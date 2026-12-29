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
    /// Claude Code's usage report or control response, for `PlanUsage` to read.
    func usageReport(configDirectory: URL) async throws -> Data
}

extension ClaudeCodeRunning {
    public func usageReport(configDirectory: URL) async throws -> Data {
        throw ClaudeCodeRunnerError.executableNotFound
    }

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

    /// Uses no tokens, saves no session, and runs none of the user's hooks.
    public func usageReport(configDirectory: URL) async throws -> Data {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeProfileSwitcher-usage", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        var arguments = [
            "-p", "--safe-mode", "--no-session-persistence", "--output-format", "stream-json", "--verbose",
            // After some seconds, Claude Code deletes sessions that are older
            // than this. Being asked for usage is no reason to.
            "--settings", #"{"cleanupPeriodDays":3650}"#,
        ]
        var input = FileHandle.nullDevice
        if PlanUsage.account(cliDirectory: configDirectory)?.isUsageBasedEnterprise == true {
            // In print mode /usage only reports this empty session on usage-based seats.
            // Ask for account usage directly, without a prompt or a scan of transcripts.
            arguments += ["--input-format", "stream-json"]
            let request =
                #"{"type":"control_request","request_id":"usage","request":{"subtype":"get_usage","skip_behaviors":true}}"#
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: Data((request + "\n").utf8))
            try pipe.fileHandleForWriting.close()
            input = pipe.fileHandleForReading
        } else {
            arguments.append("/usage")
        }
        let output = try await run(
            arguments: arguments, configDirectory: configDirectory,
            // Claude Code tidies its plugins at every start like this one, and
            // may remove some that are only turned off. Let it tidy a folder without any.
            adding: ["CLAUDE_CODE_PLUGIN_CACHE_DIR": scratch.path, "DISABLE_AUTOUPDATER": "1"], directory: scratch,
            standardInput: input, timeout: 30)
        try Self.requireSuccess(output)
        return output.stdout
    }

    private func run(
        arguments: [String], configDirectory: URL?, adding: [String: String] = [:], directory: URL? = nil,
        standardInput: FileHandle = .nullDevice, timeout: TimeInterval? = nil
    ) async throws -> Subprocess.Output {
        guard let executable = executableURL() else { throw ClaudeCodeRunnerError.executableNotFound }
        var environment = ProcessInfo.processInfo.environment
        environment["CLAUDE_CONFIG_DIR"] = configDirectory?.path
        environment["CLAUDE_PROFILE_SWITCHER_DISPATCHED"] = nil
        environment.merge(adding) { $1 }
        let output = try await Subprocess.runInBackground(
            executable, arguments, environment: environment, directory: directory, standardInput: standardInput,
            timeout: timeout ?? self.timeout)
        if output.timedOut { throw ClaudeCodeRunnerError.timedOut }
        return output
    }

    private static func requireSuccess(_ output: Subprocess.Output) throws {
        guard output.exitedNormally, output.status == 0 else {
            throw ClaudeCodeRunnerError.failed(output.status, output.errorText)
        }
    }
}
