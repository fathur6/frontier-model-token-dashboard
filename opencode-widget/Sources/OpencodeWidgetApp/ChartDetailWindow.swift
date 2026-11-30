import AppKit
import SwiftUI

/// Pure layout math for the floating chart window. Kept free of window state so
/// the 70% screen rule and the pan clamp can be tested without a running app.
enum ChartDetailWindowLayout {
    /// Compact overlay anchored under the status item rather than a full-screen
    /// centred window, so it sits beside the menu bar and over the active app.
    static let maxWidth: CGFloat = 1_280
    static let maxHeight: CGFloat = 700
    static let minimumWidth: CGFloat = 760
    static let minimumHeight: CGFloat = 420
    static let edgeMargin: CGFloat = 12
    /// One week of history fills the popup; older hours are reached by panning.
    static let visibleHours: Double = 168
    static var visibleDomainSeconds: TimeInterval { visibleHours * 3_600 }

    /// Top-right anchored rectangle: its right edge sits near the status item and
    /// its top edge just under the menu bar, capped to a compact size.
    static func frame(in visibleFrame: CGRect) -> CGRect {
        let availableWidth = max(minimumWidth, visibleFrame.width - edgeMargin * 2)
        let availableHeight = max(minimumHeight, visibleFrame.height - edgeMargin * 2)
        let preferredWidth = max(minimumWidth, (visibleFrame.width * 0.72).rounded())
        let preferredHeight = max(minimumHeight, (visibleFrame.height * 0.62).rounded())
        let width = min(maxWidth, availableWidth, preferredWidth)
        let height = min(maxHeight, availableHeight, preferredHeight)
        return CGRect(
            x: visibleFrame.maxX - edgeMargin - width,
            y: visibleFrame.maxY - 8 - height,
            width: width,
            height: height
        )
    }

    /// Keeps a panned window inside the retained history.
    static func clampedWindowEnd(_ end: Date, in domain: ClosedRange<Date>) -> Date {
        let earliest = min(domain.upperBound, domain.lowerBound.addingTimeInterval(visibleDomainSeconds))
        return min(domain.upperBound, max(earliest, end))
    }
}

/// Owns the single floating panel. Both chart cards open the same combined view,
/// so the window is reused instead of stacking copies.
@MainActor
final class ChartDetailWindowController {
    static let shared = ChartDetailWindowController()

    private var panel: NSPanel?
    /// The status-item menu currently hosting the chart cards. Closing it first
    /// keeps menu tracking from holding key focus away from the detail panel.
    weak var statusMenu: NSMenu?

    private init() {}

    /// Called from a button inside the status-item menu. The short delay lets the
    /// menu finish tracking and close before the panel takes key focus.
    func scheduleShow() {
        Task { @MainActor [weak self] in
            self?.statusMenu?.cancelTracking()
            try? await Task.sleep(nanoseconds: 150_000_000)
            self?.show()
        }
    }

    func show() {
        let panel = self.panel ?? makePanel()
        let root = ChartDetailView(onClose: { [weak panel] in panel?.close() })

        // A fresh hosting view on every open resets the charts to the newest week.
        panel.contentView = NSHostingView(rootView: root)
        panel.setFrame(ChartDetailWindowLayout.frame(in: targetScreenFrame()), display: false)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Usage & Quota"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 760, height: 420)
        panel.backgroundColor = .windowBackgroundColor
        self.panel = panel
        return panel
    }

    private func targetScreenFrame() -> CGRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        return screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }
}
