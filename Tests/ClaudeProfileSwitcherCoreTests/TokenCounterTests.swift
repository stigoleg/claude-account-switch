import XCTest

@testable import ClaudeProfileSwitcherCore

final class TokenCounterTests: XCTestCase {
    private let now = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now)!

    private func line(
        _ id: String, at date: Date, input: Int = 0, write: Int = 0, read: Int = 0, output: Int = 0,
        type: String = "assistant"
    ) -> String {
        let time = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        return """
            {"type":"\(type)","timestamp":"\(time)","requestId":"r-\(id)","message":{"id":"\(id)","content":[{"text":"å"}],\
            "usage":{"input_tokens":\(input),"cache_creation_input_tokens":\(write),"cache_read_input_tokens":\(read),\
            "output_tokens":\(output),"service_tier":"standard"}}}

            """
    }

    private func save(_ text: String, _ name: String, in folder: URL) throws -> URL {
        let file = folder.appendingPathComponent("projects/\(name).jsonl")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    func testCountsEachMessageOnceAndOnTheRightDay() async throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let today = line("a", at: now.addingTimeInterval(-60), input: 2, write: 100, read: 9_000, output: 30)
        let yesterday = line("b", at: now.addingTimeInterval(-86_400), input: 1, write: 10, read: 500, output: 4)
        // One line per part of the answer, and an older session copied into this one.
        _ = try save(yesterday + today + today, "p/one", in: folder)
        _ = try save(yesterday + today, "p/continued", in: folder)
        // Agents have files of their own, further down.
        _ = try save(line("c", at: now, output: 5), "p/one/subagents/agent", in: folder)
        _ = try save(
            line("old", at: now.addingTimeInterval(-8 * 86_400), output: 1_000)
                + line("user", at: now, output: 1_000, type: "user"), "q/two", in: folder)

        let usage = await TokenCounter().count(in: [folder], now: now)[folder]
        XCTAssertEqual(usage?.today, .init(sent: 102, written: 35, reused: 9_000))
        XCTAssertEqual(usage?.today.total, 137, "what is reused is not part of the total")
        XCTAssertEqual(usage?.lastSevenDays, .init(sent: 113, written: 39, reused: 9_500))
    }

    func testFollowsASessionWhileItIsWritten() async throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let counter = TokenCounter()
        func written() async -> Int? { await counter.count(in: [folder], now: now)[folder]?.today.written }
        var count = await written()
        XCTAssertEqual(count, 0, "no history yet")

        let second = line("b", at: now, output: 20)
        let file = try save(line("a", at: now, output: 10) + second.prefix(90), "p/s", in: folder)
        count = await written()
        XCTAssertEqual(count, 10, "half a line is left for later")
        try append(String(second.dropFirst(90)), to: file)
        count = await written()
        XCTAssertEqual(count, 30)
        // Saved again with the final number.
        try append(line("b", at: now, output: 25), to: file)
        count = await written()
        XCTAssertEqual(count, 35)

        // Replaced by something shorter, and then gone: it was still used.
        _ = try save(line("c", at: now, output: 1), "p/s", in: folder)
        count = await written()
        XCTAssertEqual(count, 36)
        try FileManager.default.removeItem(at: file)
        count = await written()
        XCTAssertEqual(count, 36)
        // A week later none of it counts.
        let later = await counter.count(in: [folder], now: now.addingTimeInterval(8 * 86_400))[folder]
        XCTAssertEqual(later, TokenUsage())
    }

    func testAReplacedFileIsReadFromTheStart() async throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let counter = TokenCounter()
        func written() async -> Int? { await counter.count(in: [folder], now: now)[folder]?.today.written }
        let file = try save(line("a", at: now, output: 1), "p/s", in: folder)
        var count = await written()
        XCTAssertEqual(count, 1)
        // As a sync tool does it: a new file, already longer than the old one.
        let text = line("b", at: now, output: 10) + line("c", at: now, output: 100) + line("d", at: now, output: 1_000)
        try Data(text.utf8).write(to: file, options: .atomic)
        count = await written()
        XCTAssertEqual(count, 1_111)
    }

    func testCountsAgainAfterTheClockWasWrong() async throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let counter = TokenCounter()
        _ = try save(line("a", at: now, output: 3), "p/s", in: folder)
        for (days, expected) in [(0.0, 3), (30, 0), (0, 3)] {
            let usage = await counter.count(in: [folder], now: now.addingTimeInterval(days * 86_400))[folder]
            XCTAssertEqual(usage?.lastSevenDays.written, expected)
        }
    }

    func testSessionsCanBeSharedWithALink() async throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (shared, profile) = (folder.appendingPathComponent("shared"), folder.appendingPathComponent("1"))
        _ = try save(line("a", at: now, output: 6), "p/s", in: shared)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: profile.appendingPathComponent("projects"),
            withDestinationURL: shared.appendingPathComponent("projects"))
        let usage = await TokenCounter().count(in: [profile], now: now)[profile]
        XCTAssertEqual(usage?.today.written, 6)
    }

    func testUnknownAndDamagedLinesAreSkipped() async throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let damaged = [
            "", "{", #"{"type":"assistant","message":{"usage":{}}}"#, #"["assistant","usage"]"#,
            #"{"type":"assistant","timestamp":"soon","message":{"id":"x","usage":{"output_tokens":5}}}"#,
            #"{"type":"assistant","timestamp":7,"message":{"id":"x","usage":"assistant"}}"#,
        ].joined(separator: "\n")
        let extreme =
            line("big", at: now, output: Int.max) + line("big2", at: now, output: Int.max)
            + line("negative", at: now, output: -5)
        _ = try save("\(damaged)\n\(line("a", at: now, output: 7))\(extreme)", "p/s", in: folder)
        let usage = await TokenCounter().count(in: [folder], now: now)[folder]
        XCTAssertEqual(usage?.today.written, 2_000_000_007, "too large numbers are cut, and never crash")
    }

    /// Lines can be longer than what is read at a time, with pictures in them.
    func testLongLinesAreWhole() async throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let picture = #"{"type":"user","message":"\#(String(repeating: "x", count: 9_000_000))"}"# + "\n"
        _ = try save(
            line("a", at: now, output: 1) + picture + line("b", at: now, output: 2) + picture
                + line("c", at: now, output: 4), "p/s", in: folder)
        let usage = await TokenCounter().count(in: [folder], now: now)[folder]
        XCTAssertEqual(usage?.today.written, 7)
    }

    func testProfilesAreKeptApart() async throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let (one, other) = (folder.appendingPathComponent("1"), folder.appendingPathComponent("2"))
        _ = try save(line("a", at: now, output: 1), "p/s", in: one)
        _ = try save(line("a", at: now, output: 2), "p/s", in: other)
        let counter = TokenCounter()
        let both = await counter.count(in: [one, other], now: now)
        XCTAssertEqual(both[one]?.today.written, 1)
        XCTAssertEqual(both[other]?.today.written, 2)
        let left = await counter.count(in: [other], now: now)
        XCTAssertEqual(left.count, 1, "a deleted profile is forgotten")
    }

    func testNumbersAreShort() {
        let locale = Locale(identifier: "en_US")
        for (tokens, text) in [
            (0, "0"), (950, "950"), (192_213, "192K"), (2_123_152, "2.12M"), (5_844_231_049, "5.84B"),
        ] {
            XCTAssertEqual(TokenUsage.text(tokens, locale: locale), text)
        }
    }
}
