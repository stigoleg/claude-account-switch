import XCTest

@testable import ClaudeProfileSwitcherCore

@MainActor
final class UpdateTests: XCTestCase {
    private static let identifier = "com.example.updatetest"
    private var root: URL!
    private var cleanup: (() -> Void)!
    private var app: URL { root.appendingPathComponent("Applications/Test.app") }

    override func setUp() async throws {
        (root, cleanup) = try TestSupport.makeTempDirectory()
    }

    override func tearDown() async throws { cleanup() }

    // MARK: - Fixtures

    /// A small app, signed ad hoc, so that its signature can really be broken.
    private func makeApp(at url: URL, version: String, identifier: String = identifier, minimum: String = "14.0") throws
    {
        let files = FileManager.default
        let contents = url.appendingPathComponent("Contents")
        for folder in ["MacOS", "Resources"] {
            try files.createDirectory(
                at: contents.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try files.copyItem(
            at: URL(fileURLWithPath: "/usr/bin/true"), to: contents.appendingPathComponent("MacOS/Test"))
        try Data("version \(version)".utf8).write(to: contents.appendingPathComponent("Resources/data.txt"))
        let info: NSDictionary = [
            "CFBundleIdentifier": identifier, "CFBundleExecutable": "Test", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version, "LSMinimumSystemVersion": minimum,
        ]
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        try run("/usr/bin/codesign", "--force", "--sign", "-", url.path)
    }

    private func run(_ tool: String, _ arguments: String...) throws {
        let output = try Subprocess.run(URL(fileURLWithPath: tool), arguments, timeout: 60)
        XCTAssertEqual(output.status, 0, output.errorText)
    }

    /// The release archive, made the way `make package-release-zip` does it.
    private func makeArchive(_ change: (URL) throws -> Void) throws -> URL {
        let new = root.appendingPathComponent("new/Test.app")
        try change(new)
        let archive = root.appendingPathComponent("new.zip")
        try run("/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", new.path, archive.path)
        return archive
    }

    private var installer: UpdateInstaller {
        UpdateInstaller(appURL: app, requirement: "identifier \"\(Self.identifier)\"")
    }

    private func installedData() throws -> String {
        try String(contentsOf: app.appendingPathComponent("Contents/Resources/data.txt"), encoding: .utf8)
    }

    private func writeFeed(tag: String, archive: URL?) throws -> URL {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let assets = archive.map {
            [["name": "ClaudeProfileSwitcher-\(version).zip", "browser_download_url": $0.absoluteString]]
        }
        let feed = root.appendingPathComponent("latest.json")
        try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "html_url": "https://example.com/release", "assets": assets ?? [],
        ]).write(to: feed)
        return feed
    }

    private func makeService(feed: URL, current: String? = "2.0.0", settings: UserDefaults? = nil) -> UpdateService {
        let service = UpdateService(
            feed: feed, currentVersion: current.flatMap(AppVersion.init), installer: installer, settings: settings,
            restart: { _ in XCTFail("must not restart") })
        return service
    }

    /// Without the check that every new service starts by itself.
    private func makeQuietService(feed: URL, current: String = "2.0.0") -> UpdateService {
        let service = makeService(feed: feed, current: current)
        service.checksAutomatically = false
        return service
    }

    // MARK: - Versions

    func testVersionOrder() throws {
        let ascending = try ["2.0.0-rc.2", "2.0.0-rc.10", "2.0.0", "2.0.1", "2.9.0", "2.10.0", "10.0.0"]
            .map { try XCTUnwrap(AppVersion($0)) }
        XCTAssertEqual(ascending.reversed().sorted().map(\.description), ascending.map(\.description))
        XCTAssertEqual(AppVersion("v2.1.0"), AppVersion("2.1.0"))
        XCTAssertEqual(AppVersion("0.0.0-dev")?.isDevelopmentBuild, true)
        for invalid in ["", "v", "2", "2.1", "2.1.0.4", "2.x.0", "2..0", "latest"] {
            XCTAssertNil(AppVersion(invalid), invalid)
        }
    }

    // MARK: - Checking

    func testFindsOnlyNewerVersions() async throws {
        let archive = root.appendingPathComponent("any.zip")
        for (tag, isNewer) in [("v2.0.1", true), ("v2.0.0", false), ("v1.9.9", false)] {
            let service = makeQuietService(feed: try writeFeed(tag: tag, archive: archive))
            await service.check()
            XCTAssertEqual(service.available != nil, isNewer, tag)
            XCTAssertNil(service.problem)
            XCTAssertNotNil(service.lastChecked)
        }
    }

    func testReleaseWithoutTheAppIsNotOffered() async throws {
        let service = makeQuietService(feed: try writeFeed(tag: "v2.1.0", archive: nil))
        await service.check()
        XCTAssertNil(service.available)
        XCTAssertNotNil(service.problem)
    }

    func testOnlyCheckingYourselfReportsProblems() async throws {
        let service = makeQuietService(feed: root.appendingPathComponent("missing.json"))
        let automatic = await service.check(reportsProblems: false)
        XCTAssertFalse(automatic)
        XCTAssertNil(service.problem)
        XCTAssertNil(service.lastChecked)
        await service.check()
        XCTAssertNotNil(service.problem)
    }

    func testChecksAtLaunchUnlessTurnedOff() async throws {
        let suite = "UpdateTests-\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let feed = try writeFeed(tag: "v2.1.0", archive: root.appendingPathComponent("any.zip"))

        let first = makeService(feed: feed, settings: settings)
        let deadline = Date().addingTimeInterval(15)
        while first.available == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(first.available?.version.description, "2.1.0")
        first.checksAutomatically = false

        let second = makeService(feed: feed, settings: settings)
        XCTAssertFalse(second.checksAutomatically, "the choice is remembered")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(second.lastChecked)
    }

    func testDevelopmentBuildNeverUpdates() async throws {
        let feed = try writeFeed(tag: "v2.1.0", archive: root.appendingPathComponent("any.zip"))
        let service = makeService(feed: feed, current: nil)
        await service.check()
        XCTAssertNil(service.available)
        XCTAssertNil(service.lastChecked)
    }

    // MARK: - Installing

    func testInstallsAndRestarts() async throws {
        try makeApp(at: app, version: "2.0.0")
        let archive = try makeArchive { try makeApp(at: $0, version: "2.1.0") }
        let service = makeQuietService(feed: try writeFeed(tag: "v2.1.0", archive: archive))
        var restarted: [URL] = []
        service.restart = { restarted.append($0) }

        await service.check()
        await service.install()

        XCTAssertNil(service.problem)
        XCTAssertEqual(restarted, [app])
        XCTAssertEqual(try installedData(), "version 2.1.0")
        try run("/usr/bin/codesign", "--verify", "--strict", app.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path), "only its own copy is removed")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: app.deletingLastPathComponent().path), ["Test.app"])
    }

    // MARK: - Installing by itself

    private func makeSettings() throws -> (UserDefaults, () -> Void) {
        let suite = "UpdateTests-\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (settings, { settings.removePersistentDomain(forName: suite) })
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), what)
    }

    func testInstallsByItselfOnlyWhenAskedAndNotInUse() async throws {
        let (settings, remove) = try makeSettings()
        defer { remove() }
        try makeApp(at: app, version: "2.0.0")
        let archive = try makeArchive { try makeApp(at: $0, version: "2.1.0") }
        let feed = try writeFeed(tag: "v2.1.0", archive: archive)

        let service = makeService(feed: feed, settings: settings)
        var restarts = 0
        var isIdle = true
        service.restart = { _ in restarts += 1 }
        service.isIdle = { isIdle }
        service.idleInterval = .milliseconds(20)
        try await eventually("found") { service.available != nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try installedData(), "version 2.0.0", "off until it is turned on")

        // It is turned on in a window, so the app is in use at that time.
        isIdle = false
        service.installsAutomatically = true
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try installedData(), "version 2.0.0")
        isIdle = true
        try await eventually("restarted") { restarts == 1 }
        XCTAssertEqual(try installedData(), "version 2.1.0")

        let next = makeService(feed: feed, current: "2.1.0", settings: settings)
        XCTAssertTrue(next.installsAutomatically, "the choice is remembered")
        XCTAssertEqual(try XCTUnwrap(next.installedAt).timeIntervalSinceNow, 0, accuracy: 30)
        XCTAssertNil(makeQuietService(feed: feed, current: "2.2.0").installedAt)
    }

    /// The answers are for: before the download, after it, and after installing.
    func testInstallingByItselfNeverInterrupts() async throws {
        let (settings, remove) = try makeSettings()
        defer { remove() }
        settings.set(true, forKey: "com.stigole.ClaudeProfileSwitcher.installsUpdates")
        try makeApp(at: app, version: "2.0.0")
        let archive = try makeArchive { try makeApp(at: $0, version: "2.1.0") }
        let service = makeService(feed: try writeFeed(tag: "v2.1.0", archive: archive), settings: settings)
        var answers = [true, false, true, true, false]
        var isIdle = false
        var restarts = 0
        service.isIdle = { answers.isEmpty ? isIdle : answers.removeFirst() }
        service.idleInterval = .milliseconds(20)
        service.restart = { _ in restarts += 1 }

        try await eventually("waits") { service.activity == .waitingToRestart(AppVersion("2.1.0")!) }
        XCTAssertEqual(answers, [], "put off after the first download, and tried again")
        XCTAssertEqual(try installedData(), "version 2.1.0")
        XCTAssertTrue(service.statusText.contains("starts when you close"), service.statusText)
        XCTAssertEqual(restarts, 0)
        // The new version is in place, so none of this may stop the restart.
        service.installsAutomatically = false
        service.installsAutomatically = true
        service.checksAutomatically = false
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.activity, .waitingToRestart(AppVersion("2.1.0")!))
        isIdle = true
        try await eventually("restarted") { restarts == 1 }
    }

    func testFailedVersionIsNotInstalledByItselfAgain() async throws {
        let (settings, remove) = try makeSettings()
        defer { remove() }
        settings.set(true, forKey: "com.stigole.ClaudeProfileSwitcher.installsUpdates")
        try makeApp(at: app, version: "2.0.0")
        let broken = root.appendingPathComponent("broken.zip")
        try Data("not a zip".utf8).write(to: broken)
        let first = makeService(feed: try writeFeed(tag: "v2.1.0", archive: broken), settings: settings)
        first.isIdle = { true }
        first.idleInterval = .milliseconds(20)
        try await eventually("failed") { first.problem != nil }
        XCTAssertNotNil(first.available, "the user can still try")
        XCTAssertEqual(try installedData(), "version 2.0.0")

        // Not after a restart either, even if the download works by then.
        let archive = try makeArchive { try makeApp(at: $0, version: "2.1.0") }
        let second = makeService(feed: try writeFeed(tag: "v2.1.0", archive: archive), settings: settings)
        second.isIdle = { true }
        second.idleInterval = .milliseconds(20)
        try await eventually("found") { second.available != nil && second.activity == nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try installedData(), "version 2.0.0")

        // The next version gets its own chance.
        try? FileManager.default.removeItem(at: root.appendingPathComponent("new"))
        try? FileManager.default.removeItem(at: archive)
        let newer = try makeArchive { try makeApp(at: $0, version: "2.2.0") }
        let third = makeService(feed: try writeFeed(tag: "v2.2.0", archive: newer), settings: settings)
        var restarts = 0
        third.isIdle = { true }
        third.restart = { _ in restarts += 1 }
        try await eventually("restarted") { restarts == 1 }
        XCTAssertEqual(try installedData(), "version 2.2.0")
    }

    /// Whatever is wrong with the download, the installed app stays.
    func testRefusesWhatItCannotTrust() throws {
        let version = try XCTUnwrap(AppVersion("2.1.0"))
        let resource = "Contents/Resources/data.txt"
        let cases: [(String, UpdateError, (URL) throws -> Void)] = [
            (
                "changed after signing", .notTrusted,
                {
                    try self.makeApp(at: $0, version: "2.1.0")
                    try Data("evil".utf8).write(to: $0.appendingPathComponent(resource))
                }
            ),
            (
                "file added after signing", .notTrusted,
                {
                    try self.makeApp(at: $0, version: "2.1.0")
                    try Data("evil".utf8).write(to: $0.appendingPathComponent("Contents/Resources/extra"))
                }
            ),
            (
                "another app", .notTrusted,
                { try self.makeApp(at: $0, version: "2.1.0", identifier: "com.example.other") }
            ),
            (
                "not signed", .notTrusted,
                {
                    try self.makeApp(at: $0, version: "2.1.0")
                    try self.run("/usr/bin/codesign", "--remove-signature", $0.path)
                }
            ),
            ("older version", .wrongVersion, { try self.makeApp(at: $0, version: "1.0.0") }),
            (
                "too new for this Mac", .needsNewerSystem("99.0"),
                { try self.makeApp(at: $0, version: "2.1.0", minimum: "99.0") }
            ),
        ]
        try makeApp(at: app, version: "2.0.0")
        for (name, expected, change) in cases {
            try? FileManager.default.removeItem(at: root.appendingPathComponent("new"))
            try? FileManager.default.removeItem(at: root.appendingPathComponent("new.zip"))
            let archive = try makeArchive(change)
            XCTAssertThrowsError(try installer.install(archive: archive, version: version), name) {
                XCTAssertEqual($0 as? UpdateError, expected, name)
            }
            XCTAssertEqual(try installedData(), "version 2.0.0", name)
        }

        let broken = root.appendingPathComponent("broken.zip")
        try Data("not a zip".utf8).write(to: broken)
        XCTAssertThrowsError(try installer.install(archive: broken, version: version)) {
            XCTAssertEqual($0 as? UpdateError, .unreadableArchive)
        }
        XCTAssertEqual(try installedData(), "version 2.0.0")
        try run("/usr/bin/codesign", "--verify", "--strict", app.path)
    }

    func testDamagedDownloadDoesNotRestartTheApp() async throws {
        try makeApp(at: app, version: "2.0.0")
        let archive = root.appendingPathComponent("broken.zip")
        try Data("not a zip".utf8).write(to: archive)
        let service = makeQuietService(feed: try writeFeed(tag: "v2.1.0", archive: archive))
        await service.check()
        await service.install()
        XCTAssertNotNil(service.problem)
        XCTAssertNotNil(service.available, "the user can try again")
        XCTAssertNil(service.activity)
    }

    func testSaysWhenOnlyTheRestartFailed() async throws {
        try makeApp(at: app, version: "2.0.0")
        let archive = try makeArchive { try makeApp(at: $0, version: "2.1.0") }
        let service = makeQuietService(feed: try writeFeed(tag: "v2.1.0", archive: archive))
        service.restart = { _ in throw UpdateError.notRestarted }
        await service.check()
        await service.install()
        XCTAssertEqual(service.problem, UpdateError.notRestarted.localizedDescription)
        XCTAssertEqual(try installedData(), "version 2.1.0")
    }

    func testSaysWhenTheAppCannotBeReplaced() throws {
        let folder = app.deletingLastPathComponent()
        try makeApp(at: app, version: "2.0.0")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        XCTAssertThrowsError(try installer.checkLocation()) {
            XCTAssertEqual($0 as? UpdateError, .folderNotWritable(folder.path))
        }
        let translocated = UpdateInstaller(
            appURL: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/Test.app"), requirement: "")
        XCTAssertThrowsError(try translocated.checkLocation()) {
            XCTAssertEqual($0 as? UpdateError, .translocated)
        }
    }
}
