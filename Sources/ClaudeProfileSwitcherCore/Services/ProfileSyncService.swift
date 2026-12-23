import Foundation
import Observation

public enum SyncStatus: Equatable, Sendable {
    case disabled
    case syncing
    case current(Date)
    case offline(String)
    case failed(String)
}

/// Mirrors `profiles.json` to iCloud Drive so the same profile list shows up
/// on every Mac signed into the user's iCloud account.
///
/// **Privacy**: only metadata (id, name, color, timestamps, tombstones) leaves
/// the device. No tokens, credentials, or project paths are uploaded.
///
/// **Conflict resolution**: deterministic per-profile logical revisions.
/// Deletions are represented as tombstones so a "deleted on Mac A" doesn't get
/// resurrected by a stale entry from Mac B.
///
/// **Never overwrites blindly**: every pass reads the cloud file, merges, and
/// writes only when the file lacks something. A failed read ends the pass.
///
/// Uses the app's registered ubiquity container. The previous general
/// CloudDocs file is read once for migration and preserved as a backup.
@MainActor
@Observable
public final class ProfileSyncService {
    public private(set) var status: SyncStatus = .disabled
    /// Profiles deleted on another Mac that still have data here.
    public private(set) var pendingRemoteDeletions: Set<UUID> = []

    @ObservationIgnored private let store: ProfileStore
    @ObservationIgnored private let cloudDirectoryOverride: URL?
    @ObservationIgnored private var onMerge: (() -> Void)?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var pass: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherPass = false
    /// Changes when sync is stopped, so a slow iCloud answer that arrives
    /// afterwards is ignored.
    @ObservationIgnored private var session: UUID?

    public init(store: ProfileStore, cloudDirectory: URL? = nil) {
        self.store = store
        self.cloudDirectoryOverride = cloudDirectory
    }

    /// Begin mirroring. Returns at once; `status` tells how it goes. When
    /// iCloud is unavailable, `syncNow` tries again later.
    public func start(onMerge: @escaping () -> Void) {
        guard session == nil else { return }
        session = UUID()
        self.onMerge = onMerge
        status = .syncing
        syncNow()
    }

    public func stop() {
        session = nil
        pass?.cancel()
        pass = nil
        needsAnotherPass = false
        watcher?.cancel()
        watcher = nil
        onMerge = nil
        status = .disabled
    }

    /// Called by `ProfileStore.didPersist` so any local mutation reaches the
    /// cloud. No-op when sync is disabled.
    public func localDidChange() { syncNow() }

    public func resolvePendingRemoteDeletion(for profileID: UUID) {
        pendingRemoteDeletions.remove(profileID)
        syncNow()
    }

    public func syncNow() {
        guard let session else { return }
        guard pass == nil else {
            needsAnotherPass = true
            return
        }
        pass = Task { [weak self] in
            repeat {
                self?.needsAnotherPass = false
                await self?.runPass(session)
            } while self?.session == session && self?.needsAnotherPass == true
            if self?.session == session { self?.pass = nil }
        }
    }

    func waitUntilIdle() async {
        while let pass { await pass.value }
    }

    // MARK: - Private

    private func runPass(_ session: UUID) async {
        do {
            guard !store.requiresMetadataRecovery else { throw ProfileStoreError.recoveryRequired }
            let override = cloudDirectoryOverride
            let file = try await Self.inBackground { try CloudFile.locate(override: override) }
            guard self.session == session else { return }
            if watcher?.isValid != true {
                watcher?.cancel()
                watcher = FolderWatcher(file.directory) { [weak self] in self?.syncNow() }
                guard watcher != nil else { throw SyncError.cannotWatch }
            }

            let remote = try await Self.inBackground { try file.read() }
            guard self.session == session else { return }
            let merged = try merge(remote)
            if remote.map(merged.hasSameContents) != true {
                try await Self.inBackground { try file.write(merged) }
                guard self.session == session else { return }
            }
            status = .current(.now)
        } catch {
            guard self.session == session else { return }
            if case SyncError.unavailable = error {
                status = .offline(error.localizedDescription)
            } else {
                status = .failed(error.localizedDescription)
            }
        }
    }

    /// Bring the local list up to date and return what the cloud should hold.
    private func merge(_ remote: Snapshot?) throws -> Snapshot {
        let local = Snapshot(
            profiles: store.profiles, tombstones: store.tombstones, tombstoneRevisions: store.tombstoneRevisions)
        let result = Self.merge(
            localProfiles: local.profiles,
            localTombstones: local.tombstones,
            remoteProfiles: remote?.profiles ?? [],
            remoteTombstones: remote?.tombstones ?? [:],
            localTombstoneRevisions: local.tombstoneRevisions,
            remoteTombstoneRevisions: remote?.tombstoneRevisions ?? [:])
        let merged = Snapshot(
            profiles: result.profiles, tombstones: result.tombstones, tombstoneRevisions: result.tombstoneRevisions)

        // A deletion on another Mac never removes data here by itself.
        let kept = Set(merged.profiles.map(\.id))
        let deletedElsewhere = local.profiles.filter { !kept.contains($0.id) }
        pendingRemoteDeletions = Set(deletedElsewhere.map(\.id))
        var updated = merged
        updated.profiles = (merged.profiles + deletedElsewhere).sorted { $0.createdAt < $1.createdAt }
        if !updated.hasSameContents(as: local) {
            try store.replaceFromSyncThrowing(
                profiles: updated.profiles,
                tombstones: updated.tombstones,
                tombstoneRevisions: updated.tombstoneRevisions)
            onMerge?()
        }
        return merged
    }

    /// iCloud calls can block for as long as a download takes.
    private nonisolated static func inBackground<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(with: Result(catching: work)) }
        }
    }

    /// Pure merge function. No file I/O, no shared state — given local and
    /// remote snapshots, produces a deterministic merged result. Extracted so
    /// the conflict-resolution policy can be tested in isolation from the
    /// DispatchSource / FileManager plumbing.
    public nonisolated static func merge(
        localProfiles: [Profile],
        localTombstones: [UUID: Date],
        remoteProfiles: [Profile],
        remoteTombstones: [UUID: Date],
        localTombstoneRevisions: [UUID: ProfileRevision] = [:],
        remoteTombstoneRevisions: [UUID: ProfileRevision] = [:]
    ) -> (
        profiles: [Profile],
        tombstones: [UUID: Date],
        tombstoneRevisions: [UUID: ProfileRevision]
    ) {
        var localById = Dictionary(uniqueKeysWithValues: localProfiles.map { ($0.id, $0) })
        var tombstones = localTombstones
        var tombstoneRevisions = localTombstoneRevisions

        // Pull in remote tombstones — keep the later of the two if both sides
        // tombstoned the same id.
        for (id, when) in remoteTombstones {
            let localRevision = tombstoneRevisions[id] ?? .legacy
            let remoteRevision = remoteTombstoneRevisions[id] ?? .legacy
            if localRevision != .legacy || remoteRevision != .legacy {
                if remoteRevision > localRevision {
                    tombstones[id] = when
                    tombstoneRevisions[id] = remoteRevision
                }
            } else {
                tombstones[id] = max(tombstones[id] ?? .distantPast, when)
            }
        }

        // Honor tombstones: remove any local entries that the cloud says are
        // deleted *after* the local entry was last updated.
        for (id, deletedAt) in tombstones {
            if let local = localById[id] {
                let deletionRevision = tombstoneRevisions[id] ?? .legacy
                let deletionWins =
                    deletionRevision != .legacy
                    ? deletionRevision >= local.revision
                    : local.updatedAt <= deletedAt
                if deletionWins { localById.removeValue(forKey: id) }
            }
        }

        // Merge remote profiles in.
        for remoteProfile in remoteProfiles {
            // Skip if tombstoned more recently than the remote update.
            if let deletedAt = tombstones[remoteProfile.id] {
                let deletionRevision = tombstoneRevisions[remoteProfile.id] ?? .legacy
                let deletionWins =
                    deletionRevision != .legacy
                    ? deletionRevision >= remoteProfile.revision
                    : deletedAt >= remoteProfile.updatedAt
                if deletionWins { continue }
            }
            if let local = localById[remoteProfile.id] {
                if isNewer(remoteProfile, than: local) { localById[remoteProfile.id] = remoteProfile }
            } else {
                localById[remoteProfile.id] = remoteProfile
            }
        }

        let merged = localById.values.sorted { $0.createdAt < $1.createdAt }
        return (Array(merged), tombstones, tombstoneRevisions)
    }

    /// By revision, then by when it was changed. The rest only makes sure that
    /// two Macs with different versions agree on one, instead of overwriting
    /// each other for ever. Dates are compared the way the file stores them.
    private nonisolated static func isNewer(_ a: Profile, than b: Profile) -> Bool {
        func order(_ profile: Profile) -> (ProfileRevision, Int, String, String, String, Int) {
            (
                profile.revision, Int(profile.updatedAt.timeIntervalSince1970), profile.name, profile.colorHex,
                profile.aliases.joined(separator: "\n"), Int(profile.createdAt.timeIntervalSince1970)
            )
        }
        return order(a) > order(b)
    }

    struct Snapshot: Codable, Sendable {
        var profiles: [Profile]
        var tombstones: [UUID: Date]
        var tombstoneRevisions: [UUID: ProfileRevision]

        enum CodingKeys: String, CodingKey {
            case profiles
            case tombstones
            case tombstoneRevisions
        }

        init(
            profiles: [Profile],
            tombstones: [UUID: Date],
            tombstoneRevisions: [UUID: ProfileRevision]
        ) {
            self.profiles = profiles
            self.tombstones = tombstones
            self.tombstoneRevisions = tombstoneRevisions
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.profiles = try c.decode([Profile].self, forKey: .profiles)
            let strKeyed = try c.decodeIfPresent([String: Date].self, forKey: .tombstones) ?? [:]
            var out: [UUID: Date] = [:]
            for (k, v) in strKeyed { if let id = UUID(uuidString: k) { out[id] = v } }
            self.tombstones = out
            let revisionStrings =
                try c.decodeIfPresent([String: ProfileRevision].self, forKey: .tombstoneRevisions) ?? [:]
            var revisions: [UUID: ProfileRevision] = [:]
            for (key, value) in revisionStrings {
                if let id = UUID(uuidString: key) { revisions[id] = value }
            }
            self.tombstoneRevisions = revisions
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(profiles, forKey: .profiles)
            let strKeyed = Dictionary(uniqueKeysWithValues: tombstones.map { ($0.key.uuidString, $0.value) })
            try c.encode(strKeyed, forKey: .tombstones)
            let revisionStrings = Dictionary(
                uniqueKeysWithValues: tombstoneRevisions.map { ($0.key.uuidString, $0.value) })
            try c.encode(revisionStrings, forKey: .tombstoneRevisions)
        }

        /// Equal for equal contents, whatever order the profiles are in and
        /// however precise the dates in memory are.
        func hasSameContents(as other: Snapshot) -> Bool {
            func canonical(_ snapshot: Snapshot) -> Data? {
                var sorted = snapshot
                sorted.profiles.sort { $0.id.uuidString < $1.id.uuidString }
                return try? JSONEncoder.iso.encode(sorted)
            }
            return canonical(self) == canonical(other)
        }
    }

    public enum SyncError: LocalizedError {
        case unavailable
        case cannotWatch
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .unavailable:
                return
                    "iCloud Drive is not available on this Mac. Turn it on in System Settings → [Your Name] → iCloud."
            case .cannotWatch: return "Couldn’t open the iCloud Drive folder for watching."
            case .unreadable(let message):
                return "The list of profiles in iCloud could not be read, so nothing was uploaded. \(message)"
            }
        }
    }
}

/// The shared file in iCloud Drive. Every call can block; keep it off the main
/// actor.
private struct CloudFile: Sendable {
    let directory: URL
    private var url: URL { directory.appendingPathComponent("profiles.json") }

    static func locate(override: URL?) throws -> CloudFile {
        let fm = FileManager.default
        if let override {
            guard fm.fileExists(atPath: override.deletingLastPathComponent().path) else {
                throw ProfileSyncService.SyncError.unavailable
            }
            try fm.createDirectory(at: override, withIntermediateDirectories: true)
            return CloudFile(directory: override)
        }
        guard fm.ubiquityIdentityToken != nil,
            let container = fm.url(forUbiquityContainerIdentifier: "iCloud.com.stigole.ClaudeProfileSwitcher")
        else { throw ProfileSyncService.SyncError.unavailable }
        let file = CloudFile(
            directory: container.appendingPathComponent("Documents/ClaudeProfileSwitcher", isDirectory: true))
        try fm.createDirectory(at: file.directory, withIntermediateDirectories: true)
        try file.migrateLegacyFileIfNeeded()
        return file
    }

    /// nil when no Mac has uploaded anything yet.
    func read() throws -> ProfileSyncService.Snapshot? {
        guard exists else { return nil }
        do {
            var coordinationError: NSError?
            var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
                result = Result { try Data(contentsOf: url) }
            }
            if let coordinationError { throw coordinationError }
            let data = try result.get()
            return data.isEmpty ? nil : try JSONDecoder.iso.decode(ProfileSyncService.Snapshot.self, from: data)
        } catch {
            throw ProfileSyncService.SyncError.unreadable(error.localizedDescription)
        }
    }

    func write(_ snapshot: ProfileSyncService.Snapshot) throws {
        let data = try JSONEncoder.iso.encode(snapshot)
        var coordinationError: NSError?
        var result: Result<Void, Error> = .success(())
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            result = Result { try data.write(to: url, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }

    /// A file that is still only in the cloud shows up as a placeholder.
    private var exists: Bool {
        ["profiles.json", ".profiles.json.icloud"].contains {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }

    private func migrateLegacyFileIfNeeded() throws {
        let fm = FileManager.default
        let legacy = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
            "Library/Mobile Documents/com~apple~CloudDocs/ClaudeProfileSwitcher", isDirectory: true)
        let old = legacy.appendingPathComponent("profiles.json")
        guard fm.fileExists(atPath: old.path), !exists else { return }
        try fm.copyItem(at: old, to: url)
        let preserved = legacy.appendingPathComponent("profiles.pre-v2-migrated.json")
        if !fm.fileExists(atPath: preserved.path) { try fm.copyItem(at: old, to: preserved) }
    }
}
