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

        XCTAssertNil(try spend(#"{"is_enabled":false,"monthly_limit":5000,"used_credits":10,"utilization":0.2}"#))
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

    func testOldNumbersShowTheirDate() {
        let day = PlanUsage.time(now, now: now.addingTimeInterval(10 * 86_400))
        XCTAssertEqual(day, now.formatted(.dateTime.month(.abbreviated).day()))
    }
}
