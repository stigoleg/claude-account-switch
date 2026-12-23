import ClaudeProfileSwitcherCore
import Darwin
import Foundation

enum DispatcherError: LocalizedError {
    case manifestMissing(String)
    case manifestUnreadable(String)
    case profileDirectoryMissing(String)
    case unsupportedManifest(Int)
    case claudeBinaryMissing
    case recursion
    case execFailed(String)

    var errorDescription: String? {
        switch self {
        case .manifestMissing(let path):
            return "Claude Profile Switcher file is missing at \(path). Open the app and choose Diagnose & Repair."
        case .manifestUnreadable(let reason): return "Claude Profile Switcher manifest is invalid: \(reason)"
        case .profileDirectoryMissing(let path):
            return "The selected Claude profile directory is missing or unsafe at \(path). Open the app to repair it."
        case .unsupportedManifest(let schema):
            return "Claude Profile Switcher manifest schema \(schema) is not supported by this dispatcher."
        case .claudeBinaryMissing:
            return
                "The real claude executable could not be found. Install Claude Code, or open Claude Profile Switcher and choose Diagnose & Repair."
        case .recursion: return "Claude Profile Switcher refused to dispatch recursively."
        case .execFailed(let reason): return "Could not start Claude Code: \(reason)"
        }
    }
}

/// Value of `ProfileSelection.sessionVariable`: `<pid>:<depth>`. `execve` keeps
/// the PID, so seeing our own PID means the "real" claude led straight back
/// here. Another PID is simply a claude started from inside a Claude session.
struct DispatchMarker {
    /// Stops wrapper scripts that spawn `claude` instead of exec'ing it.
    static let maximumDepth = 10

    let pid: Int32?
    let depth: Int

    init?(_ rawValue: String?) {
        guard let rawValue, !rawValue.isEmpty else { return nil }
        let parts = rawValue.split(separator: ":")
        if parts.count == 2, let pid = Int32(parts[0]), let depth = Int(parts[1]) {
            self.pid = pid
            self.depth = depth
        } else {
            // Dispatchers up to 2.0.0 wrote a plain "1".
            self.pid = nil
            self.depth = 1
        }
    }

    var isLoop: Bool { pid == getpid() || depth >= Self.maximumDepth }
}

struct Dispatcher {
    let fm: FileManager
    let environment: [String: String]
    var arguments: [String]
    let currentDirectory: URL

    init(
        fm: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) {
        self.fm = fm
        self.environment = environment
        self.arguments = arguments
        self.currentDirectory = currentDirectory
    }

    /// What `claude` does: pick the profile and become the real Claude Code.
    func run() throws -> Never {
        let manifest = try loadManifest()
        let marker = try sessionMarker()

        if manifest.disabled == true {
            // Profiles were turned off, but this shell still has us on PATH.
            var stock = environment
            if let current = stock["CLAUDE_CONFIG_DIR"], manifest.profile(atCLIPath: current) != nil {
                stock["CLAUDE_CONFIG_DIR"] = nil
            }
            try exec(try resolveClaudeBinary(manifest: manifest), environment: stock, marker: marker)
        }

        let selection = try ProfileSelection.resolve(
            manifest: manifest, directory: currentDirectory, environment: environment)
        try start(selection, manifest: manifest, marker: marker)
    }

    func start(
        _ selection: ProfileSelection, manifest: CLIProfileDispatcherManifest, marker: DispatchMarker?
    ) throws -> Never {
        let entry = selection.profile
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: entry.cliPath, isDirectory: &isDirectory),
            isDirectory.boolValue,
            !isSymbolicLink(entry.cliPath)
        else { throw DispatcherError.profileDirectoryMissing(entry.cliPath) }

        let executable = try resolveClaudeBinary(manifest: manifest)
        if case .pinned(let folder) = selection.reason {
            // Pins made by hand show up in the app too. Never in the way.
            let value = (try? FolderPin.read(in: folder)) ?? entry.name
            try? PinnedFolders(configDirectory: configDirectory).remember(folder, value)
        }
        // Someone who picked a profile for one session doesn't want to switch.
        if marker == nil, selection.reason != .chosen { writeDesktopHint(profileID: entry.id) }

        var nextEnvironment = environment
        nextEnvironment["CLAUDE_CONFIG_DIR"] = entry.cliPath
        nextEnvironment[ProfileSelection.chosenVariable] =
            selection.reason == .chosen ? entry.id.uuidString : nil
        try exec(executable, environment: nextEnvironment, marker: marker)
    }

    func loadManifest() throws -> CLIProfileDispatcherManifest {
        let manifestURL = configDirectory.appendingPathComponent("dispatcher.json")
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw DispatcherError.manifestMissing(manifestURL.path)
        }
        let manifest: CLIProfileDispatcherManifest
        do {
            manifest = try JSONDecoder().decode(
                CLIProfileDispatcherManifest.self, from: Data(contentsOf: manifestURL))
        } catch {
            throw DispatcherError.manifestUnreadable(error.localizedDescription)
        }
        guard manifest.schemaVersion == 2 else {
            throw DispatcherError.unsupportedManifest(manifest.schemaVersion)
        }
        return manifest
    }

    func sessionMarker() throws -> DispatchMarker? {
        let marker = DispatchMarker(environment[ProfileSelection.sessionVariable])
        if let marker, marker.isLoop { throw DispatcherError.recursion }
        return marker
    }

    private func exec(_ executable: String, environment: [String: String], marker: DispatchMarker?) throws -> Never {
        var nextEnvironment = environment
        nextEnvironment[ProfileSelection.sessionVariable] = "\(getpid()):\((marker?.depth ?? 0) + 1)"
        let argv = [executable] + Array(arguments.dropFirst())
        let result = argv.withCStringArray { argvPointer in
            nextEnvironment.map { "\($0.key)=\($0.value)" }.withCStringArray { environmentPointer in
                execve(executable, argvPointer, environmentPointer)
            }
        }
        throw DispatcherError.execFailed("\(String(cString: strerror(errno))) (\(result))")
    }

    private func resolveClaudeBinary(manifest: CLIProfileDispatcherManifest) throws -> String {
        let home = URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory(), isDirectory: true)
        let recorded = manifest.realClaudePath.isEmpty ? [] : [URL(fileURLWithPath: manifest.realClaudePath)]
        let candidates =
            recorded
            + ClaudeExecutableLocator.pathCandidates(environment["PATH"] ?? "")
            + ClaudeExecutableLocator.candidates(
                profileCLIDirectories: manifest.profiles.map { URL(fileURLWithPath: $0.cliPath) }, home: home)
        // argv[0] is just "claude" when started from a shell, so ask the
        // system which file is running. Never pick any copy of ourselves.
        let own = [
            Self.runningExecutable(),
            configDirectory.appendingPathComponent("bin/claude"),
        ].compactMap { $0 }
        guard let match = ClaudeExecutableLocator.firstExecutable(in: candidates, excluding: own) else {
            throw DispatcherError.claudeBinaryMissing
        }
        return match.path
    }

    private static func runningExecutable() -> URL? {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let path = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return URL(fileURLWithPath: String(decoding: path, as: UTF8.self))
    }

    private func writeDesktopHint(profileID: UUID) {
        let url = configDirectory.appendingPathComponent("desktop-hint")
        let value = "\(profileID.uuidString)\n\(Int(Date().timeIntervalSince1970))\n"
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? value.write(to: url, atomically: true, encoding: .utf8)
    }

    private func isSymbolicLink(_ path: String) -> Bool {
        guard let type = try? fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType else {
            return false
        }
        return type == .typeSymbolicLink
    }

    /// Shared with the app; in its sandbox too.
    var configDirectory: URL {
        if let sandbox = environment["CPS_TEST_ROOT"] {
            return URL(fileURLWithPath: sandbox).appendingPathComponent("config")
        }
        let home = environment["HOME"] ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent(".config/claude-profile-switcher")
    }
}

extension Array where Element == String {
    fileprivate func withCStringArray<Result>(
        _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Result
    ) -> Result {
        let pointers = map { strdup($0) }
        let buffer = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: count + 1)
        defer {
            for pointer in pointers { free(pointer) }
            buffer.deallocate()
        }
        for (index, pointer) in pointers.enumerated() { buffer[index] = pointer }
        buffer[count] = nil
        return body(buffer)
    }
}
