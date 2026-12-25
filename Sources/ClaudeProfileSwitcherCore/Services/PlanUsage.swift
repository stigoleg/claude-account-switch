import Foundation

/// How much of an account's limits is used. Only Claude Code asks for it, with
/// its own sign-in, and leaves the answer in the profile in up to three places:
/// the status line of the shared Claude setup, the `/usage` report the app has
/// it make, and its own copy. The last one is all there is for Enterprise
/// accounts that pay by use.
public struct PlanUsage: Equatable, Sendable {
    /// A part of the plan that starts over after a while.
    public struct Limit: Equatable, Sendable {
        public let usedPercentage: Double
        public let resetsAt: Date

        public var usedText: String { "\(Int(usedPercentage.rounded()))% used" }
        /// Together with what is used it is always 100.
        public var leftText: String { "\(100 - Int(usedPercentage.rounded()))% left" }
    }

    /// An amount of money, for Team and Enterprise accounts and usage credits.
    public struct Spend: Equatable, Sendable {
        public enum Period: String, Decodable, Sendable {
            case daily, weekly, monthly

            var now: String {
                switch self {
                case .daily: return "today"
                case .weekly: return "this week"
                case .monthly: return "this month"
                }
            }
        }

        public let used: Double?
        /// Nil when the account has none of its own.
        public let limit: Double?
        public let currency: String
        /// Above 100 when more was used than allowed.
        public let usedPercentage: Double?
        public let period: Period?
        /// Not known for a calendar month.
        public let resetsAt: Date?

        public var usedText: String {
            if let used { return "\(money(used)) used" }
            return "\(Int((usedPercentage ?? 0).rounded()))% used"
        }

        public var leftText: String? {
            if let used, let limit { return "\(money(max(0, limit - used))) left" }
            return usedPercentage.map { "\(max(0, 100 - Int($0.rounded())))% left" }
        }

        public var limitText: String? { limit.map(money) }

        private func money(_ amount: Double) -> String { amount.formatted(.currency(code: currency)) }
    }

    /// Written by the status line, and by the app from Claude Code's answer.
    public static let filename = ".claude-profile-usage.json"
    static let reportFilename = ".claude-profile-usage-report.json"

    public var fiveHour: Limit?
    public var sevenDay: Limit?
    public var spend: Spend?
    /// No number is older than this.
    public var readAt: Date

    private var isEmpty: Bool { fiveHour == nil && sevenDay == nil && spend == nil }
    var hasPlanLimits: Bool { fiveHour != nil || sevenDay != nil }

    /// From 0 to 1, the outer ring first: the 5-hour and the weekly limit, or
    /// what may be spent when the account has no such limits.
    var rings: [Double?] {
        if hasPlanLimits { return [fiveHour, sevenDay].map { $0.map { $0.usedPercentage / 100 } } }
        return (spend?.usedPercentage).map { [$0 / 100] } ?? []
    }

    /// Nil when there is nothing that still applies: no files, damaged ones, or
    /// limits that have been reset since. Each number comes from the newest
    /// place that has it.
    public static func read(cliDirectory: URL, now: Date = .now) -> PlanUsage? {
        let found = [statusLine(cliDirectory, now), report(cliDirectory, now), claudeCopy(cliDirectory, now)]
            .compactMap { $0 }.filter { !$0.isEmpty }.sorted { $0.readAt > $1.readAt }
        guard var usage = found.first else { return nil }
        for older in found.dropFirst() {
            let newer = usage
            usage.fiveHour = usage.fiveHour ?? older.fiveHour
            usage.sevenDay = usage.sevenDay ?? older.sevenDay
            usage.spend = usage.spend ?? older.spend
            if usage != newer { usage.readAt = older.readAt }
        }
        return usage
    }

    /// `output` is what Claude Code printed for `/usage`.
    static func save(report output: Data, cliDirectory: URL, now: Date = .now) {
        for line in output.split(separator: UInt8(ascii: "\n")) {
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                let report = message["usage_report"] as? [String: Any], let limits = report["rate_limits"],
                JSONSerialization.isValidJSONObject(limits),
                let file = try? JSONSerialization.data(
                    withJSONObject: ["read_at": now.timeIntervalSince1970, "answer": limits])
            else { continue }
            try? file.write(to: cliDirectory.appendingPathComponent(reportFilename), options: .atomic)
        }
    }

    static func forget(cliDirectory: URL) {
        for name in [filename, reportFilename] {
            try? FileManager.default.removeItem(at: cliDirectory.appendingPathComponent(name))
        }
    }

    // MARK: - As text

    /// What is left, in one line. Says when it was read, because other apps use
    /// the same limits.
    public func summary(now: Date = .now) -> String {
        var parts = [fiveHour?.leftText, sevenDay.map { "weekly \($0.leftText)" }].compactMap { $0 }
        if parts.isEmpty, let spend {
            parts = ["\(spend.leftText ?? spend.usedText)\(spend.period.map { " \($0.now)" } ?? "")"]
        }
        let text = parts.joined(separator: ", ")
        return "\(text.prefix(1).uppercased())\(text.dropFirst()) (\(Self.time(readAt, now: now)))"
    }

    /// "14:00", "Fri 14:00" on another day, or "Dec 15" when that is not clear.
    public static func time(_ date: Date, now: Date = .now) -> String {
        if abs(date.timeIntervalSince(now)) > 6 * 86_400 {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        let time = Date.FormatStyle(date: .omitted, time: .shortened)
        return Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(time) : "\(date.formatted(.dateTime.weekday(.abbreviated))) \(date.formatted(time))"
    }

    // MARK: - The three places

    private static func statusLine(_ folder: URL, _ now: Date) -> PlanUsage? {
        struct File: Decodable {
            struct Window: Decodable {
                let usedPercentage, resetsAt, usedUsd, limitUsd: Double?
                let period: String?
            }
            struct Limits: Decodable { let fiveHour, sevenDay, spendLimit: Window? }
            let readAt: Double
            let rateLimits: Limits
        }
        guard let file = decode(File.self, folder.appendingPathComponent(filename)) else { return nil }
        func limit(_ window: File.Window?) -> Limit? {
            window.flatMap {
                current(used: $0.usedPercentage, resetsAt: $0.resetsAt.map(Date.init(timeIntervalSince1970:)), now)
            }
        }
        var usage = PlanUsage(
            fiveHour: limit(file.rateLimits.fiveHour), sevenDay: limit(file.rateLimits.sevenDay),
            readAt: Date(timeIntervalSince1970: file.readAt))
        // Of a company's own gateway.
        if let spend = file.rateLimits.spendLimit, let used = spend.usedPercentage, used >= 0,
            let resets = spend.resetsAt, resets > now.timeIntervalSince1970
        {
            usage.spend = Spend(
                used: spend.usedUsd, limit: spend.limitUsd, currency: "USD", usedPercentage: used,
                period: spend.period.flatMap(Spend.Period.init), resetsAt: Date(timeIntervalSince1970: resets))
        }
        return usage
    }

    private static func report(_ folder: URL, _ now: Date) -> PlanUsage? {
        struct File: Decodable {
            let readAt: Double
            let answer: Answer
        }
        guard let file = decode(File.self, folder.appendingPathComponent(reportFilename)) else { return nil }
        return usage(file.answer, readAt: Date(timeIntervalSince1970: file.readAt), now)
    }

    /// Not documented, so it may be gone one day. The other two are.
    private static func claudeCopy(_ folder: URL, _ now: Date) -> PlanUsage? {
        struct File: Decodable {
            struct Account: Decodable { let accountUuid: String }
            struct Copy: Decodable {
                let fetchedAtMs: Double
                let accountUuid: String
                let utilization: Answer
            }
            let oauthAccount: Account
            let cachedUsageUtilization: Copy
        }
        guard let file = decode(File.self, folder.appendingPathComponent(".claude.json")),
            // Someone else may have signed in since.
            file.oauthAccount.accountUuid == file.cachedUsageUtilization.accountUuid
        else { return nil }
        let copy = file.cachedUsageUtilization
        return usage(copy.utilization, readAt: Date(timeIntervalSince1970: copy.fetchedAtMs / 1000), now)
    }

    /// What the server tells Claude Code, the same in the last two places.
    private struct Answer: Decodable {
        struct Row: Decodable {
            let kind: String?
            let percent: Double?
            let resetsAt: String?
        }
        struct Credits: Decodable {
            let isEnabled: Bool?
            /// In cents, or the smallest unit that the currency has.
            let monthlyLimit, usedCredits: Double?
            let utilization: Double?
            let currency: String?
        }
        let limits: [Row]?
        let extraUsage: Credits?
    }

    private static func usage(_ answer: Answer, readAt: Date, _ now: Date) -> PlanUsage {
        func limit(_ kind: String) -> Limit? {
            answer.limits?.first { $0.kind == kind }.flatMap {
                current(used: $0.percent, resetsAt: $0.resetsAt.flatMap(date), now)
            }
        }
        var usage = PlanUsage(fiveHour: limit("session"), sevenDay: limit("weekly_all"), readAt: readAt)
        var months = Calendar(identifier: .gregorian)
        months.timeZone = .gmt
        if let credits = answer.extraUsage,
            // Not there until something is spent.
            let used = credits.usedCredits ?? credits.monthlyLimit.map({ _ in 0 }), used >= 0,
            // Turned off is also what they are when all is used.
            credits.isEnabled == true || (credits.utilization ?? 0) >= 100,
            months.isDate(readAt, equalTo: now, toGranularity: .month)
        {
            let currency = credits.currency ?? "USD"
            let style = NumberFormatter()
            style.numberStyle = .currency
            style.currencyCode = currency
            let unit = pow(10, Double(style.maximumFractionDigits))
            usage.spend = Spend(
                used: used / unit, limit: credits.monthlyLimit.map { $0 / unit }, currency: currency,
                usedPercentage: credits.monthlyLimit.map { $0 > 0 ? used / $0 * 100 : 100 }, period: .monthly,
                resetsAt: nil)
        }
        return usage
    }

    private static func current(used: Double?, resetsAt: Date?, _ now: Date) -> Limit? {
        guard let used, let resetsAt, (0...100).contains(used), resetsAt > now else { return nil }
        return Limit(usedPercentage: used, resetsAt: resetsAt)
    }

    private static func date(_ text: String) -> Date? {
        // With or without parts of a second, which don't matter here.
        let whole = text.replacingOccurrences(of: "\\.[0-9]+", with: "", options: .regularExpression)
        return try? Date(whole, strategy: .iso8601)
    }

    private static func decode<File: Decodable>(_ type: File.Type, _ url: URL) -> File? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(type, from: $0) }
    }
}

/// Why there are no limits to show.
enum MissingLimits {
    case notInstalled, signedOut, asking, none

    var text: String {
        switch self {
        case .notInstalled: return "Install Claude Code to see how much is left of your limits."
        case .signedOut: return "Sign in to Claude Code to see how much is left of your limits."
        case .asking: return "Asking Claude Code for your limits…"
        case .none:
            return
                "Claude Code gave no limits for this account. If it has one, type /usage in Claude Code in a terminal once."
        }
    }
}
