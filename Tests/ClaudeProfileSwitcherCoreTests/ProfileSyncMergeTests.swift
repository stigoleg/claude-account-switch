import XCTest

@testable import ClaudeProfileSwitcherCore

final class ProfileSyncMergeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private func t(_ offset: TimeInterval) -> Date { now.addingTimeInterval(offset) }

    private func profile(id: String, name: String, updatedAt: Date, createdAt: Date? = nil) -> Profile {
        Profile(
            id: UUID(uuidString: id)!,
            name: name,
            colorHex: "#E07856",
            createdAt: createdAt ?? updatedAt,
            updatedAt: updatedAt
        )
    }

    func testRemoteOnlyProfileEndsUpInMerged() {
        let local: [Profile] = []
        let remote = [profile(id: "11111111-1111-1111-1111-111111111111", name: "work", updatedAt: t(0))]

        let result = ProfileSyncService.merge(
            localProfiles: local,
            localTombstones: [:],
            remoteProfiles: remote,
            remoteTombstones: [:]
        )
        XCTAssertEqual(result.profiles.map(\.name), ["work"])
        XCTAssertTrue(result.tombstones.isEmpty)
    }

    func testLocalNewerThanRemoteWins() {
        let id = "22222222-2222-2222-2222-222222222222"
        let local = [profile(id: id, name: "renamed-local", updatedAt: t(100))]
        let remote = [profile(id: id, name: "old-remote", updatedAt: t(50))]

        let result = ProfileSyncService.merge(
            localProfiles: local,
            localTombstones: [:],
            remoteProfiles: remote,
            remoteTombstones: [:]
        )
        XCTAssertEqual(result.profiles.first?.name, "renamed-local")
    }

    func testRemoteNewerThanLocalWins() {
        let id = "33333333-3333-3333-3333-333333333333"
        let local = [profile(id: id, name: "old-local", updatedAt: t(50))]
        let remote = [profile(id: id, name: "fresh-remote", updatedAt: t(100))]

        let result = ProfileSyncService.merge(
            localProfiles: local,
            localTombstones: [:],
            remoteProfiles: remote,
            remoteTombstones: [:]
        )
        XCTAssertEqual(result.profiles.first?.name, "fresh-remote")
    }

    func testRemoteTombstoneNewerRemovesLocalProfile() {
        let id = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        let local = [profile(id: id.uuidString, name: "ought-to-die", updatedAt: t(50))]
        let remoteTombstones: [UUID: Date] = [id: t(100)]

        let result = ProfileSyncService.merge(
            localProfiles: local,
            localTombstones: [:],
            remoteProfiles: [],
            remoteTombstones: remoteTombstones
        )
        XCTAssertTrue(result.profiles.isEmpty)
        XCTAssertEqual(result.tombstones[id], t(100))
    }

    func testLocalTombstonePreventsRemoteResurrection() {
        let id = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!
        let localTombstones: [UUID: Date] = [id: t(100)]
        // Remote still has the (old) profile.
        let remote = [profile(id: id.uuidString, name: "stale-remote", updatedAt: t(50))]

        let result = ProfileSyncService.merge(
            localProfiles: [],
            localTombstones: localTombstones,
            remoteProfiles: remote,
            remoteTombstones: [:]
        )
        XCTAssertTrue(result.profiles.isEmpty, "tombstone must block remote resurrection")
        XCTAssertEqual(result.tombstones[id], t(100))
    }

    func testRemoteUpdateAfterTombstoneResurrects() {
        // Edge case: the remote updated the profile *after* both sides
        // tombstoned it. This is the user "undeleting" by upserting on Mac A;
        // Mac B should pick it up.
        let id = UUID(uuidString: "66666666-6666-6666-6666-666666666666")!
        let localTombstones: [UUID: Date] = [id: t(50)]
        let remote = [profile(id: id.uuidString, name: "undeleted", updatedAt: t(100))]

        let result = ProfileSyncService.merge(
            localProfiles: [],
            localTombstones: localTombstones,
            remoteProfiles: remote,
            remoteTombstones: [:]
        )
        XCTAssertEqual(result.profiles.first?.name, "undeleted")
    }

    func testEqualRevisionsGiveTheSameAnswerOnBothMacs() {
        let id = "77777777-7777-7777-7777-777777777777"
        var one = profile(id: id, name: "one", updatedAt: t(0))
        var two = profile(id: id, name: "two", updatedAt: t(0))
        one.revision = ProfileRevision(counter: 3, deviceID: "a")
        two.revision = one.revision
        func merge(_ local: Profile, _ remote: Profile) -> [String] {
            ProfileSyncService.merge(
                localProfiles: [local], localTombstones: [:], remoteProfiles: [remote], remoteTombstones: [:]
            ).profiles.map(\.name)
        }
        XCTAssertEqual(merge(one, two), merge(two, one), "or they overwrite each other for ever")
    }

    func testLogicalRevisionWinsDespiteClockSkew() {
        let id = UUID(uuidString: "77777777-7777-7777-7777-777777777777")!
        let local = Profile(
            id: id,
            name: "clock-is-newer",
            createdAt: t(0),
            updatedAt: t(1_000),
            revision: ProfileRevision(counter: 2, deviceID: "a"))
        let remote = Profile(
            id: id,
            name: "logical-is-newer",
            createdAt: t(0),
            updatedAt: t(10),
            revision: ProfileRevision(counter: 3, deviceID: "b"))
        let result = ProfileSyncService.merge(
            localProfiles: [local],
            localTombstones: [:],
            remoteProfiles: [remote],
            remoteTombstones: [:])
        XCTAssertEqual(result.profiles.first?.name, "logical-is-newer")
    }

    func testLogicalTombstoneRevisionWinsDespiteClockSkew() {
        let id = UUID(uuidString: "88888888-8888-8888-8888-888888888888")!
        let profile = Profile(
            id: id,
            name: "newer-clock",
            createdAt: t(0),
            updatedAt: t(1_000),
            revision: ProfileRevision(counter: 4, deviceID: "mac-a"))
        let result = ProfileSyncService.merge(
            localProfiles: [profile],
            localTombstones: [:],
            remoteProfiles: [],
            remoteTombstones: [id: t(10)],
            remoteTombstoneRevisions: [
                id: ProfileRevision(counter: 5, deviceID: "mac-b")
            ])
        XCTAssertTrue(result.profiles.isEmpty)
        XCTAssertEqual(result.tombstoneRevisions[id]?.counter, 5)
    }
}

@MainActor
final class ProfileSyncServiceIOTests: XCTestCase {
    private var fm: FileManager { .default }

    /// One Mac: its own profile list, sharing `cloud` with the others.
    private struct Mac {
        let store: ProfileStore
        let sync: ProfileSyncService

        @MainActor
        init(_ name: String, in root: URL) {
            let store = ProfileStore(supportRoot: root.appendingPathComponent(name))
            store.load()
            let sync = ProfileSyncService(store: store, cloudDirectory: root.appendingPathComponent("icloud"))
            store.didPersist = { sync.localDidChange() }
            self.store = store
            self.sync = sync
        }

        @MainActor var names: Set<String> { Set(store.profiles.map(\.name)) }
    }

    private func cloudFile(_ root: URL) -> URL { root.appendingPathComponent("icloud/profiles.json") }

    private func eventually(
        _ what: String, timeout: TimeInterval = 15, line: UInt = #line, _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out waiting for: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testRemoteDeletionIsPendingUntilTheUserDecides() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let mac = Mac("a", in: root)
        let profile = Profile(name: "Privat", updatedAt: Date(timeIntervalSince1970: 10))
        try mac.store.upsertThrowing(profile)
        try fm.createDirectory(
            at: cloudFile(root).deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "profiles": [],
            "tombstones": [profile.id.uuidString: "2030-09-03T18:00:00Z"],
        ]
        try JSONSerialization.data(withJSONObject: payload).write(to: cloudFile(root))

        mac.sync.start {}
        defer { mac.sync.stop() }
        await mac.sync.waitUntilIdle()

        XCTAssertEqual(mac.store.profiles.map(\.id), [profile.id])
        XCTAssertEqual(mac.sync.pendingRemoteDeletions, [profile.id])
        guard case .current = mac.sync.status else { return XCTFail("expected current sync status") }

        try mac.store.removeThrowing(profile)
        mac.sync.resolvePendingRemoteDeletion(for: profile.id)
        await mac.sync.waitUntilIdle()
        XCTAssertTrue(mac.sync.pendingRemoteDeletions.isEmpty)
    }

    func testNothingIsUploadedAfterAFailedRead() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let mac = Mac("a", in: root)
        try mac.store.upsertThrowing(Profile(name: "Local"))
        try fm.createDirectory(
            at: cloudFile(root).deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("not json, perhaps from a newer version".utf8)
        try damaged.write(to: cloudFile(root))

        mac.sync.start {}
        defer { mac.sync.stop() }
        await mac.sync.waitUntilIdle()
        try mac.store.upsertThrowing(Profile(name: "Another"))
        await mac.sync.waitUntilIdle()

        guard case .failed = mac.sync.status else { return XCTFail("expected a failure") }
        XCTAssertEqual(try Data(contentsOf: cloudFile(root)), damaged)

        // Readable again: sync picks up by itself.
        try Data("{\"profiles\":[]}".utf8).write(to: cloudFile(root), options: .atomic)
        await eventually("upload") {
            (try? String(contentsOf: cloudFile(root), encoding: .utf8))?.contains("Another") == true
        }
    }

    func testUnavailableCloudIsRetried() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let store = ProfileStore(supportRoot: root.appendingPathComponent("a"))
        store.load()
        let container = root.appendingPathComponent("later")
        let sync = ProfileSyncService(store: store, cloudDirectory: container.appendingPathComponent("icloud"))
        sync.start {}
        defer { sync.stop() }
        await sync.waitUntilIdle()
        guard case .offline = sync.status else { return XCTFail("expected offline") }

        try fm.createDirectory(at: container, withIntermediateDirectories: true)
        sync.syncNow()
        await sync.waitUntilIdle()
        guard case .current = sync.status else { return XCTFail("expected current") }
    }

    func testTwoMacsConvergeAndThenLeaveTheFileAlone() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let macs = [Mac("a", in: root), Mac("b", in: root)]
        // Both add a profile before either has seen the other's.
        try macs[0].store.upsertThrowing(Profile(name: "From A"))
        try macs[1].store.upsertThrowing(Profile(name: "From B"))
        for mac in macs { mac.sync.start {} }
        defer { for mac in macs { mac.sync.stop() } }
        await eventually("both lists") { macs.allSatisfy { $0.names == ["From A", "From B"] } }

        try macs[0].store.upsertThrowing(Profile(name: "Later"))
        await eventually("later change") { macs[1].names.contains("Later") }

        try await Task.sleep(for: .milliseconds(300))
        let modified = { try self.fm.attributesOfItem(atPath: self.cloudFile(root).path)[.modificationDate] as? Date }
        let settled = try modified()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(try modified(), settled, "the Macs must not keep answering each other")
    }

    func testRebuiltListGetsItsNamesBackFromTheCloud() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let mac = Mac("a", in: root)
        let work = Profile(name: "Work", colorHex: "#AF52DE")
        try mac.store.upsertThrowing(work)
        try fm.createDirectory(at: mac.store.cliDirectory(work), withIntermediateDirectories: true)
        mac.sync.start {}
        defer { mac.sync.stop() }
        await eventually("uploaded") { fm.fileExists(atPath: cloudFile(root).path) }
        mac.sync.stop()

        for url in [mac.store.profilesFileURL, mac.store.previousProfilesFileURL] { try? fm.removeItem(at: url) }
        mac.store.load()
        try mac.store.recoverMetadataThrowing(activeOnDisk: nil)
        XCTAssertEqual(mac.names, ["Recovered profile"])

        mac.sync.start {}
        await eventually("name from the cloud") { mac.names == ["Work"] }
        XCTAssertEqual(mac.store.profiles.first?.colorHex, "#AF52DE")
    }

    func testStoppedSyncIgnoresLateAnswers() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let mac = Mac("a", in: root)
        mac.sync.start {}
        mac.sync.stop()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(mac.sync.status, .disabled)
    }

    // MARK: - Desktop suggestions

    func testEveryNewHintIsSuggested() async throws {
        let (root, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let store = ProfileStore(supportRoot: root.appendingPathComponent("a"))
        store.load()
        let home = Profile(name: "Home")
        let work = Profile(name: "Work")
        for profile in [home, work] { try store.upsertThrowing(profile) }
        let hint = root.appendingPathComponent("config/desktop-hint")
        try fm.createDirectory(at: hint.deletingLastPathComponent(), withIntermediateDirectories: true)
        func write(_ profile: Profile, _ stamp: Int) throws {
            try "\(profile.id.uuidString)\n\(stamp)\n".write(to: hint, atomically: true, encoding: .utf8)
        }
        try write(home, 0)

        var suggested: [String] = []
        let watcher = DesktopHintWatcher(store: store, hintFileURL: hint) { suggested.append($0.name) }
        watcher.start()
        defer { watcher.stop() }

        // Another file in the same folder must not bring back the old hint.
        try Data().write(to: hint.deletingLastPathComponent().appendingPathComponent("dispatcher.json"))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(suggested, [])

        try write(work, 1)
        await eventually("first") { suggested == ["Work"] }
        try write(home, 2)
        await eventually("second") { suggested == ["Work", "Home"] }
        try write(work, 3)
        await eventually("third") { suggested == ["Work", "Home", "Work"] }
    }
}
