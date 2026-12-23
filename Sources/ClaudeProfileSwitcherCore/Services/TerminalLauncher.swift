import AppKit
import Foundation
import Observation

/// Runs a command in a new window of the user's terminal app. A `.command`
/// file works in every app listed here and, unlike AppleScript, needs no
/// permission to control the app.
@MainActor
@Observable
public final class TerminalLauncher {
    public struct App: Identifiable, Hashable, Sendable {
        /// The bundle identifier.
        public let id: String
        public let name: String
        /// Ghostty shows the file's name in a question that can't be turned off.
        public var asksEachTime = false
    }

    /// Only apps that have been tried. Terminal comes with macOS.
    static let supported = [
        App(id: "com.apple.Terminal", name: "Terminal"),
        App(id: "com.mitchellh.ghostty", name: "Ghostty", asksEachTime: true),
    ]

    public private(set) var installed: [App]
    public var selected: App {
        didSet { settings?.set(selected.id, forKey: Self.selectedKey) }
    }

    @ObservationIgnored private let folder: URL
    /// Nil in the sandbox, which must not change the real app's settings.
    @ObservationIgnored private let settings: UserDefaults?
    @ObservationIgnored private let openFile: @MainActor (URL, App) async throws -> Void

    private static let selectedKey = "com.stigole.ClaudeProfileSwitcher.terminalApp"

    /// Without `opensWindows`, as in the sandbox, the files are only written.
    public convenience init(configDirectory: URL, settings: UserDefaults?, opensWindows: Bool) {
        self.init(configDirectory: configDirectory, settings: settings) { file, app in
            if opensWindows { try await Self.open(file, in: app) }
        }
    }

    init(
        configDirectory: URL, settings: UserDefaults?,
        openFile: @escaping @MainActor (URL, App) async throws -> Void
    ) {
        folder = configDirectory.appendingPathComponent("commands", isDirectory: true)
        self.settings = settings
        self.openFile = openFile
        let installed = Self.findInstalled()
        self.installed = installed
        let saved = settings?.string(forKey: Self.selectedKey)
        // An app that was removed since is replaced by Terminal.
        selected = installed.first { $0.id == saved } ?? Self.supported[0]
    }

    public func refreshInstalled() {
        let found = Self.findInstalled()
        if found != installed { installed = found }
        if !found.contains(selected) { selected = Self.supported[0] }
    }

    private static func findInstalled() -> [App] {
        supported.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }
    }

    /// `command` is a program and its arguments, as they are.
    public func run(_ command: [String], environment: [String: String] = [:], in directory: URL? = nil) async throws {
        do {
            let fm = FileManager.default
            try fm.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            removeLeftovers()
            let file = folder.appendingPathComponent("Claude Code \(UUID().uuidString.prefix(8)).command")
            let script = Self.script(command, environment: environment, in: directory)
            guard fm.createFile(atPath: file.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700])
            else { throw CocoaError(.fileWriteUnknown) }
            try await openFile(file, selected)
        } catch {
            throw SignInError.terminalLaunchFailed(app: selected.name, error.localizedDescription)
        }
    }

    /// Both apps start the user's shell first and run the file from there, so
    /// the command finds the same tools as in any other window. Going through
    /// the startup files once more could change the folder, or start another
    /// shell instead of the command. The window stays usable afterwards.
    static func script(_ command: [String], environment: [String: String], in directory: URL?) -> String {
        let assignments = environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let words = (assignments.isEmpty ? [] : ["/usr/bin/env"] + assignments) + command
        let folder = directory.map { "cd -- \(quoted($0.path)) || exit 1\n" } ?? "cd\n"
        return """
            #!/bin/sh
            rm -f -- "$0"
            \(folder)# Control-C is for the command, not for this window.
            trap : INT
            \(words.map(quoted).joined(separator: " "))
            exec "${SHELL:-/bin/zsh}" -l

            """
    }

    private static func quoted(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// A file deletes itself when it runs; these never did.
    private func removeLeftovers() {
        let fm = FileManager.default
        for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "command" {
            let created = (try? fm.attributesOfItem(atPath: file.path))?[.creationDate] as? Date
            if let created, created < Date(timeIntervalSinceNow: -60 * 60) { try? fm.removeItem(at: file) }
        }
    }

    private static func open(_ file: URL, in app: App) async throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id) else {
            throw CocoaError(.fileNoSuchFile)
        }
        _ = try await NSWorkspace.shared.open(
            [file], withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
