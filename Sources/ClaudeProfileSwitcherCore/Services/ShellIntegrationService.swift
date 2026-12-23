import Darwin
import Foundation

public struct CLIProfileDispatcherManifest: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let id: UUID
        public let name: String
        public let aliases: [String]
        public let cliPath: String

        public init(id: UUID, name: String, aliases: [String], cliPath: String) {
            self.id = id
            self.name = name
            self.aliases = aliases
            self.cliPath = cliPath
        }
    }

    public let schemaVersion: Int
    public let activeProfileID: UUID?
    public let realClaudePath: String
    public let profiles: [Entry]
    /// True after the user turned profiles off. Shells that still have the
    /// dispatcher on PATH then run stock Claude Code instead of failing.
    public let disabled: Bool?

    public init(
        schemaVersion: Int = 2,
        activeProfileID: UUID?,
        realClaudePath: String,
        profiles: [Entry],
        disabled: Bool? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.activeProfileID = activeProfileID
        self.realClaudePath = realClaudePath
        self.profiles = profiles
        self.disabled = disabled
    }

    public func profile(atCLIPath path: String) -> Entry? {
        let wanted = URL(fileURLWithPath: path).standardizedFileURL.path
        return profiles.first { URL(fileURLWithPath: $0.cliPath).standardizedFileURL.path == wanted }
    }

    public func profile(matching rawValue: String) -> Entry? { profiles.matching(rawValue) }
}

/// What a `.claude-profile` file or a command can refer to.
protocol NamedProfile {
    var id: UUID { get }
    var name: String { get }
    var aliases: [String] { get }
}

extension CLIProfileDispatcherManifest.Entry: NamedProfile {}
extension Profile: NamedProfile {}

extension Collection where Element: NamedProfile {
    /// By ID, name or earlier name. Nil when more than one matches.
    func matching(_ rawValue: String) -> Element? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = UUID(uuidString: value) { return first { $0.id == id } }
        let matches = filter { profile in
            ([profile.name] + profile.aliases).contains { $0.caseInsensitiveCompare(value) == .orderedSame }
        }
        return matches.count == 1 ? matches.first : nil
    }
}

public struct CLIIntegrationStatus: Equatable, Sendable {
    public enum Shell: String, CaseIterable, Sendable, Hashable {
        case zsh
        case bash
        case fish
    }

    public let shell: Shell
    public let installed: Bool
    /// False when the user left this shell out.
    public let wanted: Bool

    public init(shell: Shell, installed: Bool, wanted: Bool = true) {
        self.shell = shell
        self.installed = installed
        self.wanted = wanted
    }
}

/// Per-project CLI binding via a zsh shell function.
///
/// The shell function walks up from `$PWD` looking for a `.claude-profile`
/// file. If found, it reads the profile name, looks up the matching CLI
/// directory from the manifest we write, sets `CLAUDE_CONFIG_DIR`, and execs
/// the real `claude`. Because `CLAUDE_CONFIG_DIR` changes the suffix on
/// Claude Code's macOS keychain entry name, this is *also* the mechanism
/// that lets per-project sign-ins use a different account than the
/// globally-active profile — solving the keychain-isolation limitation we
/// documented in v1.0.
@MainActor
public final class ShellIntegrationService {
    private let store: ProfileStore
    private let fm = FileManager.default

    /// Optional overrides for tests so install/uninstall can target a tmp dir
    /// instead of the real `~/.config/...` and `~/.zshrc`.
    private let configDirectoryOverride: URL?
    private let zshrcOverride: URL?
    private let shellIsZshOverride: Bool?
    private let bashrcOverride: URL?
    private let bashProfileOverride: URL?
    private let fishConfigOverride: URL?
    private let dispatcherSourceOverride: URL?
    private let claudeCandidatesOverride: [URL]?
    private let discovery: ClaudeDiscovery
    /// Nil in the sandbox, which must not change the real app's settings.
    private let settings: UserDefaults?
    /// Shells the user left out. All others get the line.
    private var skippedShells: Set<CLIIntegrationStatus.Shell>
    private static let skippedShellsKey = "com.stigole.ClaudeProfileSwitcher.skippedShells"

    public init(
        store: ProfileStore,
        configDirectoryOverride: URL? = nil,
        zshrcOverride: URL? = nil,
        shellIsZshOverride: Bool? = nil,
        bashrcOverride: URL? = nil,
        bashProfileOverride: URL? = nil,
        fishConfigOverride: URL? = nil,
        dispatcherSourceOverride: URL? = nil,
        claudeCandidatesOverride: [URL]? = nil,
        discovery: ClaudeDiscovery = .shared,
        settings: UserDefaults? = nil
    ) {
        self.settings = settings
        let skipped = settings?.stringArray(forKey: Self.skippedShellsKey) ?? []
        self.skippedShells = Set(skipped.compactMap(CLIIntegrationStatus.Shell.init))
        self.store = store
        self.configDirectoryOverride = configDirectoryOverride
        self.zshrcOverride = zshrcOverride
        self.shellIsZshOverride = shellIsZshOverride
        self.bashrcOverride = bashrcOverride
        self.bashProfileOverride = bashProfileOverride
        self.fishConfigOverride = fishConfigOverride
        self.dispatcherSourceOverride = dispatcherSourceOverride
        self.claudeCandidatesOverride = claudeCandidatesOverride
        self.discovery = discovery
    }

    /// `~/.config/claude-profile-switcher/`
    public var configDirectory: URL {
        configDirectoryOverride ?? Self.configDirectory(testRoot: nil)
    }

    public static func configDirectory(testRoot: URL?) -> URL {
        testRoot?.appendingPathComponent("config", isDirectory: true)
            ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("claude-profile-switcher", isDirectory: true)
    }

    /// `~/.config/claude-profile-switcher/profile-paths.json`
    public var profilePathsURL: URL {
        configDirectory.appendingPathComponent("profile-paths.json")
    }

    public var dispatcherManifestURL: URL {
        configDirectory.appendingPathComponent("dispatcher.json")
    }

    public var dispatcherDirectory: URL {
        configDirectory.appendingPathComponent("bin", isDirectory: true)
    }

    public var dispatcherURL: URL {
        dispatcherDirectory.appendingPathComponent("claude")
    }

    /// The `claude-profile` command: the same program under another name.
    public var profileCommandURL: URL {
        dispatcherDirectory.appendingPathComponent("claude-profile")
    }

    /// `~/.config/claude-profile-switcher/claude-profile.zsh`
    public var functionFileURL: URL {
        configDirectory.appendingPathComponent("claude-profile.zsh")
    }

    /// `~/.config/claude-profile-switcher/desktop-hint`
    public var desktopHintURL: URL {
        configDirectory.appendingPathComponent("desktop-hint")
    }

    /// `~/.zshrc`
    public var zshrcURL: URL {
        zshrcOverride ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".zshrc")
    }

    /// The marker line we add to `~/.zshrc` so it's idempotent and easy to detect.
    public static let zshrcMarker = "# Added by Claude Profile Switcher"
    public static let zshrcSourceLine = "source \"$HOME/.config/claude-profile-switcher/claude-profile.zsh\""
    public static let pathLine = "export PATH=\"$HOME/.config/claude-profile-switcher/bin:$PATH\""
    public static let fishPathLine = "fish_add_path --prepend $HOME/.config/claude-profile-switcher/bin"

    /// Persist the name → CLI directory mapping the shell function reads.
    /// Returns an error message on failure (caller surfaces it via lastError).
    @discardableResult
    public func writeProfilePathsManifest() -> String? {
        do {
            try fm.createDirectory(
                at: configDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            return "Couldn’t create shell config dir: \(error.localizedDescription)"
        }

        var dict: [String: [String: String]] = [:]
        for profile in store.profiles {
            dict[profile.name.lowercased()] = [
                "id": profile.id.uuidString,
                "cli": store.cliDirectory(profile).path,
                "desktop": store.desktopDirectory(profile).path,
            ]
        }
        let payload: [String: Any] = [
            "schemaVersion": 1,
            "activeProfileID": store.activeProfileID?.uuidString as Any,
            "profiles": dict,
        ]
        do {
            let data = try JSONSerialization.data(
                withJSONObject: payload,
                options: [.prettyPrinted, .sortedKeys]
            )
            try writeAtomicallyAndSynchronize(data, to: profilePathsURL)
            let manifest = CLIProfileDispatcherManifest(
                activeProfileID: store.activeProfileID,
                realClaudePath: resolveRealClaudePath()?.path ?? "",
                profiles: store.profiles.map {
                    CLIProfileDispatcherManifest.Entry(
                        id: $0.id,
                        name: $0.name,
                        aliases: $0.aliases,
                        cliPath: store.cliDirectory($0).path)
                },
                disabled: store.activeProfileID == nil && store.disabledProfileID != nil ? true : nil)
            try writeAtomicallyAndSynchronize(
                try JSONEncoder.iso.encode(manifest), to: dispatcherManifestURL)
            return nil
        } catch {
            return "Couldn’t write profile-paths.json: \(error.localizedDescription)"
        }
    }

    /// Rewrite the manifest when the recorded claude path is no longer the one
    /// the app would pick (Claude Code installed, moved or found late).
    @discardableResult
    public func updateManifestIfClaudeMoved() -> String? {
        guard let data = try? Data(contentsOf: dispatcherManifestURL),
            let manifest = try? JSONDecoder.iso.decode(CLIProfileDispatcherManifest.self, from: data),
            manifest.realClaudePath != resolveRealClaudePath()?.path ?? ""
        else { return nil }
        return writeProfilePathsManifest()
    }

    /// True if `$SHELL` points at zsh. Used to short-circuit the install flow
    /// for bash/fish users who'd otherwise see "Installed" without anything
    /// taking effect.
    public var currentShellIsZsh: Bool {
        if let override = shellIsZshOverride { return override }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        return shell.hasSuffix("/zsh") || shell == "zsh"
    }

    /// Write the shell-function file. Idempotent — overwrites with the latest
    /// canonical contents on every call.
    public func writeFunctionFile() throws {
        try fm.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        guard let data = Self.shellFunctionContents.data(using: .utf8) else {
            throw IntegrationError.encoding
        }
        try data.write(to: functionFileURL, options: .atomic)
    }

    public func installDispatcher() throws {
        try fm.createDirectory(at: dispatcherDirectory, withIntermediateDirectories: true)
        guard let source = dispatcherSourceOverride ?? bundledDispatcherURL(),
            fm.isExecutableFile(atPath: source.path)
        else { throw IntegrationError.dispatcherMissing }
        let temporary = dispatcherDirectory.appendingPathComponent(".claude.new-\(UUID().uuidString)")
        try fm.copyItem(at: source, to: temporary)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temporary.path)
        if fm.fileExists(atPath: dispatcherURL.path) {
            _ = try fm.replaceItemAt(dispatcherURL, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: dispatcherURL)
        }
        guard !profileCommandIsInstalled else { return }
        // Also removes a link that leads nowhere, which `fileExists` misses.
        try? fm.removeItem(at: profileCommandURL)
        try fm.createSymbolicLink(
            atPath: profileCommandURL.path, withDestinationPath: dispatcherURL.lastPathComponent)
    }

    private var profileCommandIsInstalled: Bool {
        (try? fm.destinationOfSymbolicLink(atPath: profileCommandURL.path)) == dispatcherURL.lastPathComponent
    }

    /// True when the installed dispatcher is not the one this app ships.
    public func dispatcherNeedsUpdate() -> Bool {
        guard fm.isExecutableFile(atPath: dispatcherURL.path),
            let source = dispatcherSourceOverride ?? bundledDispatcherURL(),
            fm.isExecutableFile(atPath: source.path)
        else { return false }
        return !fm.contentsEqual(atPath: source.path, andPath: dispatcherURL.path) || !profileCommandIsInstalled
    }

    /// App updates replace the bundle only, so bring an already installed
    /// dispatcher along. Never installs one that isn't there.
    @discardableResult
    public func updateInstalledDispatcher() throws -> Bool {
        guard dispatcherNeedsUpdate() else { return false }
        try installDispatcher()
        return true
    }

    /// True if `~/.zshrc` already sources our function file.
    public func isInstalledInZshrc() -> Bool {
        file(zshrcURL, runs: [Self.zshrcSourceLine])
    }

    /// Write the function file and append a sourcing block to `~/.zshrc` if it
    /// isn't already there. No-op if already installed.
    ///
    /// Throws `IntegrationError.notZsh` when `$SHELL` isn't zsh. Use
    /// `installFunctionFileOnly()` if the user is on bash/fish and wants the
    /// function file written for manual sourcing anyway.
    public func install() throws {
        guard currentShellIsZsh else { throw IntegrationError.notZsh }
        try writeFunctionFile()
        _ = writeProfilePathsManifest()

        let existing = try existingContents(of: zshrcURL)
        if Self.contents(existing, run: [Self.zshrcSourceLine]) { return }

        // Only prefix a newline when we have to — avoids stacking blank lines
        // on top of clean zshrc files.
        var prefix = ""
        if !existing.isEmpty, !existing.hasSuffix("\n") {
            prefix = "\n"
        } else if !existing.isEmpty {
            prefix = ""
        }
        let block = "\(prefix)\(Self.zshrcMarker)\n\(Self.zshrcSourceLine)\n"

        try writeStartupFile(existing + block, to: zshrcURL)
    }

    /// Production installation, for all shells the user has not left out. The
    /// legacy `install` method remains zsh-only for API compatibility and
    /// focused unit tests.
    public func installAllSupportedShells() throws {
        try installDispatcher()
        try writeFunctionFile()
        if let error = writeProfilePathsManifest() { throw IntegrationError.manifest(error) }
        for shell in CLIIntegrationStatus.Shell.allCases where !skippedShells.contains(shell) {
            try addLine(to: shell)
        }
    }

    /// Include or leave out one shell, now and when Terminal support is
    /// installed again later.
    public func setShell(_ shell: CLIIntegrationStatus.Shell, on: Bool) throws {
        if on {
            skippedShells.remove(shell)
            try installAllSupportedShells()
        } else {
            try removeLine(from: shell)
            skippedShells.insert(shell)
        }
        settings?.set(skippedShells.map(\.rawValue).sorted(), forKey: Self.skippedShellsKey)
    }

    private func addLine(to shell: CLIIntegrationStatus.Shell) throws {
        switch shell {
        case .zsh:
            try installBlock(in: zshrcURL, marker: Self.zshrcMarker, line: Self.zshrcSourceLine)
        case .bash:
            try installBlock(in: bashrcURL, marker: Self.zshrcMarker, line: Self.zshrcSourceLine)
            let login = bashLoginFileURL
            try installBlock(
                in: login,
                marker: Self.zshrcMarker,
                // ~/.profile is also read by plain sh, which has no `source`.
                line: login == profileURL ? Self.pathLine : Self.zshrcSourceLine)
        case .fish:
            let fish = fishConfigURL
            try fm.createDirectory(at: fish.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fishContents = "# Added by Claude Profile Switcher\n\(Self.fishPathLine)\n"
            try fishContents.write(to: fish, atomically: true, encoding: .utf8)
        }
    }

    /// The startup file that has the line, or would get it.
    public func startupFile(for shell: CLIIntegrationStatus.Shell) -> URL {
        switch shell {
        case .zsh: return zshrcURL
        case .bash: return bashrcURL
        case .fish: return fishConfigURL
        }
    }

    /// Write the function file without touching any rc file. Useful for non-zsh
    /// users who want to source it manually from their own shell config.
    public func installFunctionFileOnly() throws {
        try writeFunctionFile()
        _ = writeProfilePathsManifest()
    }

    /// Remove the sourcing block from `~/.zshrc`. Leaves the function file in
    /// place so the user can reinstall without losing customizations.
    public func uninstall() throws {
        guard fm.fileExists(atPath: zshrcURL.path) else { return }
        let existing = try String(contentsOf: zshrcURL, encoding: .utf8)
        var lines = existing.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        lines.removeAll { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed == Self.zshrcMarker || trimmed == Self.zshrcSourceLine
        }
        try writeStartupFile(lines.joined(separator: "\n"), to: zshrcURL)
    }

    public func uninstallAllSupportedShells() throws {
        for shell in CLIIntegrationStatus.Shell.allCases { try removeLine(from: shell) }
    }

    private func removeLine(from shell: CLIIntegrationStatus.Shell) throws {
        switch shell {
        case .zsh:
            try removeManagedBlock(from: zshrcURL)
        case .bash:
            try removeManagedBlock(from: bashrcURL)
            for url in bashLoginFiles { try removeManagedBlock(from: url) }
            // An empty ~/.bash_profile we created would keep hiding ~/.profile.
            if !fm.fileExists(atPath: backupURL(for: bashProfileURL).path),
                let rest = try? String(contentsOf: bashProfileURL, encoding: .utf8),
                rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                try fm.removeItem(at: bashProfileURL)
            }
        case .fish:
            if fm.fileExists(atPath: fishConfigURL.path) { try fm.removeItem(at: fishConfigURL) }
        }
    }

    public func integrationStatuses() -> [CLIIntegrationStatus] {
        let lines = [Self.zshrcSourceLine, Self.pathLine]
        return CLIIntegrationStatus.Shell.allCases.map { shell in
            let installed =
                switch shell {
                case .zsh: file(zshrcURL, runs: lines)
                case .bash: ([bashrcURL] + bashLoginFiles).contains { file($0, runs: lines) }
                case .fish: file(fishConfigURL, runs: [Self.fishPathLine])
                }
            return CLIIntegrationStatus(shell: shell, installed: installed, wanted: !skippedShells.contains(shell))
        }
    }

    /// Bash reads only the first login file it finds. Versions up to 2.0.0
    /// always created `~/.bash_profile`, which silently disables an existing
    /// `~/.profile`. Returns the file in use and the one it hides.
    public func hiddenBashProfile() -> (used: URL, hidden: URL)? {
        let used = bashLoginFileURL
        guard used != profileURL, file(used, runs: [Self.zshrcSourceLine, Self.pathLine]),
            let usedContents = try? String(contentsOf: used, encoding: .utf8),
            !usedContents.contains(".profile"),
            let hidden = try? String(contentsOf: profileURL, encoding: .utf8),
            !hidden.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return (used, profileURL)
    }

    public func dispatcherSignatureValid() -> Bool {
        Self.signatureValid(at: dispatcherURL)
    }

    /// `codesign` can take a while on a cold cache; the UI uses this one.
    public func verifyDispatcherSignature() async -> Bool {
        let url = dispatcherURL
        return await Task.detached(priority: .userInitiated) { Self.signatureValid(at: url) }.value
    }

    private nonisolated static func signatureValid(at url: URL) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: url.path),
            let output = try? Subprocess.run(
                URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--strict", url.path], timeout: 20)
        else { return false }
        return output.exitedNormally && output.status == 0
    }

    /// Shared zsh/bash fragment that prepends the compiled dispatcher.
    public static let shellFunctionContents: String = #"""
        # Claude Profile Switcher integration — sourced by zsh/bash.
        # The compiled dispatcher selects the active or project-bound profile.
        export PATH="$HOME/.config/claude-profile-switcher/bin:$PATH"
        """#

    public enum IntegrationError: LocalizedError {
        case encoding
        case notZsh
        case dispatcherMissing
        case manifest(String)
        public var errorDescription: String? {
            switch self {
            case .encoding: return "A file for Terminal could not be written."
            case .notZsh:
                return
                    "Your $SHELL isn’t zsh. The function file can still be written via \"Install function file only\" and sourced manually from your shell’s rc file."
            case .dispatcherMissing:
                return "A part of the app is missing. Reinstall Claude Profile Switcher."
            case .manifest(let message):
                return message
            }
        }
    }

    private var bashrcURL: URL {
        bashrcOverride ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".bashrc")
    }

    private var bashProfileURL: URL {
        bashProfileOverride ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".bash_profile")
    }

    private var profileURL: URL {
        bashProfileURL.deletingLastPathComponent().appendingPathComponent(".profile")
    }

    /// In the order bash looks for them; it reads only the first that exists.
    private var bashLoginFiles: [URL] {
        [
            bashProfileURL,
            bashProfileURL.deletingLastPathComponent().appendingPathComponent(".bash_login"),
            profileURL,
        ]
    }

    private var bashLoginFileURL: URL {
        bashLoginFiles.first { fm.fileExists(atPath: $0.path) } ?? bashProfileURL
    }

    private var fishConfigURL: URL {
        fishConfigOverride
            ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".config/fish/conf.d/claude-profile-switcher.fish")
    }

    private func bundledDispatcherURL() -> URL? {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ClaudeProfileDispatcher")
    }

    private func resolveRealClaudePath() -> URL? {
        let candidates =
            claudeCandidatesOverride
            ?? ClaudeExecutableLocator.candidates(profileCLIDirectories: store.profiles.map(store.cliDirectory))
        return ClaudeExecutableLocator.firstExecutable(
            in: candidates + [discovery.url].compactMap { $0 }, excluding: [dispatcherURL])
    }

    private func installBlock(in url: URL, marker: String, line: String) throws {
        let existing = try existingContents(of: url)
        if Self.contents(existing, run: [line]) { return }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) {
            let backup = backupURL(for: url)
            if !fm.fileExists(atPath: backup.path) {
                try fm.copyItem(at: url.resolvingSymlinksInPath(), to: backup)
            }
        }
        let prefix = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        try writeStartupFile(existing + prefix + marker + "\n" + line + "\n", to: url)
    }

    private func backupURL(for url: URL) -> URL {
        url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).claude-profile-switcher-backup")
    }

    /// Dotfile managers keep these files as links into a repository, so write
    /// through the link and keep the file's permissions.
    private func writeStartupFile(_ contents: String, to url: URL) throws {
        let target = url.resolvingSymlinksInPath()
        let permissions = (try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions]
        try Data(contents.utf8).write(to: target, options: .atomic)
        if let permissions {
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path)
        }
    }

    private func removeManagedBlock(from url: URL) throws {
        guard fm.fileExists(atPath: url.path) else { return }
        let existing = try String(contentsOf: url, encoding: .utf8)
        let lines = existing.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let filtered = lines.filter {
            let value = $0.trimmingCharacters(in: .whitespaces)
            return value != Self.zshrcMarker && value != Self.zshrcSourceLine && value != Self.pathLine
        }
        guard filtered.count != lines.count else { return }
        try writeStartupFile(filtered.joined(separator: "\n"), to: url)
    }

    private func file(_ url: URL, runs lines: [String]) -> Bool {
        (try? String(contentsOf: url, encoding: .utf8)).map { Self.contents($0, run: lines) } ?? false
    }

    /// True when a line that is not commented out contains one of `lines`.
    private static func contents(_ contents: String, run lines: [String]) -> Bool {
        contents.split(separator: "\n").contains { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            return !line.hasPrefix("#") && lines.contains { line.contains($0) }
        }
    }

    private func existingContents(of url: URL) throws -> String {
        guard fm.fileExists(atPath: url.path) else { return "" }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func writeAtomicallyAndSynchronize(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).new-\(UUID().uuidString)")
        try data.write(to: temporary, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        let handle = try FileHandle(forWritingTo: temporary)
        try handle.synchronize()
        try handle.close()
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: url)
        }
        let descriptor = open(url.deletingLastPathComponent().path, O_RDONLY)
        guard descriptor >= 0 else { throw IntegrationError.manifest("Could not synchronize CLI metadata.") }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else {
            throw IntegrationError.manifest("Could not synchronize CLI metadata.")
        }
    }
}
