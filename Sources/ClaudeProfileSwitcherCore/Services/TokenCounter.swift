import Foundation

/// The tokens Claude Code has used with one profile on this Mac.
public struct TokenUsage: Equatable, Sendable {
    public struct Count: Equatable, Sendable {
        /// New to Claude, whether it was saved for later or not.
        public var sent = 0
        public var written = 0
        /// Sent before and read again from Claude's cache. Far more than the
        /// rest together, so it is never part of the total.
        public var reused = 0

        public var total: Int { sent + written }

        static func + (one: Count, other: Count) -> Count {
            Count(
                sent: one.sent + other.sent, written: one.written + other.written, reused: one.reused + other.reused)
        }
    }

    public var today = Count()
    public var lastSevenDays = Count()

    /// "129M"
    static func text(_ tokens: Int, locale: Locale = .current) -> String {
        tokens.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(locale))
    }
}

/// Adds up the numbers in the history Claude Code saves for each session. Nothing
/// else in it is kept, and nothing leaves the Mac.
///
/// The format belongs to Claude Code and can change. Then the lines aren't
/// recognized and the count is too low, but nothing breaks.
actor TokenCounter {
    private struct Message {
        let date: Date
        var count: TokenUsage.Count
    }
    /// What has been read so far. Sessions only grow, so the rest is enough next time.
    private struct History {
        var read: [String: UInt64] = [:]
        /// Claude Code repeats a message for each part of the answer, and copies
        /// the whole history when a session is continued as a new one.
        var messages: [String: Message] = [:]
    }

    private var histories: [URL: History] = [:]
    private var lastCount = Date.distantPast
    private let period: TimeInterval = 7 * 24 * 60 * 60

    /// `folders` are the profiles' Claude Code folders.
    func count(in folders: [URL], now: Date = .now) -> [URL: TokenUsage] {
        // With the clock ahead, too much was old and is gone from the count.
        if now < lastCount.addingTimeInterval(-60 * 60) { histories = [:] }
        lastCount = now
        histories = histories.filter { folders.contains($0.key) }
        let start = now.addingTimeInterval(-period)
        let midnight = Calendar.current.startOfDay(for: now)
        return folders.reduce(into: [:]) { result, folder in
            var history = histories[folder] ?? History()
            // It can be a link, so that several profiles share their sessions.
            let projects = folder.appendingPathComponent("projects", isDirectory: true).resolvingSymlinksInPath()
            read(projects, since: start, into: &history)
            history.messages = history.messages.filter { $0.value.date >= start }
            histories[folder] = history
            var usage = TokenUsage()
            for message in history.messages.values {
                usage.lastSevenDays = usage.lastSevenDays + message.count
                if message.date >= midnight { usage.today = usage.today + message.count }
            }
            result[folder] = usage
        }
    }

    private func read(_ projects: URL, since start: Date, into history: inout History) {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .contentModificationDateKey, .fileSizeKey, .fileIdentifierKey,
        ]
        let files = FileManager.default.enumerator(at: projects, includingPropertiesForKeys: Array(keys))
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "jsonl", let values = try? file.resourceValues(forKeys: keys),
                values.isRegularFile == true, let changed = values.contentModificationDate, changed >= start,
                let size = values.fileSize
            else { continue }
            // One that was replaced is read again; what was counted is recognized.
            let key = "\(values.fileIdentifier ?? 0) \(file.path)"
            var position = history.read[key] ?? 0
            if UInt64(size) < position { position = 0 }
            guard UInt64(size) > position else { continue }
            history.read[key] = read(file, from: position) { line in
                guard let (id, message) = Self.message(in: line), message.date >= start else { return }
                history.messages[id] = history.messages[id].map { Self.merge($0, message) } ?? message
            }
        }
    }

    /// Returns where the last whole line ends. Claude Code may be writing the next.
    private func read(_ file: URL, from start: UInt64, line: (Data) -> Void) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: file), (try? handle.seek(toOffset: start)) != nil
        else { return start }
        defer { try? handle.close() }
        var position = start
        var rest = Data()
        while autoreleasepool(invoking: {
            guard let chunk = try? handle.read(upToCount: 1 << 22), !chunk.isEmpty else { return false }
            rest.append(chunk)
            let used = Self.lines(in: rest, line)
            position += UInt64(used)
            rest = Data(rest.dropFirst(used))
            return true
        }) {}
        return position
    }

    /// Calls `line` for those that may have tokens. There can be gigabytes, so the
    /// rest is never decoded. Returns how many bytes the whole lines took.
    private static func lines(in data: Data, _ line: (Data) -> Void) -> Int {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return 0 }
            var start = 0
            while start < bytes.count, let end = memchr(base + start, 0x0A, bytes.count - start) {
                let length = UnsafeRawPointer(end) - (base + start)
                if contains(base + start, length, "\"assistant\""), contains(base + start, length, "\"usage\"") {
                    line(Data(bytes: base + start, count: length))
                }
                start += length + 1
            }
            return start
        }
    }

    private static func contains(_ bytes: UnsafeRawPointer, _ length: Int, _ text: StaticString) -> Bool {
        memmem(bytes, length, text.utf8Start, text.utf8CodeUnitCount) != nil
    }

    private static func message(in line: Data) -> (id: String, Message)? {
        guard let entry = try? JSONDecoder().decode(Entry.self, from: line), entry.type == "assistant",
            let id = entry.message.id, let date = try? Date(entry.timestamp, strategy: dates)
        else { return nil }
        let usage = entry.message.usage
        // A damaged number must not crash the sum.
        func number(_ value: Int?) -> Int { min(max(value ?? 0, 0), 1_000_000_000) }
        let count = TokenUsage.Count(
            sent: number(usage.input) + number(usage.cacheWrite),
            written: number(usage.output), reused: number(usage.cacheRead))
        return (id + (entry.requestId ?? ""), Message(date: date, count: count))
    }

    /// A repeated message can have been saved before it was finished.
    private static func merge(_ one: Message, _ other: Message) -> Message {
        Message(
            date: one.date,
            count: .init(
                sent: max(one.count.sent, other.count.sent), written: max(one.count.written, other.count.written),
                reused: max(one.count.reused, other.count.reused)))
    }

    private static let dates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// Only what is counted, so that nothing else is even read into the app's types.
    private struct Entry: Decodable {
        struct Message: Decodable {
            let id: String?
            let usage: Usage
        }
        struct Usage: Decodable {
            let input: Int?
            let output: Int?
            let cacheWrite: Int?
            let cacheRead: Int?

            private enum CodingKeys: String, CodingKey {
                case input = "input_tokens"
                case output = "output_tokens"
                case cacheWrite = "cache_creation_input_tokens"
                case cacheRead = "cache_read_input_tokens"
            }
        }
        let type: String
        let timestamp: String
        let requestId: String?
        let message: Message
    }
}
