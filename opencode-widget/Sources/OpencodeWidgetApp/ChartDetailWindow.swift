import Foundation

/// Preferred chart size and time-domain limits, independent of the dock position.
enum ChartDetailWindowLayout {
    static let maxWidth: CGFloat = 1_280
    static let maxHeight: CGFloat = 700
    static let minimumWidth: CGFloat = 760
    static let minimumHeight: CGFloat = 420
    /// One week of history fills the popup; older hours are reached by panning.
    static let visibleHours: Double = 168
    static var visibleDomainSeconds: TimeInterval { visibleHours * 3_600 }

    static func preferredSize(in visibleFrame: CGRect) -> CGSize {
        CGSize(
            width: min(maxWidth, max(minimumWidth, (visibleFrame.width * 0.72).rounded())),
            height: min(maxHeight, max(minimumHeight, (visibleFrame.height * 0.62).rounded()))
        )
    }

    /// Keeps a panned window inside the retained history.
    static func clampedWindowEnd(_ end: Date, in domain: ClosedRange<Date>) -> Date {
        let earliest = min(domain.upperBound, domain.lowerBound.addingTimeInterval(visibleDomainSeconds))
        return min(domain.upperBound, max(earliest, end))
    }
}
