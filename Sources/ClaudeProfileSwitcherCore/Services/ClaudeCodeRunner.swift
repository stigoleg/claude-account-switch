import Foundation

public struct ClaudeCodeAuthStatus: Codable, Equatable, Sendable {
    public let loggedIn: Bool
    public let authMethod: String?
    public let apiProvider: String?

    public init(loggedIn: Bool, authMethod: String? = nil, apiProvider: String? = nil) {
        self.loggedIn = loggedIn
        self.authMethod = authMethod
        self.apiProvider = apiProvider
    }
}

public enum ClaudeCodeRunnerError: LocalizedError, Equatable {
    case executableNotFound
    case timedOut
    case failed(Int32, String)
    case invalidStatus

    public var errorDescription: String? {
        switch self {
        case .executableNotFound: return "The real Claude Code executable could not be found."
        case .timedOut: return "Claude Code did not respond before the operation timed out."
        case .failed(let status, let message):
            return message.isEmpty ? "Claude Code exited with status \(status)." : message
        case .invalidStatus: return "Claude Code returned an unreadable authentication status."
        }
    }
}

public protocol ClaudeCodeRunning: Sendable {
    func executableURL() -> URL?
    func authStatus(configDirectory: URL) async throws -> ClaudeCodeAuthStatus
    func logout(configDirectory: URL?) async throws
    /// Run an arbitrary `claude` subcommand against one profile's config dir.
    func runCommand(_ arguments: [String], configDirectory: URL, timeout: TimeInterval) async throws
}

extension ClaudeCodeRunning {
    public func runCommand(_ arguments: [String], configDirectory: URL, timeout: TimeInterval) async throws {
        throw ClaudeCodeRunnerError.executableNotFound
    }
}

public struct ClaudeCodeRunner: ClaudeCodeRunning, Sendable {
    public let candidates: [URL]
    public let timeout: TimeInterval
    private let discovery: ClaudeDiscovery

    public init(candidates: [URL]? = nil, timeout: TimeInterval = 5, discovery: ClaudeDiscovery = .shared) {
        self.candidates = candidates ?? ClaudeExecutableLocator.installCandidates()
        self.timeout = timeout
        self.discovery = discovery
    }

    public func executableURL() -> URL? {
        ClaudeExecutableLocator.firstExecutable(
            in: candidates + [discovery.url].compactMap { $0 }, excluding: [])
    }

    public func authStatus(configDirectory: URL) async throws -> ClaudeCodeAuthStatus {
        let output = try await run(
            arguments: ["auth", "status", "--json"], configDirectory: configDirectory)
        // Claude Code exits with 1 when signed out, and says so in the JSON.
        if let value = try? JSONDecoder().decode(ClaudeCodeAuthStatus.self, from: output.stdout) {
            return value
        }
        try Self.requireSuccess(output)
        throw ClaudeCodeRunnerError.invalidStatus
    }

    public func logout(configDirectory: URL?) async throws {
        try Self.requireSuccess(try await run(arguments: ["auth", "logout"], configDirectory: configDirectory))
    }

    public func runCommand(_ arguments: [String], configDirectory: URL, timeout: TimeInterval) async throws {
        try Self.requireSuccess(
            try await run(arguments: arguments, configDirectory: configDirectory, timeout: timeout))
    }

    private func run(
        arguments: [String], configDirectory: URL?, timeout: TimeInterval? = nil
    ) async throws -> Subprocess.Output {
        guard let executable = executableURL() else { throw ClaudeCodeRunnerError.executableNotFound }
        var environment = ProcessInfo.processInfo.environment
        environment["CLAUDE_CONFIG_DIR"] = configDirectory?.path
        environment["CLAUDE_PROFILE_SWITCHER_DISPATCHED"] = nil
        let output = try await Subprocess.runInBackground(
            executable, arguments, environment: environment, timeout: timeout ?? self.timeout)
        if output.timedOut { throw ClaudeCodeRunnerError.timedOut }
        return output
    }

    private static func requireSuccess(_ output: Subprocess.Output) throws {
        guard output.exitedNormally, output.status == 0 else {
            throw ClaudeCodeRunnerError.failed(output.status, output.errorText)
        }
    }
}
