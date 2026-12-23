import Foundation

/// How much of an account's limits is used, as the status line of the shared
/// Claude setup last saw it. Claude Code gives these values to status lines;
/// the app never asks for them or reads a sign-in.
public struct PlanUsage: Equatable, Sendable {
    public struct Limit: Equatable, Sendable {
        public let usedPercentage: Double
        public let resetsAt: Date

        public var percentText: String { "\(Int(usedPercentage.rounded()))%" }
    }

    public static let filename = ".claude-profile-usage.json"

    public let fiveHour: Limit?
    public let sevenDay: Limit?
    public let readAt: Date

    /// Nil when there is nothing that still applies: no file, a damaged one, or
    /// limits that have been reset since.
    public static func read(cliDirectory: URL, now: Date = .now) -> PlanUsage? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let data = try? Data(contentsOf: cliDirectory.appendingPathComponent(filename)),
            let file = try? decoder.decode(File.self, from: data)
        else { return nil }
        func limit(_ window: File.Window?) -> Limit? {
            guard let window, let used = window.usedPercentage, let resets = window.resetsAt,
                (0...100).contains(used)
            else { return nil }
            let date = Date(timeIntervalSince1970: resets)
            return date > now ? Limit(usedPercentage: used, resetsAt: date) : nil
        }
        let usage = PlanUsage(
            fiveHour: limit(file.rateLimits.fiveHour), sevenDay: limit(file.rateLimits.sevenDay),
            readAt: Date(timeIntervalSince1970: file.readAt))
        return usage.fiveHour == nil && usage.sevenDay == nil ? nil : usage
    }

    static func forget(cliDirectory: URL) {
        try? FileManager.default.removeItem(at: cliDirectory.appendingPathComponent(filename))
    }

    /// One line for the menu. Says when it was read, because other apps use the
    /// same limits.
    public func summary(now: Date = .now) -> String {
        let limits = [
            fiveHour.map { "5-hour limit \($0.percentText)" }, sevenDay.map { "weekly limit \($0.percentText)" },
        ]
        let text = limits.compactMap { $0 }.joined(separator: ", ")
        return "\(text.prefix(1).uppercased())\(text.dropFirst()) (\(Self.time(readAt, now: now)))"
    }

    /// "14:00", or "Fri 14:00" on another day.
    public static func time(_ date: Date, now: Date = .now) -> String {
        let time = Date.FormatStyle(date: .omitted, time: .shortened)
        return Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(time) : "\(date.formatted(.dateTime.weekday(.abbreviated))) \(date.formatted(time))"
    }

    private struct File: Decodable {
        struct Window: Decodable {
            let usedPercentage: Double?
            let resetsAt: Double?
        }
        struct Limits: Decodable {
            let fiveHour: Window?
            let sevenDay: Window?
        }
        let readAt: Double
        let rateLimits: Limits
    }
}
