import XCTest

@testable import ClaudeProfileSwitcherCore

@MainActor
final class ProfileManagerTests: XCTestCase {
    private var fm: FileManager { .default }

    private struct Harness {
        let manager: ProfileManager
        let store: ProfileStore
        let claudeApp: FakeClaudeAppController
        let cleanup: () -> Void
    }

    private func makeHarness(fileManager: FileManager = .default) throws -> Harness {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        let store = ProfileStore(supportRoot: tmp.appendingPathComponent("support", isDirectory: true))
        store.load()
        let cli = tmp.appendingPathComponent("home/.claude", isDirectory: true)
        let desktop = tmp.appendingPathComponent("home/Library/Application Support/Claude", isDirectory: true)
        try fm.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: desktop.deletingLastPathComponent(), withIntermediateDirectories: true)
        let app = FakeClaudeAppController()
        let manager = ProfileManager(
            store: store,
            claudeApp: app,
            cliCanonicalPath: cli,
            desktopCanonicalPath: desktop,
            layout: ProfileLayoutService(
                store: store, canonicalDesktop: desktop, canonicalCLI: cli, fm: fileManager))
        return Harness(manager: manager, store: store, claudeApp: app, cleanup: cleanup)
    }

    private func write(_ value: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try value.write(to: url, atomically: true, encoding: .utf8)
    }

    @discardableResult
    private func migrateFresh(_ harness: Harness) throws -> Profile {
        try write("cli", to: harness.manager.cliCanonicalPath.appendingPathComponent("settings.json"))
        try write("desktop", to: harness.manager.desktopCanonicalPath.appendingPathComponent("config.json"))
        try harness.manager.runFirstRunMigration()
        return try XCTUnwrap(harness.store.activeProfile)
    }

    func testFreshMigrationCreatesPhysicalLayoutBackupAndRestores() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let active = try migrateFresh(h)

        XCTAssertFalse(h.manager.symlinks.isSymlink(h.manager.cliCanonicalPath))
        XCTAssertFalse(h.manager.symlinks.isSymlink(h.manager.desktopCanonicalPath))
        XCTAssertEqual(
            try String(contentsOf: h.store.cliDirectory(active).appendingPathComponent("settings.json")),
            "cli")
        XCTAssertEqual(
            try String(contentsOf: h.manager.desktopCanonicalPath.appendingPathComponent("config.json")),
            "desktop")
        XCTAssertEqual(h.manager.migrationState(), .notNeeded)
        let backups = h.store.supportDirectory.appendingPathComponent("Backups")
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: backups.path).isEmpty)

        try await h.manager.disableAndRestore(targetProfile: active)
        XCTAssertNil(h.store.activeProfileID)
        XCTAssertEqual(
            try String(contentsOf: h.manager.cliCanonicalPath.appendingPathComponent("settings.json")),
            "cli")
        XCTAssertFalse(h.manager.symlinks.isSymlink(h.manager.desktopCanonicalPath))

        try h.manager.runFirstRunMigration()
        XCTAssertEqual(h.store.activeProfileID, active.id)
        XCTAssertNil(h.store.disabledProfileID)
        XCTAssertEqual(
            try String(contentsOf: h.store.cliDirectory(active).appendingPathComponent("settings.json")),
            "cli")
    }

    func testLegacyMigrationPreservesEveryProfile() throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let first = Profile(name: "Privat")
        let second = Profile(name: "Sopra Steria")
        for profile in [first, second] {
            try h.manager.layout.prepareNewProfile(profile)
            try write(profile.name, to: h.store.cliDirectory(profile).appendingPathComponent("settings.json"))
            try write(profile.name, to: h.store.desktopDirectory(profile).appendingPathComponent("config.json"))
            try h.store.upsertThrowing(profile)
        }
        try h.store.setActiveThrowing(first)
        try h.manager.symlinks.replaceSymlink(
            at: h.manager.cliCanonicalPath, pointingTo: h.store.cliDirectory(first))
        try h.manager.symlinks.replaceSymlink(
            at: h.manager.desktopCanonicalPath, pointingTo: h.store.desktopDirectory(first))

        try h.manager.runFirstRunMigration()

        XCTAssertEqual(h.store.activeProfileID, first.id)
        XCTAssertFalse(h.manager.symlinks.isSymlink(h.manager.desktopCanonicalPath))
        XCTAssertEqual(
            try String(contentsOf: h.manager.desktopCanonicalPath.appendingPathComponent("config.json")),
            "Privat")
        XCTAssertEqual(
            try String(contentsOf: h.store.desktopDirectory(second).appendingPathComponent("config.json")),
            "Sopra Steria")
        XCTAssertEqual(
            try String(contentsOf: h.store.cliDirectory(first).appendingPathComponent("settings.json")),
            "Privat")
    }

    func testRestorePreV2BackupRestoresLegacyBytesIntoPhysicalLayout() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let first = Profile(name: "Privat")
        let second = Profile(name: "Sopra Steria")
        for profile in [first, second] {
            try h.manager.layout.prepareNewProfile(profile)
            try write("cli-\(profile.name)", to: h.store.cliDirectory(profile).appendingPathComponent("settings.json"))
            try write(
                "desktop-\(profile.name)",
                to: h.store.desktopDirectory(profile).appendingPathComponent("config.json"))
            try h.store.upsertThrowing(profile)
        }
        try h.store.setActiveThrowing(first)
        try h.manager.symlinks.replaceSymlink(
            at: h.manager.cliCanonicalPath, pointingTo: h.store.cliDirectory(first))
        try h.manager.symlinks.replaceSymlink(
            at: h.manager.desktopCanonicalPath, pointingTo: h.store.desktopDirectory(first))
        try h.manager.runFirstRunMigration()
        let backup = try XCTUnwrap(h.manager.layout.availableBackups().first)
        try write("changed", to: h.manager.desktopCanonicalPath.appendingPathComponent("config.json"))
        try write("changed", to: h.store.cliDirectory(first).appendingPathComponent("settings.json"))

        try await h.manager.restorePreV2Backup(backup)

        XCTAssertEqual(h.store.activeProfileID, first.id)
        XCTAssertFalse(h.manager.symlinks.isSymlink(h.manager.desktopCanonicalPath))
        XCTAssertEqual(
            try String(contentsOf: h.manager.desktopCanonicalPath.appendingPathComponent("config.json")),
            "desktop-Privat")
        XCTAssertEqual(
            try String(contentsOf: h.store.cliDirectory(first).appendingPathComponent("settings.json")),
            "cli-Privat")
        let recoveryDirectories = try fm.contentsOfDirectory(
            at: h.store.supportDirectory.appendingPathComponent("Backups"),
            includingPropertiesForKeys: nil)
        let recovery = try XCTUnwrap(
            recoveryDirectories.first { $0.lastPathComponent.hasPrefix("pre-restore-v2-") })
        XCTAssertEqual(
            try String(contentsOf: recovery.appendingPathComponent("canonical-desktop/config.json")),
            "changed")
    }

    func testBackupRestoreRecoveryCompletesAfterRestartBeforeJournalRemoval() throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        _ = try migrateFresh(h)
        let backup = try XCTUnwrap(h.manager.layout.availableBackups().first)
        try write("changed", to: h.manager.desktopCanonicalPath.appendingPathComponent("config.json"))

        _ = try h.manager.layout.restorePreV2Backup(
            backup, currentActiveID: h.store.activeProfileID)
        XCTAssertTrue(
            fm.fileExists(atPath: h.store.supportDirectory.appendingPathComponent("operation-journal.json").path))

        let reloadedStore = ProfileStore(supportRoot: h.store.supportDirectory)
        reloadedStore.load()
        let restarted = ProfileManager(
            store: reloadedStore,
            claudeApp: FakeClaudeAppController(),
            cliCanonicalPath: h.manager.cliCanonicalPath,
            desktopCanonicalPath: h.manager.desktopCanonicalPath)
        let recoveredID = try restarted.recoverLayoutIfNeeded()

        XCTAssertEqual(recoveredID, reloadedStore.activeProfileID)
        XCTAssertEqual(
            try String(contentsOf: h.manager.desktopCanonicalPath.appendingPathComponent("config.json")),
            "desktop")
        XCTAssertFalse(
            fm.fileExists(atPath: h.store.supportDirectory.appendingPathComponent("operation-journal.json").path))
    }

    func testDesktopSwitchUsesPhysicalDirectoriesAndPreservesPreviousProfile() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let previous = try migrateFresh(h)
        let target = try h.manager.createProfile(name: "work")
        try write("work", to: h.store.desktopDirectory(target).appendingPathComponent("account"))

        try await h.manager.switchTo(target, relaunchDesktop: false)

        XCTAssertEqual(h.store.activeProfileID, target.id)
        XCTAssertEqual(
            try String(contentsOf: h.manager.desktopCanonicalPath.appendingPathComponent("account")),
            "work")
        XCTAssertEqual(
            try String(contentsOf: h.store.desktopDirectory(previous).appendingPathComponent("config.json")),
            "desktop")
        XCTAssertFalse(h.manager.symlinks.isSymlink(h.manager.desktopCanonicalPath))
        XCTAssertFalse(fm.fileExists(atPath: h.store.desktopDirectory(target).path))
    }

    func testSwitchAbortsWhenDesktopWillNotQuit() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let previous = try migrateFresh(h)
        let target = try h.manager.createProfile(name: "work")
        h.claudeApp.isClaudeRunning = true
        h.claudeApp.quitSucceeds = false

        await assertThrowsErrorAsync(try await h.manager.switchTo(target, relaunchDesktop: false))
        XCTAssertEqual(h.store.activeProfileID, previous.id)
        XCTAssertTrue(fm.fileExists(atPath: h.store.desktopDirectory(target).path))
    }

    func testSwitchResultReportsCommittedSwitchWhenRelaunchFails() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        _ = try migrateFresh(h)
        let target = try h.manager.createProfile(name: "work")
        h.claudeApp.isClaudeRunning = true
        h.claudeApp.launchShouldFail = true

        let result = try await h.manager.switchTo(target, relaunchDesktop: true)

        XCTAssertTrue(result.switched)
        XCTAssertFalse(result.desktopRelaunched)
        XCTAssertNotNil(result.relaunchError)
        XCTAssertEqual(h.store.activeProfileID, target.id)
    }

    func testDesktopSignOutClearsToken() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        _ = try migrateFresh(h)
        let profile = try h.manager.createProfile(name: "p")
        let config = h.store.desktopDirectory(profile).appendingPathComponent("config.json")
        try #"{"oauth:tokenCache":"tok","other":"kept"}"#.write(to: config, atomically: true, encoding: .utf8)

        try await h.manager.signOut(profile, surfaces: [.desktop])
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any]
        XCTAssertNil(json?["oauth:tokenCache"])
        XCTAssertEqual(json?["other"] as? String, "kept")
    }

    func testDesktopSignOutThrowsOnUnreadableConfig() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        _ = try migrateFresh(h)
        let profile = try h.manager.createProfile(name: "p")
        let config = h.store.desktopDirectory(profile).appendingPathComponent("config.json")
        try "not json {{{".write(to: config, atomically: true, encoding: .utf8)
        await assertThrowsErrorAsync(try await h.manager.signOut(profile, surfaces: [.desktop]))
        XCTAssertTrue(fm.fileExists(atPath: config.path))
    }

    func testCopyConfigRefusesSameProfile() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        _ = try migrateFresh(h)
        let profile = try h.manager.createProfile(name: "only")
        await assertThrowsErrorAsync(
            try await h.manager.copyConfigPlan(from: profile, to: profile, categories: [.cliSettings], mode: .merge))
    }

    func testCopyPlanNeverQuitsAndExecutionQuitsOnlyForActiveDesktop() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        _ = try migrateFresh(h)
        let source = try h.manager.createProfile(name: "src")
        let target = try h.manager.createProfile(name: "tgt")
        try #"{"mcpServers":{"s":{"command":"x"}}}"#.write(
            to: h.store.desktopDirectory(source).appendingPathComponent("claude_desktop_config.json"),
            atomically: true, encoding: .utf8)

        h.claudeApp.isClaudeRunning = true
        var plan = try await h.manager.copyConfigPlan(
            from: source, to: target, categories: [.desktopMCPAndConfig], mode: .merge)
        XCTAssertEqual(h.claudeApp.quitCalls, 0)
        _ = try await h.manager.performConfigCopy(plan, resolutions: [:], from: source, to: target)
        XCTAssertEqual(h.claudeApp.quitCalls, 0)

        h.claudeApp.isClaudeRunning = false
        try await h.manager.switchTo(target, relaunchDesktop: false)
        try #"{"mcpServers":{"s":{"command":"x"},"t":{"command":"y"}}}"#.write(
            to: h.store.desktopDirectory(source).appendingPathComponent("claude_desktop_config.json"),
            atomically: true, encoding: .utf8)
        h.claudeApp.isClaudeRunning = true
        plan = try await h.manager.copyConfigPlan(
            from: source, to: target, categories: [.desktopMCPAndConfig], mode: .merge)
        _ = try await h.manager.performConfigCopy(plan, resolutions: [:], from: source, to: target)
        XCTAssertEqual(h.claudeApp.quitCalls, 1)
    }

    func testCopyConfigAppendsLog() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        _ = try migrateFresh(h)
        let source = try h.manager.createProfile(name: "src")
        let target = try h.manager.createProfile(name: "tgt")
        try "{}".write(
            to: h.store.cliDirectory(source).appendingPathComponent("settings.json"),
            atomically: true, encoding: .utf8)
        let plan = try await h.manager.copyConfigPlan(
            from: source, to: target, categories: [.cliSettings], mode: .merge)
        _ = try await h.manager.performConfigCopy(plan, resolutions: [:], from: source, to: target)
        let log = try String(contentsOf: h.store.logFileURL, encoding: .utf8)
        XCTAssertTrue(log.contains("copyconfig: src -> tgt"))
    }

    func testProfileNameValidationAndRenameAlias() throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let profile = try h.manager.createProfile(name: "  old name  ")
        try h.manager.rename(profile, to: "new name")
        let renamed = try XCTUnwrap(h.store.profiles.first(where: { $0.id == profile.id }))
        XCTAssertEqual(renamed.name, "new name")
        XCTAssertEqual(renamed.aliases, ["old name"])
        XCTAssertThrowsError(try h.manager.createProfile(name: "   "))
        XCTAssertThrowsError(try h.manager.createProfile(name: String(repeating: "x", count: 65)))
        XCTAssertThrowsError(try h.manager.rename(renamed, to: "evil\u{0000}"))
    }

    func testKeepOnThisMacAssignsNewIDWithoutLosingActiveData() throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let old = try migrateFresh(h)
        let oldCLI = h.store.cliDirectory(old).appendingPathComponent("settings.json")
        XCTAssertEqual(try String(contentsOf: oldCLI), "cli")

        let replacement = try h.manager.keepOnThisMac(old)

        XCTAssertNotEqual(replacement.id, old.id)
        XCTAssertEqual(h.store.activeProfileID, replacement.id)
        XCTAssertTrue(h.store.tombstones.keys.contains(old.id))
        XCTAssertFalse(fm.fileExists(atPath: h.store.profileDirectory(old).path))
        XCTAssertEqual(
            try String(contentsOf: h.store.cliDirectory(replacement).appendingPathComponent("settings.json")),
            "cli")
        XCTAssertEqual(
            (h.manager.layout as? ProfileLayoutService)?.marker(at: h.manager.desktopCanonicalPath),
            replacement.id)
    }

    // MARK: - Failed switches

    /// Fails the next move of a Desktop folder, as a full disk or a locked file would.
    private final class FailingMoves: FileManager {
        var failNext = false
        override func moveItem(at source: URL, to destination: URL) throws {
            if failNext, destination.lastPathComponent == "desktop" {
                failNext = false
                throw CocoaError(.fileWriteNoPermission)
            }
            try super.moveItem(at: source, to: destination)
        }
    }

    func testSwitchThatStopsAfterTheSwapIsFinishedAtOnce() async throws {
        let files = FailingMoves()
        let h = try makeHarness(fileManager: files)
        defer { h.cleanup() }
        try migrateFresh(h)
        let work = try h.manager.createProfile(name: "Work")

        files.failNext = true
        let result = try await h.manager.switchTo(work, relaunchDesktop: false)

        XCTAssertTrue(result.switched)
        XCTAssertEqual(h.store.activeProfileID, work.id)
        XCTAssertEqual(h.manager.layoutHealth, .healthy)
    }

    func testSwitchThatNeverStartsIsUndoneAndDesktopReopened() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let first = try migrateFresh(h)
        let work = try h.manager.createProfile(name: "Work")
        let folder = h.store.profileDirectory(work).path
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        h.claudeApp.isClaudeRunning = true

        do {
            _ = try await h.manager.switchTo(work, relaunchDesktop: true)
            XCTFail("expected the switch to fail")
        } catch ProfileLayoutError.undone {}

        XCTAssertEqual(h.store.activeProfileID, first.id)
        XCTAssertEqual(h.manager.layoutHealth, .healthy, "the app must not stay locked until the next launch")
        XCTAssertEqual(h.claudeApp.launchCalls, 1, "Claude Desktop was open before, so open it again")
    }

    // MARK: - States that used to be dead ends

    func testResetClaudeFolderCanBeUsedAgain() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let active = try migrateFresh(h)
        let work = try h.manager.createProfile(name: "Work")
        // The user reinstalls Claude: a new folder without our marker.
        try fm.removeItem(at: h.manager.desktopCanonicalPath)
        try write("new", to: h.manager.desktopCanonicalPath.appendingPathComponent("config.json"))
        XCTAssertNotEqual(h.manager.layoutHealth, .healthy)
        XCTAssertEqual(h.manager.desktopRepair(), .claim(active))

        try h.manager.repairDesktop()

        XCTAssertEqual(h.manager.layoutHealth, .healthy)
        XCTAssertEqual(
            try String(contentsOf: h.manager.desktopCanonicalPath.appendingPathComponent("config.json")), "new")
        _ = try await h.manager.switchTo(work, relaunchDesktop: false)
        _ = try await h.manager.switchTo(active, relaunchDesktop: false)
        XCTAssertEqual(h.store.activeProfileID, active.id)
    }

    func testClaimKeepsStoredDataThatIsInTheWay() throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let active = try migrateFresh(h)
        try fm.removeItem(at: h.manager.desktopCanonicalPath)
        try write("new", to: h.manager.desktopCanonicalPath.appendingPathComponent("config.json"))
        try write("old", to: h.store.desktopDirectory(active).appendingPathComponent("config.json"))

        try h.manager.repairDesktop()

        XCTAssertEqual(h.manager.layoutHealth, .healthy)
        let repairs = h.store.supportDirectory.appendingPathComponent("repairs")
        let kept = try XCTUnwrap(fm.subpathsOfDirectory(atPath: repairs.path).first { $0.hasSuffix("config.json") })
        XCTAssertEqual(try String(contentsOf: repairs.appendingPathComponent(kept)), "old")
    }

    func testFolderOfAnotherProfileMakesThatProfileActive() throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let first = try migrateFresh(h)
        let work = try h.manager.createProfile(name: "Work")
        try h.store.setActiveThrowing(work)
        XCTAssertEqual(h.manager.desktopRepair(), .activate(first))
        try h.manager.repairDesktop()
        XCTAssertEqual(h.store.activeProfileID, first.id)
        XCTAssertEqual(h.manager.layoutHealth, .healthy)
    }

    func testTurnedOffIsItsOwnStateAndCanBeTurnedOnAgain() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let active = try migrateFresh(h)
        try await h.manager.disableAndRestore(targetProfile: active)
        XCTAssertEqual(h.manager.layoutHealth, .turnedOff)
        XCTAssertEqual(h.manager.migrationState(), .notNeeded, "don't nag about something the user turned off")

        // A session that was left open writes to the old profile folder.
        try write("stray", to: h.store.cliDirectory(active).appendingPathComponent("history.jsonl"))
        try await h.manager.runFirstRunMigrationAsync()

        XCTAssertEqual(h.manager.layoutHealth, .healthy)
        XCTAssertEqual(
            try String(contentsOf: h.store.cliDirectory(active).appendingPathComponent("settings.json")), "cli")
        let backups = h.store.supportDirectory.appendingPathComponent("Backups")
        XCTAssertTrue(
            try fm.subpathsOfDirectory(atPath: backups.path).contains {
                $0.hasPrefix("setup-") && $0.hasSuffix("cli/history.jsonl")
            })
    }

    func testProfilesSyncedBeforeSetupStillLeadToSetup() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        try h.store.upsertThrowing(Profile(name: "default"))
        try write("cli", to: h.manager.cliCanonicalPath.appendingPathComponent("settings.json"))
        XCTAssertEqual(h.manager.layoutHealth, .migrationRequired)

        try await h.manager.runFirstRunMigrationAsync()

        XCTAssertEqual(h.manager.layoutHealth, .healthy)
        XCTAssertEqual(h.store.activeProfile?.name, "default 2")
        XCTAssertEqual(h.store.profiles.count, 2)
    }

    // MARK: - Damaged list of profiles

    func testDamagedProfileListIsRestoredWithTheProfileThatIsReallyActive() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        try migrateFresh(h)
        let work = try h.manager.createProfile(name: "Work")
        _ = try await h.manager.switchTo(work, relaunchDesktop: false)
        try "damaged".write(to: h.store.profilesFileURL, atomically: true, encoding: .utf8)
        h.store.load()
        XCTAssertNotEqual(h.store.activeProfileID, work.id, "the previous snapshot is from before the switch")

        try h.manager.repairProfileList()

        XCTAssertFalse(h.store.requiresMetadataRecovery)
        XCTAssertEqual(h.store.activeProfileID, work.id)
        XCTAssertEqual(h.manager.layoutHealth, .healthy)
        let files = try fm.contentsOfDirectory(atPath: h.store.supportDirectory.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("profiles.json.damaged-") }, "keep the damaged file")
    }

    func testProfileListIsRebuiltFromTheFolders() throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let active = try migrateFresh(h)
        let work = try h.manager.createProfile(name: "Work")
        try fm.removeItem(at: h.store.profilesFileURL)
        try? fm.removeItem(at: h.store.previousProfilesFileURL)
        h.store.load()
        XCTAssertEqual(h.store.metadataProblem, .damaged(hasPrevious: false))

        try h.manager.repairProfileList()

        XCTAssertEqual(Set(h.store.profiles.map(\.id)), [active.id, work.id])
        XCTAssertEqual(Set(h.store.profiles.map(\.name)), ["Recovered profile", "Recovered profile 2"])
        XCTAssertEqual(h.manager.layoutHealth, .healthy)
    }

    // MARK: - Terminal data at setup

    func testSetupCarriesOverMCPServersAndPluginPaths() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let home = h.manager.cliCanonicalPath.deletingLastPathComponent()
        try write(#"{"mcpServers":{"github":{}}}"#, to: home.appendingPathComponent(".claude.json"))
        let plugins = h.manager.cliCanonicalPath.appendingPathComponent("plugins")
        try write("x", to: plugins.appendingPathComponent("cache/market/tool/1.0/plugin.json"))
        let path = { (root: URL) in root.appendingPathComponent("cache/market/tool/1.0").path }
        try write(
            #"{"version":2,"plugins":{"tool@market":[{"installPath":"\#(path(plugins))"}]}}"#,
            to: plugins.appendingPathComponent("installed_plugins.json"))

        let active = try migrateFresh(h)

        let cli = h.store.cliDirectory(active)
        XCTAssertEqual(
            try String(contentsOf: cli.appendingPathComponent(".claude.json")), #"{"mcpServers":{"github":{}}}"#)
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent(".claude.json").path), "leave the original")
        let moved = cli.appendingPathComponent("plugins")
        XCTAssertEqual(
            try String(contentsOf: moved.appendingPathComponent("installed_plugins.json")),
            #"{"version":2,"plugins":{"tool@market":[{"installPath":"\#(path(moved))"}]}}"#)

        try await h.manager.disableAndRestore(targetProfile: active)
        XCTAssertTrue(
            try String(contentsOf: plugins.appendingPathComponent("installed_plugins.json")).contains(path(plugins)))
    }

    /// Without a profile, Claude Code reads `~/.claude.json`.
    func testTerminalDataFollowsWhenTurnedOffAndOnAgain() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let home = h.manager.cliCanonicalPath.deletingLastPathComponent()
        let standard = home.appendingPathComponent(".claude.json")
        try write("before setup", to: standard)
        let active = try migrateFresh(h)
        let own = h.store.cliDirectory(active).appendingPathComponent(".claude.json")
        try write("changed in the profile", to: own)

        try await h.manager.disableAndRestore(targetProfile: active)
        XCTAssertEqual(try String(contentsOf: standard), "changed in the profile")
        let backups = try fm.contentsOfDirectory(atPath: home.path).filter { $0.hasPrefix(".claude.json.backup-") }
        XCTAssertEqual(try backups.map { try String(contentsOf: home.appendingPathComponent($0)) }, ["before setup"])

        try write("changed while off", to: standard)
        try await h.manager.runFirstRunMigrationAsync()
        XCTAssertEqual(try String(contentsOf: own), "changed while off")
        XCTAssertTrue(fm.fileExists(atPath: standard.path))
    }

    /// Version 2.0.0 left the profile's file behind in `~/.claude`.
    func testTurningOnUsesTheTerminalDataThatWasUsedLast() async throws {
        for standardIsNewer in [true, false] {
            let h = try makeHarness()
            defer { h.cleanup() }
            let active = try migrateFresh(h)
            try await h.manager.disableAndRestore(targetProfile: active)
            let left = h.manager.cliCanonicalPath.appendingPathComponent(".claude.json")
            let standard = h.manager.cliCanonicalPath.deletingLastPathComponent()
                .appendingPathComponent(".claude.json")
            try write("profile", to: left)
            try write("standard", to: standard)
            try fm.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: standardIsNewer ? 60 : -60)],
                ofItemAtPath: standard.path)

            try await h.manager.runFirstRunMigrationAsync()

            let cli = h.store.cliDirectory(active)
            XCTAssertEqual(
                try String(contentsOf: cli.appendingPathComponent(".claude.json")),
                standardIsNewer ? "standard" : "profile")
            let backups = try fm.contentsOfDirectory(atPath: cli.path).filter { $0.hasPrefix(".claude.json.backup-") }
            XCTAssertEqual(backups.count, standardIsNewer ? 1 : 0, "keep what is replaced")
        }
    }

    // MARK: - Setup that can't run, and its backup

    func testSetupThatCannotRunLeavesNothingBehind() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let dotfiles = h.manager.cliCanonicalPath.deletingLastPathComponent().appendingPathComponent("dotfiles")
        try write("cli", to: dotfiles.appendingPathComponent("settings.json"))
        try fm.createSymbolicLink(at: h.manager.cliCanonicalPath, withDestinationURL: dotfiles)
        try write("desktop", to: h.manager.desktopCanonicalPath.appendingPathComponent("config.json"))

        for _ in 1...2 { await assertThrowsErrorAsync(try await h.manager.runFirstRunMigrationAsync()) }

        XCTAssertTrue(h.store.profiles.isEmpty)
        XCTAssertTrue(h.manager.layout.availableBackups().isEmpty)
        XCTAssertEqual(try String(contentsOf: dotfiles.appendingPathComponent("settings.json")), "cli")
    }

    func testBackupMadeWhileTurnedOffCanBeRestored() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let active = try migrateFresh(h)
        let work = try h.manager.createProfile(name: "Work")
        try await h.manager.disableAndRestore(targetProfile: active)
        try write("while off", to: h.manager.cliCanonicalPath.appendingPathComponent("settings.json"))
        for backup in h.manager.layout.availableBackups() { try fm.removeItem(at: backup.directory) }
        try await h.manager.runFirstRunMigrationAsync()
        try write("later", to: h.store.cliDirectory(active).appendingPathComponent("settings.json"))

        let backup = try XCTUnwrap(h.manager.layout.availableBackups().first)
        try await h.manager.restorePreV2Backup(backup)

        XCTAssertEqual(h.store.activeProfileID, active.id)
        XCTAssertEqual(h.manager.layoutHealth, .healthy)
        XCTAssertEqual(
            try String(contentsOf: h.store.cliDirectory(active).appendingPathComponent("settings.json")), "while off")
        XCTAssertEqual(
            try String(contentsOf: h.manager.desktopCanonicalPath.appendingPathComponent("config.json")), "desktop")
        XCTAssertEqual(h.manager.layout.localState(for: work, activeProfileID: active.id), .ready)
    }

    func testBackupMadeBeforeSetupWithSyncedProfilesCanBeRestored() async throws {
        let h = try makeHarness()
        defer { h.cleanup() }
        let synced = Profile(name: "From another Mac")
        try h.store.upsertThrowing(synced)
        try migrateFresh(h)

        let backup = try XCTUnwrap(h.manager.layout.availableBackups().first)
        try await h.manager.restorePreV2Backup(backup)

        XCTAssertEqual(h.manager.layoutHealth, .healthy)
        XCTAssertEqual(h.store.profiles.count, 2)
        let active = try XCTUnwrap(h.store.activeProfile)
        XCTAssertNotEqual(active.id, synced.id)
        XCTAssertEqual(
            try String(contentsOf: h.store.cliDirectory(active).appendingPathComponent("settings.json")), "cli")
        XCTAssertEqual(h.manager.layout.localState(for: synced, activeProfileID: active.id), .setupRequired)
    }
}

@MainActor
private func assertThrowsErrorAsync<T: Sendable>(
    _ expression: @autoclosure () async throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("Expected error", file: file, line: line)
    } catch {}
}
