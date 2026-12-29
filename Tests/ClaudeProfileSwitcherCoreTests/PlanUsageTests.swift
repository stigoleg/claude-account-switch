import XCTest

@testable import ClaudeProfileSwitcherCore

final class PlanUsageTests: XCTestCase {
    /// December 15, 2026 at 12:38 UTC.
    private let now = Date(timeIntervalSince1970: 1_797_338_296)

    private func money(_ amount: Double, _ currency: String = "USD") -> String {
        amount.formatted(.currency(code: currency))
    }

    private func write(_ text: String, _ name: String, _ folder: URL) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    /// Claude Code's own copy, as it is for an Enterprise account that pays by use.
    private func enterprise(
        _ credits: String, account: String = "a", limits: String = "[]", at date: Date? = nil
    ) -> String {
        """
        {"numStartups":36,"oauthAccount":{"accountUuid":"a","organizationType":"claude_enterprise"},
        "cachedUsageUtilization":{"fetchedAtMs":\((date ?? now).timeIntervalSince1970 * 1000),"accountUuid":"\(account)",
        "utilization":{"five_hour":null,"seven_day":null,"extra_usage":\(credits),"limits":\(limits),
        "meter":{"show_from":70},"member_dashboard_available":true}}}
        """
    }

    func testEnterpriseAccountShowsItsSpendLimit() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        try write(
            enterprise(
                #"{"is_enabled":true,"monthly_limit":40000,"used_credits":12345,"utilization":30.86,"currency":"USD","#
                    + #""decimal_places":2,"disabled_reason":null}"#),
            ".claude.json", folder)
        let usage = try XCTUnwrap(PlanUsage.read(cliDirectory: folder, now: now))
        XCTAssertFalse(usage.hasPlanLimits)
        let spend = try XCTUnwrap(usage.spend)
        XCTAssertEqual(spend.usedText, "\(money(123.45)) used")
        XCTAssertEqual(spend.leftText, "\(money(276.55)) left")
        XCTAssertEqual(spend.limitText, money(400))
        XCTAssertEqual(try XCTUnwrap(usage.rings.first ?? nil), 0.308625, accuracy: 0.000001)
        XCTAssertEqual(usage.rings.count, 1)
        XCTAssertEqual(usage.summary(now: now), "\(money(276.55)) left this month (\(PlanUsage.time(now, now: now)))")

        // Next month starts from zero, which only Claude Code can tell.
        XCTAssertNil(PlanUsage.read(cliDirectory: folder, now: now.addingTimeInterval(17 * 86_400)))
    }

    func testEnterpriseRefreshKeepsTheLastBalanceAndTimeWhenClaudeCodeCannotAnswer() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        try write(enterprise("null"), ".claude.json", folder)
        XCTAssertEqual(PlanUsage.account(cliDirectory: folder)?.isUsageBasedEnterprise, true)
        func response(_ limits: String, id: String = "usage", subtype: String = "success") -> Data {
            Data(
                """
                {"type":"control_response","response":{"subtype":"\(subtype)","request_id":"\(id)",\
                "response":{"rate_limits":\(limits)}}}
                """.utf8)
        }
        let limits = #"{"extra_usage":{"is_enabled":true,"monthly_limit":50000,"used_credits":12345},"meter":{}}"#
        XCTAssertTrue(PlanUsage.save(report: response(limits), cliDirectory: folder, now: now))
        let saved = try String(contentsOf: folder.appendingPathComponent(PlanUsage.reportFilename), encoding: .utf8)
        XCTAssertFalse(saved.contains("meter"))
        let later = now.addingTimeInterval(120)
        for failed in [response("null"), response(limits, id: "other"), response(limits, subtype: "error")] {
            XCTAssertFalse(PlanUsage.save(report: failed, cliDirectory: folder, now: later))
            let usage = try XCTUnwrap(PlanUsage.read(cliDirectory: folder, now: later))
            XCTAssertEqual(usage.spend?.used, 123.45)
            XCTAssertEqual(usage.readAt, now)
        }
    }

    func testSpendInOtherSituations() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        func spend(_ credits: String, account: String = "a") throws -> PlanUsage.Spend? {
            try write(enterprise(credits, account: account), ".claude.json", folder)
            return PlanUsage.read(cliDirectory: folder, now: now)?.spend
        }
        let none = try XCTUnwrap(
            try spend(#"{"is_enabled":true,"monthly_limit":null,"used_credits":4120,"utilization":null}"#))
        XCTAssertEqual(none.usedText, "\(money(41.2)) used")
        XCTAssertNil(none.leftText, "having no limit of your own is not the same as unlimited")
        XCTAssertNil(none.usedPercentage)

        let unspent = try spend(#"{"is_enabled":true,"monthly_limit":5000,"used_credits":null}"#)
        XCTAssertEqual(unspent?.leftText, "\(money(50)) left")
        let over = try spend(#"{"is_enabled":false,"monthly_limit":5000,"used_credits":5100,"utilization":100}"#)
        XCTAssertEqual(over?.leftText, "\(money(0)) left", "turned off, because all is used")
        XCTAssertEqual(over?.usedPercentage, 102)
        let zero = try spend(#"{"is_enabled":true,"monthly_limit":0,"used_credits":0}"#)
        XCTAssertEqual(zero?.usedPercentage, 100)
        // Yen have no smaller unit.
        let yen = try spend(#"{"is_enabled":true,"monthly_limit":5000,"used_credits":1200,"currency":"JPY"}"#)
        XCTAssertEqual(yen?.leftText, "\(money(3800, "JPY")) left")

        XCTAssertEqual(none.isPaused, false)
        let paused = try spend(#"{"is_enabled":false,"monthly_limit":5000,"used_credits":10,"utilization":0.2}"#)
        XCTAssertEqual(paused?.isPaused, true, "the organization ran out, and it is all that this account has")
        XCTAssertEqual(paused?.leftText, "\(money(49.9)) left")
        XCTAssertNil(
            try spend(#"{"is_enabled":false,"monthly_limit":5000,"used_credits":10,"user_disabled":true}"#))
        let forints = try spend(
            #"{"is_enabled":true,"monthly_limit":500000,"used_credits":0,"currency":"HUF","decimal_places":2}"#)
        XCTAssertEqual(forints?.limit, 5000)
        let untold = try spend(#"{"is_enabled":true,"monthly_limit":500000,"used_credits":0,"currency":"HUF"}"#)
        XCTAssertEqual(untold?.limit, 5000, "macOS says that forints have no smaller unit")
        XCTAssertNil(try spend(#"{"is_enabled":false,"monthly_limit":null,"used_credits":null}"#))
        XCTAssertNil(try spend("null"))
        XCTAssertNil(try spend(#"{"is_enabled":true,"monthly_limit":5000,"used_credits":1}"#, account: "b"))
    }

    func testAnswerFromClaudeCodeIsSavedAndRead() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let output = """
            {"type":"system","subtype":"init"}
            {"type":"assistant","message":{"content":[{"type":"text","text":"47% used"}]},"usage_report":{"session":\
            {"total_cost_usd":0},"rate_limits":{"limits":[{"kind":"session","group":"session","percent":12,"resets_at":\
            "2026-12-15T15:00:00.447740+00:00","scope":null},{"kind":"weekly_all","percent":47,"resets_at":\
            "2026-12-31T22:00:00+00:00"},{"kind":"weekly_scoped","percent":2,"resets_at":"2026-12-31T22:00:00+00:00"}],\
            "extra_usage":{"is_enabled":false,"monthly_limit":null,"used_credits":null}}}}
            {"type":"result","subtype":"success"}
            """
        PlanUsage.save(report: Data(output.utf8), cliDirectory: folder, now: now)
        let usage = try XCTUnwrap(PlanUsage.read(cliDirectory: folder, now: now))
        XCTAssertEqual(usage.fiveHour?.leftText, "88% left")
        XCTAssertEqual(usage.fiveHour?.resetsAt, Date(timeIntervalSince1970: 1_797_346_800))
        XCTAssertEqual(usage.sevenDay?.usedText, "47% used")
        XCTAssertNil(usage.spend)
        XCTAssertEqual(usage.rings, [0.12, 0.47])
        XCTAssertEqual(usage.readAt, now)

        // An answer without a report, as for an API key, leaves the last one.
        for text in ["", "nonsense", #"{"type":"assistant"}"#, #"{"usage_report":{"rate_limits":null}}"#] {
            PlanUsage.save(report: Data(text.utf8), cliDirectory: folder, now: now.addingTimeInterval(60))
            XCTAssertEqual(PlanUsage.read(cliDirectory: folder, now: now), usage, text)
        }
        PlanUsage.forget(cliDirectory: folder)
        XCTAssertNil(PlanUsage.read(cliDirectory: folder, now: now))
    }

    func testEachNumberComesFromTheNewestPlaceThatHasIt() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let resets = now.timeIntervalSince1970 + 5000
        let iso = Date(timeIntervalSince1970: resets).formatted(.iso8601)
        try write(
            enterprise(
                #"{"is_enabled":true,"monthly_limit":1000,"used_credits":500}"#,
                limits: #"[{"kind":"session","percent":1,"resets_at":"\#(iso)"}]"#, at: now.addingTimeInterval(-900)),
            ".claude.json", folder)
        PlanUsage.save(
            report: Data(
                #"{"usage_report":{"rate_limits":{"limits":[{"kind":"session","percent":2,"resets_at":"\#(iso)"}]}}}"#
                    .utf8), cliDirectory: folder, now: now.addingTimeInterval(-600))
        // Some accounts only get the weekly one.
        try write(
            #"{"read_at":\#(now.timeIntervalSince1970),"rate_limits":{"seven_day":{"used_percentage":41,"resets_at":\#(resets)}}}"#,
            PlanUsage.filename, folder)
        let usage = try XCTUnwrap(PlanUsage.read(cliDirectory: folder, now: now))
        XCTAssertEqual(usage.sevenDay?.usedPercentage, 41)
        XCTAssertEqual(usage.fiveHour?.usedPercentage, 2)
        XCTAssertEqual(usage.spend?.usedPercentage, 50)
        XCTAssertEqual(usage.readAt, now.addingTimeInterval(-900), "never says that a number is newer than it is")
        XCTAssertEqual(usage.rings.count, 2, "the plan's own limits come first")
    }

    private func report(_ limits: String, _ more: String = "") -> Data {
        Data(#"{"usage_report":{"rate_limits":{"limits":\#(limits)\#(more)}}}"#.utf8)
    }

    private func session(_ percent: Int, resets: String? = nil) -> String {
        let time = resets.map { "\"\($0)\"" } ?? "null"
        return #"{"kind":"session","percent":\#(percent),"resets_at":\#(time)}"#
    }

    private func statusLine(_ percent: Double, at date: Date, in folder: URL) throws {
        try write(
            #"{"read_at":\#(date.timeIntervalSince1970),"rate_limits":{"five_hour":{"used_percentage":\#(percent),"#
                + #""resets_at":\#(now.timeIntervalSince1970 + 5000)}}}"#, PlanUsage.filename, folder)
    }

    func testUnusedLimitsWithoutAResetTime() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let rows = "[\(session(0)),{\"kind\":\"weekly_all\",\"percent\":0,\"resets_at\":null}]"
        PlanUsage.save(report: report(rows), cliDirectory: folder, now: now)
        let usage = try XCTUnwrap(PlanUsage.read(cliDirectory: folder, now: now))
        XCTAssertEqual(usage.rings, [0, 0])
        XCTAssertEqual(usage.fiveHour?.leftText, "100% left")
        XCTAssertNil(usage.fiveHour?.resetsAt)
        let later = try XCTUnwrap(PlanUsage.read(cliDirectory: folder, now: now.addingTimeInterval(6 * 3600)))
        XCTAssertEqual(later.rings, [nil, 0], "much can happen in five hours")
    }

    func testStatusLineThatRepeatsOldNumbersIsNotNewer() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        func used() -> Double? { PlanUsage.read(cliDirectory: folder, now: now)?.fiveHour?.usedPercentage }
        try statusLine(20.5, at: now.addingTimeInterval(-900), in: folder)
        let resets = now.addingTimeInterval(5000).formatted(.iso8601)
        PlanUsage.save(
            report: report("[\(session(60, resets: resets))]"), cliDirectory: folder, now: now.addingTimeInterval(-60))
        XCTAssertEqual(used(), 60)
        // An idle session redraws its status line, with a new time.
        try statusLine(20.5, at: now, in: folder)
        XCTAssertEqual(used(), 60)
        try statusLine(62, at: now, in: folder)
        XCTAssertEqual(used(), 62)
        try statusLine(101, at: now, in: folder)
        XCTAssertEqual(used(), 100, "older versions of Claude Code can say more than 100")
    }

    func testNumbersOfAnotherAccountAreNotShown() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        func signIn(_ account: String) throws {
            try write(#"{"oauthAccount":{"accountUuid":"\#(account)"}}"#, ".claude.json", folder)
        }
        try signIn("max")
        try statusLine(90, at: now, in: folder)
        PlanUsage.save(report: report("[\(session(91))]"), cliDirectory: folder, now: now)
        XCTAssertEqual(PlanUsage.read(cliDirectory: folder, now: now)?.fiveHour?.usedPercentage, 91)

        // `/login` in a terminal, which the app is not told about.
        try write(
            enterprise(#"{"is_enabled":true,"monthly_limit":40000,"used_credits":39000}"#), ".claude.json", folder)
        let usage = try XCTUnwrap(PlanUsage.read(cliDirectory: folder, now: now))
        XCTAssertFalse(usage.hasPlanLimits)
        XCTAssertEqual(usage.rings, [0.975])
        // Even without a report, it is known now who was asked.
        PlanUsage.save(report: Data(), cliDirectory: folder, now: now)
        XCTAssertFalse(try XCTUnwrap(PlanUsage.read(cliDirectory: folder, now: now)).hasPlanLimits)
        try statusLine(5, at: now, in: folder)
        try signIn("a third")
        XCTAssertNil(PlanUsage.read(cliDirectory: folder, now: now))

        // Signed out in a terminal, and then in with an API key or through a gateway.
        try signIn("max")
        try statusLine(90, at: now, in: folder)
        PlanUsage.save(report: report("[\(session(91))]"), cliDirectory: folder, now: now)
        try write(#"{"numStartups":3}"#, ".claude.json", folder)
        XCTAssertNil(PlanUsage.read(cliDirectory: folder, now: now))
        PlanUsage.save(report: Data(), cliDirectory: folder, now: now)
        XCTAssertNil(PlanUsage.read(cliDirectory: folder, now: now))
        // Half a file says nothing about who it is.
        try signIn("max")
        PlanUsage.save(report: report("[\(session(91))]"), cliDirectory: folder, now: now)
        try write(#"{"numSta"#, ".claude.json", folder)
        XCTAssertEqual(PlanUsage.read(cliDirectory: folder, now: now)?.fiveHour?.usedPercentage, 91)

        // The same person, with a plan of their own and a seat at work.
        func signIn(to organization: String) throws {
            try write(
                #"{"oauthAccount":{"accountUuid":"a","organizationUuid":"\#(organization)"}}"#, ".claude.json", folder)
        }
        try signIn(to: "own")
        PlanUsage.save(report: report("[\(session(91))]"), cliDirectory: folder, now: now)
        XCTAssertNotNil(PlanUsage.read(cliDirectory: folder, now: now))
        try signIn(to: "work")
        XCTAssertNil(PlanUsage.read(cliDirectory: folder, now: now))

        // Claude Code's file can look different one day.
        try write(#"{"oauthAccount":{"accountUuid":"b"},"cachedUsageUtilization":[1]}"#, ".claude.json", folder)
        PlanUsage.save(report: report("[\(session(7))]"), cliDirectory: folder, now: now)
        XCTAssertEqual(PlanUsage.read(cliDirectory: folder, now: now)?.fiveHour?.usedPercentage, 7)
    }

    func testFullAnswerOverrulesOlderOnes() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        try write(
            enterprise(
                #"{"is_enabled":true,"monthly_limit":40000,"used_credits":39000}"#, limits: "[\(session(90))]",
                at: now.addingTimeInterval(-900)), ".claude.json", folder)
        XCTAssertEqual(PlanUsage.read(cliDirectory: folder, now: now)?.rings, [0.9, nil])
        PlanUsage.save(
            report: report("[]", #","extra_usage":{"is_enabled":false,"monthly_limit":null,"used_credits":null}"#),
            cliDirectory: folder, now: now)
        XCTAssertNil(
            PlanUsage.read(cliDirectory: folder, now: now), "there are none now, which is not the same as unknown")

        // One that has been reset since is not the same as none either.
        try write(
            enterprise(
                "null", limits: "[\(session(90, resets: "2026-12-15T12:30:00Z"))]", at: now.addingTimeInterval(-900)),
            ".claude.json", folder)
        try statusLine(30, at: now.addingTimeInterval(-300), in: folder)
        PlanUsage.save(report: report("[]"), cliDirectory: folder, now: now)
        XCTAssertNil(PlanUsage.read(cliDirectory: folder, now: now))
    }

    func testOldAnswerIsNotCalledNew() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let before = now.addingTimeInterval(-3000)
        let credits = #"{"is_enabled":true,"monthly_limit":40000,"used_credits":39000}"#
        try write(enterprise(credits, limits: "[\(session(40))]", at: before), ".claude.json", folder)
        // Claude Code repeats what it had when the server doesn't answer.
        PlanUsage.save(
            report: report("[\(session(40))]", ",\"extra_usage\":\(credits)"), cliDirectory: folder, now: now)
        XCTAssertEqual(PlanUsage.read(cliDirectory: folder, now: now)?.readAt, before)
        // The status line can have newer ones.
        try statusLine(85, at: now.addingTimeInterval(-60), in: folder)
        PlanUsage.save(
            report: report("[\(session(40, resets: "2026-12-15T15:00:00Z"))]"), cliDirectory: folder,
            now: now.addingTimeInterval(-600))
        try write(
            enterprise("null", limits: "[\(session(40, resets: "2026-12-15T15:00:00Z"))]", at: before), ".claude.json",
            folder)
        PlanUsage.save(
            report: report("[\(session(40, resets: "2026-12-15T15:00:00Z"))]"), cliDirectory: folder, now: now)
        let usage = try XCTUnwrap(PlanUsage.read(cliDirectory: folder, now: now))
        XCTAssertEqual(usage.fiveHour?.usedPercentage, 85)
        XCTAssertEqual(usage.readAt, now.addingTimeInterval(-60))

        // Also when nothing was used by then.
        try write(
            enterprise("null", limits: "[\(session(0))]", at: now.addingTimeInterval(-50)), ".claude.json", folder)
        try statusLine(35, at: now.addingTimeInterval(-10), in: folder)
        PlanUsage.save(report: report("[\(session(0))]"), cliDirectory: folder, now: now)
        XCTAssertEqual(PlanUsage.read(cliDirectory: folder, now: now)?.fiveHour?.usedPercentage, 35)
        // From before the clock was corrected.
        try statusLine(70, at: now.addingTimeInterval(86_400), in: folder)
        XCTAssertEqual(PlanUsage.read(cliDirectory: folder, now: now)?.fiveHour?.usedPercentage, 0)
    }

    /// Claude Code leaves out a limit that was reset, and draws the status line
    /// again with what an idle session still has.
    func testRepeatedWeeklyLimitIsNotNewWhenTheOtherOneIsGone() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let week = now.timeIntervalSince1970 + 300_000
        func draw(_ fiveHour: String, weekly: Double = 41, resets: Double? = nil, at date: Date) throws {
            try write(
                #"{"read_at":\#(date.timeIntervalSince1970),"rate_limits":{\#(fiveHour)"seven_day":{"used_percentage":"#
                    + #"\#(weekly),"resets_at":\#(resets ?? week)}}}"#, PlanUsage.filename, folder)
        }
        func weekly() -> Double? { PlanUsage.read(cliDirectory: folder, now: now)?.sevenDay?.usedPercentage }
        try draw(
            #""five_hour":{"used_percentage":20,"resets_at":\#(now.timeIntervalSince1970 - 30)},"#,
            at: now.addingTimeInterval(-9000))
        let resets = Date(timeIntervalSince1970: week).formatted(.iso8601)
        PlanUsage.save(
            report: report(#"[{"kind":"weekly_all","percent":70,"resets_at":"\#(resets)"}]"#), cliDirectory: folder,
            now: now.addingTimeInterval(-120))
        try draw("", at: now)
        XCTAssertEqual(weekly(), 70)

        // Another session was the last to save, so the idle one's was not known.
        try draw("", weekly: 70, at: now.addingTimeInterval(-90))
        let answer = report(#"[{"kind":"weekly_all","percent":70,"resets_at":"\#(resets)"}]"#)
        PlanUsage.save(report: answer, cliDirectory: folder, now: now.addingTimeInterval(-60))
        try draw("", at: now.addingTimeInterval(-10))
        XCTAssertEqual(weekly(), 70)
        // What Claude Code says when the server doesn't answer.
        let noAnswer = Data(#"{"usage_report":{"rate_limits":{"limits":null,"extra_usage":null}}}"#.utf8)
        PlanUsage.save(report: noAnswer, cliDirectory: folder, now: now.addingTimeInterval(-5))
        XCTAssertEqual(weekly(), 70)
        XCTAssertEqual(PlanUsage.read(cliDirectory: folder, now: now)?.readAt, now.addingTimeInterval(-60))

        // It can be a whole number in one place, and not in the other.
        try draw("", weekly: 69.6, resets: week + 1, at: now)
        XCTAssertEqual(weekly(), 69.6)
        try draw("", weekly: 71, at: now.addingTimeInterval(-4))
        XCTAssertEqual(weekly(), 71)
        // Still no answer, and then the session is idle.
        for _ in 1...2 {
            PlanUsage.save(report: noAnswer, cliDirectory: folder, now: now.addingTimeInterval(-3))
            try draw("", weekly: 71, at: now)
            XCTAssertEqual(
                PlanUsage.read(cliDirectory: folder, now: now)?.readAt, now.addingTimeInterval(-4))
        }
        // The clock was wrong for a while.
        try draw("", weekly: 71, at: now.addingTimeInterval(86_400))
        XCTAssertEqual(weekly(), 71)
        try draw("", weekly: 2, resets: week + 7 * 86_400, at: now)
        XCTAssertEqual(weekly(), 2, "a new week starts from zero")
    }

    func testCompanyGatewayWithASpendLimit() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let resets = now.timeIntervalSince1970 + 5000
        func read(_ more: String, percent: Double = 50) throws -> PlanUsage? {
            try write(
                #"{"read_at":\#(now.timeIntervalSince1970),"rate_limits":{"spend_limit":{"used_percentage":\#(percent),"#
                    + #""resets_at":\#(resets)\#(more)}}}"#, PlanUsage.filename, folder)
            return PlanUsage.read(cliDirectory: folder, now: now)
        }
        let full = try XCTUnwrap(try read(#","used_usd":250,"limit_usd":500,"period":"weekly""#))
        XCTAssertEqual(full.spend?.leftText, "\(money(250)) left")
        XCTAssertTrue(full.summary(now: now).hasPrefix("\(money(250)) left this week ("), full.summary(now: now))
        XCTAssertEqual(full.rings, [0.5])
        // The amounts arrive later than the percentage.
        let early = try XCTUnwrap(try read(""))
        XCTAssertEqual(early.spend?.usedText, "50% used")
        XCTAssertTrue(early.summary(now: now).hasPrefix("50% left ("), early.summary(now: now))
        XCTAssertEqual(try read("", percent: 120)?.spend?.leftText, "0% left")
        XCTAssertNil(PlanUsage.read(cliDirectory: folder, now: now.addingTimeInterval(6000)))
    }

    /// After a limit was raised, the same week can have less used.
    func testOnlyTheNewestAnswerTellsWhatIsOld() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let resets = now.addingTimeInterval(5000).formatted(.iso8601)
        func used() -> Double? { PlanUsage.read(cliDirectory: folder, now: now)?.fiveHour?.usedPercentage }
        func copy(_ percent: Int, at date: Date) throws {
            try write(
                enterprise("null", limits: "[\(session(percent, resets: resets))]", at: date), ".claude.json", folder)
        }
        try copy(80, at: now.addingTimeInterval(-900))
        PlanUsage.save(
            report: report("[\(session(40, resets: resets))]"), cliDirectory: folder, now: now.addingTimeInterval(-60))
        try statusLine(45, at: now, in: folder)
        XCTAssertEqual(used(), 45)
        try copy(80, at: now.addingTimeInterval(86_400))
        XCTAssertEqual(used(), 45, "from before the clock was corrected")
    }

    /// From an account to a company's gateway, in a terminal.
    func testGatewayNumberIsKeptWhenItReplacesAnAccount() throws {
        let (folder, cleanup) = try TestSupport.makeTempDirectory()
        defer { cleanup() }
        let resets = now.timeIntervalSince1970 + 5000
        let gateway =
            #"{"read_at":\#(now.timeIntervalSince1970 - 20),"rate_limits":{"spend_limit":{"used_percentage":97,"#
            + #""used_usd":485,"limit_usd":500,"period":"monthly","resets_at":\#(resets)}}}"#
        let account = #"{"oauthAccount":{"accountUuid":"a"}}"#
        func rings() -> [Double?]? { PlanUsage.read(cliDirectory: folder, now: now)?.rings }
        try write(account, ".claude.json", folder)
        try statusLine(90, at: now.addingTimeInterval(-600), in: folder)
        PlanUsage.save(report: report("[\(session(91))]"), cliDirectory: folder, now: now.addingTimeInterval(-600))

        try write("{}", ".claude.json", folder)
        XCTAssertNil(rings(), "signed out")
        try write(gateway, PlanUsage.filename, folder)
        XCTAssertEqual(rings(), [0.97])
        // The session doesn't write it again until it changes.
        for _ in 1...2 {
            PlanUsage.save(report: Data(), cliDirectory: folder, now: now)
            XCTAssertEqual(rings(), [0.97])
        }
        try write(account, ".claude.json", folder)
        XCTAssertNil(rings(), "the gateway's limit is not the account's")
        PlanUsage.save(report: Data(), cliDirectory: folder, now: now)
        XCTAssertNil(rings())
    }

    func testOldNumbersShowTheirDate() {
        let day = PlanUsage.time(now, now: now.addingTimeInterval(10 * 86_400))
        XCTAssertEqual(day, now.formatted(.dateTime.month(.abbreviated).day()))
    }
}
