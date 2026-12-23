import Foundation

/// A `.claude-profile` file: its first line names the profile that `claude`
/// uses in that folder and everything below it.
public enum FolderPin {
    public static let filename = ".claude-profile"

    /// The profile name or ID in the folder's own file, if it has one.
    public static func read(in folder: URL) throws -> String? {
        let value = try lines(in: folder)?.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    /// The pin that applies in `folder`: its own, or that of the closest parent.
    public static func nearest(to folder: URL) throws -> (folder: URL, value: String)? {
        var directory = folder.standardizedFileURL
        while true {
            // An empty file ends the search, so a subfolder can opt out.
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(filename).path) {
                return try read(in: directory).map { (directory, $0) }
            }
            let parent = directory.deletingLastPathComponent().standardizedFileURL
            if directory.path == "/" || parent.path == directory.path { return nil }
            directory = parent
        }
    }

    /// Only the first line is ours; anything the user wrote below it stays.
    public static func write(_ profileName: String, in folder: URL) throws {
        let rest = try lines(in: folder)?.dropFirst() ?? [""]
        try ([profileName] + rest).joined(separator: "\n")
            .write(to: folder.appendingPathComponent(filename), atomically: true, encoding: .utf8)
    }

    /// Deletes the file, unless the user keeps something else in it.
    public static func remove(in folder: URL) throws {
        guard let rest = try lines(in: folder)?.dropFirst() else { return }
        let file = folder.appendingPathComponent(filename)
        if rest.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            try FileManager.default.removeItem(at: file)
        } else {
            try ([""] + rest).joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }

    /// After `remove`: the parent's pin that still doesn't apply, because the
    /// file had to stay.
    public static func hiddenPin(in folder: URL) -> (folder: URL, value: String)? {
        guard (try? lines(in: folder)) != nil, (try? read(in: folder)) == nil else { return nil }
        return try? nearest(to: folder.deletingLastPathComponent())
    }

    private static func lines(in folder: URL) throws -> [String]? {
        let file = folder.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
    }
}

public struct PinnedFolder: Equatable, Identifiable, Sendable {
    public let folder: URL
    /// What the file says: a name, an old name or an ID.
    public let value: String
    /// The folder was moved or deleted, or its disk is not connected.
    public var isMissing = false
    public var id: String { folder.path }
}

/// Remembers the `.claude-profile` files, to list them.
public struct PinnedFolders: Sendable {
    private let file: URL

    public init(configDirectory: URL) {
        file = configDirectory.appendingPathComponent("pinned-folders.json")
    }

    /// What was last known, without touching the folders. macOS asks for
    /// permission when an app looks in Documents, and a server may not answer.
    public func remembered() -> [PinnedFolder] {
        load().map { PinnedFolder(folder: URL(fileURLWithPath: $0, isDirectory: true), value: $1) }
            .sorted { $0.folder.path.localizedStandardCompare($1.folder.path) == .orderedAscending }
    }

    /// What the files say now. Forgets a folder whose file was deleted.
    public func all() -> [PinnedFolder] {
        var current: [PinnedFolder] = []
        for pin in remembered() {
            do {
                if let value = try FolderPin.read(in: pin.folder) {
                    if value != pin.value { try? refresh(pin.folder) }
                    current.append(PinnedFolder(folder: pin.folder, value: value))
                } else if FileManager.default.fileExists(atPath: pin.folder.path) {
                    try? refresh(pin.folder)
                } else {
                    current.append(PinnedFolder(folder: pin.folder, value: pin.value, isMissing: true))
                }
            } catch {
                // Not readable, but it still applies.
                current.append(pin)
            }
        }
        return current
    }

    public func pin(_ folder: URL, to profileName: String) throws {
        try FolderPin.write(profileName, in: folder)
        try remember(folder, profileName)
    }

    public func unpin(_ folder: URL) throws {
        try FolderPin.remove(in: folder)
        try update { $0[folder.standardizedFileURL.path] = nil }
    }

    /// Adds a pin that was made outside the app. Does nothing for a known one.
    public func remember(_ folder: URL, _ value: String) throws {
        try update { $0[folder.standardizedFileURL.path] = value }
    }

    /// Reads the file again under the lock: the folder may have been pinned
    /// since it was looked at.
    private func refresh(_ folder: URL) throws {
        try update { $0[folder.standardizedFileURL.path] = try FolderPin.read(in: folder) }
    }

    /// The app and every `claude` that starts share the list, so only one at a
    /// time may read and save it. The lock is on the directory, because saving
    /// replaces the file, and closing the directory releases it.
    private func update(_ change: (inout [String: String]) throws -> Void) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.path, O_RDONLY | O_CLOEXEC)
        defer { if descriptor >= 0 { close(descriptor) } }
        // A process that hangs with the lock must not keep `claude` from starting.
        let deadline = Date().addingTimeInterval(2)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK || errno == EINTR, Date() < deadline {
            usleep(2_000)
        }

        let before = load()
        var known = before
        try change(&known)
        if known != before { try save(known) }
    }

    private func load() -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))) ?? [:]
    }

    private func save(_ known: [String: String]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(known).write(to: file, options: .atomic)
    }
}
