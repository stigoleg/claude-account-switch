import Foundation

/// Claude Code records installed plugins with absolute paths. When a
/// configuration folder is moved or copied, those paths still point to the old
/// folder and the plugins stop loading. These helpers point them to the same
/// plugin inside the folder the manifest is in.
enum PluginPaths {
    static let manifests = ["plugins/installed_plugins.json", "plugins/known_marketplaces.json"]
    private static let pathKeys: Set<String> = ["installPath", "installLocation"]
    private static let contentFolders = ["/plugins/cache/", "/plugins/marketplaces/"]

    /// Paths that no longer exist although the plugin is present in `cliRoot`.
    static func brokenCount(in cliRoot: URL) -> Int {
        manifests.reduce(0) { $0 + moves(cliRoot.appendingPathComponent($1), into: cliRoot, onlyMissing: true).count }
    }

    /// Rewrites only the paths `brokenCount` counts. Returns how many.
    @discardableResult
    static func repair(in cliRoot: URL) throws -> Int {
        try manifests.reduce(0) { count, manifest in
            let url = cliRoot.appendingPathComponent(manifest)
            let moves = moves(url, into: cliRoot, onlyMissing: true)
            try rewrite(url, moves)
            return count + moves.count
        }
    }

    /// After the manifests were copied from `source`: bring along the plugin
    /// folders `target` lacks, then let `target` use its own.
    static func adopt(from source: URL, into target: URL, fm: FileManager = .default) throws {
        let sourcePrefix = source.standardizedFileURL.path + "/"
        for manifest in manifests {
            let url = target.appendingPathComponent(manifest)
            let copied = moves(url, into: target, onlyMissing: false).filter { $0.key.hasPrefix(sourcePrefix) }
            for (old, new) in copied where !fm.fileExists(atPath: new) && fm.fileExists(atPath: old) {
                try fm.createDirectory(
                    at: URL(fileURLWithPath: new).deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(atPath: old, toPath: new)
            }
            try rewrite(url, copied.filter { fm.fileExists(atPath: $0.value) })
        }
    }

    /// The manifest with paths inside `cliRoot` written relative to it, so the
    /// same plugins in two profiles compare as equal.
    static func comparableManifest(_ url: URL, cliRoot: URL) -> Any? {
        guard let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data)
        else { return nil }
        let prefix = cliRoot.standardizedFileURL.path + "/"
        func normalize(_ value: Any) -> Any {
            switch value {
            case let dict as [String: Any]: return dict.mapValues(normalize)
            case let array as [Any]: return array.map(normalize)
            case let string as String where string.hasPrefix(prefix): return "./" + string.dropFirst(prefix.count)
            default: return value
            }
        }
        return normalize(json)
    }

    /// Old path → the same plugin folder inside `cliRoot`.
    private static func moves(_ manifest: URL, into cliRoot: URL, onlyMissing: Bool) -> [String: String] {
        guard let data = try? Data(contentsOf: manifest), let json = try? JSONSerialization.jsonObject(with: data)
        else { return [:] }
        let root = cliRoot.standardizedFileURL.path
        var result: [String: String] = [:]
        func visit(_ value: Any) {
            if let array = value as? [Any] { array.forEach(visit) }
            guard let dict = value as? [String: Any] else { return }
            for (key, value) in dict {
                guard pathKeys.contains(key), let old = value as? String else {
                    visit(value)
                    continue
                }
                guard let folder = contentFolders.compactMap({ old.range(of: $0) }).first else { continue }
                let new = root + old[folder.lowerBound...]
                guard new != old, !new.components(separatedBy: "/").contains("..") else { continue }
                if onlyMissing {
                    let fm = FileManager.default
                    guard !fm.fileExists(atPath: old), fm.fileExists(atPath: new) else { continue }
                }
                result[old] = new
            }
        }
        visit(json)
        return result
    }

    /// Replaces the strings in the text, so Claude Code's own key order and
    /// formatting survive.
    private static func rewrite(_ url: URL, _ moves: [String: String]) throws {
        guard !moves.isEmpty else { return }
        var text = try String(contentsOf: url, encoding: .utf8)
        for (old, new) in moves {
            for escape in [{ $0 }, { $0.replacingOccurrences(of: "/", with: "\\/") }] as [(String) -> String] {
                text = text.replacingOccurrences(of: "\"\(escape(old))\"", with: "\"\(escape(new))\"")
            }
        }
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
        try Data(text.utf8).write(to: url, options: .atomic)
        if let permissions {
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
    }
}
