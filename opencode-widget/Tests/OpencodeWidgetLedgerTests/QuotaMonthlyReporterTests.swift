import XCTest
@testable import OpencodeWidgetLedger

final class QuotaMonthlyReporterTests: XCTestCase {
    private var ledger: QuotaLedger!
    private var dbPath: String!

    override func setUp() {
        super.setUp()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mrep-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dbPath = dir.appendingPathComponent("quota.db").path
        ledger = QuotaLedger.open(path: dbPath)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: dbPath)
        ledger = nil
        super.tearDown()
    }

    final class FakeSender: QuotaEmailSending, @unchecked Sendable {
        var calls: [(subject: String, body: String, to: String)] = []
        var result = true
        func sendQuotaReport(subject: String, body: String, to: String) async -> Bool {
            calls.append((subject, body, to))
            return result
        }
    }

    // MARK: - Month boundary

    func testCurrentMonthIsNeverReported() async {
        let midMonth = isoDate(2026, 8, 15)
        ledger.record(hour: isoDate(2026, 8, 1), deepseekUSD: 10, openaiPercent: 50, source: "both")
        let sender = FakeSender()
        let reporter = QuotaMonthlyReporter(ledger: ledger, sender: sender, to: "fathur6@gmail.com", now: { midMonth })

        let sent = await reporter.runIfDue()

        XCTAssertFalse(sent, "August is still running on 15 August and must not be reported")
        XCTAssertEqual(sender.calls.count, 0)
        XCTAssertFalse(ledger.isMonthEmailed(yyyyMM: "2026-08"))
    }

    func testMonthIsSentOnTheFirstRefreshAfterItCloses() async {
        let firstOfNextMonth = isoDate(2026, 9, 1)
        ledger.record(hour: isoDate(2026, 8, 1), deepseekUSD: 10, openaiPercent: 50, source: "both")
        let sender = FakeSender()
        let reporter = QuotaMonthlyReporter(ledger: ledger, sender: sender, to: "fathur6@gmail.com", now: { firstOfNextMonth })

        let sent = await reporter.runIfDue()

        XCTAssertTrue(sent)
        XCTAssertEqual(sender.calls.count, 1)
        XCTAssertEqual(sender.calls[0].to, "fathur6@gmail.com")
        XCTAssertTrue(sender.calls[0].subject.contains("August 2026"))
        XCTAssertTrue(sender.calls[0].body.contains("hour,deepseek_usd,openai_percent,source"))
        XCTAssertTrue(ledger.isMonthEmailed(yyyyMM: "2026-08"))
    }

    func testLastDayOfMonthIsNoLongerSpecial() async {
        let lastDay = isoDate(2026, 8, 31)
        ledger.record(hour: isoDate(2026, 8, 1), deepseekUSD: 10, openaiPercent: 50, source: "both")
        let sender = FakeSender()
        let reporter = QuotaMonthlyReporter(ledger: ledger, sender: sender, to: "fathur6@gmail.com", now: { lastDay })

        let sent = await reporter.runIfDue()

        XCTAssertFalse(sent, "August is still open on 31 August")
        XCTAssertEqual(sender.calls.count, 0)
    }

    // MARK: - Catch-up

    func testSleepingMacCatchesUpWhenItWakesLater() async {
        // The Mac was asleep for the whole of September; it wakes on 3 November.
        let wakesOn = isoDate(2026, 11, 3)
        ledger.record(hour: isoDate(2026, 8, 10), deepseekUSD: 10, openaiPercent: 50, source: "both")
        ledger.record(hour: isoDate(2026, 9, 10), deepseekUSD: 12, openaiPercent: 40, source: "both")
        ledger.record(hour: isoDate(2026, 10, 10), deepseekUSD: 14, openaiPercent: 30, source: "both")
        let sender = FakeSender()
        let reporter = QuotaMonthlyReporter(ledger: ledger, sender: sender, to: "fathur6@gmail.com", now: { wakesOn })

        let sent = await reporter.runIfDue()

        XCTAssertTrue(sent)
        XCTAssertEqual(sender.calls.count, 1)
        XCTAssertTrue(
            sender.calls[0].subject.contains("August 2026"),
            "the oldest unreported month must go first, got \(sender.calls[0].subject)"
        )
    }

    func testBacklogIsDeliveredInChronologicalOrderOnePerRefresh() async {
        let fixedNow = isoDate(2026, 11, 3)
        let now: @Sendable () -> Date = { fixedNow }
        ledger.record(hour: isoDate(2026, 8, 10), deepseekUSD: 10, openaiPercent: 50, source: "both")
        ledger.record(hour: isoDate(2026, 9, 10), deepseekUSD: 12, openaiPercent: 40, source: "both")
        ledger.record(hour: isoDate(2026, 10, 10), deepseekUSD: 14, openaiPercent: 30, source: "both")
        let sender = FakeSender()
        let reporter = QuotaMonthlyReporter(ledger: ledger, sender: sender, to: "fathur6@gmail.com", now: now)

        for _ in 0..<3 { _ = await reporter.runIfDue() }

        XCTAssertEqual(sender.calls.count, 3)
        XCTAssertTrue(sender.calls[0].subject.contains("August 2026"))
        XCTAssertTrue(sender.calls[1].subject.contains("September 2026"))
        XCTAssertTrue(sender.calls[2].subject.contains("October 2026"))
        XCTAssertTrue(ledger.isMonthEmailed(yyyyMM: "2026-08"))
        XCTAssertTrue(ledger.isMonthEmailed(yyyyMM: "2026-09"))
        XCTAssertTrue(ledger.isMonthEmailed(yyyyMM: "2026-10"))
    }

    func testNothingIsSentAgainOnceTheBacklogIsCleared() async {
        let fixedNow = isoDate(2026, 11, 3)
        let now: @Sendable () -> Date = { fixedNow }
        ledger.record(hour: isoDate(2026, 10, 10), deepseekUSD: 14, openaiPercent: 30, source: "both")
        let sender = FakeSender()
        let reporter = QuotaMonthlyReporter(ledger: ledger, sender: sender, to: "fathur6@gmail.com", now: now)

        _ = await reporter.runIfDue()
        let second = await reporter.runIfDue()

        XCTAssertFalse(second)
        XCTAssertEqual(sender.calls.count, 1)
    }

    func testMonthWithoutRowsIsSkipped() async {
        let firstOfNextMonth = isoDate(2026, 9, 1)
        let sender = FakeSender()
        let reporter = QuotaMonthlyReporter(ledger: ledger, sender: sender, to: "fathur6@gmail.com", now: { firstOfNextMonth })

        let sent = await reporter.runIfDue()

        XCTAssertFalse(sent)
        XCTAssertEqual(sender.calls.count, 0)
        XCTAssertFalse(ledger.isMonthEmailed(yyyyMM: "2026-08"))
    }

    // MARK: - Failure handling

    func testSendFailureDoesNotArchiveOrMark() async {
        let firstOfNextMonth = isoDate(2026, 9, 1)
        ledger.record(hour: isoDate(2026, 8, 1), deepseekUSD: 10, openaiPercent: 50, source: "both")
        let sender = FakeSender()
        sender.result = false
        let reporter = QuotaMonthlyReporter(ledger: ledger, sender: sender, to: "fathur6@gmail.com", now: { firstOfNextMonth })

        let sent = await reporter.runIfDue()

        XCTAssertFalse(sent)
        XCTAssertFalse(ledger.isMonthEmailed(yyyyMM: "2026-08"))
    }

    func testFailedSendIsRetriedOnTheNextRefresh() async {
        let firstOfNextMonth = isoDate(2026, 9, 1)
        ledger.record(hour: isoDate(2026, 8, 1), deepseekUSD: 10, openaiPercent: 50, source: "both")
        let sender = FakeSender()
        sender.result = false
        let reporter = QuotaMonthlyReporter(ledger: ledger, sender: sender, to: "fathur6@gmail.com", now: { firstOfNextMonth })

        _ = await reporter.runIfDue()
        sender.result = true
        let second = await reporter.runIfDue()

        XCTAssertTrue(second)
        XCTAssertEqual(sender.calls.count, 2)
        XCTAssertTrue(ledger.isMonthEmailed(yyyyMM: "2026-08"))
    }

    func testWritesArchiveWhenDirProvided() async {
        let firstOfNextMonth = isoDate(2026, 9, 1)
        ledger.record(hour: isoDate(2026, 8, 1), deepseekUSD: 10, openaiPercent: 50, source: "both")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("archive-\(UUID().uuidString)").path
        let sender = FakeSender()
        let reporter = QuotaMonthlyReporter(
            ledger: ledger, sender: sender, to: "fathur6@gmail.com",
            now: { firstOfNextMonth }, archiveDir: dir
        )

        let sent = await reporter.runIfDue()

        XCTAssertTrue(sent)
        let file = URL(fileURLWithPath: dir).appendingPathComponent("quota-2026-08.csv")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let content = try? String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(content?.contains("hour,deepseek_usd,openai_percent,source") ?? false)
    }

    // MARK: - Formatter helpers

    func testPreviousMonthCrossesYearBoundary() {
        let january = isoDate(2026, 1, 15)
        let previous = QuotaReportFormatter.previousMonth(of: january)
        XCTAssertNotNil(previous)
        XCTAssertEqual(QuotaReportFormatter.yyyyMM(previous!), "2025-12")
    }

    private func isoDate(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var comp = DateComponents()
        comp.year = y; comp.month = m; comp.day = d; comp.hour = 12
        return Calendar.current.date(from: comp)!
    }
}
