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

    /// Only the first line is ours; anything the user wrote below it stays.
    public static func write(_ profileName: String, in folder: URL) throws {
        let rest = try lines(in: folder)?.dropFirst() ?? [""]
        try ([profileName] + rest).joined(separator: "\n")
            .write(to: folder.appendingPathComponent(filename), atomically: true, encoding: .utf8)
    }

    private static func lines(in folder: URL) throws -> [String]? {
        let file = folder.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
    }
}
