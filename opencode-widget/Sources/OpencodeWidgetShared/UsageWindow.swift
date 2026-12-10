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
