import XCTest
@testable import OpencodeWidgetApp
@testable import OpencodeWidgetShared

final class ChartDetailTests: XCTestCase {
    private let hour: TimeInterval = 3_600

    func testWindowFrameAnchorsTopRightAndCapsSize() {
        let visible = CGRect(x: 0, y: 48, width: 1_920, height: 1_157)
        let frame = ChartDetailWindowLayout.frame(in: visible)

        XCTAssertEqual(frame.width, 1_280)
        XCTAssertEqual(frame.height, 700)
        XCTAssertEqual(frame.maxX, visible.maxX - 12)
        XCTAssertEqual(frame.maxY, visible.maxY - 8)
    }

    func testWindowFrameUsesCompactFractionOnSmallerScreens() {
        let visible = CGRect(x: 0, y: 25, width: 1_440, height: 875)
        let frame = ChartDetailWindowLayout.frame(in: visible)

        XCTAssertEqual(frame.width, 1_037)
        XCTAssertEqual(frame.height, 543)
        XCTAssertEqual(frame.maxX, visible.maxX - 12)
        XCTAssertEqual(frame.maxY, visible.maxY - 8)
    }

    func testClampedWindowEndStaysInsideHistory() {
        let start = Date(timeIntervalSince1970: 1_000 * hour)
        let end = Date(timeIntervalSince1970: 2_000 * hour)
        let domain = start...end

        XCTAssertEqual(ChartDetailWindowLayout.clampedWindowEnd(end, in: domain), end)
        XCTAssertEqual(
            ChartDetailWindowLayout.clampedWindowEnd(Date(timeIntervalSince1970: 0), in: domain),
            start.addingTimeInterval(168 * hour)
        )
        XCTAssertEqual(
            ChartDetailWindowLayout.clampedWindowEnd(Date(timeIntervalSince1970: 5_000 * hour), in: domain),
            end
        )
    }

    func testClampedWindowEndIsFixedForShortHistory() {
        let start = Date(timeIntervalSince1970: 1_000 * hour)
        let end = start.addingTimeInterval(24 * hour)

        XCTAssertEqual(ChartDetailWindowLayout.clampedWindowEnd(start, in: start...end), end)
    }

    func testDomainUsesFullRetainedHistory() {
        let start = Date(timeIntervalSince1970: 1_000 * hour)
        let end = Date(timeIntervalSince1970: 1_719 * hour)

        let range = ChartDetailDomain.range(for: [end, start])

        XCTAssertEqual(range.lowerBound, start)
        XCTAssertEqual(range.upperBound, end)
    }

    func testDomainFallsBackWhenHistoryIsEmpty() {
        let end = Date(timeIntervalSince1970: 5_000 * hour)
        let range = ChartDetailDomain.range(for: [], fallbackEnd: end, fallbackHours: 24)

        XCTAssertEqual(range.upperBound, end)
        XCTAssertEqual(range.lowerBound, end.addingTimeInterval(-24 * hour))
    }

    func testDomainPadsSingleSample() {
        let only = Date(timeIntervalSince1970: 5_000 * hour)
        let range = ChartDetailDomain.range(for: [only])

        XCTAssertEqual(range.lowerBound, only)
        XCTAssertEqual(range.upperBound, only.addingTimeInterval(hour))
    }

    func testNearestHourSnapsWithinOneHourAndRejectsDistance() {
        let start = Date(timeIntervalSince1970: 100 * hour)
        let hours = [start, start.addingTimeInterval(hour), start.addingTimeInterval(2 * hour)]

        XCTAssertEqual(
            ChartDetailLookup.nearestHour(to: start.addingTimeInterval(hour + 1_200), in: hours),
            start.addingTimeInterval(hour)
        )
        XCTAssertNil(ChartDetailLookup.nearestHour(to: start.addingTimeInterval(10 * hour), in: hours))
        XCTAssertNil(ChartDetailLookup.nearestHour(to: Date(), in: []))
    }

    func testUsageTooltipShowsBothProviders() {
        let bucket = HourlyUsageBucket(
            hour: Date(timeIntervalSince1970: 100 * hour),
            openAIInputTokens: 2_500,
            deepseekInputTokens: 12_000
        )

        let content = ChartDetailTooltip.usage(hour: bucket.hour, bucket: bucket)

        XCTAssertEqual(content?.rows.map(\.label), ["DeepSeek", "OpenAI"])
        XCTAssertEqual(content?.rows[0].value, "12K tokens")
        XCTAssertEqual(content?.rows[1].value, "2.5K tokens")
        XCTAssertEqual(content?.title, ChartDetailTooltipFormat.dateText(bucket.hour))
    }

    func testUsageTooltipIsHiddenWithoutData() {
        XCTAssertNil(ChartDetailTooltip.usage(hour: Date(), bucket: nil))
    }

    func testQuotaTooltipListsBalancePercentAndConsumption() {
        let at = Date(timeIntervalSince1970: 100 * hour)
        let deepseek = DeepSeekBalanceSnapshot(hour: at, remainingRM: 45)
        let openAI = OpenAIQuotaSnapshot(hour: at, remainingPercent: 87.4)
        let consumption = HourlyUsageBucket(hour: at, openAIInputTokens: 400, deepseekInputTokens: 600)

        let content = ChartDetailTooltip.quota(
            hour: at,
            deepseek: deepseek,
            openAI: openAI,
            consumption: consumption
        )

        XCTAssertEqual(content.rows.map(\.label), ["DeepSeek", "OpenAI", "Consumption"])
        XCTAssertEqual(content.rows[0].value, "$10.00")
        XCTAssertEqual(content.rows[1].value, "87% remaining")
        XCTAssertEqual(content.rows[2].value, "1K tokens")
    }

    func testQuotaTooltipShowsDashesWithoutSnapshots() {
        let at = Date(timeIntervalSince1970: 100 * hour)
        let consumption = HourlyUsageBucket(hour: at, openAIInputTokens: 0, deepseekInputTokens: 0)

        let content = ChartDetailTooltip.quota(
            hour: at,
            deepseek: nil,
            openAI: nil,
            consumption: consumption
        )

        XCTAssertEqual(content.rows.map(\.value), ["—", "—", "0 tokens"])
    }

    func testRangeTextDescribesBothEnds() {
        let start = Date(timeIntervalSince1970: 1_000 * hour)
        let end = start.addingTimeInterval(6 * 24 * hour)
        let text = ChartDetailTooltipFormat.rangeText(start...end)

        let expectedStart = start.formatted(.dateTime.day().month(.abbreviated))
        let expectedEnd = end.formatted(.dateTime.day().month(.abbreviated))
        XCTAssertEqual(text, "\(expectedStart) – \(expectedEnd)")
    }

    func testTooltipFormattingClampsInvalidValues() {
        XCTAssertEqual(ChartDetailTooltipFormat.tokenText(.nan), "0 tokens")
        XCTAssertEqual(ChartDetailTooltipFormat.usdText(-4), "$0.00")
        XCTAssertEqual(ChartDetailTooltipFormat.percentText(140), "100% remaining")
    }
}
