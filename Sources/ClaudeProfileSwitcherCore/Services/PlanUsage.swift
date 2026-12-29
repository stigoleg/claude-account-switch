import Foundation

/// How much of an account's limits is used. Only Claude Code asks for it, with
/// its own sign-in, and leaves the answer in the profile in up to three places:
/// the status line of the shared Claude setup, the report the app requests,
/// and Claude Code's own copy.
public struct PlanUsage: Equatable, Sendable {
    /// A part of the plan that starts over after a while.
    public struct Limit: Equatable, Sendable {
        public let usedPercentage: Double
        /// Not always told, such as before the first use.
        public let resetsAt: Date?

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
        /// Can't pay for anything now, whatever is left.
        public var isPaused = false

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
    /// place that knows about it.
    public static func read(cliDirectory: URL, now: Date = .now) -> PlanUsage? {
        let places = newestFirst(places(cliDirectory, now), now)
        var usage = PlanUsage(readAt: now)
        var knowsLimits = false
        var knowsSpend = false
        for place in places {
            let newer = usage
            if !knowsLimits {
                usage.fiveHour = usage.fiveHour ?? place.usage.fiveHour
                usage.sevenDay = usage.sevenDay ?? place.usage.sevenDay
            }
            if !knowsSpend { usage.spend = usage.spend ?? place.usage.spend }
            if usage != newer { usage.readAt = place.usage.readAt }
            knowsLimits = knowsLimits || place.knowsLimits
            knowsSpend = knowsSpend || place.knowsSpend
        }
        return usage.isEmpty ? nil : usage
    }

    struct Account: Equatable, Sendable {
        let id: String
        let isUsageBasedEnterprise: Bool
    }

    /// Whose limits they are. Nil without a Claude account, as with an API key.
    static func account(cliDirectory: URL) -> Account? {
        guard let claude = claudeFile(cliDirectory), let id = claude.account, let account = claude.oauthAccount?.value
        else { return nil }
        let byUse =
            account.seatTier.map { $0 == "enterprise_usage_based" }
            ?? (account.organizationType == "claude_enterprise" && claude.copy?.utilization.limits?.isEmpty != false)
        return Account(id: id, isUsageBasedEnterprise: byUse)
    }

    /// Without a report, what the same account had stays.
    @discardableResult
    static func save(report output: Data, cliDirectory: URL, now: Date = .now) -> Bool {
        let answer = output.split(separator: UInt8(ascii: "\n")).lazy.compactMap { line -> [String: Any]? in
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
            var report = message["usage_report"] as? [String: Any]
            if message["type"] as? String == "control_response" {
                guard let reply = message["response"] as? [String: Any], reply["request_id"] as? String == "usage",
                    reply["subtype"] as? String == "success"
                else { return nil }
                report = reply["response"] as? [String: Any]
            }
            // Both are null when the server didn't answer.
            guard let limits = report?["rate_limits"] as? [String: Any],
                limits["limits"] is [Any] || limits["extra_usage"] is [String: Any]
            else { return nil }
            return limits.filter { $0.key == "limits" || $0.key == "extra_usage" }
        }.first
        let claude = claudeFile(cliDirectory)
        let reportFile = cliDirectory.appendingPathComponent(reportFilename)
        let last = decode(ReportFile.self, reportFile)
        var file: [String: Any] = ["read_at": now.timeIntervalSince1970]
        file["account"] = claude?.account
        file["answer"] = answer
        if let last {
            if let claude, last.account != claude.account {
                if statusLine(cliDirectory, claude, last) == nil { forget(cliDirectory: cliDirectory) }
            } else if answer == nil, last.answer != nil, let data = try? Data(contentsOf: reportFile),
                let kept = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                file = kept
            }
        }
        if let data = try? Data(contentsOf: cliDirectory.appendingPathComponent(filename)),
            let statusLine = decode(StatusLineFile.self, data),
            let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            file["status_line"] = raw["rate_limits"]
            // When these were new, as far as that is known.
            let repeats = last?.statusLine.flatMap {
                statusLine.rateLimits.hasNothingNew(since: $0) ? last?.statusLineReadAt : nil
            }
            file["status_line_read_at"] = min(statusLine.readAt, repeats ?? .infinity)
        }
        // Claude Code doesn't ask the server every time, but repeats its copy.
        if let answer, let data = try? JSONSerialization.data(withJSONObject: answer),
            let told = decode(Answer.self, data), let copy = claude?.copy
        {
            // Compared as they were then, because one that was reset since is left out.
            let then = Date(timeIntervalSince1970: copy.fetchedAtMs / 1000)
            if place(told, readAt: then, then).usage == place(copy.utilization, readAt: then, then).usage {
                file["read_at"] = min(now, then).timeIntervalSince1970
            }
        }
        try? JSONSerialization.data(withJSONObject: file)
            .write(to: reportFile, options: .atomic)
        return answer != nil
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

    private struct Place {
        var usage: PlanUsage
        /// Then what it leaves out is not there, rather than not told.
        var knowsLimits = false
        var knowsSpend = false
    }

    private static func places(_ folder: URL, _ now: Date) -> [Place] {
        let claude = claudeFile(folder)
        var places: [Place] = []
        if let copy = claude?.copy {
            places.append(place(copy.utilization, readAt: Date(timeIntervalSince1970: copy.fetchedAtMs / 1000), now))
        }
        let report = decode(ReportFile.self, folder.appendingPathComponent(reportFilename))
        if let report, let answer = report.answer, claude == nil || report.account == claude?.account {
            places.append(place(answer, readAt: Date(timeIntervalSince1970: report.readAt), now))
        }
        guard var statusLine = statusLine(folder, claude, report) else { return places }
        let told = newestFirst(places, now).map(\.usage)
        // It repeats old numbers with a new time while a session is idle.
        if let before = report?.statusLine, let readAt = report?.statusLineReadAt {
            var old = StatusLineFile(readAt: min(readAt, statusLine.readAt), rateLimits: .init())
            for limit in StatusLineFile.Limits.all
            where statusLine.rateLimits[keyPath: limit] == before[keyPath: limit] {
                old.rateLimits[keyPath: limit] = before[keyPath: limit]
                statusLine.rateLimits[keyPath: limit] = nil
            }
            places.append(place(old, now, told: told))
        }
        places.append(place(statusLine, now, told: told))
        return places
    }

    /// One from the future is from before the clock was corrected.
    private static func newestFirst(_ places: [Place], _ now: Date) -> [Place] {
        places.filter { $0.usage.readAt < now.addingTimeInterval(300) }.sorted { $0.usage.readAt > $1.usage.readAt }
    }

    /// Nil when it can be about someone who was signed in before. It doesn't say
    /// who it is for, but only a company's gateway has such a spend limit.
    private static func statusLine(_ folder: URL, _ claude: ClaudeFile?, _ last: ReportFile?) -> StatusLineFile? {
        guard let file = decode(StatusLineFile.self, folder.appendingPathComponent(filename)) else { return nil }
        guard let last, let claude, last.account != claude.account else { return file }
        let limits = file.rateLimits
        let isOfGateway = limits.spendLimit != nil && limits.fiveHour == nil && limits.sevenDay == nil
        return claude.account == nil && isOfGateway ? file : nil
    }

    private struct StatusLineFile: Decodable {
        struct Window: Decodable, Equatable {
            let usedPercentage, resetsAt, usedUsd, limitUsd: Double?
            let period: String?
        }
        struct Limits: Decodable, Equatable {
            var fiveHour, sevenDay, spendLimit: Window?

            static var all: [WritableKeyPath<Self, Window?>] { [\.fiveHour, \.sevenDay, \.spendLimit] }
            /// One that was reset is left out, which is nothing new either.
            func hasNothingNew(since old: Self) -> Bool {
                Self.all.allSatisfy { self[keyPath: $0] == nil || self[keyPath: $0] == old[keyPath: $0] }
            }
        }
        var readAt: Double
        var rateLimits: Limits
    }

    private struct ReportFile: Decodable {
        let readAt: Double
        let account: String?
        /// Nil when Claude Code has none to give for this account.
        let answer: Answer?
        /// What the status line had saved by then.
        let statusLine: StatusLineFile.Limits?
        let statusLineReadAt: Double?
    }

    /// Not documented, so any part may be gone or different one day.
    private struct ClaudeFile: Decodable {
        struct Account: Decodable {
            let accountUuid: String
            let organizationUuid: String?
            let organizationType, seatTier: String?
        }
        struct Copy: Decodable {
            let fetchedAtMs: Double
            let accountUuid: String
            let utilization: Answer
        }
        struct Maybe<Part: Decodable>: Decodable {
            let value: Part?
            init(from decoder: Decoder) { value = try? Part(from: decoder) }
        }
        let oauthAccount: Maybe<Account>?
        let cachedUsageUtilization: Maybe<Copy>?

        /// One person can have a plan of their own and a seat at work.
        var account: String? {
            (oauthAccount?.value).map {
                [$0.accountUuid, $0.organizationUuid].compactMap { $0 }.joined(separator: "/")
            }
        }
        /// Someone else may have signed in since.
        var copy: Copy? {
            cachedUsageUtilization?.value.flatMap { $0.accountUuid == oauthAccount?.value?.accountUuid ? $0 : nil }
        }
    }

    /// What the server tells Claude Code, the same in the report and the copy.
    private struct Answer: Decodable {
        struct Row: Decodable {
            let kind: String?
            let percent: Double?
            let resetsAt: String?
        }
        struct Credits: Decodable {
            let isEnabled, userDisabled: Bool?
            /// In cents, or the smallest unit that the currency has.
            let monthlyLimit, usedCredits: Double?
            let decimalPlaces: Int?
            let utilization: Double?
            let currency: String?
        }
        let limits: [Row]?
        let extraUsage: Credits?
    }

    private static func claudeFile(_ folder: URL) -> ClaudeFile? {
        decode(ClaudeFile.self, folder.appendingPathComponent(".claude.json"))
    }

    /// `told` is what Claude Code answered, the newest first.
    private static func place(_ file: StatusLineFile, _ now: Date, told: [PlanUsage]) -> Place {
        let readAt = Date(timeIntervalSince1970: file.readAt)
        func limit(_ window: StatusLineFile.Window?, _ hours: Double, _ told: Limit?) -> Limit? {
            let limit = current(
                used: window?.usedPercentage, resetsAt: window?.resetsAt.map(Date.init(timeIntervalSince1970:)),
                hours: hours, readAt, now)
            // Until it is reset it only goes up, so a session that was idle has
            // an old one when it is lower. Less than one is only rounding.
            if let limit, let told, let resets = limit.resetsAt, let toldResets = told.resetsAt,
                abs(resets.timeIntervalSince(toldResets)) < 60, limit.usedPercentage + 1 <= told.usedPercentage
            {
                return nil
            }
            return limit
        }
        var usage = PlanUsage(
            fiveHour: limit(file.rateLimits.fiveHour, 5, told.lazy.compactMap(\.fiveHour).first),
            sevenDay: limit(file.rateLimits.sevenDay, 7 * 24, told.lazy.compactMap(\.sevenDay).first),
            readAt: readAt)
        // Of a company's own gateway.
        if let spend = file.rateLimits.spendLimit, let used = spend.usedPercentage, used >= 0,
            let resets = spend.resetsAt, resets > now.timeIntervalSince1970
        {
            usage.spend = Spend(
                used: spend.usedUsd, limit: spend.limitUsd, currency: "USD", usedPercentage: used,
                period: spend.period.flatMap(Spend.Period.init), resetsAt: Date(timeIntervalSince1970: resets))
        }
        return Place(usage: usage)
    }

    private static func place(_ answer: Answer, readAt: Date, _ now: Date) -> Place {
        func limit(_ kind: String, _ hours: Double) -> Limit? {
            answer.limits?.first { $0.kind == kind }.flatMap {
                current(used: $0.percent, resetsAt: $0.resetsAt.flatMap(date), hours: hours, readAt, now)
            }
        }
        var usage = PlanUsage(
            fiveHour: limit("session", 5), sevenDay: limit("weekly_all", 7 * 24), readAt: readAt)
        var months = Calendar(identifier: .gregorian)
        months.timeZone = .gmt
        if let credits = answer.extraUsage,
            // Not there until something is spent.
            let used = credits.usedCredits ?? credits.monthlyLimit.map({ _ in 0 }), used >= 0,
            months.isDate(readAt, equalTo: now, toGranularity: .month)
        {
            let isOn = credits.isEnabled == true
            let isUsedUp = (credits.utilization ?? 0) >= 100
            // All that such an account has, so say it also when it can't pay now.
            let paysByUse = answer.limits?.contains { ["session", "weekly_all"].contains($0.kind) } == false
            if isOn || isUsedUp || paysByUse && credits.userDisabled != true && credits.monthlyLimit != nil {
                let currency = credits.currency ?? "USD"
                let unit = pow(10, Double(credits.decimalPlaces ?? (wholeCurrencies.contains(currency) ? 0 : 2)))
                usage.spend = Spend(
                    used: used / unit, limit: credits.monthlyLimit.map { $0 / unit }, currency: currency,
                    usedPercentage: credits.monthlyLimit.map { $0 > 0 ? used / $0 * 100 : 100 }, period: .monthly,
                    resetsAt: nil, isPaused: !isOn && !isUsedUp)
            }
        }
        return Place(usage: usage, knowsLimits: answer.limits != nil, knowsSpend: answer.extraUsage != nil)
    }

    /// Those without a smaller unit in ISO 4217. macOS says it also of some
    /// others, whose smaller unit is only out of use.
    private static let wholeCurrencies: Set = [
        "BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF", "UGX", "VND", "VUV", "XAF", "XOF", "XPF",
    ]

    private static func current(
        used: Double?, resetsAt: Date?, hours: Double, _ readAt: Date, _ now: Date
    ) -> Limit? {
        guard let used, used >= 0, resetsAt ?? readAt.addingTimeInterval(hours * 3600) > now else { return nil }
        return Limit(usedPercentage: min(used, 100), resetsAt: resetsAt)
    }

    private static func date(_ text: String) -> Date? {
        // With or without parts of a second, which don't matter here.
        let whole = text.replacingOccurrences(of: "\\.[0-9]+", with: "", options: .regularExpression)
        return try? Date(whole, strategy: .iso8601)
    }

    private static func decode<File: Decodable>(_ type: File.Type, _ url: URL) -> File? {
        (try? Data(contentsOf: url)).flatMap { decode(type, $0) }
    }

    private static func decode<File: Decodable>(_ type: File.Type, _ data: Data) -> File? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(type, from: data)
    }
}

/// Why there are no limits to show.
enum MissingLimits {
    case notInstalled, signedOut, asking, failed, none

    var text: String {
        switch self {
        case .notInstalled: return "Install Claude Code to see how much is left of your limits."
        case .signedOut: return "Sign in to Claude Code to see how much is left of your limits."
        case .asking: return "Asking Claude Code for your limits…"
        case .failed:
            return
                "Claude Code didn’t answer. The app tries again in a few minutes. If this stays, update Claude Code."
        case .none:
            return
                "Claude Code gave no limits for this account. If it has one, type /usage in Claude Code in a terminal once."
        }
    }
}
