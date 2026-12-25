import Foundation

/// Safe fake surfaces used only when CPS_TEST_ROOT is explicitly set. This
/// makes the menu-bar UI automatable without launching or quitting real Claude
/// processes or touching the user's profile directories.
@MainActor
final class TestModeClaudeAppController: ClaudeAppControlling {
    private var running = false
    private let desktopDirectory: URL?
    var isClaudeRunning: Bool { running }

    /// With a directory, opening Desktop completes a sign-in a moment later.
    init(desktopDirectory: URL? = nil) {
        self.desktopDirectory = desktopDirectory
    }

    func quitClaude(timeout: TimeInterval) async -> Bool {
        running = false
        return true
    }

    func locateClaudeBundleURL() -> URL? {
        URL(fileURLWithPath: "/Applications/Claude.app")
    }

    func launchClaude(activate: Bool) async throws {
        running = true
        guard activate, let desktopDirectory else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            let config = desktopDirectory.appendingPathComponent("config.json")
            guard running, !FileManager.default.fileExists(atPath: config.path) else { return }
            try? Data(#"{"oauth:tokenCache":"sandbox"}"#.utf8).write(to: config)
        }
    }
}

struct TestModeSurfaceLocator: SurfaceLocator {
    func desktopAppURL() -> URL? { URL(fileURLWithPath: "/Applications/Claude.app") }
    func cliExecutableURL() async -> URL? { URL(fileURLWithPath: "/usr/bin/true") }
}

/// Signed in means that a fake credentials file exists in the profile.
struct TestModeClaudeCodeRunner: ClaudeCodeRunning {
    private static func credentials(_ configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent(".credentials.json")
    }

    func executableURL() -> URL? { URL(fileURLWithPath: "/usr/bin/true") }
    func authStatus(configDirectory: URL) async throws -> ClaudeCodeAuthStatus {
        let signedIn = FileManager.default.fileExists(atPath: Self.credentials(configDirectory).path)
        return ClaudeCodeAuthStatus(loggedIn: signedIn, authMethod: "none", apiProvider: "test")
    }
    func logout(configDirectory: URL?) async throws {
        guard let configDirectory else { return }
        try? FileManager.default.removeItem(at: Self.credentials(configDirectory))
    }
    func runCommand(_ arguments: [String], configDirectory: URL, timeout: TimeInterval) async throws {}
    func usageReport(configDirectory: URL) async throws -> Data {
        try Data().write(to: configDirectory.appendingPathComponent("test-usage-asked"))
        let wait = configDirectory.appendingPathComponent("test-usage-wait").path
        while FileManager.default.fileExists(atPath: wait) { try await Task.sleep(for: .milliseconds(10)) }
        return try Data(contentsOf: configDirectory.appendingPathComponent("test-usage-answer.jsonl"))
    }

    /// Stands in for the Terminal window; the "user" finishes after a moment.
    @MainActor
    static func completeLogin(_ claude: URL, _ configDirectory: URL) async throws {
        Task {
            try? await Task.sleep(for: .seconds(4))
            try? Data("{}".utf8).write(to: credentials(configDirectory))
        }
    }
}
