import AppKit
import SwiftUI
import XCTest

@testable import ClaudeProfileSwitcherCore

/// Counts checks and answers when the test says so.
private actor GatedRunner: ClaudeCodeRunning {
    private(set) var checks = 0
    private var waiting: [CheckedContinuation<Bool, Never>] = []

    nonisolated func executableURL() -> URL? { URL(fileURLWithPath: "/usr/bin/true") }
    nonisolated func logout(configDirectory: URL?) async throws {}

    func authStatus(configDirectory: URL) async throws -> ClaudeCodeAuthStatus {
        checks += 1
        return ClaudeCodeAuthStatus(loggedIn: await withCheckedContinuation { waiting.append($0) })
    }

    func answer(_ signedIn: Bool) {
        waiting.removeFirst().resume(returning: signedIn)
    }

    func waitForChecks(_ count: Int) async {
        while checks < count { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

@MainActor
final class SignInStatusTests: XCTestCase {
    private func eventually(
        _ what: String, timeout: TimeInterval = 15, line: UInt = #line, _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out waiting for: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testSimultaneousChecksShareOneProcess() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let runner = GatedRunner()
        let inspector = CredentialsInspector(
            store: ProfileStore(supportRoot: tmp), canonicalDesktopPath: tmp, claudeCodeRunner: runner)
        let first = Task { await inspector.inspectCLIWithKeychain(directory: tmp) }
        await runner.waitForChecks(1)
        let second = Task { await inspector.inspectCLIWithKeychain(directory: tmp) }
        try await Task.sleep(for: .milliseconds(50))
        await runner.answer(true)

        let states = [await first.value.state, await second.value.state]
        XCTAssertEqual(states, [.signedIn, .signedIn])
        let checks = await runner.checks
        XCTAssertEqual(checks, 1)
    }

    func testAnswerFromBeforeASignOutIsNotReused() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let store = ProfileStore(supportRoot: tmp)
        let profile = Profile(name: "Work")
        let runner = GatedRunner()
        let inspector = CredentialsInspector(store: store, canonicalDesktopPath: tmp, claudeCodeRunner: runner)
        let directory = store.cliDirectory(profile)

        let before = Task { await inspector.inspectCLIWithKeychain(directory: directory) }
        await runner.waitForChecks(1)
        await inspector.invalidateCLIStatus(for: profile)
        await runner.answer(true)
        _ = await before.value

        let after = Task { await inspector.inspectCLIWithKeychain(directory: directory) }
        await runner.waitForChecks(2)
        await runner.answer(false)
        let state = await after.value.state
        XCTAssertEqual(state, .signedOut)
    }

    // MARK: - View model

    private func makeViewModel(in tmp: URL) async throws -> (vm: AppViewModel, profile: Profile) {
        let fm = FileManager.default
        for path in ["home/.claude", "home/Library/Application Support/Claude"] {
            try fm.createDirectory(at: tmp.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let vm = AppViewModel(environment: ["CPS_TEST_ROOT": tmp.path])
        // Errors go to `lastError` instead of a modal alert.
        vm.profilesWindowVisible = true
        vm.sheet = nil
        try vm.manager.runFirstRunMigration()
        return (vm, try XCTUnwrap(vm.store.activeProfile))
    }

    func testBadgeNeverFlashesSignedOutWhileChecking() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)
        XCTAssertEqual(vm.status(for: profile).cli.state, .checking, "unknown is not the same as signed out")

        vm.refreshLoginStatuses()
        await eventually("first answer") { vm.status(for: profile).cli.state == .signedOut }

        let credentials = vm.store.cliDirectory(profile).appendingPathComponent(".credentials.json")
        try Data("{}".utf8).write(to: credentials)
        vm.refreshLoginStatuses()
        XCTAssertEqual(vm.status(for: profile).cli.state, .signedIn)

        // The file is gone but Claude Code hasn't answered yet: keep the last state.
        try FileManager.default.removeItem(at: credentials)
        vm.refreshLoginStatuses()
        XCTAssertEqual(vm.status(for: profile).cli.state, .signedIn)
        await eventually("second answer") { vm.status(for: profile).cli.state == .signedOut }
    }

    func testTerminalSignInUpdatesTheBadgeWithoutBlockingTheApp() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)

        vm.signIn(profile, method: .cli)
        await eventually("terminal opened") { vm.isWaitingForTerminalSignIn(profile) && !vm.isSwitching }
        await eventually("badge") { vm.status(for: profile).cli.isSignedIn }
        await eventually("done waiting") { !vm.isWaitingForTerminalSignIn(profile) }
        XCTAssertNil(vm.lastError)
        XCTAssertNil(vm.signInFailure)
    }

    func testWaitingForTheTerminalCanBeStopped() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)
        vm.signIn(profile, method: .cli)
        await eventually("terminal opened") { vm.isWaitingForTerminalSignIn(profile) }
        vm.stopWaitingForTerminalSignIn(profile)
        XCTAssertFalse(vm.isWaitingForTerminalSignIn(profile))
        await eventually("sign-in task ended") { !vm.isSwitching }

        // Its page has the instructions and Cancel, wherever it was started.
        let work = try vm.manager.createProfile(name: "Work")
        vm.page = .settings(.general)
        vm.signIn(work, method: .cli)
        XCTAssertEqual(vm.shownPage, .profile(work.id))
        vm.cancelSignIn()
        await eventually("sign-in task ended") { !vm.isSwitching }
    }

    // MARK: - Window flows

    func testCreatingAProfileLeadsToSignInAndErrorsStayInTheForm() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)

        vm.sheet = .newProfile
        XCTAssertThrowsError(try vm.createProfile(named: first.name))
        XCTAssertEqual(vm.sheet, .newProfile, "the form stays open")
        XCTAssertNil(vm.lastError)

        try vm.createProfile(named: "Work")
        let work = try XCTUnwrap(vm.store.profiles.first { $0.name == "Work" })
        XCTAssertEqual(vm.sheet?.id, WindowSheet.signIn(work).id)
    }

    func testSetupUsesTheChosenNameAndEndsWithSignIn() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        for path in ["home/.claude", "home/Library/Application Support/Claude"] {
            try FileManager.default.createDirectory(
                at: tmp.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let vm = AppViewModel(environment: ["CPS_TEST_ROOT": tmp.path])
        // There is no terminal helper to install in the test bundle.
        vm.runAlert = { _ in .alertFirstButtonReturn }
        XCTAssertEqual(vm.sheet, .setup, "setup opens by itself on first launch")
        XCTAssertEqual(vm.plannedSetup, .adopt)

        XCTAssertEqual(vm.frameHex, vm.store.unusedColor())
        vm.setupColor = "#123456"
        XCTAssertEqual(vm.frameHex, "#123456", "the window shows the color while it is chosen")

        vm.performSetup(profileName: "  ")
        await eventually("problem shown in the sheet") { vm.setupError != nil && !vm.isSwitching }
        XCTAssertEqual(vm.sheet, .setup)

        vm.performSetup(profileName: "Private")
        await eventually("sign-in sheet") { vm.sheet != .setup }
        let active = try XCTUnwrap(vm.store.activeProfile)
        XCTAssertEqual(active.name, "Private")
        XCTAssertEqual(active.colorHex, "#123456")
        XCTAssertEqual(vm.frameHex, "#123456")
        XCTAssertEqual(vm.sheet?.id, WindowSheet.signIn(active).id)
        XCTAssertNil(vm.setupError)
    }

    func testSignOutAndSwitchAskFirst() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)
        let credentials = vm.store.cliDirectory(profile).appendingPathComponent(".credentials.json")
        try Data("{}".utf8).write(to: credentials)
        var asked: [String] = []
        var answer = NSApplication.ModalResponse.alertSecondButtonReturn
        vm.runAlert = {
            asked.append($0.messageText)
            return answer
        }

        vm.requestSignOut(profile, surface: .cli)
        XCTAssertEqual(asked, ["Sign “\(profile.name)” out of Claude Code?"])
        XCTAssertFalse(vm.isSwitching, "Cancel does nothing")

        answer = .alertFirstButtonReturn
        vm.requestSignOut(profile, surface: .cli)
        await eventually("signed out") { !vm.isSwitching }
        XCTAssertFalse(FileManager.default.fileExists(atPath: credentials.path))

        // Switching only asks when Claude Desktop is open.
        asked = []
        try vm.createProfile(named: "Work")
        let work = try XCTUnwrap(vm.store.profiles.first { $0.name == "Work" })
        try await vm.manager.claudeApp.launchClaude()
        answer = .alertSecondButtonReturn
        vm.requestSwitch(to: work)
        XCTAssertEqual(asked, ["Switch to “Work”?"])
        XCTAssertEqual(vm.store.activeProfileID, profile.id)
    }

    func testMenuSaysWhatIsMissing() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)
        XCTAssertNotEqual(vm.signInNote(for: profile), "Not signed in to Claude Code", "not known yet")

        vm.refreshLoginStatuses()
        await eventually("signed out") { vm.signInNote(for: profile) == "Not signed in" }

        try Data(#"{"oauth:tokenCache":"x"}"#.utf8).write(
            to: tmp.appendingPathComponent("home/Library/Application Support/Claude/config.json"))
        vm.refreshLoginStatuses()
        await eventually("Desktop only") { vm.signInNote(for: profile) == "Not signed in to Claude Code" }

        try Data("{}".utf8).write(to: vm.store.cliDirectory(profile).appendingPathComponent(".credentials.json"))
        vm.refreshLoginStatuses()
        await eventually("both") { vm.signInNote(for: profile) == nil }
        XCTAssertEqual(vm.signInText(for: profile), "Signed in")

        // Not known is not the same as signed in.
        try Data("{broken".utf8).write(
            to: tmp.appendingPathComponent("home/Library/Application Support/Claude/config.json"))
        vm.refreshLoginStatuses()
        await eventually("unknown") { vm.signInText(for: profile) == "Can’t check the sign-in right now" }
    }

    func testRepairingTheClaudeFolderUpdatesTheWindow() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, _) = try await makeViewModel(in: tmp)
        let desktop = tmp.appendingPathComponent("home/Library/Application Support/Claude")
        try FileManager.default.removeItem(at: desktop)
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        vm.refreshForWindow()
        XCTAssertNotEqual(vm.layoutHealth, .healthy)
        XCTAssertEqual(vm.frameHex, ProfileTheme.off, "no profile is in use")

        vm.runDiagnostics()
        await eventually("finding") { vm.diagnosticFindings.contains { $0.repair == .useCurrentDesktop } }
        vm.runAlert = { _ in .alertFirstButtonReturn }
        vm.applyRepair(.useCurrentDesktop)
        await eventually("window knows") { vm.layoutHealth == .healthy }
    }

    func testPanelFollowsTheStateOfTheApp() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)
        try vm.createProfile(named: "Work")
        let model = SwitcherModel(vm: vm)
        model.open()
        XCTAssertEqual(model.rows.map(\.profile.name), [profile.name, "Work"])

        try await vm.manager.disableAndRestore(targetProfile: profile)
        vm.refreshForWindow()
        model.open()
        XCTAssertFalse(model.showsProfiles)
        XCTAssertEqual(model.rows, [], "nothing to switch to while turned off")
        XCTAssertEqual(vm.frameHex, ProfileTheme.off)
        var actions: [SwitcherModel.Action] = []
        model.perform = { actions.append($0) }
        for key in [SwitcherModel.Key.enter(option: false), .enter(option: true), .command("2"), .command("n")] {
            XCTAssertTrue(model.handle(key))
        }
        XCTAssertEqual(actions, [])
        XCTAssertTrue(model.handle(.command(",")))
        XCTAssertEqual(actions, [.settings], "settings are always there")
    }

    func testEscStopsEditingWithoutRenaming() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)
        var isDone = false
        let window = NSWindow(
            contentViewController: NSHostingController(
                rootView: ProfileEditor(vm: vm, profile: profile) { isDone = true }))
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.layoutIfNeeded()
        func field(in view: NSView?) -> NSTextField? {
            guard let view else { return nil }
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        let name = try XCTUnwrap(field(in: window.contentView))
        XCTAssertTrue(window.makeFirstResponder(name))
        let editor = try XCTUnwrap(name.currentEditor() as? NSTextView)
        editor.insertText("Unfinished", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        let esc = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
            ))
        vm.setColor(profile, hex: "#123456")
        XCTAssertTrue(window.performKeyEquivalent(with: esc))
        await eventually("closed") { isDone }
        XCTAssertEqual(vm.store.profiles.first?.name, profile.name)
    }

    func testTheWindowShowsTheRightPage() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        XCTAssertEqual(vm.shownPage, .profile(first.id), "the active one, without a choice")

        try vm.createProfile(named: "Work", colorHex: "#654321")
        let work = try XCTUnwrap(vm.store.profiles.last)
        XCTAssertEqual(work.colorHex, "#654321")
        XCTAssertEqual(vm.shownPage, .profile(work.id), "a new one is shown at once")
        XCTAssertEqual(vm.frameHex, first.colorHex, "looking at another doesn't change the frame")
        XCTAssertTrue(vm.isActive(first))

        // Whoever looks at the active profile sees the next one after a switch.
        vm.page = .profile(first.id)
        await vm.switchTo(work)?.value
        XCTAssertEqual(vm.shownPage, .profile(work.id))
        XCTAssertEqual(vm.frameHex, vm.store.activeProfile?.colorHex)
        XCTAssertNil(vm.switchingTo)

        // Someone who reads the settings isn't moved.
        vm.page = .settings(.terminal)
        await vm.switchTo(first)?.value
        XCTAssertEqual(vm.shownPage, .settings(.terminal))

        vm.page = .profile(work.id)
        vm.delete(work)
        XCTAssertEqual(vm.shownPage, .profile(first.id), "a deleted one gives way to the active one")

        var opened = 0
        vm.openWindow = { opened += 1 }
        vm.showWindow(.settings(.repair))
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(vm.shownPage, .settings(.repair))

        vm.sheet = .newProfile
        vm.showWindow(sheet: .update)
        XCTAssertEqual(vm.sheet, .newProfile, "a form someone fills in stays")
        vm.sheet = nil
        vm.showWindow(sheet: .update)
        XCTAssertEqual(vm.sheet, .update)
    }

    func testAThemeKeepsItsColorsWhenYouSwitch() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        try vm.createProfile(named: "Work", colorHex: "#654321")
        let work = try XCTUnwrap(vm.store.profiles.last)
        XCTAssertEqual(vm.theme, .profile, "nothing changes by itself")
        XCTAssertEqual(vm.framePalette, ThemePalette(first.colorHex))
        XCTAssertEqual(vm.palette(for: work.colorHex), ThemePalette("#654321"))

        vm.theme = .ocean
        XCTAssertEqual(vm.framePalette, AppTheme.ocean.palette)
        XCTAssertEqual(vm.palette(for: work.colorHex), AppTheme.ocean.palette)
        await vm.switchTo(work)?.value
        XCTAssertEqual(vm.framePalette, AppTheme.ocean.palette)
        XCTAssertEqual(vm.store.profiles.last?.colorHex, "#654321", "profiles keep their own")

        // Setup shows the color someone is choosing.
        vm.sheet = .setup
        XCTAssertEqual(vm.framePalette, ThemePalette(vm.frameHex))
        vm.sheet = nil
        vm.theme = .profile
        XCTAssertEqual(vm.framePalette, ThemePalette("#654321"))
    }

    func testUsageOfEachProfileIsShown() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        try vm.createProfile(named: "Work", colorHex: "#654321")
        let work = try XCTUnwrap(vm.store.profiles.last)
        XCTAssertNil(vm.tokenUsage[first.id], "counted only when someone looks")
        let now = Date()
        for (profile, tokens) in [(first, 1_000), (work, 2_000)] {
            let cli = vm.store.cliDirectory(profile)
            let history = cli.appendingPathComponent("projects/p", isDirectory: true)
            try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
            let time = now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            try """
            {"type":"assistant","timestamp":"\(time)","message":{"id":"m","usage":{"output_tokens":\(tokens)}}}

            """.write(to: history.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
            try """
            {"read_at":\(now.timeIntervalSince1970),"rate_limits":{"five_hour":{"used_percentage":62.6,\
            "resets_at":\(now.timeIntervalSince1970 + 3600)}}}
            """.write(to: cli.appendingPathComponent(PlanUsage.filename), atomically: true, encoding: .utf8)
            try "{}".write(to: cli.appendingPathComponent(".credentials.json"), atomically: true, encoding: .utf8)
            let desktop =
                profile.id == first.id ? vm.manager.desktopCanonicalPath : vm.store.desktopDirectory(profile)
            try #"{"oauth:tokenCache":"x"}"#.write(
                to: desktop.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        }
        vm.refreshLoginStatuses()
        await vm.refreshUsage()
        XCTAssertEqual(vm.tokenUsage[first.id]?.lastSevenDays.total, 1_000)
        XCTAssertEqual(vm.tokenUsage[work.id]?.lastSevenDays.total, 2_000)
        XCTAssertEqual(vm.planUsage[first.id]?.fiveHour?.leftText, "37% left")
        for profile in [first, work] {
            let note = vm.menuNote(for: profile)
            XCTAssertEqual(note?.hasPrefix("37% left ("), true, note ?? "nothing")
            XCTAssertEqual(vm.ring(for: profile), .usage([0.626, nil]))
        }
    }

    func testEnterpriseSpendRefreshesInThePanelAndWindow() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)
        let cli = vm.store.cliDirectory(profile)
        let cached = """
            {"oauthAccount":{"accountUuid":"a","organizationType":"claude_enterprise","seatTier":"enterprise_usage_based"},
            "cachedUsageUtilization":{"accountUuid":"a","fetchedAtMs":\(Date.now.timeIntervalSince1970 * 1000),
            "utilization":{"limits":[],"extra_usage":{"is_enabled":true,"monthly_limit":40000,"used_credits":4000}}}}
            """
        try cached.write(to: cli.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        vm.refreshLoginStatuses()
        await eventually("signed out") { vm.status(for: profile).cli.state == .signedOut }
        await vm.refreshUsage()
        XCTAssertNil(vm.planUsage[profile.id], "a signed-out account cannot refresh its cached balance")
        XCTAssertEqual(vm.ring(for: profile), .none)

        let report = """
            {"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{
            "rate_limits_available":true,"rate_limits":{"limits":[],"extra_usage":{
            "is_enabled":true,"monthly_limit":40000,"used_credits":15000,"currency":"USD","decimal_places":2}}}}}
            """.replacingOccurrences(of: "\n", with: "")
        try report.write(to: cli.appendingPathComponent("test-usage-answer.jsonl"), atomically: true, encoding: .utf8)
        try Asking(folder: cli).signIn()
        let desktop = vm.manager.desktopCanonicalPath.appendingPathComponent("config.json")
        try #"{"oauth:tokenCache":"x"}"#.write(to: desktop, atomically: true, encoding: .utf8)
        // The user signed in from a terminal while the panel stayed open.
        await vm.refreshUsage()
        await eventually("new balance after sign-in") { vm.planUsage[profile.id]?.spend?.used == 150 }
        let usage = try XCTUnwrap(vm.planUsage[profile.id])
        XCTAssertEqual(usage.spend?.used, 150)
        XCTAssertEqual(usage.spend?.limit, 400)
        XCTAssertEqual(vm.ring(for: profile), .usage([0.375]))
        XCTAssertEqual(vm.menuNote(for: profile), usage.summary())
        XCTAssertEqual(PlanUsage.read(cliDirectory: cli), usage)
        let asking = Asking(folder: cli)
        asking.forgetQuestion()
        await vm.refreshUsage()
        XCTAssertFalse(asking.wasAsked, "opening both surfaces shares the recent request")
    }

    func testClaudeCodeIsAskedForTheLimitsOfEveryProfile() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        for name in ["Work", "Signed out", "No limits", "Fifth"] {
            try vm.createProfile(named: name, colorHex: "#654321")
        }
        let profiles = vm.store.profiles
        func answer(_ profile: Profile, _ percent: Int) throws {
            let resets = Date.now.addingTimeInterval(3600).formatted(.iso8601)
            try """
            {"type":"assistant","usage_report":{"rate_limits":{"limits":[{"kind":"session","percent":\(percent),\
            "resets_at":"\(resets)"}]}}}
            """.write(
                to: vm.store.cliDirectory(profile).appendingPathComponent("test-usage-answer.jsonl"), atomically: true,
                encoding: .utf8)
        }
        for (index, profile) in profiles.enumerated() where profile.name != "Fifth" {
            try answer(profile, 10 + index)
        }
        // Signed in with an API key, for one.
        try #"{"type":"assistant","message":{}}"#.write(
            to: vm.store.cliDirectory(profiles[3]).appendingPathComponent("test-usage-answer.jsonl"), atomically: true,
            encoding: .utf8)
        for profile in profiles where profile.name != "Signed out" {
            try "{}".write(
                to: vm.store.cliDirectory(profile).appendingPathComponent(".credentials.json"), atomically: true,
                encoding: .utf8)
        }
        XCTAssertEqual(vm.missingLimits(for: first), .asking)
        vm.refreshLoginStatuses()
        await eventually("all signed in, or out") {
            profiles.allSatisfy { vm.status(for: $0).cli.state == ($0.id == profiles[2].id ? .signedOut : .signedIn) }
        }
        await vm.refreshUsage()
        XCTAssertEqual(
            profiles.map { vm.planUsage[$0.id]?.fiveHour?.usedPercentage }, [10, 11, nil, nil, nil],
            "also of profiles that are not in use")
        XCTAssertEqual(vm.missingLimits(for: profiles[4]), .failed, "not the same as having none")
        XCTAssertEqual(vm.missingLimits(for: profiles[2]), .signedOut)
        XCTAssertEqual(vm.missingLimits(for: profiles[3]), MissingLimits.none)
        XCTAssertEqual(vm.ring(for: first), .usage([0.1, nil]), "the weekly ring keeps its place")
        XCTAssertEqual(vm.ring(for: profiles[3]), .none)
        try """
        {"oauthAccount":{"accountUuid":"a"},"cachedUsageUtilization":{"accountUuid":"a",\
        "fetchedAtMs":\(Date.now.timeIntervalSince1970 * 1000),"utilization":{"extra_usage":\
        {"is_enabled":true,"monthly_limit":null,"used_credits":1200,"utilization":null,"currency":"USD"}}}}
        """.write(
            to: vm.store.cliDirectory(profiles[3]).appendingPathComponent(".claude.json"), atomically: true,
            encoding: .utf8)
        await vm.refreshUsage()
        XCTAssertEqual(vm.planUsage[profiles[3].id]?.spend?.used, 12)
        XCTAssertEqual(vm.ring(for: profiles[3]), .none, "nothing to measure against")

        // Asking starts a whole Claude Code, so not every time.
        try answer(first, 90)
        await vm.refreshUsage()
        XCTAssertEqual(vm.planUsage[first.id]?.fiveHour?.usedPercentage, 10)

        // The next account has its own limits.
        try await vm.manager.signOut(first, surfaces: [.cli])
        vm.refreshFromDisk()
        XCTAssertNil(vm.planUsage[first.id])
    }

    /// Files that `TestModeClaudeCodeRunner` reads and leaves.
    private struct Asking {
        let folder: URL
        var wasAsked: Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent("test-usage-asked").path)
        }

        func signIn() throws { try write("{}", ".credentials.json") }
        func account(_ id: String) throws { try write(#"{"oauthAccount":{"accountUuid":"\#(id)"}}"#, ".claude.json") }
        func answer(_ percent: Int) throws {
            try write(
                #"{"usage_report":{"rate_limits":{"limits":[{"kind":"session","percent":\#(percent),"resets_at":null}]}}}"#,
                "test-usage-answer.jsonl")
        }
        func hold() throws { try write("", "test-usage-wait") }
        func release() { remove("test-usage-wait") }
        func forgetQuestion() { remove("test-usage-asked") }

        private func write(_ text: String, _ name: String) throws {
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        private func remove(_ name: String) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    func testNothingIsMovedWhileClaudeCodeIsAsked() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, _) = try await makeViewModel(in: tmp)
        for name in ["B", "C", "D", "E"] { try vm.createProfile(named: name, colorHex: "#654321") }
        let profiles = vm.store.profiles
        let asking = profiles.map { Asking(folder: vm.store.cliDirectory($0)) }
        for (index, one) in asking.enumerated() {
            try one.signIn()
            try one.answer(index)
            try one.hold()
        }
        vm.refreshLoginStatuses()
        let looking = Task { await vm.refreshUsage() }
        await eventually("asked") { asking.filter(\.wasAsked).count == 3 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(asking.map(\.wasAsked), [true, true, true, false, false], "each is a whole Claude Code")

        vm.delete(profiles[1])
        XCTAssertTrue(vm.isSwitching)
        XCTAssertEqual(vm.store.profiles.count, 5, "Claude Code would make its folder anew")
        await eventually("the window says why nothing happens") { vm.isWaitingForClaudeCode }
        for one in asking { one.release() }
        await looking.value
        await eventually("deleted") { !vm.isSwitching }
        XCTAssertNil(vm.lastError)
        XCTAssertFalse(vm.isWaitingForClaudeCode)
        XCTAssertEqual(vm.store.profiles.map(\.name), [profiles[0].name, "C", "D", "E"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: asking[1].folder.path))
        XCTAssertEqual(asking.map(\.wasAsked), [true, false, true, false, false], "the others don't start any more")

        vm.sheet = .copyConfig(profiles[0])
        await vm.refreshUsage()
        XCTAssertFalse(asking[3].wasAsked, "it changes a file that is compared")
        vm.sheet = nil
        await vm.refreshUsage()
        XCTAssertEqual(vm.store.profiles.map { vm.planUsage[$0.id]?.fiveHour?.usedPercentage }, [0, 2, 3, 4])
    }

    func testSignInWaitsForClaudeCodeAndCanBeCancelled() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        try vm.createProfile(named: "Work", colorHex: "#654321")
        let work = try XCTUnwrap(vm.store.profiles.last)
        vm.sheet = nil
        let (one, other) = (
            Asking(folder: vm.store.cliDirectory(first)), Asking(folder: vm.store.cliDirectory(work))
        )
        try one.hold()
        try one.signIn()
        try one.answer(1)
        try other.answer(2)
        vm.refreshLoginStatuses()
        let looking = Task { await vm.refreshUsage() }
        await eventually("asked") { one.wasAsked }
        vm.signIn(work, method: .cli)
        await eventually("says that it is under way") { vm.signInStatusText != nil }
        vm.cancelSignIn()
        await eventually("cancelled, though Claude Code is still asking") { !vm.isSwitching }
        XCTAssertFalse(vm.isWaitingForTerminalSignIn(work))
        XCTAssertNil(vm.signInFailure)

        // Signed in elsewhere while another is asked: its turn comes right after.
        await eventually("signed out") { vm.status(for: work).cli.state == .signedOut }
        try other.signIn()
        vm.refreshLoginStatuses()
        one.release()
        await looking.value
        await eventually("asked too") { vm.planUsage[work.id]?.fiveHour?.usedPercentage == 2 }
    }

    func testLimitsFollowTheAccount() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)
        let asking = Asking(folder: vm.store.cliDirectory(profile))
        try asking.answer(77)
        await vm.refreshUsage()
        XCTAssertFalse(asking.wasAsked, "nobody knows yet whether it is signed in")
        XCTAssertEqual(vm.missingLimits(for: profile), .asking)
        vm.refreshLoginStatuses()
        await eventually("signed out") { vm.status(for: profile).cli.state == .signedOut }
        await vm.refreshUsage()
        XCTAssertFalse(asking.wasAsked)

        // Someone looks, so the numbers come at once.
        try asking.account("a")
        try asking.hold()
        try asking.signIn()
        vm.refreshLoginStatuses()
        await eventually("asked") { asking.wasAsked }
        // Another one signs in before the answer is there.
        try asking.account("b")
        asking.forgetQuestion()
        // Holds back the next question, to see what became of this one.
        vm.sheet = .copyConfig(profile)
        asking.release()
        await vm.refreshUsage()
        XCTAssertNil(vm.planUsage[profile.id], "it is about the first account")
        vm.sheet = nil
        try asking.answer(12)
        await vm.refreshUsage()
        XCTAssertTrue(asking.wasAsked, "does not wait five minutes")
        XCTAssertEqual(vm.planUsage[profile.id]?.fiveHour?.usedPercentage, 12)

        // Also when nothing was being asked.
        try asking.account("c")
        try asking.answer(5)
        await vm.refreshUsage()
        XCTAssertEqual(vm.planUsage[profile.id]?.fiveHour?.usedPercentage, 5)
    }

    func testVoiceOverHearsUsageOfAProfileThatIsNotSignedInToDesktop() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)
        let asking = Asking(folder: vm.store.cliDirectory(profile))
        try asking.signIn()
        try asking.answer(30)
        vm.refreshLoginStatuses()
        await vm.refreshUsage()
        XCTAssertEqual(vm.menuNote(for: profile), "Not signed in to Claude Desktop")
        let spoken = try XCTUnwrap(vm.spokenNote(for: profile))
        XCTAssertTrue(spoken.hasPrefix("Not signed in to Claude Desktop, 70% left ("), spoken)
    }

    /// Below the list, until someone goes to another profile.
    func testThePanelShowsTheUsageOfTheProfileThatIsLookedAt() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        try vm.createProfile(named: "Work", colorHex: "#654321")
        let work = try XCTUnwrap(vm.store.profiles.last)
        vm.refreshFromDisk()
        let model = SwitcherModel(vm: vm)
        var pointer = CGPoint.zero
        model.pointer = { pointer }
        model.open()
        XCTAssertEqual(model.selection, work.id, "Return switches")
        XCTAssertEqual(model.usageProfile?.id, first.id)
        model.hover(work.id)
        XCTAssertEqual(model.usageProfile?.id, first.id, "the panel opened under a pointer that lies still")
        pointer.x = 5
        model.hover(work.id)
        XCTAssertEqual(model.usageProfile?.id, work.id)
        XCTAssertTrue(model.handle(.down))
        XCTAssertEqual(model.usageProfile?.id, first.id)
        model.query = "wo"
        XCTAssertEqual(model.usageProfile?.id, work.id)
        model.query = "nobody"
        XCTAssertEqual(model.usageProfile?.id, first.id)
        model.open()
        XCTAssertEqual(model.usageProfile?.id, first.id)
    }

    /// The buttons at the bottom must be on the screen, however many profiles there are.
    func testThePanelIsNeverTallerThanTheScreen() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, _) = try await makeViewModel(in: tmp)
        vm.refreshFromDisk()
        let model = SwitcherModel(vm: vm)
        func height(on screen: CGFloat = .infinity) -> CGFloat {
            model.maxHeight = screen
            return NSHostingView(rootView: SwitcherView(model: model) { _ in }).fittingSize.height
        }
        var full = height()
        for count in 2...12 {
            try vm.createProfile(named: "Profile \(count)", colorHex: "#654321")
            let row: CGFloat = count < 8 ? 50 : count == 8 ? 27 : 0
            XCTAssertEqual(height(), full + row, accuracy: 0.5, "\(count) profiles")
            full = height()
            XCTAssertEqual(height(on: full + 100), full, accuracy: 0.5, "no empty space")
            if count > 4 { XCTAssertEqual(height(on: 480), min(full, 480), accuracy: 0.5, "\(count) profiles") }
        }
        XCTAssertGreaterThan(full, 600)
    }

    func testAFailedSwitchKeepsThePageAndTheFrame() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        let work = try vm.manager.createProfile(name: "Work")
        try FileManager.default.removeItem(at: vm.store.desktopDirectory(work))
        vm.runAlert = { _ in .alertFirstButtonReturn }
        await vm.switchTo(work)?.value
        XCTAssertEqual(vm.store.activeProfileID, first.id)
        XCTAssertEqual(vm.shownPage, .profile(first.id))
        XCTAssertEqual(vm.frameHex, first.colorHex)
        XCTAssertNil(vm.switchingTo)
    }

    func testDesktopStaysClosedWhenAFailedSetupNeedsRepair() async throws {
        for needsRepair in [true, false] {
            let (tmp, cleanup) = try TestSupport.makeTempDirectory()
            defer { cleanup() }
            let fm = FileManager.default
            let home = tmp.appendingPathComponent("home")
            try fm.createDirectory(
                at: home.appendingPathComponent("Library/Application Support/Claude"), withIntermediateDirectories: true
            )
            // Setup refuses a linked folder.
            try fm.createDirectory(at: home.appendingPathComponent("dotfiles"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(
                at: home.appendingPathComponent(".claude"), withDestinationURL: home.appendingPathComponent("dotfiles"))
            let vm = AppViewModel(environment: ["CPS_TEST_ROOT": tmp.path])
            vm.runAlert = { _ in .alertFirstButtonReturn }
            try await vm.manager.claudeApp.launchClaude()
            if needsRepair {
                try Data("{}".utf8).write(
                    to: vm.store.supportDirectory.appendingPathComponent("operation-journal.json"))
            }

            vm.performSetup(profileName: "Personal")
            await eventually("failed") { vm.setupError != nil && !vm.isSwitching }

            XCTAssertEqual(vm.manager.claudeApp.isClaudeRunning, !needsRepair)
        }
    }

    func testAlertTitleIsTheFirstSentence() {
        let long = AlertText("Couldn’t open claude.ai. Check your connection. Then try again.")
        XCTAssertEqual(long.title, "Couldn’t open claude.ai.")
        XCTAssertEqual(long.detail, "Check your connection. Then try again.")
        XCTAssertEqual(AlertText("Copied").title, "Copied")
        XCTAssertEqual(AlertText("Copied").detail, "")
        XCTAssertEqual(AlertText("").title, "")
    }

    func testPanelIsUsedFromTheKeyboard() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        let work = try vm.manager.createProfile(name: "Work")
        let elsewhere = try vm.manager.createProfile(name: "Elsewhere")
        let last = try vm.manager.createProfile(name: "Café")
        try FileManager.default.removeItem(at: vm.store.desktopDirectory(elsewhere))
        vm.refreshFromDisk()
        await vm.surfaces.refresh()
        let model = SwitcherModel(vm: vm)
        var actions: [SwitcherModel.Action] = []
        model.perform = { actions.append($0) }
        func press(_ keys: SwitcherModel.Key...) -> [SwitcherModel.Action] {
            actions = []
            for key in keys { XCTAssertTrue(model.handle(key), "\(key)") }
            return actions
        }

        model.open()
        XCTAssertEqual(model.selection, work.id, "Return alone goes to another profile")
        XCTAssertEqual(press(.enter(option: false)), [.switchTo(work.id)])
        XCTAssertEqual(press(.enter(option: true)), [.openClaudeCode(work.id)])

        // The one that is not set up here can't be chosen, in any way.
        _ = press(.down)
        XCTAssertEqual(model.selection, last.id)
        model.pointer = { CGPoint(x: 1, y: 1) }
        model.hover(elsewhere.id)
        XCTAssertEqual(model.selection, last.id)
        XCTAssertEqual(press(.command("3")), [])
        _ = press(.down)
        XCTAssertEqual(model.selection, first.id, "around the end")
        XCTAssertEqual(press(.enter(option: false)), [.close], "already active")
        _ = press(.up)
        XCTAssertEqual(model.selection, last.id)

        // Search ignores case and accents, and keeps the numbers.
        model.query = "CAFE"
        XCTAssertEqual(model.rows.map(\.number), [4])
        XCTAssertEqual(press(.enter(option: false)), [.switchTo(last.id)])
        model.query = "nobody"
        XCTAssertNil(model.selection)
        XCTAssertEqual(press(.enter(option: false), .down), [])
        XCTAssertEqual(press(.escape), [], "first clears the search")
        XCTAssertEqual(model.query, "")
        XCTAssertEqual(press(.escape), [.close])

        XCTAssertEqual(press(.command("2")), [.switchTo(work.id)])
        XCTAssertEqual(press(.command("9")), [])
        XCTAssertEqual(
            press(.command(","), .command("n"), .command("w"), .command("q")), [.settings, .newProfile, .close, .quit])
        XCTAssertFalse(model.handle(.command("v")), "paste is for the search field")

        // Nothing else while a switch is under way.
        vm.isSwitching = true
        XCTAssertEqual(press(.command("2")), [])
        vm.isSwitching = false
        model.progress = work
        XCTAssertEqual(press(.escape, .enter(option: false), .command("q")), [])
    }

    func testTheWindowKeepsASmallestSize() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, _) = try await makeViewModel(in: tmp)
        let window = AppShell.makeWindow(vm)
        window.layoutIfNeeded()
        XCTAssertEqual(window.frame.size, CGSize(width: 860, height: 660))
        await eventually("smallest size known") { window.contentMinSize.width >= 760 }
        window.setFrame(CGRect(x: 0, y: 0, width: 293, height: 300), display: false)
        await eventually("grows back") { window.frame.width >= 760 && window.frame.height >= 520 }
    }

    func testAPointerThatLiesStillDoesNotChoose() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, _) = try await makeViewModel(in: tmp)
        let work = try vm.manager.createProfile(name: "Work")
        let woodwork = try vm.manager.createProfile(name: "Woodwork")
        vm.refreshFromDisk()
        let model = SwitcherModel(vm: vm)
        var pointer = CGPoint(x: 10, y: 10)
        model.pointer = { pointer }

        model.open()
        model.hover(woodwork.id)
        XCTAssertEqual(model.selection, work.id, "the panel opened under the pointer")
        model.query = "wo"
        model.hover(woodwork.id)
        XCTAssertEqual(model.selection, work.id, "the list moved, not the pointer")
        pointer.x += 1
        model.hover(woodwork.id)
        XCTAssertEqual(model.selection, woodwork.id)
        XCTAssertTrue(model.handle(.up))
        model.hover(woodwork.id)
        XCTAssertEqual(model.selection, work.id, "the arrow keys win over a pointer that lies still")
    }

    func testPanelOpenedDuringASwitchShowsIt() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, _) = try await makeViewModel(in: tmp)
        let work = try vm.manager.createProfile(name: "Work")
        let model = SwitcherModel(vm: vm)
        let switching = vm.switchTo(work)
        await eventually("under way") { vm.switchingTo != nil || vm.isActive(work) }
        if vm.switchingTo != nil {
            model.open()
            XCTAssertEqual(model.progress?.id, work.id)
        }
        await switching?.value
        model.open()
        XCTAssertNil(model.progress)
    }

    func testSetupCanNotBeLeftHalfway() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, _) = try await makeViewModel(in: tmp)
        let shell = AppShell(vm: vm, opensWindowAtLaunch: false)
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        XCTAssertEqual(shell.applicationShouldTerminate(.shared), .terminateNow)

        vm.sheet = .setup
        XCTAssertTrue(shell.windowShouldClose(window), "nothing has started yet")
        vm.isSwitching = true
        XCTAssertFalse(shell.windowShouldClose(window))
        XCTAssertEqual(shell.applicationShouldTerminate(.shared), .terminateCancel)
        vm.showWindow(sheet: .update)
        XCTAssertEqual(vm.sheet, .setup)

        vm.sheet = nil
        XCTAssertEqual(shell.applicationShouldTerminate(.shared), .terminateNow, "a sign-in can take minutes")
    }

    func testTheSuggestedColorIsKeptDuringSetup() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        for path in ["home/.claude", "home/Library/Application Support/Claude"] {
            try FileManager.default.createDirectory(
                at: tmp.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let vm = AppViewModel(environment: ["CPS_TEST_ROOT": tmp.path])
        vm.runAlert = { _ in .alertFirstButtonReturn }
        let suggested = vm.setupColor
        vm.performSetup(profileName: "Private")
        await eventually("set up") { vm.sheet != .setup }
        XCTAssertEqual(vm.store.activeProfile?.colorHex, suggested)
        XCTAssertEqual(vm.setupColor, suggested, "the window doesn't change on the way")
    }

    func testPinnedFoldersAreAlwaysShownSomewhere() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        let elsewhere = try vm.manager.createProfile(name: "Elsewhere")
        try FileManager.default.removeItem(at: vm.store.desktopDirectory(elsewhere))
        vm.refreshFromDisk()
        XCTAssertTrue(vm.showsPins(of: first))
        XCTAssertFalse(vm.showsPins(of: elsewhere), "shown under Terminal")
        try await vm.manager.disableAndRestore(targetProfile: first)
        vm.refreshForWindow()
        XCTAssertFalse(vm.showsPins(of: first))
    }

    func testPanelOpensBelowTheIcon() {
        let main = (
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visible: CGRect(x: 0, y: 0, width: 1512, height: 948)
        )
        let second = (
            frame: CGRect(x: 1512, y: 100, width: 1920, height: 1080),
            visible: CGRect(x: 1512, y: 100, width: 1920, height: 1056)
        )
        func place(_ icon: CGRect, _ pointer: CGPoint? = nil) -> CGPoint? {
            SwitcherController.place(below: icon, pointer: pointer, screens: [main, second])
        }
        XCTAssertEqual(place(CGRect(x: 900, y: 950, width: 80, height: 32)), CGPoint(x: 900, y: 943))
        XCTAssertEqual(
            place(CGRect(x: 1480, y: 950, width: 30, height: 32)),
            CGPoint(x: 1512 - SwitcherView.width - 8, y: 943), "stays on the screen")
        XCTAssertEqual(place(CGRect(x: 2000, y: 1156, width: 80, height: 24)), CGPoint(x: 2000, y: 1151))

        // What macOS says about an icon that is hidden.
        let hidden = CGRect(x: 0, y: 0, width: 73, height: 0)
        XCTAssertNil(place(hidden))
        XCTAssertNil(place(CGRect(x: 0, y: -11, width: 73, height: 22)))
        XCTAssertEqual(place(hidden, CGPoint(x: 1000, y: 981)), CGPoint(x: 980, y: 943))
        XCTAssertNil(place(hidden, CGPoint(x: 1000, y: 400)), "not in a menu bar")

        // The part of a small screen that apps can use.
        let small = (
            frame: CGRect(x: 0, y: 0, width: 1280, height: 800), visible: CGRect(x: 0, y: 70, width: 1280, height: 705)
        )
        func top(_ y: CGFloat, height: CGFloat) -> CGFloat {
            let point = CGPoint(x: 460, y: y)
            return SwitcherController.fit(
                point, height: height, area: SwitcherController.area(for: point, screens: [small])
            ).y
        }
        XCTAssertEqual(top(606, height: 470), 606, "stays where it is when there is room")
        XCTAssertEqual(top(606, height: 600), 678, "moves up when there isn't")
        XCTAssertEqual(top(606, height: 900), 770, "but never over the menu bar")
        XCTAssertEqual(top(770, height: 900), 770)
    }

    func testPanelUnderstandsTheKeyboard() throws {
        func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], _ characters: String = "") throws
            -> SwitcherModel.Key?
        {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                    keyCode: code))
            return SwitcherPanel.key(for: event)
        }
        // Arrow keys always come with these two.
        let arrow: NSEvent.ModifierFlags = [.numericPad, .function]
        XCTAssertEqual(try key(126, arrow), .up)
        XCTAssertEqual(try key(125, arrow), .down)
        XCTAssertEqual(try key(36), .enter(option: false))
        XCTAssertEqual(try key(76, .option), .enter(option: true))
        XCTAssertEqual(try key(53), .escape)
        XCTAssertEqual(try key(19, .command, "2"), .command("2"))
        XCTAssertNil(try key(19, [], "2"), "goes to the search field")
        // A French keyboard, without and with Shift, and a numeric keypad.
        XCTAssertEqual(try key(19, .command, "é"), .command("2"))
        XCTAssertEqual(try key(19, [.command, .shift], "2"), .command("2"))
        XCTAssertEqual(try key(84, [.command, .numericPad], "2"), .command("2"))
        XCTAssertEqual(try key(45, .command, "n"), .command("n"))
        XCTAssertNil(try key(45, [.command, .shift], "n"))
        XCTAssertNil(try key(125, [.shift, .numericPad, .function]))
    }

    func testOpenClaudeCodeRunsTheProfileWithoutSwitching() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        let work = try vm.manager.createProfile(name: "Work")
        let config = tmp.appendingPathComponent("config")
        // As if Terminal support is on; there is no app bundle to copy it from.
        let bin = config.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: bin.appendingPathComponent("claude-profile").path, contents: Data("#!/bin/sh".utf8),
            attributes: [.posixPermissions: 0o755])

        vm.openClaudeCode(with: work, in: tmp)
        let commands = config.appendingPathComponent("commands")
        var file: URL?
        await eventually("the command") {
            file = try? FileManager.default.contentsOfDirectory(at: commands, includingPropertiesForKeys: nil).first
            return file != nil
        }
        let script = try String(contentsOf: XCTUnwrap(file), encoding: .utf8)
        XCTAssertTrue(script.contains("cd -- '\(tmp.path)'"), script)
        XCTAssertTrue(script.contains("'run' '\(work.id.uuidString)'"), script)
        XCTAssertEqual(vm.store.activeProfileID, first.id)
        XCTAssertNil(vm.lastError)
    }

    /// `claude-profile use` goes through the same question as the menu.
    func testSwitchRequestsAreAnswered() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, first) = try await makeViewModel(in: tmp)
        let work = try vm.manager.createProfile(name: "Work")
        let folder = SwitchRequestFolder(configDirectory: tmp.appendingPathComponent("config"))
        var questions = 0
        var allows = false
        vm.runAlert = { _ in
            questions += 1
            return allows ? .alertFirstButtonReturn : .alertSecondButtonReturn
        }
        func ask(_ id: UUID) async throws -> SwitchRequest.Answer? {
            let request = SwitchRequest(profileID: id)
            try folder.send(request)
            var answer: SwitchRequest.Answer?
            await eventually("an answer") {
                answer = answer ?? folder.takeAnswer(to: request)
                return answer != nil
            }
            return answer
        }

        var answer = try await ask(first.id)
        XCTAssertEqual(answer?.outcome, .alreadyActive)
        answer = try await ask(UUID())
        XCTAssertEqual(answer?.outcome, .failed)

        try await vm.manager.claudeApp.launchClaude()
        answer = try await ask(work.id)
        XCTAssertEqual(answer?.outcome, .declined)
        XCTAssertEqual(vm.store.activeProfileID, first.id)

        allows = true
        answer = try await ask(work.id)
        XCTAssertEqual(answer?.outcome, .switched)
        XCTAssertEqual(vm.store.activeProfileID, work.id)
        XCTAssertEqual(questions, 2)

        // Came from another Mac and has no files here. Switching can't work, so
        // Claude Desktop must not be closed for it.
        let elsewhere = try vm.manager.createProfile(name: "Elsewhere")
        try FileManager.default.removeItem(at: vm.store.desktopDirectory(elsewhere))
        XCTAssertEqual(vm.localState(for: elsewhere), .setupRequired)
        try await vm.manager.claudeApp.launchClaude()
        answer = try await ask(elsewhere.id)
        XCTAssertEqual(answer?.outcome, .failed)
        XCTAssertEqual(answer?.message, "“Elsewhere” is not set up on this Mac yet.")
        XCTAssertTrue(vm.manager.claudeApp.isClaudeRunning)
        XCTAssertEqual(questions, 2)

        vm.isSwitching = true
        answer = try await ask(first.id)
        XCTAssertEqual(answer?.outcome, .failed)
        XCTAssertEqual(vm.store.activeProfileID, work.id)
    }

    func testTerminalState() {
        func state(_ installed: [Bool], helperWorks: Bool) -> TerminalState {
            TerminalState(
                shells: zip(CLIIntegrationStatus.Shell.allCases, installed).map {
                    CLIIntegrationStatus(shell: $0, installed: $1)
                }, helperWorks: helperWorks)
        }
        XCTAssertEqual(state([false, false, false], helperWorks: true), .off)
        XCTAssertEqual(state([true, true, true], helperWorks: true), .on)
        XCTAssertEqual(state([true, true, true], helperWorks: false), .needsRepair)
        XCTAssertEqual(state([true, false, false], helperWorks: true), .needsRepair)
        let leftOut = [
            CLIIntegrationStatus(shell: .zsh, installed: true),
            CLIIntegrationStatus(shell: .fish, installed: false, wanted: false),
        ]
        XCTAssertEqual(TerminalState(shells: leftOut, helperWorks: true), .on)
    }

    func testPinningAFolder() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (vm, profile) = try await makeViewModel(in: tmp)
        let folder = tmp.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertNil(try FolderPin.read(in: folder))

        vm.pinFolder(folder, to: profile)
        let file = folder.appendingPathComponent(".claude-profile")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "\(profile.name)\n")
        let pin = try XCTUnwrap(vm.pinnedFolders.first)
        XCTAssertEqual(pin.folder.path, folder.path)
        XCTAssertEqual(vm.profile(for: pin)?.id, profile.id)

        // Changing it in the list doesn't ask; that is what was clicked.
        let work = try vm.manager.createProfile(name: "Work")
        vm.runAlert = { _ in
            XCTFail("no question")
            return .alertSecondButtonReturn
        }
        vm.pinFolder(folder, to: work)
        XCTAssertEqual(vm.pinnedFolders.map(\.value), ["Work"])
        vm.unpin(vm.pinnedFolders[0])
        XCTAssertEqual(vm.pinnedFolders, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        // A note stays, and with it an empty first line, which hides the pin above.
        try "Work\n".write(to: tmp.appendingPathComponent(".claude-profile"), atomically: true, encoding: .utf8)
        vm.pinFolder(folder, to: profile)
        try "\(profile.name)\n# billing\n".write(to: file, atomically: true, encoding: .utf8)
        vm.profilesWindowVisible = true
        vm.unpin(vm.pinnedFolders[0])
        XCTAssertTrue(vm.notice?.contains("was kept") == true, vm.notice ?? "nothing")
        XCTAssertEqual(vm.pinnedFolders, [])

        try "Old\n# why: billing\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(try FolderPin.read(in: folder), "Old")
        try FolderPin.write("New", in: folder)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "New\n# why: billing\n")
    }
}
