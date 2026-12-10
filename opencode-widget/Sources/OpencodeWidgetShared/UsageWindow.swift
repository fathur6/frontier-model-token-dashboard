import Foundation

/// What this account actually processed inside one quota window, from local
/// token telemetry. This is not ChatGPT account analytics: OpenAI exposes no
/// API for message counts or per-feature usage.
public struct UsageWindowSummary: Equatable, Sendable {
    public let totalTokens: Double
    public let activeHours: Int
    public let windowHours: Int
    public let peakHour: Date?
    public let peakTokens: Double

    public init(
        totalTokens: Double,
        activeHours: Int,
        windowHours: Int,
        peakHour: Date?,
        peakTokens: Double
    ) {
        self.totalTokens = totalTokens
        self.activeHours = activeHours
        self.windowHours = windowHours
        self.peakHour = peakHour
        self.peakTokens = peakTokens
    }

    /// Average tokens per hour that had any activity, so idle hours do not
    /// dilute the figure into something that looks like a unit error.
    public var averagePerActiveHour: Double {
        activeHours > 0 ? totalTokens / Double(activeHours) : 0
    }

    public var isEmpty: Bool { totalTokens <= 0 }
}

public enum UsageWindow {
    /// One slice of the distribution donut.
    public struct Share: Equatable, Sendable, Identifiable {
        public let id: String
        public let tokens: Double
        public let fraction: Double

        public init(id: String, tokens: Double, fraction: Double) {
            self.id = id
            self.tokens = tokens
            self.fraction = fraction
        }

        public var percent: Double { fraction * 100 }
    }

    /// Turns per-source token totals into ordered slices, largest first.
    /// Non-positive and non-finite totals are dropped so an empty source never
    /// claims a slice.
    public static func shares(from totals: [String: Double]) -> [Share] {
        let usable = totals.filter { $0.value.isFinite && $0.value > 0 }
        let total = usable.values.reduce(0, +)
        guard total > 0, total.isFinite else { return [] }
        return usable
            .map { Share(id: $0.key, tokens: $0.value, fraction: $0.value / total) }
            .sorted { $0.tokens == $1.tokens ? $0.id < $1.id : $0.tokens > $1.tokens }
    }
    /// Accepts one entry per observed hour; hours outside the window are the
    /// caller's responsibility. Non-finite or negative counts are treated as 0.
    public static func summarize(_ points: [(hour: Date, tokens: Double)]) -> UsageWindowSummary {
        var total = 0.0
        var active = 0
        var peakHour: Date?
        var peakTokens = 0.0

        for point in points {
            guard point.tokens.isFinite, point.tokens > 0,
                  point.hour.timeIntervalSinceReferenceDate.isFinite else { continue }
            total += point.tokens
            active += 1
            if point.tokens > peakTokens {
                peakTokens = point.tokens
                peakHour = point.hour
            }
        }

        return UsageWindowSummary(
            totalTokens: total,
            activeHours: active,
            windowHours: Int(SolCreditModel.cycleHours),
            peakHour: peakHour,
            peakTokens: peakTokens
        )
    }
}
