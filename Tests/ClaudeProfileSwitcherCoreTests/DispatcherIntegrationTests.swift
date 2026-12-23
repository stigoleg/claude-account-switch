import XCTest

@testable import ClaudeProfileSwitcherCore

final class DispatcherIntegrationTests: XCTestCase {
    private let fm = FileManager.default

    func testProjectBindingPreservesSpacesArgumentsEnvironmentAndExitCode() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let workProfile = Profile(name: "Sopra Steria", aliases: ["old work name"])
        let privateProfile = Profile(name: "Privat")
        try prepareManifest(harness, profiles: [privateProfile, workProfile], active: privateProfile)
        let project = harness.root.appendingPathComponent("project/child", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try "  Sopra Steria  \n".write(
            to: project.deletingLastPathComponent().appendingPathComponent(".claude-profile"),
            atomically: true,
            encoding: .utf8)

        let result = try runDispatcher(
            harness, currentDirectory: project, arguments: ["argument with spaces", "--flag"])

        XCTAssertEqual(result.status, 23)
        let captured = try String(contentsOf: harness.capture, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(String(captured[0]), harness.cliDirectory(workProfile).path)
        XCTAssertEqual(String(captured[1]), "2")
        XCTAssertEqual(String(captured[2]), "argument with spaces")
        XCTAssertEqual(String(captured[3]), "--flag")
    }

    func testTwoConcurrentSessionsReceiveDifferentProfileDirectories() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let first = Profile(name: "Privat")
        let second = Profile(name: "Sopra Steria")
        try prepareManifest(harness, profiles: [first, second], active: first)
        let firstProject = harness.root.appendingPathComponent("first", isDirectory: true)
        let secondProject = harness.root.appendingPathComponent("second", isDirectory: true)
        try fm.createDirectory(at: firstProject, withIntermediateDirectories: true)
        try fm.createDirectory(at: secondProject, withIntermediateDirectories: true)
        try first.id.uuidString.write(
            to: firstProject.appendingPathComponent(".claude-profile"), atomically: true, encoding: .utf8)
        try "Sopra Steria".write(
            to: secondProject.appendingPathComponent(".claude-profile"), atomically: true, encoding: .utf8)

        let firstCapture = harness.root.appendingPathComponent("first.out")
        let secondCapture = harness.root.appendingPathComponent("second.out")
        let firstProcess = try dispatcherProcess(
            harness, currentDirectory: firstProject, capture: firstCapture, arguments: ["one"])
        let secondProcess = try dispatcherProcess(
            harness, currentDirectory: secondProject, capture: secondCapture, arguments: ["two"])
        firstProcess.waitUntilExit()
        secondProcess.waitUntilExit()

        XCTAssertEqual(firstProcess.terminationStatus, 23)
        XCTAssertEqual(secondProcess.terminationStatus, 23)
        XCTAssertTrue(try String(contentsOf: firstCapture).hasPrefix(harness.cliDirectory(first).path))
        XCTAssertTrue(try String(contentsOf: secondCapture).hasPrefix(harness.cliDirectory(second).path))
    }

    func testMissingProfileDirectoryFailsClosed() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let profile = Profile(name: "Privat")
        try prepareManifest(harness, profiles: [profile], active: profile)
        try fm.removeItem(at: harness.cliDirectory(profile))

        let result = try runDispatcher(harness, currentDirectory: harness.root, arguments: [])

        XCTAssertEqual(result.status, 78)
        XCTAssertTrue(result.stderr.contains("missing or unsafe"))
        XCTAssertFalse(fm.fileExists(atPath: harness.capture.path))
    }

    // MARK: - claude started from inside a Claude session

    func testNestedClaudeKeepsTheParentSessionsProfile() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let active = Profile(name: "Active")
        let parent = Profile(name: "Parent")
        try prepareManifest(harness, profiles: [active, parent], active: active)

        // Both the current marker and the plain "1" written up to 2.0.0.
        for marker in ["1:1", "1"] {
            let result = try runDispatcher(
                harness, currentDirectory: harness.root, arguments: ["x"],
                environment: [
                    "CLAUDE_PROFILE_SWITCHER_DISPATCHED": marker,
                    "CLAUDE_CONFIG_DIR": harness.cliDirectory(parent).path,
                ])
            XCTAssertEqual(result.status, 23, result.stderr)
            XCTAssertTrue(
                try String(contentsOf: harness.capture, encoding: .utf8)
                    .hasPrefix(harness.cliDirectory(parent).path + "\n"))
        }
    }

    func testNestedClaudeFollowsAProjectBinding() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let parent = Profile(name: "Parent")
        let bound = Profile(name: "Bound")
        try prepareManifest(harness, profiles: [parent, bound], active: parent)
        try "Bound\n".write(
            to: harness.root.appendingPathComponent(".claude-profile"), atomically: true, encoding: .utf8)

        let result = try runDispatcher(
            harness, currentDirectory: harness.root, arguments: ["x"],
            environment: [
                "CLAUDE_PROFILE_SWITCHER_DISPATCHED": "1:1",
                "CLAUDE_CONFIG_DIR": harness.cliDirectory(parent).path,
            ])

        XCTAssertEqual(result.status, 23, result.stderr)
        XCTAssertTrue(
            try String(contentsOf: harness.capture, encoding: .utf8)
                .hasPrefix(harness.cliDirectory(bound).path + "\n"))
    }

    func testWrapperThatLeadsBackToTheDispatcherIsStopped() throws {
        for call in ["exec claude", "claude"] {
            let harness = try makeHarness()
            defer { harness.cleanup() }
            let profile = Profile(name: "Privat")
            try prepareManifest(harness, profiles: [profile], active: profile)
            let installed = try installDispatcher(harness)
            try "#!/bin/sh\n\(call) \"$@\"\n".write(to: harness.fakeClaude, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: harness.fakeClaude.path)

            let result = try runDispatcher(
                harness, currentDirectory: harness.root, arguments: [], dispatcher: installed,
                environment: ["PATH": installed.deletingLastPathComponent().path + ":/usr/bin:/bin"])

            XCTAssertEqual(result.status, 78)
            XCTAssertTrue(result.stderr.contains("recursively"), result.stderr)
        }
    }

    // MARK: - Finding the real claude

    func testMissingRecordedPathFallsBackToPATHWithoutFindingItself() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let profile = Profile(name: "Privat")
        try prepareManifest(
            harness, profiles: [profile], active: profile,
            realClaudePath: harness.root.appendingPathComponent("deleted-version/claude").path)
        let installed = try installDispatcher(harness)
        let bin = harness.root.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.moveItem(at: harness.fakeClaude, to: bin.appendingPathComponent("claude"))

        // argv[0] is a bare "claude", as when a shell starts it from PATH.
        let result = try runDispatcher(
            harness, currentDirectory: harness.root, arguments: ["-c", "claude hello"],
            dispatcher: URL(fileURLWithPath: "/bin/sh"),
            environment: ["PATH": "\(installed.deletingLastPathComponent().path):\(bin.path):/usr/bin:/bin"])

        XCTAssertEqual(result.status, 23, result.stderr)
        XCTAssertTrue(
            try String(contentsOf: harness.capture, encoding: .utf8)
                .hasPrefix(harness.cliDirectory(profile).path + "\n1\nhello\n"))
    }

    // MARK: - Profiles turned off

    func testDisabledManifestRunsStockClaude() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let profile = Profile(name: "Privat")
        try prepareManifest(harness, profiles: [profile], active: nil, disabled: true)
        try "Privat".write(
            to: harness.root.appendingPathComponent(".claude-profile"), atomically: true, encoding: .utf8)

        let result = try runDispatcher(
            harness, currentDirectory: harness.root, arguments: ["x"],
            environment: ["CLAUDE_CONFIG_DIR": harness.cliDirectory(profile).path])
        XCTAssertEqual(result.status, 23, result.stderr)
        XCTAssertTrue(try String(contentsOf: harness.capture, encoding: .utf8).hasPrefix("\n1\nx\n"))

        // A config directory the user chose themselves is left alone.
        _ = try runDispatcher(
            harness, currentDirectory: harness.root, arguments: ["x"],
            environment: ["CLAUDE_CONFIG_DIR": "/own/choice"])
        XCTAssertTrue(try String(contentsOf: harness.capture, encoding: .utf8).hasPrefix("/own/choice\n"))
    }

    // MARK: - claude-profile

    /// Runs `claude-profile` the way the app installs it. `app` stands in for
    /// the app: it gets each switch request and answers it.
    private func command(
        _ harness: Harness, _ arguments: String..., in folder: URL? = nil, environment: [String: String] = [:]
    ) throws -> (status: Int32, output: String, error: String) {
        let link = harness.home.appendingPathComponent(".config/claude-profile-switcher/bin/claude-profile")
        if !fm.fileExists(atPath: link.path) {
            _ = try installDispatcher(harness)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "claude")
        }
        let process = try dispatcherProcess(
            harness, currentDirectory: folder ?? harness.root, capture: harness.capture, arguments: arguments,
            dispatcher: link, environment: environment)
        let output = (process.standardOutput as! Pipe).fileHandleForReading.readDataToEndOfFile()
        let error = (process.standardError as! Pipe).fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            process.terminationStatus, String(decoding: output, as: UTF8.self), String(decoding: error, as: UTF8.self)
        )
    }

    private func captured(_ harness: Harness) throws -> [String] {
        defer { try? fm.removeItem(at: harness.capture) }
        return try String(contentsOf: harness.capture, encoding: .utf8).components(separatedBy: "\n")
    }

    func testCommandListsProfiles() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let work = Profile(name: "Side “project”")
        try prepareManifest(harness, profiles: [work, Profile(name: "Private")], active: work)

        XCTAssertEqual(try command(harness, "list").output, "* Side “project”\n  Private\n")
        let json = try JSONSerialization.jsonObject(with: Data(command(harness, "list", "--json").output.utf8))
        let first = try XCTUnwrap((json as? [[String: Any]])?.first)
        XCTAssertEqual(first["name"] as? String, "Side “project”")
        XCTAssertEqual(first["active"] as? Bool, true)
        XCTAssertEqual(first["id"] as? String, work.id.uuidString)
    }

    func testCurrentAlwaysAgreesWithClaude() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let active = Profile(name: "Active")
        let other = Profile(name: "Other", aliases: ["Old name"])
        try prepareManifest(harness, profiles: [active, other], active: active)
        let pinned = harness.root.appendingPathComponent("pinned/deep", isDirectory: true)
        let plain = harness.root.appendingPathComponent("plain", isDirectory: true)
        for folder in [pinned, plain] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        try FolderPin.write("old NAME", in: pinned.deletingLastPathComponent())
        let session = [
            "CLAUDE_PROFILE_SWITCHER_DISPATCHED": "1:1", "CLAUDE_CONFIG_DIR": harness.cliDirectory(other).path,
        ]
        let chosen = ["CLAUDE_PROFILE_SWITCHER_CHOSEN": active.id.uuidString]

        for (folder, environment, expected, reason) in [
            (plain, [:], active, "active"),
            (plain, session, other, "session"),
            (pinned, [:], other, "pinned"),
            (pinned, chosen, active, "chosen"),
            (pinned, session.merging(chosen) { $1 }, active, "chosen"),
        ] {
            let result = try command(harness, "current", "--json", in: folder, environment: environment)
            let json = try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any]
            XCTAssertEqual(json?["name"] as? String, expected.name, reason)
            XCTAssertEqual(json?["reason"] as? String, reason)
            _ = try runDispatcher(harness, currentDirectory: folder, arguments: [], environment: environment)
            XCTAssertEqual(try captured(harness).first, harness.cliDirectory(expected).path, reason)
        }
    }

    func testRunStartsClaudeWithoutSwitching() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let active = Profile(name: "Active")
        let other = Profile(name: "Ola's \"side\" project")
        try prepareManifest(harness, profiles: [active, other], active: active)
        // The choice is stronger than the pin, for that session's children too.
        try FolderPin.write("Active", in: harness.root)

        let result = try command(harness, "run", "ola's \"side\" PROJECT", "two words", "--flag")
        XCTAssertEqual(result.status, 23, result.error)
        XCTAssertEqual(
            try captured(harness).prefix(4), [harness.cliDirectory(other).path, "2", "two words", "--flag"])
        XCTAssertEqual(try command(harness, "run", other.id.uuidString, "--", "-p").status, 23)
        XCTAssertEqual(try captured(harness).prefix(3), [harness.cliDirectory(other).path, "1", "-p"])
        let hint = harness.home.appendingPathComponent(".config/claude-profile-switcher/desktop-hint")
        XCTAssertFalse(fm.fileExists(atPath: hint.path), "don’t suggest switching Desktop")
    }

    func testCommandManagesPins() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let work = Profile(name: "Work")
        try prepareManifest(harness, profiles: [work, Profile(name: "Private")], active: work)
        let repo = harness.root.appendingPathComponent("my repo", isDirectory: true)
        let byHand = harness.root.appendingPathComponent("by hand", isDirectory: true)
        for folder in [repo, byHand] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }

        XCTAssertEqual(try command(harness, "pin", "work", "my repo").status, 0)
        XCTAssertEqual(try FolderPin.read(in: repo), "Work")
        XCTAssertTrue(try command(harness, "pin", "Private", in: repo).output.contains("It was “Work” before."))

        // One made by hand is listed once claude has been used there.
        try FolderPin.write("Gone", in: byHand)
        XCTAssertFalse(try command(harness, "pins").output.contains("by hand"))
        try FolderPin.write("Work", in: byHand)
        _ = try runDispatcher(harness, currentDirectory: byHand, arguments: [])
        try FolderPin.write("Gone", in: byHand)
        let list = try command(harness, "pins").output
        XCTAssertTrue(list.contains("my repo: Private\n"), list)
        XCTAssertTrue(list.contains("by hand: Gone (there is no such profile)\n"), list)

        XCTAssertEqual(try command(harness, "unpin", repo.path).status, 0)
        XCTAssertFalse(fm.fileExists(atPath: repo.appendingPathComponent(".claude-profile").path))
        XCTAssertFalse(try command(harness, "pins").output.contains("my repo"))
        XCTAssertEqual(try command(harness, "unpin", repo.path).status, 1)
    }

    func testCommandExplainsMistakes() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let work = Profile(name: "Work")
        try prepareManifest(harness, profiles: [work], active: work)
        for (arguments, status, text) in [
            (["run", "Wrok"], 1, "no profile named “Wrok”. Profiles: Work"), (["run"], 64, "Which profile"),
            (["use"], 64, "name of one profile"), (["dance"], 64, "not a command"),
            (["list", "--all"], 64, "does not belong"), (["pin", "Work", "/no/such"], 1, "no folder at /no/such"),
        ] as [([String], Int32, String)] {
            let result =
                switch arguments.count {
                case 1: try command(harness, arguments[0])
                case 2: try command(harness, arguments[0], arguments[1])
                default: try command(harness, arguments[0], arguments[1], arguments[2])
                }
            XCTAssertEqual(result.status, status, "\(arguments)")
            XCTAssertTrue(result.error.contains(text), "\(arguments): \(result.error)")
            XCTAssertFalse(fm.fileExists(atPath: harness.capture.path))
        }

        try prepareManifest(harness, profiles: [work], active: nil, disabled: true)
        XCTAssertTrue(try command(harness, "run", "Work").error.contains("turned off"))
        XCTAssertTrue(try command(harness, "use", "Work").error.contains("turned off"))
    }

    func testUseAsksTheAppAndReportsItsAnswer() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let work = Profile(name: "Work")
        try prepareManifest(harness, profiles: [work], active: work)
        // Keeps the command from opening the real app.
        let sandbox = harness.home.appendingPathComponent(".config/claude-profile-switcher")
        let config = harness.root.appendingPathComponent("sandbox/config")
        try fm.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: sandbox, to: config)
        let folder = SwitchRequestFolder(configDirectory: config)

        for (answer, status, text) in [
            (SwitchRequest.Answer(.switched), 0, "Switched to Work."),
            (.init(.alreadyActive), 0, "already active"),
            (.init(.declined), 1, "cancelled"),
            (.init(.failed, message: "Busy right now."), 1, "Busy right now."),
        ] as [(SwitchRequest.Answer, Int32, String)] {
            let app = Thread {
                for _ in 0..<200 {
                    if let request = folder.takeRequests().first {
                        XCTAssertEqual(request.profileID, work.id)
                        try? folder.answer(request, answer)
                        return
                    }
                    usleep(50_000)
                }
            }
            app.start()
            let result = try command(
                harness, "use", "work",
                environment: ["CPS_TEST_ROOT": config.deletingLastPathComponent().path])
            XCTAssertEqual(result.status, status, result.error)
            XCTAssertTrue((result.output + result.error).contains(text), result.output + result.error)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.url.path), [], "leave nothing behind")
    }

    func testPinnedFoldersFollowTheFiles() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let pins = PinnedFolders(configDirectory: tmp.appendingPathComponent("config"))
        let names = ["edited", "removed by hand", "unreadable", "moved"]
        let folders = names.map { tmp.appendingPathComponent($0, isDirectory: true).standardizedFileURL }
        for folder in folders {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try pins.pin(folder, to: "Work")
        }
        let file = { (folder: URL) in folder.appendingPathComponent(".claude-profile") }
        try "Private\n".write(to: file(folders[0]), atomically: true, encoding: .utf8)
        try fm.removeItem(at: file(folders[1]))
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file(folders[2]).path)
        try fm.removeItem(at: folders[3])

        // The menu shows what is known without touching the folders.
        XCTAssertEqual(
            pins.remembered().map(\.folder.lastPathComponent), ["edited", "moved", "removed by hand", "unreadable"])
        let found = pins.all()
        XCTAssertEqual(found.map(\.folder.lastPathComponent), ["edited", "moved", "unreadable"])
        XCTAssertEqual(found.map(\.value), ["Private", "Work", "Work"])
        XCTAssertEqual(found.map(\.isMissing), [false, true, false])
        XCTAssertEqual(pins.remembered().map(\.value), ["Private", "Work", "Work"], "the edit is remembered")
        try pins.unpin(folders[3])
        XCTAssertEqual(pins.all().count, 2, "a folder that is gone can be removed from the list")
    }

    /// Every `claude` that starts in a pinned folder may add it to the list.
    func testPinsAddedAtTheSameTimeAreAllKept() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let config = tmp.appendingPathComponent("config")
        DispatchQueue.concurrentPerform(iterations: 50) { number in
            let folder = tmp.appendingPathComponent("folder \(number)")
            try? PinnedFolders(configDirectory: config).remember(folder, "Work")
        }
        XCTAssertEqual(PinnedFolders(configDirectory: config).remembered().count, 50)
    }

    func testUnpinningSaysWhenTheParentsPinStaysHidden() throws {
        let harness = try makeHarness()
        defer { harness.cleanup() }
        let work = Profile(name: "Work")
        let other = Profile(name: "Other")
        try prepareManifest(harness, profiles: [work, other], active: other)
        let parent = harness.root.appendingPathComponent("parent")
        let child = parent.appendingPathComponent("child")
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        try FolderPin.write("Work", in: parent)
        try "Other\n# why: billing\n".write(
            to: child.appendingPathComponent(".claude-profile"), atomically: true, encoding: .utf8)
        let result = try command(harness, "unpin", child.path)
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("does not apply here"), result.output)
    }

    func testOldRequestsAreNotCarriedOut() throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let folder = SwitchRequestFolder(configDirectory: root)
        let new = SwitchRequest(profileID: UUID(), createdAt: Date(timeIntervalSince1970: 1_000_000))
        try folder.send(new)
        try folder.send(SwitchRequest(profileID: UUID(), createdAt: Date(timeIntervalSince1970: 999_000)))
        XCTAssertEqual(folder.takeRequests(now: Date(timeIntervalSince1970: 1_000_010)), [new])
        XCTAssertEqual(folder.takeRequests(now: Date(timeIntervalSince1970: 1_000_010)), [])
    }

    func testRemovingAPinKeepsWhatTheUserWrote() throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let file = root.appendingPathComponent(".claude-profile")
        try "Work\n# a note\n".write(to: file, atomically: true, encoding: .utf8)
        try FolderPin.remove(in: root)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "\n# a note\n")
        XCTAssertNil(try FolderPin.read(in: root))
        try "Work\n\n".write(to: file, atomically: true, encoding: .utf8)
        try FolderPin.remove(in: root)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        try FolderPin.remove(in: root)
    }

    private struct Harness {
        let root: URL
        let home: URL
        let dispatcher: URL
        let fakeClaude: URL
        let capture: URL
        let cleanup: () -> Void

        func cliDirectory(_ profile: Profile) -> URL {
            root.appendingPathComponent("profiles/\(profile.id.uuidString)/cli", isDirectory: true)
        }
    }

    private func makeHarness() throws -> Harness {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        let dispatcher = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent(".build/debug/ClaudeProfileDispatcher")
        guard fm.isExecutableFile(atPath: dispatcher.path) else {
            cleanup()
            throw XCTSkip("ClaudeProfileDispatcher product is not available at \(dispatcher.path)")
        }
        let fake = root.appendingPathComponent("real-claude")
        let script = """
            #!/bin/sh
            printf '%s\n%s\n%s\n%s\n' "$CLAUDE_CONFIG_DIR" "$#" "$1" "$2" > "$CAPTURE"
            exit 23
            """
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        return Harness(
            root: root,
            home: home,
            dispatcher: dispatcher,
            fakeClaude: fake,
            capture: root.appendingPathComponent("capture"),
            cleanup: cleanup)
    }

    /// Copy the dispatcher to where the app installs it.
    private func installDispatcher(_ harness: Harness) throws -> URL {
        let url = harness.home.appendingPathComponent(".config/claude-profile-switcher/bin/claude")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: harness.dispatcher, to: url)
        return url
    }

    private func prepareManifest(
        _ harness: Harness,
        profiles: [Profile],
        active: Profile?,
        realClaudePath: String? = nil,
        disabled: Bool? = nil
    ) throws {
        for profile in profiles {
            try fm.createDirectory(at: harness.cliDirectory(profile), withIntermediateDirectories: true)
        }
        let manifest = CLIProfileDispatcherManifest(
            activeProfileID: active?.id,
            realClaudePath: realClaudePath ?? harness.fakeClaude.path,
            profiles: profiles.map {
                .init(
                    id: $0.id,
                    name: $0.name,
                    aliases: $0.aliases,
                    cliPath: harness.cliDirectory($0).path)
            },
            disabled: disabled)
        let url = harness.home.appendingPathComponent(".config/claude-profile-switcher/dispatcher.json")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: url)
    }

    private func runDispatcher(
        _ harness: Harness,
        currentDirectory: URL,
        arguments: [String],
        dispatcher: URL? = nil,
        environment: [String: String] = [:]
    ) throws -> (status: Int32, stderr: String) {
        let process = try dispatcherProcess(
            harness,
            currentDirectory: currentDirectory,
            capture: harness.capture,
            arguments: arguments,
            dispatcher: dispatcher,
            environment: environment)
        let stderr = process.standardError as! Pipe
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        )
    }

    private func dispatcherProcess(
        _ harness: Harness,
        currentDirectory: URL,
        capture: URL,
        arguments: [String],
        dispatcher: URL? = nil,
        environment: [String: String] = [:]
    ) throws -> Process {
        let process = Process()
        process.executableURL = dispatcher ?? harness.dispatcher
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        process.environment = [
            "HOME": harness.home.path,
            "PATH": "/usr/bin:/bin",
            "CAPTURE": capture.path,
        ].merging(environment) { $1 }
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        return process
    }
}
