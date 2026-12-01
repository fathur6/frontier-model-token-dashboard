import XCTest
@testable import OpencodeWidgetApp
@testable import OpencodeWidgetShared

@MainActor
final class MenuContentTests: XCTestCase {
    func testDualRowsAreIndependentAndFiveHourComesFirst() {
        let weekReset = Date(timeIntervalSince1970: 1_800_000_000)
        let fiveReset = weekReset.addingTimeInterval(-100_000)
        let quota = OpenAIQuota(remainingPercent: 25, resetDate: weekReset, fiveHourRemainingPercent: 80, fiveHourResetDate: fiveReset)
        let rows = MenuContent.quotaRows(quota)
        XCTAssertEqual(rows.map(\.label), ["5h", "Weekly"])
        XCTAssertEqual(rows.map(\.cycleHours), [5, 168])
        XCTAssertEqual(rows.map(\.remainingPercent), [80, 25])
        XCTAssertEqual(rows.map(\.resetDate), [fiveReset, weekReset])
        let missing = MenuContent.quotaRows(OpenAIQuota(remainingPercent: 25))
        XCTAssertNil(missing[0].remainingPercent)
        XCTAssertEqual(missing[1].remainingPercent, 25)
    }

    func testFiveHourResetNeverChangesWeeklyEstimateAnchor() {
        var anchors: [Date] = []
        let state = MenuBarState(estimatedCost: { anchors.append($0); return 12 })
        let week = Date(timeIntervalSince1970: 1_800_000_000)
        for reset in [week.addingTimeInterval(-18000), week.addingTimeInterval(-9000)] {
            let quota = OpenAIQuota(remainingPercent: 40, resetDate: week, fiveHourRemainingPercent: 60, fiveHourResetDate: reset)
            state.update(with: WidgetCache(openAIQuota: quota))
            XCTAssertEqual(state.openAIQuota, quota)
            XCTAssertEqual(state.openAIEstimatedCost, 12)
        }
        state.update(with: WidgetCache(openAIQuota: OpenAIQuota(fiveHourRemainingPercent: 90, fiveHourResetDate: week)))
        XCTAssertEqual(anchors, [week, week])
        XCTAssertNil(state.openAIEstimatedCost)
    }

    func testUnavailableBarHasNeitherUsageFillNorInventedMarker() {
        let bar = QuotaResetBar(remainingPercent: nil, resetDate: nil, cycleHours: 5)
        XCTAssertNil(bar.usedFraction)
        XCTAssertNil(bar.markerFraction(at: Date()))
        XCTAssertEqual(QuotaResetBar(remainingPercent: 100, resetDate: nil).usedFraction, 0)
        XCTAssertNil(QuotaResetBar(remainingPercent: .nan, resetDate: nil).usedFraction)
    }
    func testQuotaTextShowsRemainingPercentage() {
        XCTAssertEqual(MenuContent.quotaText(OpenAIQuota(remainingPercent: 97)), "97% remaining")
    }

    func testQuotaTextShowsUnavailableWhenMissing() {
        XCTAssertEqual(MenuContent.quotaText(nil), "Quota unavailable")
    }

    func testResetTextShowsMonthAndDay() {
        let date = Date(timeIntervalSince1970: 1_784_764_800)
        let localDate = date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        XCTAssertEqual(MenuContent.resetText(date), "Resets " + localDate)
    }

    func testQuotaStatusFlagsCachedAndPassedResetIndependently() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let quota = OpenAIQuota(
            remainingPercent: 40, resetDate: now.addingTimeInterval(3600),
            fiveHourRemainingPercent: 60, fiveHourResetDate: now
        )
        let rows = MenuContent.quotaRows(quota)
        XCTAssertEqual(MenuContent.quotaStatusText(rows[0], observedAt: now, refreshedAt: now, now: now),
                       "Reset passed · awaiting refresh")
        XCTAssertTrue(MenuContent.quotaStatusText(
            rows[1], observedAt: now.addingTimeInterval(-900), refreshedAt: now, now: now
        ).hasPrefix("Stale"))
        XCTAssertTrue(MenuContent.quotaStatusText(rows[1], observedAt: now, refreshedAt: now, now: now).hasPrefix("Resets"))
        XCTAssertEqual(MenuContent.miniMaxPromptText(MiniMaxUsage(remainingPrompts: 0, totalPrompts: 500)), "0 prompts left")
    }

    func testResetTextIsEmptyWhenMissing() {
        XCTAssertEqual(MenuContent.resetText(nil), "")
    }

    func testEstimatedCostTextUsesEstimateLabel() {
        XCTAssertEqual(MenuContent.estimatedCostText(12.345), "Est. $12.35")
        XCTAssertEqual(MenuContent.estimatedCostText(0), "Est. $0.00")
        XCTAssertEqual(MenuContent.estimatedCostText(nil), "Est. unavailable")
    }

    func testMenuBarStateClearsUnanchoredEstimateWhenResetDateMissing() {
        let state = MenuBarState(estimatedCost: { _ in 42.0 })
        state.update(with: WidgetCache(openAIQuota: OpenAIQuota(remainingPercent: 50, resetDate: Date(timeIntervalSince1970: 2_000_000_000))))
        XCTAssertEqual(state.openAIEstimatedCost, 42.0)

        state.update(with: WidgetCache(openAIQuota: OpenAIQuota(remainingPercent: 50, resetDate: nil)))
        XCTAssertNil(state.openAIEstimatedCost)
    }

    func testMenuBarStateShowsUnavailableEstimateWhenNeverComputed() {
        let state = MenuBarState()
        state.update(with: WidgetCache(openAIQuota: OpenAIQuota(remainingPercent: 50, resetDate: nil)))
        XCTAssertNil(state.openAIEstimatedCost)
        XCTAssertEqual(MenuContent.estimatedCostText(state.openAIEstimatedCost), "Est. unavailable")
    }

    func testMenuBarStateUpdateKeepsDeepSeekBalanceHistory() {
        let state = MenuBarState()
        let history = [DeepSeekBalanceSnapshot(hour: Date(timeIntervalSince1970: 3_600), remainingRM: 45)]

        state.update(with: WidgetCache(deepseekBalanceHistory: history))

        XCTAssertEqual(state.deepseekBalanceHistory, history)
    }

    func testPreviousOffsetMovesBackOneDayWithoutExceedingHistory() {
        XCTAssertEqual(MenuContent.previousOffset(current: 0, historyCount: 720), 24)
        XCTAssertEqual(MenuContent.previousOffset(current: 552, historyCount: 720), 552)
    }

    func testNextOffsetMovesTowardLiveWindow() {
        XCTAssertEqual(MenuContent.nextOffset(current: 24), 0)
        XCTAssertEqual(MenuContent.nextOffset(current: 0), 0)
    }

    // MARK: - MiniMax display mode

    func testCreditOnlyModeReportsCreditAndItsRinggitEstimate() {
        let rows = MenuContent.miniMaxRows(mode: .credit, credit: 14.2, usage: nil)

        XCTAssertEqual(rows.map(\.text), ["$14.20 credit", "≈ RM63.90"])
        XCTAssertEqual(rows.map(\.style), [.value, .detail])
    }

    func testCreditOnlyModeStillReportsCreditWhenThePlanIsAlsoPresent() {
        let rows = MenuContent.miniMaxRows(
            mode: .credit, credit: 14.2, usage: MiniMaxUsage(remainingPrompts: 120, totalPrompts: 500)
        )

        XCTAssertEqual(rows.map(\.text), ["$14.20 credit", "≈ RM63.90"])
    }

    func testPlanOnlyModeReportsPromptsWithoutCredit() {
        let rows = MenuContent.miniMaxRows(
            mode: .plan, credit: 14.2, usage: MiniMaxUsage(remainingPrompts: 120, totalPrompts: 500)
        )

        XCTAssertEqual(rows.map(\.text), ["120 prompts left"])
        XCTAssertEqual(rows.map(\.style), [.value])
    }

    func testPlanOnlyModeIsExplicitWhenNoPlanExists() {
        let rows = MenuContent.miniMaxRows(mode: .plan, credit: 14.2, usage: nil)

        XCTAssertEqual(rows.map(\.text), ["Prompts unavailable"])
    }

    func testBothModeShowsBothFiguresWhenBothExist() {
        let rows = MenuContent.miniMaxRows(
            mode: .both, credit: 14.2, usage: MiniMaxUsage(remainingPrompts: 120, totalPrompts: 500)
        )

        XCTAssertEqual(rows.map(\.text), ["$14.20 credit", "≈ RM63.90", "120 prompts left"])
    }

    func testBothModeOmitsAMissingPlanInsteadOfAddingNoise() {
        let rows = MenuContent.miniMaxRows(mode: .both, credit: 14.20, usage: nil)

        XCTAssertEqual(rows.map(\.text), ["$14.20 credit", "≈ RM63.90"])
    }

    func testBothModeOmitsMissingCreditButKeepsPrompts() {
        let rows = MenuContent.miniMaxRows(
            mode: .both, credit: nil, usage: MiniMaxUsage(remainingPrompts: 40, totalPrompts: 500)
        )

        XCTAssertEqual(rows.map(\.text), ["40 prompts left"])
    }

    func testBothModeFallsBackToUnavailableWhenNothingWasFetched() {
        let rows = MenuContent.miniMaxRows(mode: .both, credit: nil, usage: nil)

        XCTAssertEqual(rows.map(\.text), ["Unavailable"])
    }

    func testCreditModeIgnoresNonFiniteCredit() {
        let rows = MenuContent.miniMaxRows(mode: .credit, credit: .nan, usage: nil)

        XCTAssertEqual(rows.map(\.text), ["Credit unavailable"])
    }

    func testDisplayModeRoundTripsThroughDefaults() {
        let suite = UserDefaults(suiteName: "minimax-mode-\(UUID().uuidString)")!
        suite.removePersistentDomain(forName: suite.description)
        let preferences = ProviderDisplayPreferences(defaults: suite)

        XCTAssertEqual(preferences.miniMaxDisplayMode(), .both, "existing installs keep showing both figures")

        preferences.setMiniMaxDisplayMode(.plan)
        XCTAssertEqual(ProviderDisplayPreferences(defaults: suite).miniMaxDisplayMode(), .plan)

        suite.set("nonsense", forKey: "provider-minimax-display-mode")
        XCTAssertEqual(ProviderDisplayPreferences(defaults: suite).miniMaxDisplayMode(), .both)
    }
}
