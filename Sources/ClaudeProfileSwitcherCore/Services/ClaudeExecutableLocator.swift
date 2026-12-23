import Foundation

/// The one place that knows where a real `claude` executable can live. The app,
/// the status runner and the terminal dispatcher all search this list, so they
/// cannot disagree about whether Claude Code is installed.
public enum ClaudeExecutableLocator {
    /// Well-known install locations. Launcher paths, never versioned ones: the
    /// native installer deletes old version folders after an update.
    public static func installCandidates(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        [
            home.appendingPathComponent(".claude/local/claude"),
            home.appendingPathComponent(".local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
            home.appendingPathComponent("bin/claude"),
            home.appendingPathComponent(".npm-global/bin/claude"),
        ]
    }

    /// Profile-local installs moved along from `~/.claude/local` come first.
    public static func candidates(
        profileCLIDirectories: [URL],
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        profileCLIDirectories.map { $0.appendingPathComponent("local/claude") } + installCandidates(home: home)
    }

    /// `claude` in every absolute directory of a PATH value.
    public static func pathCandidates(_ path: String) -> [URL] {
        path.split(separator: ":").filter { $0.hasPrefix("/") }.map {
            URL(fileURLWithPath: String($0)).appendingPathComponent("claude")
        }
    }

    /// The first executable file that is not one of `excluded`. Links are
    /// resolved only for that comparison; the returned URL is the candidate
    /// itself, so it keeps working when a launcher link moves to a new version.
    public static func firstExecutable(in candidates: [URL], excluding excluded: [URL]) -> URL? {
        let fm = FileManager.default
        let excludedPaths = Set(excluded.map(resolvedPath))
        return candidates.first { candidate in
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: candidate.path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
                && fm.isExecutableFile(atPath: candidate.path)
                && !excludedPaths.contains(resolvedPath(candidate))
        }
    }

    private static func resolvedPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

/// Remembers a `claude` that only the user's own shell setup knows about (nvm,
/// volta, a custom prefix), so every consumer can use it once it was found.
public final class ClaudeDiscovery: @unchecked Sendable {
    public static let shared = ClaudeDiscovery()

    private let lock = NSLock()
    private var found: URL?

    public init() {}

    public var url: URL? {
        lock.withLock { found }
    }

    public func record(_ url: URL?) {
        lock.withLock { found = url }
    }
}
