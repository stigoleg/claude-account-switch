import Foundation

/// How `claude-profile use` asks the app to switch: a file per request, and one
/// with the answer. Only the app switches, so the user is asked as usual before
/// Claude Desktop is closed.
public struct SwitchRequest: Codable, Equatable, Sendable {
    public let id: UUID
    public let profileID: UUID
    public let createdAt: Date

    public init(profileID: UUID, id: UUID = UUID(), createdAt: Date = .now) {
        self.id = id
        self.profileID = profileID
        self.createdAt = createdAt
    }

    public struct Answer: Codable, Equatable, Sendable {
        public enum Outcome: String, Codable, Sendable {
            case switched, alreadyActive, declined, failed
        }
        public let outcome: Outcome
        public let message: String?

        public init(_ outcome: Outcome, message: String? = nil) {
            self.outcome = outcome
            self.message = message
        }
    }
}

public struct SwitchRequestFolder: Sendable {
    /// A request from before the app was opened is not news.
    static let maximumAge: TimeInterval = 60

    public let url: URL

    public init(configDirectory: URL) {
        url = configDirectory.appendingPathComponent("requests", isDirectory: true)
    }

    private func requestURL(_ id: UUID) -> URL { url.appendingPathComponent("\(id.uuidString).request") }
    private func answerURL(_ id: UUID) -> URL { url.appendingPathComponent("\(id.uuidString).answer") }

    public func create() throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    // MARK: - The command

    public func send(_ request: SwitchRequest) throws {
        try create()
        try JSONEncoder.iso.encode(request).write(to: requestURL(request.id), options: .atomic)
    }

    /// The app removes the request when it starts working on it.
    public func isWaiting(_ request: SwitchRequest) -> Bool {
        FileManager.default.fileExists(atPath: requestURL(request.id).path)
    }

    public func withdraw(_ request: SwitchRequest) {
        try? FileManager.default.removeItem(at: requestURL(request.id))
    }

    public func takeAnswer(to request: SwitchRequest) -> SwitchRequest.Answer? {
        let file = answerURL(request.id)
        guard let data = try? Data(contentsOf: file) else { return nil }
        try? FileManager.default.removeItem(at: file)
        return try? JSONDecoder.iso.decode(SwitchRequest.Answer.self, from: data)
    }

    // MARK: - The app

    /// Removes and returns what is waiting, oldest first.
    public func takeRequests(now: Date = .now) -> [SwitchRequest] {
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        // Nobody waited for these answers.
        for file in files where file.pathExtension == "answer" {
            let written = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let written, now.timeIntervalSince(written) > 60 * 60 { try? FileManager.default.removeItem(at: file) }
        }
        return files.filter { $0.pathExtension == "request" }.compactMap { file in
            let data = try? Data(contentsOf: file)
            try? FileManager.default.removeItem(at: file)
            return data.flatMap { try? JSONDecoder.iso.decode(SwitchRequest.self, from: $0) }
        }
        .filter { abs(now.timeIntervalSince($0.createdAt)) < Self.maximumAge }
        .sorted { $0.createdAt < $1.createdAt }
    }

    public func answer(_ request: SwitchRequest, _ answer: SwitchRequest.Answer) throws {
        try JSONEncoder.iso.encode(answer).write(to: answerURL(request.id), options: .atomic)
    }
}
