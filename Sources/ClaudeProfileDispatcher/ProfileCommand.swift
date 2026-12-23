import AppKit
import ClaudeProfileSwitcherCore
import Foundation

/// The `claude-profile` command.
struct ProfileCommand {
    static let name = "claude-profile"

    enum Failure: LocalizedError {
        case usage(String)
        case unknownProfile(String, known: [String])
        case turnedOff
        case folderMissing(String)
        case notPinned(String)
        case appMissing
        case appSilent
        case notSwitched(String)

        var errorDescription: String? {
            switch self {
            case .usage(let problem): return "\(problem)\nRun “claude-profile help” to see how to use it."
            case .unknownProfile(let name, let known):
                return "There is no profile named “\(name)”. Profiles: \(known.joined(separator: ", "))"
            case .turnedOff: return "Profiles are turned off. Turn them on in Claude Profile Switcher."
            case .folderMissing(let path): return "There is no folder at \(path)."
            case .notPinned(let path): return "\(path) has no .claude-profile file of its own."
            case .appMissing: return "Claude Profile Switcher could not be opened. Open it, then try again."
            case .appSilent: return "Claude Profile Switcher did not answer. Nothing was switched."
            case .notSwitched(let reason): return reason
            }
        }

        var status: Int32 {
            if case .usage = self { return 64 }
            return 1
        }
    }

    static let help = """
        Usage: claude-profile <command>

          list [--json]              Show the profiles. * marks the active one.
          current [--json]           Show which profile “claude” uses in this folder, and why.
          run <profile> [arguments]  Start Claude Code with a profile, without switching.
          use <profile>              Switch to a profile, Claude Desktop included.
          pin <profile> [folder]     Always use a profile in a folder and everything in it.
          unpin [folder]             Remove the folder’s pin.
          pins [--json]              Show the pinned folders.
          help                       Show this help.

        Put names with spaces in quotes: claude-profile run "Side project"
        """

    private let dispatcher: Dispatcher
    init(_ dispatcher: Dispatcher) { self.dispatcher = dispatcher }

    func run() throws {
        var arguments = Array(dispatcher.arguments.dropFirst())
        let command = arguments.isEmpty ? "help" : arguments.removeFirst()
        switch command {
        case "list": try list(json: onlyJSON(arguments))
        case "current": try current(json: onlyJSON(arguments))
        case "run": try start(arguments)
        case "use": try use(arguments)
        case "pin": try pin(arguments)
        case "unpin": try unpin(arguments)
        case "pins": try pins(json: onlyJSON(arguments))
        case "help", "--help", "-h": print(Self.help)
        default: throw Failure.usage("“\(command)” is not a command.")
        }
    }

    // MARK: - Show

    private struct ProfileInfo: Encodable {
        let id: UUID
        let name: String
        let active: Bool
    }

    private func list(json: Bool) throws {
        let manifest = try dispatcher.loadManifest()
        let profiles = manifest.profiles.map {
            ProfileInfo(id: $0.id, name: $0.name, active: $0.id == manifest.activeProfileID)
        }
        if json { return try printJSON(profiles) }
        for profile in profiles { print("\(profile.active ? "*" : " ") \(profile.name)") }
    }

    private struct SelectionInfo: Encodable {
        let id: UUID
        let name: String
        let reason: String
        let folder: String?
    }

    private func current(json: Bool) throws {
        let manifest = try manifestInUse()
        let selection = try ProfileSelection.resolve(
            manifest: manifest, directory: dispatcher.currentDirectory, environment: dispatcher.environment)
        let (key, explanation, folder): (String, String, URL?) =
            switch selection.reason {
            case .chosen: ("chosen", "chosen with “claude-profile run”", nil)
            case .pinned(let folder): ("pinned", "pinned in \(folder.tildePath)", folder)
            case .parentSession: ("session", "the profile of the Claude session this runs in", nil)
            case .active: ("active", "the active profile", nil)
            }
        if json {
            return try printJSON(
                SelectionInfo(
                    id: selection.profile.id, name: selection.profile.name, reason: key, folder: folder?.path))
        }
        print("\(selection.profile.name) (\(explanation))")
    }

    // MARK: - Run and switch

    private func start(_ arguments: [String]) throws {
        guard let name = arguments.first else { throw Failure.usage("Which profile should be used?") }
        let manifest = try manifestInUse()
        let profile = try find(name, in: manifest)
        var rest = Array(arguments.dropFirst())
        if rest.first == "--" { rest.removeFirst() }
        var next = dispatcher
        next.arguments = ["claude"] + rest
        try next.start(
            ProfileSelection(profile: profile, reason: .chosen), manifest: manifest,
            marker: try dispatcher.sessionMarker())
    }

    private func use(_ arguments: [String]) throws {
        guard arguments.count == 1 else { throw Failure.usage("Give the name of one profile.") }
        let manifest = try manifestInUse()
        let profile = try find(arguments[0], in: manifest)
        let folder = SwitchRequestFolder(configDirectory: dispatcher.configDirectory)
        let request = SwitchRequest(profileID: profile.id)
        try folder.send(request)
        do {
            try openApp()
        } catch {
            folder.withdraw(request)
            throw error
        }

        let start = Date()
        var toldToAnswer = false
        while true {
            if let answer = folder.takeAnswer(to: request) {
                switch answer.outcome {
                case .switched: return print("Switched to \(profile.name).")
                case .alreadyActive: return print("\(profile.name) is already active.")
                case .declined: throw Failure.notSwitched("Not switched: it was cancelled in the app.")
                case .failed: throw Failure.notSwitched(answer.message ?? "The switch did not work.")
                }
            }
            let waited = Date().timeIntervalSince(start)
            if folder.isWaiting(request) {
                // The app takes the request within moments once it is open.
                if waited > 20 {
                    folder.withdraw(request)
                    throw Failure.appSilent
                }
            } else if waited > 2, !toldToAnswer {
                toldToAnswer = true
                FileHandle.standardError.write(Data("Waiting for Claude Profile Switcher…\n".utf8))
            } else if waited > 10 * 60 {
                // The question may still be there, and work.
                throw Failure.notSwitched(
                    "There is no answer yet. If Claude Profile Switcher is still asking, answer there.")
            }
            usleep(100_000)
        }
    }

    private func openApp() throws {
        // In the sandbox the app is started by hand; never open the real one.
        guard dispatcher.environment["CPS_TEST_ROOT"] == nil else { return }
        let id = "com.stigole.ClaudeProfileSwitcher"
        // Opening an app that already runs would show its window.
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { return }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-b", id]
        open.standardError = FileHandle.nullDevice
        do { try open.run() } catch { throw Failure.appMissing }
        open.waitUntilExit()
        guard open.terminationStatus == 0 else { throw Failure.appMissing }
    }

    // MARK: - Pins

    private struct PinInfo: Encodable {
        let folder: String
        let profile: String
        /// False when the file names a profile that doesn't exist.
        let valid: Bool
        /// True when the folder isn't there now.
        let missing: Bool
    }

    private var pinned: PinnedFolders { PinnedFolders(configDirectory: dispatcher.configDirectory) }

    private func pin(_ arguments: [String]) throws {
        guard (1...2).contains(arguments.count) else {
            throw Failure.usage("Give a profile and, if it isn’t this one, a folder.")
        }
        let profile = try find(arguments[0], in: try dispatcher.loadManifest())
        let folder = try self.folder(arguments.dropFirst().first)
        let before = try FolderPin.read(in: folder)
        try pinned.pin(folder, to: profile.name)
        let change = before.map { $0 == profile.name ? "" : " It was “\($0)” before." } ?? ""
        print("\(folder.tildePath) uses \(profile.name).\(change)")
    }

    private func unpin(_ arguments: [String]) throws {
        guard arguments.count <= 1 else { throw Failure.usage("Give one folder.") }
        let folder = try self.folder(arguments.first)
        guard try FolderPin.read(in: folder) != nil else { throw Failure.notPinned(folder.tildePath) }
        try pinned.unpin(folder)
        print("\(folder.tildePath) is no longer pinned.")
        if let hidden = FolderPin.hiddenPin(in: folder) {
            print(
                "Its .claude-profile file has more in it and was kept, so the pin in \(hidden.folder.tildePath) does not apply here. Delete the file to use it."
            )
        }
    }

    private func pins(json: Bool) throws {
        let manifest = try dispatcher.loadManifest()
        let all = pinned.all().map { pin in
            let match = manifest.profile(matching: pin.value)
            return PinInfo(
                folder: pin.folder.path, profile: match?.name ?? pin.value, valid: match != nil,
                missing: pin.isMissing)
        }
        if json { return try printJSON(all) }
        for pin in all {
            let folder = URL(fileURLWithPath: pin.folder).tildePath
            print(
                "\(folder): \(pin.profile)\(pin.valid ? "" : " (there is no such profile)")\(pin.missing ? " (folder not found)" : "")"
            )
        }
    }

    // MARK: - Helpers

    private func manifestInUse() throws -> CLIProfileDispatcherManifest {
        let manifest = try dispatcher.loadManifest()
        guard manifest.disabled != true else { throw Failure.turnedOff }
        return manifest
    }

    private func find(_ name: String, in manifest: CLIProfileDispatcherManifest) throws
        -> CLIProfileDispatcherManifest.Entry
    {
        guard let match = manifest.profile(matching: name) else {
            throw Failure.unknownProfile(name, known: manifest.profiles.map(\.name))
        }
        return match
    }

    private func folder(_ path: String?) throws -> URL {
        let folder =
            path.map { URL(fileURLWithPath: $0, relativeTo: dispatcher.currentDirectory).standardizedFileURL }
            ?? dispatcher.currentDirectory.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { throw Failure.folderMissing(folder.path) }
        return folder
    }

    private func onlyJSON(_ arguments: [String]) throws -> Bool {
        if arguments.isEmpty { return false }
        guard arguments == ["--json"] else {
            throw Failure.usage("“\(arguments.joined(separator: " "))” does not belong here.")
        }
        return true
    }

    private func printJSON(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }
}
