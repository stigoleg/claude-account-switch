import XCTest

@testable import ClaudeProfileSwitcherCore

@MainActor
final class ShellIntegrationServiceTests: XCTestCase {
    private func makeService(
        in tmp: URL,
        store: ProfileStore,
        shellIsZsh: Bool = true
    ) -> ShellIntegrationService {
        ShellIntegrationService(
            store: store,
            configDirectoryOverride: tmp.appendingPathComponent("config", isDirectory: true),
            zshrcOverride: tmp.appendingPathComponent("zshrc"),
            shellIsZshOverride: shellIsZsh
        )
    }

    func testProfilePathsManifestShape() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }

        let store = ProfileStore(supportRoot: tmp.appendingPathComponent("support"))
        store.load()
        store.upsert(Profile(name: "Work"))
        store.upsert(Profile(name: "Personal"))

        let svc = makeService(in: tmp, store: store)
        _ = svc.writeProfilePathsManifest()

        let data = try Data(contentsOf: svc.profilePathsURL)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let profiles = json?["profiles"] as? [String: [String: String]]
        XCTAssertNotNil(profiles?["work"]?["cli"])
        XCTAssertNotNil(profiles?["personal"]?["cli"])
        XCTAssertEqual(json?["schemaVersion"] as? Int, 1)
        // Names normalized lower-case.
        XCTAssertNil(profiles?["Work"])
    }

    func testInstallIsIdempotent() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }

        let store = ProfileStore(supportRoot: tmp.appendingPathComponent("support"))
        store.load()
        let svc = makeService(in: tmp, store: store)

        // Seed an existing rc with user customizations.
        try "alias g=git\n".write(to: svc.zshrcURL, atomically: true, encoding: .utf8)

        try svc.install()
        let after1 = try String(contentsOf: svc.zshrcURL, encoding: .utf8)
        XCTAssertTrue(svc.isInstalledInZshrc())
        XCTAssertTrue(after1.contains("alias g=git"))

        try svc.install()
        let after2 = try String(contentsOf: svc.zshrcURL, encoding: .utf8)
        XCTAssertEqual(after1, after2, "second install should not change anything")

        // Exactly one source line.
        let lines = after2.split(separator: "\n").filter { $0.contains("claude-profile.zsh") }
        XCTAssertEqual(lines.count, 1)
    }

    func testUninstallLeavesUserCustomizations() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }

        let store = ProfileStore(supportRoot: tmp.appendingPathComponent("support"))
        store.load()
        let svc = makeService(in: tmp, store: store)

        try "alias g=git\n".write(to: svc.zshrcURL, atomically: true, encoding: .utf8)
        try svc.install()
        try svc.uninstall()

        let after = try String(contentsOf: svc.zshrcURL, encoding: .utf8)
        XCTAssertFalse(after.contains("claude-profile.zsh"))
        XCTAssertFalse(after.contains("Added by Claude Profile Switcher"))
        XCTAssertTrue(after.contains("alias g=git"))
    }

    func testInstallRejectsNonZshShell() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }

        let store = ProfileStore(supportRoot: tmp.appendingPathComponent("support"))
        store.load()
        let svc = makeService(in: tmp, store: store, shellIsZsh: false)

        XCTAssertThrowsError(try svc.install()) { error in
            guard case ShellIntegrationService.IntegrationError.notZsh = error else {
                return XCTFail("expected notZsh, got \(error)")
            }
        }
        XCTAssertFalse(svc.isInstalledInZshrc())
    }

    func testInstallFunctionFileOnlyWritesNoZshrc() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }

        let store = ProfileStore(supportRoot: tmp.appendingPathComponent("support"))
        store.load()
        let svc = makeService(in: tmp, store: store, shellIsZsh: false)

        try svc.installFunctionFileOnly()
        XCTAssertTrue(FileManager.default.fileExists(atPath: svc.functionFileURL.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: svc.zshrcURL.path),
            "force-install must not touch the rc file")
    }

    func testDispatcherManifestUsesUUIDNamesAliasesAndActiveProfile() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let store = ProfileStore(supportRoot: tmp.appendingPathComponent("support"))
        store.load()
        var profile = Profile(name: "Sopra Steria", aliases: ["Work Account"])
        try store.upsertThrowing(profile)
        profile = try XCTUnwrap(store.profiles.first)
        try store.setActiveThrowing(profile)
        let service = makeService(in: tmp, store: store)

        XCTAssertNil(service.writeProfilePathsManifest())
        let manifest = try JSONDecoder().decode(
            CLIProfileDispatcherManifest.self,
            from: Data(contentsOf: service.dispatcherManifestURL))
        XCTAssertEqual(manifest.schemaVersion, 2)
        XCTAssertEqual(manifest.activeProfileID, profile.id)
        XCTAssertEqual(manifest.profile(matching: "Sopra Steria")?.id, profile.id)
        XCTAssertEqual(manifest.profile(matching: " work account ")?.id, profile.id)
        XCTAssertEqual(manifest.profile(matching: profile.id.uuidString)?.id, profile.id)
    }

    func testInstallAllSupportedShellsInstallsSignedDispatcherPath() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let store = ProfileStore(supportRoot: tmp.appendingPathComponent("support"))
        store.load()
        let helper = tmp.appendingPathComponent("ClaudeProfileDispatcher")
        try "#!/bin/sh\nexit 0\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let service = ShellIntegrationService(
            store: store,
            configDirectoryOverride: tmp.appendingPathComponent("config"),
            zshrcOverride: tmp.appendingPathComponent("zshrc"),
            shellIsZshOverride: true,
            bashrcOverride: tmp.appendingPathComponent("bashrc"),
            bashProfileOverride: tmp.appendingPathComponent("bash_profile"),
            fishConfigOverride: tmp.appendingPathComponent("fish/config.fish"),
            dispatcherSourceOverride: helper)

        try service.installAllSupportedShells()
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: service.dispatcherURL.path))
        XCTAssertTrue(service.integrationStatuses().allSatisfy(\.installed))
        XCTAssertTrue(
            try String(contentsOf: tmp.appendingPathComponent("bashrc"), encoding: .utf8)
                .contains("claude-profile.zsh"))
        XCTAssertTrue(
            try String(contentsOf: tmp.appendingPathComponent("fish/config.fish"), encoding: .utf8)
                .contains("fish_add_path"))
    }

    // MARK: - Startup files

    /// Service whose startup files all live in `tmp/home`, with real names.
    private func makeHomeService(
        in tmp: URL, dispatcher: String = "v1", candidates: [URL]? = nil
    ) throws -> (service: ShellIntegrationService, home: URL, helper: URL, store: ProfileStore) {
        let fm = FileManager.default
        let home = tmp.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let helper = tmp.appendingPathComponent("ClaudeProfileDispatcher")
        try "#!/bin/sh\n# \(dispatcher)\n".write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let store = ProfileStore(supportRoot: tmp.appendingPathComponent("support"))
        store.load()
        let service = ShellIntegrationService(
            store: store,
            configDirectoryOverride: tmp.appendingPathComponent("config"),
            zshrcOverride: home.appendingPathComponent(".zshrc"),
            shellIsZshOverride: true,
            bashrcOverride: home.appendingPathComponent(".bashrc"),
            bashProfileOverride: home.appendingPathComponent(".bash_profile"),
            fishConfigOverride: home.appendingPathComponent(".config/fish/conf.d/x.fish"),
            dispatcherSourceOverride: helper,
            claudeCandidatesOverride: candidates,
            discovery: ClaudeDiscovery())
        return (service, home, helper, store)
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func testOneShellCanBeLeftOut() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (service, home, _, _) = try makeHomeService(in: tmp)
        let bashrc = home.appendingPathComponent(".bashrc")
        try "alias ll='ls -l'\n".write(to: bashrc, atomically: true, encoding: .utf8)
        try service.installAllSupportedShells()

        try service.setShell(.bash, on: false)
        XCTAssertEqual(try text(bashrc), "alias ll='ls -l'\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".bash_profile").path))
        XCTAssertEqual(service.integrationStatuses().map(\.installed), [true, false, true])
        XCTAssertEqual(service.integrationStatuses().map(\.wanted), [true, false, true])

        // Repair and turning it on again respect the choice.
        try service.installAllSupportedShells()
        XCTAssertEqual(service.integrationStatuses().map(\.installed), [true, false, true])
        try service.setShell(.bash, on: true)
        XCTAssertTrue(service.integrationStatuses().allSatisfy { $0.installed && $0.wanted })
    }

    func testInstallUsesTheLoginFileBashAlreadyReads() throws {
        for name in [".profile", ".bash_login"] {
            let (tmp, cleanup) = try TestSupport.makeTempDirectory()
            defer { cleanup() }
            let (service, home, _, _) = try makeHomeService(in: tmp)
            let login = home.appendingPathComponent(name)
            try "export KEEP=1\n".write(to: login, atomically: true, encoding: .utf8)

            try service.installAllSupportedShells()

            XCTAssertFalse(
                FileManager.default.fileExists(atPath: home.appendingPathComponent(".bash_profile").path),
                "a new .bash_profile would make bash ignore \(name)")
            XCTAssertTrue(try text(login).contains("export KEEP=1"))
            XCTAssertTrue(try text(login).contains(ShellIntegrationService.zshrcMarker))
            XCTAssertNil(service.hiddenBashProfile())

            try service.uninstallAllSupportedShells()
            XCTAssertEqual(try text(login), "export KEEP=1\n")
        }
    }

    func testProfileBlockWorksInPlainSh() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (service, home, _, _) = try makeHomeService(in: tmp)
        try "export KEEP=1\n".write(
            to: home.appendingPathComponent(".profile"), atomically: true, encoding: .utf8)
        try service.installAllSupportedShells()
        let contents = try text(home.appendingPathComponent(".profile"))
        XCTAssertTrue(contents.contains(ShellIntegrationService.pathLine))
        XCTAssertFalse(contents.contains("source "), "sh has no source builtin in every implementation")
    }

    func testUninstallRemovesABashProfileItCreated() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (service, home, _, _) = try makeHomeService(in: tmp)
        let bashProfile = home.appendingPathComponent(".bash_profile")
        try service.installAllSupportedShells()
        XCTAssertTrue(FileManager.default.fileExists(atPath: bashProfile.path))
        try service.uninstallAllSupportedShells()
        XCTAssertFalse(FileManager.default.fileExists(atPath: bashProfile.path))
    }

    func testHiddenProfileIsReported() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (service, home, _, _) = try makeHomeService(in: tmp)
        try service.installAllSupportedShells()
        try "export PATH=x\n".write(
            to: home.appendingPathComponent(".profile"), atomically: true, encoding: .utf8)
        XCTAssertEqual(service.hiddenBashProfile()?.hidden.lastPathComponent, ".profile")

        let bashProfile = home.appendingPathComponent(".bash_profile")
        try (". \"$HOME/.profile\"\n" + text(bashProfile))
            .write(to: bashProfile, atomically: true, encoding: .utf8)
        XCTAssertNil(service.hiddenBashProfile())
    }

    func testSymlinkedZshrcStaysALinkAndKeepsPermissions() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let fm = FileManager.default
        let (service, home, _, _) = try makeHomeService(in: tmp)
        let dotfiles = tmp.appendingPathComponent("dotfiles", isDirectory: true)
        try fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        let real = dotfiles.appendingPathComponent("zshrc")
        try "alias g=git\n".write(to: real, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real.path)
        let zshrc = home.appendingPathComponent(".zshrc")
        try fm.createSymbolicLink(at: zshrc, withDestinationURL: real)

        try service.installAllSupportedShells()
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: zshrc.path), real.path)
        XCTAssertTrue(try text(real).contains("claude-profile.zsh"))
        XCTAssertEqual(try fm.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int, 0o600)
        let backup = home.appendingPathComponent(".zshrc.claude-profile-switcher-backup")
        XCTAssertEqual(try text(backup), "alias g=git\n")
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: backup.path), "the backup must be a real copy")

        try service.uninstallAllSupportedShells()
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: zshrc.path), real.path)
        XCTAssertEqual(try text(real), "alias g=git\n")
    }

    func testCommentedOutLineDoesNotCountAsInstalled() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (service, home, _, _) = try makeHomeService(in: tmp)
        let zshrc = home.appendingPathComponent(".zshrc")
        try "  # \(ShellIntegrationService.zshrcSourceLine)\n".write(to: zshrc, atomically: true, encoding: .utf8)
        XCTAssertFalse(service.isInstalledInZshrc())
        try service.installAllSupportedShells()
        XCTAssertTrue(service.isInstalledInZshrc())
    }

    // MARK: - Dispatcher and manifest

    func testInstalledDispatcherFollowsTheApp() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (service, _, helper, _) = try makeHomeService(in: tmp)
        XCTAssertFalse(try service.updateInstalledDispatcher(), "must not install one that isn't there")
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.dispatcherURL.path))

        try service.installDispatcher()
        XCTAssertFalse(service.dispatcherNeedsUpdate())
        try "#!/bin/sh\n# v2\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        XCTAssertTrue(service.dispatcherNeedsUpdate())
        XCTAssertTrue(try service.updateInstalledDispatcher())
        XCTAssertTrue(try text(service.dispatcherURL).contains("v2"))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: service.dispatcherURL.path))
    }

    func testManifestRecordsTheLauncherLinkNotTheVersionBehindIt() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let fm = FileManager.default
        let version = tmp.appendingPathComponent("versions/2.1.353")
        try fm.createDirectory(at: version.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: version, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: version.path)
        let launcher = tmp.appendingPathComponent("launcher")
        try fm.createSymbolicLink(at: launcher, withDestinationURL: version)
        let (service, _, _, _) = try makeHomeService(in: tmp, candidates: [launcher])

        XCTAssertNil(service.writeProfilePathsManifest())
        let manifest = try JSONDecoder().decode(
            CLIProfileDispatcherManifest.self, from: Data(contentsOf: service.dispatcherManifestURL))
        XCTAssertEqual(manifest.realClaudePath, launcher.path)
        XCTAssertNil(manifest.disabled)
    }

    func testManifestNeverRecordsALinkToTheDispatcher() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let link = tmp.appendingPathComponent("claude")
        let (service, _, _, _) = try makeHomeService(in: tmp, candidates: [link])
        try service.installDispatcher()
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: service.dispatcherURL)

        XCTAssertNil(service.writeProfilePathsManifest())
        let manifest = try JSONDecoder().decode(
            CLIProfileDispatcherManifest.self, from: Data(contentsOf: service.dispatcherManifestURL))
        XCTAssertEqual(manifest.realClaudePath, "")
    }

    func testTurningProfilesOffIsRecordedInTheManifest() throws {
        let (tmp, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (service, _, _, store) = try makeHomeService(in: tmp, candidates: [])
        try store.upsertThrowing(Profile(name: "Work"))
        let profile = try XCTUnwrap(store.profiles.first)
        try store.markDisabledThrowing(profile)
        func disabled() throws -> Bool? {
            XCTAssertNil(service.writeProfilePathsManifest())
            return try JSONDecoder().decode(
                CLIProfileDispatcherManifest.self, from: Data(contentsOf: service.dispatcherManifestURL)
            ).disabled
        }
        XCTAssertEqual(try disabled(), true)
        try store.setActiveThrowing(profile)
        XCTAssertNil(try disabled())
    }
}
