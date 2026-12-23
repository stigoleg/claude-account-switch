import XCTest

@testable import ClaudeProfileSwitcherCore

@MainActor
final class SignInFlowTests: XCTestCase {
    private var fm: FileManager { .default }

    private struct Harness {
        let manager: ProfileManager
        let store: ProfileStore
        let claudeApp: FakeClaudeAppController
        let cleanup: () -> Void
    }

    /// Tmp-rooted manager with a fake Desktop controller and a fixed CLI
    /// location, so sign-in flows never launch real apps or hit real paths.
    private func makeHarness(cliURL: URL? = nil) throws -> Harness {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        let store = ProfileStore(supportRoot: tmp.appendingPathComponent("support", isDirectory: true))
        store.load()

        let cliCanonical = tmp.appendingPathComponent("home/.claude", isDirectory: true)
        let desktopCanonical = tmp.appendingPathComponent("home/Library/Application Support/Claude", isDirectory: true)
        try fm.createDirectory(at: cliCanonical.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: desktopCanonical.deletingLastPathComponent(), withIntermediateDirectories: true)

        let claudeApp = FakeClaudeAppController()
        let manager = ProfileManager(
            store: store,
            claudeApp: claudeApp,
            surfaceLocator: FixedSurfaceLocator(cliURL: cliURL),
            cliCanonicalPath: cliCanonical,
            desktopCanonicalPath: desktopCanonical
        )
        try fm.createDirectory(at: cliCanonical, withIntermediateDirectories: true)
        try fm.createDirectory(at: desktopCanonical, withIntermediateDirectories: true)
        try manager.runFirstRunMigration()
        return Harness(manager: manager, store: store, claudeApp: claudeApp, cleanup: cleanup)
    }

    private func writeDesktopToken(for profile: Profile, in harness: Harness) throws {
        let dir = harness.manager.layout.desktopDirectory(
            for: profile, activeProfileID: harness.store.activeProfileID)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = dir.appendingPathComponent("config.json")
        try #"{"oauth:tokenCache":"tok"}"#.write(to: config, atomically: true, encoding: .utf8)
    }

    // MARK: - Preflight

    func testDesktopSignInFailsFastWhenDesktopNotInstalled() async throws {
        let h = makeHarnessOrFail(cliURL: nil)
        defer { h.cleanup() }
        h.claudeApp.installed = false
        let profile = try h.manager.createProfile(name: "p")

        do {
            try await h.manager.signIn(profile, method: .desktop, timeout: 5)
            XCTFail("expected desktopNotInstalled")
        } catch let error as SignInError {
            XCTAssertEqual(error, .desktopNotInstalled)
        }
        XCTAssertEqual(h.claudeApp.launchCalls, 0, "nothing may launch when preflight fails")
    }

    func testCLISignInFailsFastWhenCLINotInstalled() async throws {
        let h = makeHarnessOrFail(cliURL: nil)
        defer { h.cleanup() }
        let profile = try h.manager.createProfile(name: "p")

        do {
            try await h.manager.signIn(profile, method: .cli, timeout: 5)
            XCTFail("expected cliNotInstalled")
        } catch let error as SignInError {
            XCTAssertEqual(error, .cliNotInstalled)
        }
    }

    func testBothRequiresBothSurfaces() async throws {
        let h = makeHarnessOrFail(cliURL: nil)  // Desktop installed, CLI missing
        defer { h.cleanup() }
        let profile = try h.manager.createProfile(name: "p")

        do {
            try await h.manager.signIn(profile, method: .both, timeout: 5)
            XCTFail("expected cliNotInstalled")
        } catch let error as SignInError {
            XCTAssertEqual(error, .cliNotInstalled)
        }
    }

    // MARK: - Desktop credential wait

    func testDesktopSignInSucceedsWhenCredentialsAppear() async throws {
        let h = makeHarnessOrFail(cliURL: nil)
        defer { h.cleanup() }
        let profile = try h.manager.createProfile(name: "p")

        let phases = PhaseLog()

        // Drop the token shortly after the wait starts.
        let writer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            try? self.writeDesktopToken(for: profile, in: h)
        }
        defer { writer.cancel() }

        try await h.manager.signIn(profile, method: .desktop, timeout: 10) { phase in
            phases.append(phase)
        }
        XCTAssertTrue(phases.contains(.done))
        XCTAssertTrue(phases.contains(.waitingForDesktop))
        XCTAssertEqual(h.claudeApp.launchCalls, 1)
    }

    func testDesktopSignInThrowsTimedOut() async throws {
        let h = makeHarnessOrFail(cliURL: nil)
        defer { h.cleanup() }
        let profile = try h.manager.createProfile(name: "p")

        let phases = PhaseLog()
        do {
            try await h.manager.signIn(profile, method: .desktop, timeout: 1) { phases.append($0) }
            XCTFail("expected timeout")
        } catch let error as SignInError {
            XCTAssertEqual(error, .timedOut)
        }
        XCTAssertFalse(phases.contains(.done), "done must not fire on timeout")
    }

    func testDesktopExitDuringWaitIsDetected() async throws {
        let h = makeHarnessOrFail(cliURL: nil)
        defer { h.cleanup() }
        let profile = try h.manager.createProfile(name: "p")

        // Quit Desktop shortly after the wait begins (after the launch grace
        // period of timeout/4 = 0.5s).
        let quitter = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            h.claudeApp.isClaudeRunning = false
        }
        defer { quitter.cancel() }

        do {
            try await h.manager.signIn(profile, method: .desktop, timeout: 2)
            XCTFail("expected desktopQuitUnexpectedly")
        } catch let error as SignInError {
            XCTAssertEqual(error, .desktopQuitUnexpectedly)
        }
    }

    func testCancellationAbortsWaitWithoutDone() async throws {
        let h = makeHarnessOrFail(cliURL: nil)
        defer { h.cleanup() }
        let profile = try h.manager.createProfile(name: "p")

        let phases = PhaseLog()
        let manager = h.manager
        let signInTask = Task { @MainActor in
            try await manager.signIn(profile, method: .desktop, timeout: 60) { phase in
                phases.append(phase)
            }
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        signInTask.cancel()

        do {
            try await signInTask.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
            // expected
        }
        XCTAssertFalse(phases.contains(.done))
    }

    // MARK: - Running a command in a terminal window

    func testTerminalScriptKeepsEveryWordInAllShells() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let fm = FileManager.default
        let folder = tmp.appendingPathComponent("o'brien \"x\" $HOME", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let tool = folder.appendingPathComponent("tool")
        try "#!/bin/sh\n{ pwd; echo \"$KEY\"; printf '%s\\n' \"$@\"; } > \"$OUT\"\n"
            .write(to: tool, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let words = ["two words", "it's", "$HOME `date` \\", "--flag"]
        // What people have in their startup files must not get in the way.
        for name in [".zshrc", ".zprofile", ".bash_profile"] {
            try "cd /\nexit 3\n".write(to: tmp.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        let shells = ["/bin/zsh", "/bin/bash", "/opt/homebrew/bin/fish"].filter(fm.isExecutableFile)
        for shell in shells {
            let out = tmp.appendingPathComponent("out")
            let file = tmp.appendingPathComponent("run.command")
            try TerminalLauncher.script([tool.path] + words, environment: ["KEY": "a 'b'"], in: folder)
                .write(to: file, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [file.path]
            process.environment = ["HOME": tmp.path, "SHELL": shell, "OUT": out.path, "PATH": "/usr/bin:/bin"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()

            XCTAssertEqual(
                try String(contentsOf: out, encoding: .utf8),
                ([folder.path, "a 'b'"] + words).joined(separator: "\n") + "\n", shell)
            XCTAssertFalse(fm.fileExists(atPath: file.path), "the file deletes itself")
            try fm.removeItem(at: out)
        }
    }

    func testTerminalLauncherOpensTheChosenAppAndExplainsFailure() async throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        var opened: [(URL, String)] = []
        let launcher = TerminalLauncher(configDirectory: tmp, settings: nil) { file, app in
            opened.append((file, app.id))
            if opened.count == 2 { throw CocoaError(.fileNoSuchFile) }
        }
        XCTAssertEqual(launcher.selected.name, "Terminal")
        launcher.selected = TerminalLauncher.supported[1]
        try await launcher.run(["/usr/bin/true"])
        let file = try XCTUnwrap(opened.first)
        XCTAssertEqual(file.1, "com.mitchellh.ghostty")
        XCTAssertEqual(file.0.pathExtension, "command")
        XCTAssertTrue(file.0.lastPathComponent.hasPrefix("Claude Code "), "Ghostty shows it in a question")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.0.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o700)
        do {
            try await launcher.run(["/usr/bin/true"])
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.hasPrefix("Couldn’t start Claude Code in Ghostty."))
        }
    }

    // MARK: - helpers

    private func makeHarnessOrFail(cliURL: URL?, file: StaticString = #filePath, line: UInt = #line) -> Harness {
        do {
            return try makeHarness(cliURL: cliURL)
        } catch {
            XCTFail("harness setup failed: \(error)", file: file, line: line)
            fatalError("unreachable")
        }
    }
}

/// Main-actor phase recorder usable from the phase observer closure.
@MainActor
private final class PhaseLog {
    private var phases: [ProfileManager.SignInPhase] = []
    func append(_ p: ProfileManager.SignInPhase) { phases.append(p) }
    func contains(_ p: ProfileManager.SignInPhase) -> Bool { phases.contains(p) }
}
