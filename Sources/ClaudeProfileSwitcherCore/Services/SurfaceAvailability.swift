import AppKit
import Foundation
import Observation

/// Whether a Claude surface (Desktop app or `claude` CLI) is present on this
/// system, and where.
public enum SurfaceInstallState: Equatable, Sendable {
    case unknown
    case installed(URL)
    case notInstalled

    public var isInstalled: Bool {
        if case .installed = self { return true }
        return false
    }
}

/// Locates the two Claude surfaces. Injectable so the UI layer can be tested
/// against fake "CLI only" / "Desktop only" / "neither" systems.
public protocol SurfaceLocator: Sendable {
    @MainActor func desktopAppURL() -> URL?
    func cliExecutableURL() async -> URL?
}

/// Production locator.
///
/// - Desktop: Launch Services lookup by bundle identifier.
/// - CLI: fast scan of well-known install locations first, then the PATH of the
///   user's own shell (with a hard timeout) so customizations are honored.
public struct SystemSurfaceLocator: SurfaceLocator {
    /// Wall-clock cap on the login-shell lookup. Login shells that hang on a
    /// slow rc file shouldn't stall surface detection; we fail closed.
    public static let shellTimeout: TimeInterval = 2.0

    public let cliCandidatePaths: [URL]
    public let dispatcherPath: URL
    let shellLookup: @Sendable () async -> String?
    private let discovery: ClaudeDiscovery?

    public init(
        cliCandidatePaths: [URL]? = nil,
        dispatcherPath: URL? = nil,
        shellLookup: (@Sendable () async -> String?)? = nil
    ) {
        self.cliCandidatePaths = cliCandidatePaths ?? ClaudeExecutableLocator.installCandidates()
        let dispatcher =
            dispatcherPath
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/claude-profile-switcher/bin/claude")
        self.dispatcherPath = dispatcher
        // Injected lookups must not leak into the process-wide discovery.
        self.discovery = shellLookup == nil ? .shared : nil
        self.shellLookup = shellLookup ?? { await Self.loginShellLookup(excluding: dispatcher) }
    }

    @MainActor
    public func desktopAppURL() -> URL? {
        NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: ClaudeAppController.bundleIdentifier)
    }

    public func cliExecutableURL() async -> URL? {
        if let match = ClaudeExecutableLocator.firstExecutable(in: cliCandidatePaths, excluding: [dispatcherPath]) {
            return match
        }
        let found = await shellLookup().flatMap { path in
            ClaudeExecutableLocator.firstExecutable(
                in: path.isEmpty ? [] : [URL(fileURLWithPath: path)], excluding: [dispatcherPath])
        }
        discovery?.record(found)
        return found
    }

    private static let pathMarker = "__CLAUDE_PROFILE_SWITCHER_PATH__"

    /// Ask the user's shell for its PATH and search that ourselves. `command -v
    /// claude` would only find our own dispatcher once it is installed. The
    /// interactive pass covers PATH changes made in `.zshrc` and `.bashrc`.
    static func loginShellLookup(excluding dispatcher: URL) async -> String? {
        let shell = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        for flags in [["-l"], ["-l", "-i"]] {
            guard
                let output = try? await Subprocess.runInBackground(
                    shell, flags + ["-c", "echo \(pathMarker)\"$PATH\""], timeout: shellTimeout),
                let line = String(decoding: output.stdout, as: UTF8.self)
                    .split(separator: "\n").last(where: { $0.contains(pathMarker) }),
                let marker = line.range(of: pathMarker)
            else { continue }
            let candidates = ClaudeExecutableLocator.pathCandidates(String(line[marker.upperBound...]))
            if let match = ClaudeExecutableLocator.firstExecutable(in: candidates, excluding: [dispatcher]) {
                return match.path
            }
        }
        return nil
    }
}

/// Observable cache of which surfaces are installed. Owned by the view model;
/// menus and sheets read it directly so they adapt to CLI-only / Desktop-only
/// systems without re-probing on every render.
@MainActor
@Observable
public final class SurfaceAvailability {
    public private(set) var desktop: SurfaceInstallState = .unknown
    public private(set) var cli: SurfaceInstallState = .unknown

    /// How long a refresh result stays fresh. Installs/uninstalls are rare;
    /// a forced refresh is available for "Check again" UI.
    public static let ttl: TimeInterval = 30

    private let locator: any SurfaceLocator
    private var lastRefresh: Date?

    public init(locator: any SurfaceLocator = SystemSurfaceLocator()) {
        self.locator = locator
    }

    /// Recompute both surfaces. Cheap-but-cached: callers can invoke this
    /// liberally (menu open, window appear, post-switch).
    public func refresh(force: Bool = false) async {
        if !force, let last = lastRefresh, Date().timeIntervalSince(last) < Self.ttl { return }
        lastRefresh = Date()
        desktop = locator.desktopAppURL().map(SurfaceInstallState.installed) ?? .notInstalled
        let cliURL = await locator.cliExecutableURL()
        cli = cliURL.map(SurfaceInstallState.installed) ?? .notInstalled
    }

    /// Fire-and-forget variant for synchronous UI contexts.
    public func refreshSoon(force: Bool = false) {
        Task { await refresh(force: force) }
    }
}
