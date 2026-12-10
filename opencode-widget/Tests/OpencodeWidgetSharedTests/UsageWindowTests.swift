import XCTest
@testable import OpencodeWidgetShared

final class UsageWindowTests: XCTestCase {

    private func hour(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: 1_800_000_000 + Double(offset) * 3_600)
    }

    func testSummarizeCountsOnlyActiveHours() {
        let summary = UsageWindow.summarize([
            (hour(0), 1_000),
            (hour(1), 0),
            (hour(2), 3_000),
            (hour(3), 0)
        ])
        XCTAssertEqual(summary.totalTokens, 4_000, accuracy: 1e-9)
        XCTAssertEqual(summary.activeHours, 2)
        XCTAssertEqual(summary.windowHours, 168)
        XCTAssertEqual(summary.averagePerActiveHour, 2_000, accuracy: 1e-9)
        XCTAssertEqual(summary.peakTokens, 3_000, accuracy: 1e-9)
        XCTAssertEqual(summary.peakHour, hour(2))
        XCTAssertFalse(summary.isEmpty)
    }

    func testEmptyWindowIsEmptyRatherThanNaN() {
        let summary = UsageWindow.summarize([])
        XCTAssertTrue(summary.isEmpty)
        XCTAssertEqual(summary.averagePerActiveHour, 0)
        XCTAssertNil(summary.peakHour)
        XCTAssertTrue(summary.totalTokens.isFinite)
    }

    func testNegativeAndNonFiniteCountsAreIgnored() {
        let summary = UsageWindow.summarize([
            (hour(0), -500),
            (hour(1), .nan),
            (hour(2), .infinity),
            (hour(3), 250)
        ])
        XCTAssertEqual(summary.totalTokens, 250, accuracy: 1e-9)
        XCTAssertEqual(summary.activeHours, 1)
        XCTAssertEqual(summary.peakHour, hour(3))
    }

    func testPeakKeepsTheEarliestHourOnATie() {
        let summary = UsageWindow.summarize([
            (hour(5), 800),
            (hour(9), 800)
        ])
        XCTAssertEqual(summary.peakHour, hour(5))
    }

    // MARK: - Distribution

    func testSharesSortBySizeAndSumToWhole() {
        let shares = UsageWindow.shares(from: ["openCode": 60, "codex": 30, "hermes": 10])
        XCTAssertEqual(shares.map(\.id), ["openCode", "codex", "hermes"])
        XCTAssertEqual(shares[0].percent, 60, accuracy: 1e-9)
        XCTAssertEqual(shares[1].percent, 30, accuracy: 1e-9)
        XCTAssertEqual(shares[2].percent, 10, accuracy: 1e-9)
        XCTAssertEqual(shares.map(\.fraction).reduce(0, +), 1, accuracy: 1e-9)
    }

    func testSharesIgnoreEmptyNegativeAndNonFiniteSources() {
        let shares = UsageWindow.shares(from: [
            "openCode": 10, "codex": 0, "hermes": -5, "other": .nan
        ])
        XCTAssertEqual(shares.map(\.id), ["openCode"])
        XCTAssertEqual(shares[0].percent, 100, accuracy: 1e-9)
    }

    func testSharesAreEmptyWhenNothingWasRecorded() {
        XCTAssertTrue(UsageWindow.shares(from: [:]).isEmpty)
        XCTAssertTrue(UsageWindow.shares(from: ["codex": 0]).isEmpty)
    }
}
