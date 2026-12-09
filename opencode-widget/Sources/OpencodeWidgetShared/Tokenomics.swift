import Foundation

// MARK: - Credit model

/// GPT-6.2 Sol credit economics.
///
/// Credit rates are the published per-million-token values; the USD rate is the
/// purchased pack price (500 credits for USD 20), not a market estimate.
public enum SolCreditModel {
    public static let creditsPerMillionUncachedInput: Double = 50
    public static let creditsPerMillionCachedInput: Double = 2.5
    public static let creditsPerMillionOutput: Double = 250

    public static let creditsPerPack: Double = 500
    public static let usdPerPack: Double = 20

    /// USD paid per purchased credit: 20 / 500 = $0.04.
    public static var usdPerCredit: Double { usdPerPack / creditsPerPack }

    public static let cycleHours: Double = 168

    /// Credits consumed by a token mix. Returns nil for non-finite or negative input.
    public static func credits(
        uncachedInput: Double,
        cachedInput: Double,
        output: Double
    ) -> Double? {
        guard uncachedInput.isFinite, cachedInput.isFinite, output.isFinite,
              uncachedInput >= 0, cachedInput >= 0, output >= 0 else { return nil }
        return (uncachedInput / 1_000_000) * creditsPerMillionUncachedInput
            + (cachedInput / 1_000_000) * creditsPerMillionCachedInput
            + (output / 1_000_000) * creditsPerMillionOutput
    }

    public static func usd(forCredits credits: Double) -> Double? {
        guard credits.isFinite, credits >= 0 else { return nil }
        return credits * usdPerCredit
    }
}

// MARK: - Token distribution

/// Fraction of processed tokens in each billing category. Must sum to 1 when valid.
public struct TokenDistribution: Equatable, Sendable {
    public var uncachedInput: Double
    public var cachedInput: Double
    public var output: Double

    public init(uncachedInput: Double, cachedInput: Double, output: Double) {
        self.uncachedInput = uncachedInput
        self.cachedInput = cachedInput
        self.output = output
    }

    /// The 15 : 80 : 5 mix the shared analysis uses for its provisional capacity.
    public static let provisional = TokenDistribution(uncachedInput: 0.15, cachedInput: 0.80, output: 0.05)

    public var isValid: Bool {
        let values = [uncachedInput, cachedInput, output]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return false }
        let total = values.reduce(0, +)
        return total > 0 && abs(total - 1) < 0.001
    }

    /// Blended credits per million processed tokens at this mix (22 at 15:80:5).
    public var creditsPerMillionTokens: Double? {
        guard isValid else { return nil }
        let total = uncachedInput + cachedInput + output
        let weighted = uncachedInput * SolCreditModel.creditsPerMillionUncachedInput
            + cachedInput * SolCreditModel.creditsPerMillionCachedInput
            + output * SolCreditModel.creditsPerMillionOutput
        let value = weighted / total
        return value.isFinite && value > 0 ? value : nil
    }

    /// Human summary such as `15 : 80 : 5`.
    public var summary: String {
        let parts = [uncachedInput, cachedInput, output].map { value -> String in
            let percent = value * 100
            return percent == percent.rounded()
                ? String(format: "%.0f", percent)
                : String(format: "%.1f", percent)
        }
        return parts.joined(separator: " : ")
    }
}

// MARK: - Provenance

public enum TokenomicsProvenance: String, Equatable, Sendable {
    /// Computed from this account's own observations.
    case measured
    /// Derived from this account's tokens through an assumed token distribution.
    case modelled
    /// Community baseline or default; not calibrated to this account.
    case provisional

    public var label: String {
        switch self {
        case .measured: return "measured"
        case .modelled: return "modelled"
        case .provisional: return "provisional"
        }
    }
}

public struct TokenomicsMetric: Equatable, Sendable {
    public let value: Double
    public let provenance: TokenomicsProvenance
    public let note: String

    public init(value: Double, provenance: TokenomicsProvenance, note: String) {
        self.value = value
        self.provenance = provenance
        self.note = note
    }
}

// MARK: - Inputs

/// One interval where both quota windows were observed without a reset between them.
public struct QuotaWindowDelta: Equatable, Sendable {
    public let fiveHourUsedDelta: Double
    public let weeklyUsedDelta: Double

    public init(fiveHourUsedDelta: Double, weeklyUsedDelta: Double) {
        self.fiveHourUsedDelta = fiveHourUsedDelta
        self.weeklyUsedDelta = weeklyUsedDelta
    }

    /// A usable sample: both windows moved forward by a plausible amount.
    public var isUsable: Bool {
        fiveHourUsedDelta.isFinite && weeklyUsedDelta.isFinite
            && fiveHourUsedDelta > 0 && weeklyUsedDelta > 0 && weeklyUsedDelta <= 25
    }
}

public struct TokenomicsInputs: Sendable {
    /// Weekly quota consumed in the active window, 0...100.
    public var weeklyUsedPercent: Double?
    /// Processed input tokens observed inside that window.
    public var observedTokens: Double?
    public var distribution: TokenDistribution
    public var quotaWindowRatioSample: [QuotaWindowDelta]
    public var purchasedCredits: Double
    /// Intervals required before the ratio stops being treated as a baseline.
    public var minimumSampleCount: Int
    /// Weekly consumption required before WCE is modelled from tokens.
    public var minimumWeeklyPercent: Double

    public init(
        weeklyUsedPercent: Double? = nil,
        observedTokens: Double? = nil,
        distribution: TokenDistribution = .provisional,
        quotaWindowRatioSample: [QuotaWindowDelta] = [],
        purchasedCredits: Double = Tokenomics.defaultPurchasedCredits,
        minimumSampleCount: Int = 3,
        minimumWeeklyPercent: Double = 1
    ) {
        self.weeklyUsedPercent = weeklyUsedPercent
        self.observedTokens = observedTokens
        self.distribution = distribution
        self.quotaWindowRatioSample = quotaWindowRatioSample
        self.purchasedCredits = purchasedCredits
        self.minimumSampleCount = minimumSampleCount
        self.minimumWeeklyPercent = minimumWeeklyPercent
    }
}

// MARK: - Estimate

public struct TokenomicsEstimate: Equatable, Sendable {
    public let weeklyCreditEquivalent: TokenomicsMetric
    public let weeklyTokenCapacity: TokenomicsMetric
    public let creditToQuotaParity: TokenomicsMetric
    public let quotaWindowRatio: TokenomicsMetric

    public let purchasedCredits: Double
    public let distribution: TokenDistribution

    public let weeklyQuotaUSD: Double
    public let parityUSD: Double
    public let fiveHourUSD: Double
    public let usdPerMillionTokens: Double
}

public enum Tokenomics {
    public static let baselineWeeklyCredits: Double = 923
    public static let baselineWeeklyTokenCapacity: Double = 41_950_000
    public static let baselineQuotaWindowRatio: Double = 6.403
    public static let defaultPurchasedCredits: Double = 125

    public static func estimate(_ inputs: TokenomicsInputs) -> TokenomicsEstimate {
        let distribution = inputs.distribution.isValid ? inputs.distribution : .provisional
        let blend = distribution.creditsPerMillionTokens ?? 22
        let used = sanitizedPercent(inputs.weeklyUsedPercent)

        // MARK: Weekly credit equivalent

        var wce = baselineWeeklyCredits
        var wceProvenance = TokenomicsProvenance.provisional
        var wceNote = "Community baseline; not yet calibrated against this account."

        if let used, used >= max(0, inputs.minimumWeeklyPercent),
           let tokens = inputs.observedTokens, tokens.isFinite, tokens > 0 {
            let credits = tokens / 1_000_000 * blend
            let candidate = credits / (used / 100)
            if candidate.isFinite, candidate > 0, candidate <= 100_000 {
                wce = candidate
                wceProvenance = .modelled
                wceNote = "Modelled from local tokens in the current weekly window."
            }
        }

        // MARK: Quota window ratio

        let usable = inputs.quotaWindowRatioSample.filter(\.isUsable)
        var qwr = baselineQuotaWindowRatio
        var qwrProvenance = TokenomicsProvenance.provisional
        var qwrNote = "Baseline from seven tasks; needs more snapshot intervals."

        let fiveSum = usable.reduce(0) { $0 + $1.fiveHourUsedDelta }
        let weekSum = usable.reduce(0) { $0 + $1.weeklyUsedDelta }
        if usable.count >= max(1, inputs.minimumSampleCount), weekSum > 0 {
            let candidate = fiveSum / weekSum
            if candidate.isFinite, candidate >= 1, candidate <= 50 {
                qwr = candidate
                qwrProvenance = .measured
                qwrNote = "Pooled from \(usable.count) snapshot interval\(usable.count == 1 ? "" : "s")."
            }
        }

        // MARK: Weekly token capacity

        var wtc = baselineWeeklyTokenCapacity
        var wtcProvenance = TokenomicsProvenance.provisional
        var wtcNote = "Modelled at a \(distribution.summary) token mix."

        let capacity = wce * 1_000_000 / blend
        if capacity.isFinite, capacity > 0, capacity <= 1e12 {
            wtc = capacity
            if wceProvenance == .modelled { wtcProvenance = .modelled }
        }

        // MARK: Credit-to-quota parity

        let purchased = inputs.purchasedCredits.isFinite && inputs.purchasedCredits > 0
            ? inputs.purchasedCredits
            : defaultPurchasedCredits

        var parity = purchased / max(wce, 0.001) * 100
        var parityProvenance = wceProvenance == .modelled
            ? TokenomicsProvenance.modelled
            : TokenomicsProvenance.provisional
        if !(parity.isFinite && parity > 0 && parity <= 1_000) {
            parity = 0
            parityProvenance = .provisional
        }
        let parityNote = String(
            format: "%.0f purchased credits against the weekly quota.", purchased
        )

        // MARK: USD

        let weeklyUSD = max(0, SolCreditModel.usd(forCredits: wce) ?? 0)
        let parityUSD = max(0, SolCreditModel.usd(forCredits: purchased) ?? 0)
        let fiveHourUSD = weeklyUSD / max(qwr, 0.001)
        let perMillion = wtc > 0 ? weeklyUSD / (wtc / 1_000_000) : 0

        return TokenomicsEstimate(
            weeklyCreditEquivalent: TokenomicsMetric(
                value: wce, provenance: wceProvenance, note: wceNote
            ),
            weeklyTokenCapacity: TokenomicsMetric(
                value: wtc, provenance: wtcProvenance, note: wtcNote
            ),
            creditToQuotaParity: TokenomicsMetric(
                value: parity, provenance: parityProvenance, note: parityNote
            ),
            quotaWindowRatio: TokenomicsMetric(
                value: qwr, provenance: qwrProvenance, note: qwrNote
            ),
            purchasedCredits: purchased,
            distribution: distribution,
            weeklyQuotaUSD: weeklyUSD,
            parityUSD: parityUSD,
            fiveHourUSD: fiveHourUSD.isFinite ? fiveHourUSD : 0,
            usdPerMillionTokens: perMillion.isFinite ? perMillion : 0
        )
    }

    /// Accepts only a finite percentage inside 0...100.
    static func sanitizedPercent(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0, value <= 100 else { return nil }
        return value
    }
}
