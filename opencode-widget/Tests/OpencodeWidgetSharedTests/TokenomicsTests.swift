import XCTest
@testable import OpencodeWidgetShared

final class TokenomicsTests: XCTestCase {

    // MARK: - Credit rates

    func testPublishedCreditRatesPerMillionTokens() throws {
        XCTAssertEqual(
            try XCTUnwrap(SolCreditModel.credits(uncachedInput: 1_000_000, cachedInput: 0, output: 0)),
            50, accuracy: 0.0001
        )
        XCTAssertEqual(
            try XCTUnwrap(SolCreditModel.credits(uncachedInput: 0, cachedInput: 1_000_000, output: 0)),
            2.5, accuracy: 0.0001
        )
        XCTAssertEqual(
            try XCTUnwrap(SolCreditModel.credits(uncachedInput: 0, cachedInput: 0, output: 1_000_000)),
            250, accuracy: 0.0001
        )
    }

    func testCreditsRejectNegativeAndNonFiniteInput() {
        XCTAssertNil(SolCreditModel.credits(uncachedInput: -1, cachedInput: 0, output: 0))
        XCTAssertNil(SolCreditModel.credits(uncachedInput: .nan, cachedInput: 0, output: 0))
        XCTAssertNil(SolCreditModel.credits(uncachedInput: 0, cachedInput: 0, output: .infinity))
    }

    // MARK: - USD rate

    func testUSDConversionUsesFiveHundredCreditsForTwentyDollars() {
        XCTAssertEqual(SolCreditModel.usdPerCredit, 0.04, accuracy: 1e-12)
        XCTAssertEqual(SolCreditModel.usd(forCredits: 500) ?? .nan, 20, accuracy: 1e-9)
        XCTAssertEqual(SolCreditModel.usd(forCredits: 125) ?? .nan, 5, accuracy: 1e-9)
        XCTAssertEqual(SolCreditModel.usd(forCredits: 923) ?? .nan, 36.92, accuracy: 1e-9)
    }

    func testUSDRateGivesPublishedPerMillionTokenPrices() {
        // 50 credits per million input tokens at $0.04 is $2.00 per million.
        XCTAssertEqual(50 * SolCreditModel.usdPerCredit, 2.00, accuracy: 1e-9)
        XCTAssertEqual(2.5 * SolCreditModel.usdPerCredit, 0.10, accuracy: 1e-9)
        XCTAssertEqual(250 * SolCreditModel.usdPerCredit, 10.00, accuracy: 1e-9)
    }

    // MARK: - Distribution

    func testProvisionalDistributionBlendsToTwentyTwoCreditsPerMillion() {
        XCTAssertEqual(TokenDistribution.provisional.creditsPerMillionTokens ?? 0, 22, accuracy: 1e-9)
        XCTAssertEqual(TokenDistribution.provisional.summary, "15 : 80 : 5")
    }

    func testInvalidDistributionIsReplacedByProvisional() {
        let broken = TokenDistribution(uncachedInput: 0.5, cachedInput: 0.1, output: 0.1)
        XCTAssertFalse(broken.isValid)
        let estimate = Tokenomics.estimate(
            TokenomicsInputs(distribution: broken, purchasedCredits: 125)
        )
        XCTAssertEqual(estimate.distribution, .provisional)
        XCTAssertEqual(estimate.weeklyTokenCapacity.value, 41_954_545.45, accuracy: 1)
    }

    // MARK: - Baseline reproduction

    func testBaselineReproducesTheSharedAnalysis() {
        let estimate = Tokenomics.estimate(TokenomicsInputs(purchasedCredits: 125))

        XCTAssertEqual(estimate.weeklyCreditEquivalent.value, 923, accuracy: 1e-9)
        XCTAssertEqual(estimate.weeklyCreditEquivalent.provenance, .provisional)

        XCTAssertEqual(estimate.weeklyTokenCapacity.value, 41_954_545.45, accuracy: 1)
        XCTAssertEqual(estimate.weeklyTokenCapacity.provenance, .provisional)

        XCTAssertEqual(estimate.creditToQuotaParity.value, 13.5428, accuracy: 0.001)
        XCTAssertEqual(estimate.quotaWindowRatio.value, 6.403, accuracy: 1e-9)
        XCTAssertEqual(estimate.quotaWindowRatio.provenance, .provisional)
    }

    func testBaselineUSDValues() {
        let estimate = Tokenomics.estimate(TokenomicsInputs(purchasedCredits: 125))
        XCTAssertEqual(estimate.weeklyQuotaUSD, 36.92, accuracy: 0.005)
        XCTAssertEqual(estimate.parityUSD, 5.00, accuracy: 0.0001)
        XCTAssertEqual(estimate.fiveHourUSD, 36.92 / 6.403, accuracy: 0.01)
        XCTAssertEqual(estimate.usdPerMillionTokens, 36.92 / 41.954545, accuracy: 0.01)
    }

    // MARK: - Quota window ratio

    func testQuotaWindowRatioPoolsUsableIntervals() {
        let sample = [
            QuotaWindowDelta(fiveHourUsedDelta: 6, weeklyUsedDelta: 1),
            QuotaWindowDelta(fiveHourUsedDelta: 3, weeklyUsedDelta: 0.5),
            QuotaWindowDelta(fiveHourUsedDelta: 3, weeklyUsedDelta: 0.5)
        ]
        let estimate = Tokenomics.estimate(
            TokenomicsInputs(quotaWindowRatioSample: sample, minimumSampleCount: 3)
        )
        XCTAssertEqual(estimate.quotaWindowRatio.value, 6, accuracy: 1e-9)
        XCTAssertEqual(estimate.quotaWindowRatio.provenance, .measured)
    }

    func testQuotaWindowRatioIgnoresBackwardsAndOversizedIntervals() {
        let sample = [
            QuotaWindowDelta(fiveHourUsedDelta: -1, weeklyUsedDelta: 1),
            QuotaWindowDelta(fiveHourUsedDelta: 4, weeklyUsedDelta: 0),
            QuotaWindowDelta(fiveHourUsedDelta: 40, weeklyUsedDelta: 30),
            QuotaWindowDelta(fiveHourUsedDelta: .nan, weeklyUsedDelta: 1)
        ]
        XCTAssertTrue(sample.filter(\.isUsable).isEmpty)
        let estimate = Tokenomics.estimate(
            TokenomicsInputs(quotaWindowRatioSample: sample, minimumSampleCount: 1)
        )
        XCTAssertEqual(estimate.quotaWindowRatio.provenance, .provisional)
        XCTAssertEqual(estimate.quotaWindowRatio.value, 6.403, accuracy: 1e-9)
    }

    func testQuotaWindowRatioNeedsTheMinimumSampleCount() {
        let sample = [
            QuotaWindowDelta(fiveHourUsedDelta: 6, weeklyUsedDelta: 1),
            QuotaWindowDelta(fiveHourUsedDelta: 6, weeklyUsedDelta: 1)
        ]
        let estimate = Tokenomics.estimate(
            TokenomicsInputs(quotaWindowRatioSample: sample, minimumSampleCount: 3)
        )
        XCTAssertEqual(estimate.quotaWindowRatio.provenance, .provisional)
    }

    // MARK: - Modelled weekly credit equivalent

    func testObservedTokensModelWeeklyCreditEquivalent() {
        // 100M processed tokens at 22 credits per million is 2,200 credits.
        // Ten percent of the weekly quota therefore implies a 22,000 credit week.
        let estimate = Tokenomics.estimate(
            TokenomicsInputs(weeklyUsedPercent: 10, observedTokens: 100_000_000)
        )
        XCTAssertEqual(estimate.weeklyCreditEquivalent.value, 22_000, accuracy: 0.001)
        XCTAssertEqual(estimate.weeklyCreditEquivalent.provenance, .modelled)
        XCTAssertEqual(estimate.weeklyTokenCapacity.provenance, .modelled)
        XCTAssertEqual(estimate.creditToQuotaParity.provenance, .modelled)
    }

    func testSmallWeeklyConsumptionKeepsTheBaseline() {
        let estimate = Tokenomics.estimate(
            TokenomicsInputs(weeklyUsedPercent: 0.4, observedTokens: 100_000_000, minimumWeeklyPercent: 1)
        )
        XCTAssertEqual(estimate.weeklyCreditEquivalent.provenance, .provisional)
        XCTAssertEqual(estimate.weeklyCreditEquivalent.value, 923, accuracy: 1e-9)
    }

    func testMissingWeeklyPercentKeepsTheBaseline() {
        let estimate = Tokenomics.estimate(TokenomicsInputs(observedTokens: 5_000_000))
        XCTAssertEqual(estimate.weeklyCreditEquivalent.provenance, .provisional)
        XCTAssertEqual(estimate.weeklyCreditEquivalent.value, 923, accuracy: 1e-9)
    }

    // MARK: - Guards

    func testNonFiniteInputsNeverReachTheOutput() {
        let estimate = Tokenomics.estimate(
            TokenomicsInputs(
                weeklyUsedPercent: .nan,
                observedTokens: .infinity,
                purchasedCredits: .nan
            )
        )
        for metric in [
            estimate.weeklyCreditEquivalent,
            estimate.weeklyTokenCapacity,
            estimate.creditToQuotaParity,
            estimate.quotaWindowRatio
        ] {
            XCTAssertTrue(metric.value.isFinite)
            XCTAssertGreaterThanOrEqual(metric.value, 0)
        }
        XCTAssertTrue(estimate.weeklyQuotaUSD.isFinite)
        XCTAssertTrue(estimate.parityUSD.isFinite)
        XCTAssertTrue(estimate.fiveHourUSD.isFinite)
        XCTAssertTrue(estimate.usdPerMillionTokens.isFinite)
        XCTAssertEqual(estimate.purchasedCredits, Tokenomics.defaultPurchasedCredits)
    }

    func testZeroPercentContributesNothingToTheRatio() {
        XCTAssertEqual(Tokenomics.sanitizedPercent(0), 0)
        let estimate = Tokenomics.estimate(
            TokenomicsInputs(
                weeklyUsedPercent: 0,
                observedTokens: 1_000_000,
                quotaWindowRatioSample: [QuotaWindowDelta(fiveHourUsedDelta: 1, weeklyUsedDelta: 0)]
            )
        )
        XCTAssertEqual(estimate.weeklyCreditEquivalent.provenance, .provisional)
        XCTAssertTrue(estimate.usdPerMillionTokens.isFinite)
    }
}
