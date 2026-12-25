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
        // One from the future is from before the clock was corrected.
        let places = places(cliDirectory, now).filter { $0.usage.readAt < now.addingTimeInterval(300) }
            .sorted { $0.usage.readAt > $1.usage.readAt }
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

    /// Whose limits they are. Nil without a Claude account, as with an API key.
    static func account(cliDirectory: URL) -> String? { claudeFile(cliDirectory)?.account }

    /// `output` is what Claude Code printed for `/usage`. Without a report in it,
    /// what the same account had stays.
    static func save(report output: Data, cliDirectory: URL, now: Date = .now) {
        let answer = output.split(separator: UInt8(ascii: "\n")).lazy.compactMap { line -> Any? in
            let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
            let limits = (message?["usage_report"] as? [String: Any])?["rate_limits"]
            return limits.flatMap { JSONSerialization.isValidJSONObject($0) ? $0 : nil }
        }.first
        let claude = claudeFile(cliDirectory)
        let last = decode(ReportFile.self, cliDirectory.appendingPathComponent(reportFilename))
        if let last {
            if let claude, last.account != claude.account {
                forget(cliDirectory: cliDirectory)
            } else if answer == nil, last.answer != nil {
                return
            }
        }
        var file: [String: Any] = ["read_at": now.timeIntervalSince1970]
        file["account"] = claude?.account
        file["answer"] = answer
        if let data = try? Data(contentsOf: cliDirectory.appendingPathComponent(filename)),
            let statusLine = decode(StatusLineFile.self, data),
            let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            file["status_line"] = raw["rate_limits"]
            // When these were new, as far as that is known.
            let repeats = last?.statusLine == statusLine.rateLimits ? last?.statusLineReadAt : nil
            file["status_line_read_at"] = min(statusLine.readAt, repeats ?? .infinity)
        }
        // When the server doesn't answer, Claude Code repeats what it had.
        if let answer, let data = try? JSONSerialization.data(withJSONObject: answer),
            let told = decode(Answer.self, data).map({ place($0, readAt: now, now).usage }), let copy = claude?.copy,
            told == place(copy.utilization, readAt: now, now).usage,
            // Unused limits are always the same.
            told.spend != nil || told.fiveHour?.resetsAt != nil || told.sevenDay?.resetsAt != nil
        {
            file["read_at"] = min(now.timeIntervalSince1970, copy.fetchedAtMs / 1000)
        }
        try? JSONSerialization.data(withJSONObject: file)
            .write(to: cliDirectory.appendingPathComponent(reportFilename), options: .atomic)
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
        // Someone else signed in since. The status line doesn't say who it is for.
        if let report, let claude, report.account != claude.account { return places }
        if let answer = report?.answer {
            places.append(place(answer, readAt: Date(timeIntervalSince1970: report?.readAt ?? 0), now))
        }
        guard var statusLine = decode(StatusLineFile.self, folder.appendingPathComponent(filename)) else {
            return places
        }
        // It repeats old numbers with a new time while a session is idle.
        if let before = report?.statusLine, let readAt = report?.statusLineReadAt {
            var old = StatusLineFile(readAt: min(readAt, statusLine.readAt), rateLimits: .init())
            for limit in [\StatusLineFile.Limits.fiveHour, \.sevenDay, \.spendLimit]
            where statusLine.rateLimits[keyPath: limit] == before[keyPath: limit] {
                old.rateLimits[keyPath: limit] = before[keyPath: limit]
                statusLine.rateLimits[keyPath: limit] = nil
            }
            places.append(place(old, now))
        }
        places.append(place(statusLine, now))
        return places
    }

    private struct StatusLineFile: Decodable {
        struct Window: Decodable, Equatable {
            let usedPercentage, resetsAt, usedUsd, limitUsd: Double?
            let period: String?
        }
        struct Limits: Decodable, Equatable { var fiveHour, sevenDay, spendLimit: Window? }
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

    private static func place(_ file: StatusLineFile, _ now: Date) -> Place {
        let readAt = Date(timeIntervalSince1970: file.readAt)
        func limit(_ window: StatusLineFile.Window?, _ hours: Double) -> Limit? {
            current(
                used: window?.usedPercentage, resetsAt: window?.resetsAt.map(Date.init(timeIntervalSince1970:)),
                hours: hours, readAt, now)
        }
        var usage = PlanUsage(
            fiveHour: limit(file.rateLimits.fiveHour, 5), sevenDay: limit(file.rateLimits.sevenDay, 7 * 24),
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
