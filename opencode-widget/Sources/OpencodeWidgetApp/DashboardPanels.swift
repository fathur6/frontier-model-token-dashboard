import AppKit
import SwiftUI

/// Screen coordinates are in AppKit points, including on secondary displays.
enum DashboardPanelLayout {
    static let dashboardWidth: CGFloat = 220
    static let settingsContentSize = CGSize(width: 440, height: 600)
    static let edgeInset: CGFloat = 8
    static let gap: CGFloat = 10

    static func dashboardFrame(anchor: CGRect, visible: CGRect, height: CGFloat) -> CGRect {
        let width = min(dashboardWidth, visible.width)
        let inset = min(edgeInset, (visible.width - width) / 2)
        let x = min(max(anchor.midX - width / 2, visible.minX + inset), visible.maxX - inset - width)
        let top = min(anchor.minY - edgeInset, visible.maxY - edgeInset)
        let height = max(1, min(height, top - visible.minY - edgeInset))
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

    static func dockedFrames(dashboard: CGRect, visible: CGRect, preferredSize: CGSize)
        -> (start: CGRect, end: CGRect)? {
        let left = dashboard.minX - visible.minX - edgeInset - gap
        let right = visible.maxX - dashboard.maxX - edgeInset - gap
        let useLeft = left >= preferredSize.width || (right < preferredSize.width && left >= right)
        let width = min(preferredSize.width, useLeft ? left : right)
        let height = min(preferredSize.height, dashboard.maxY - visible.minY - edgeInset)
        guard width > 0, height > 0 else { return nil }

        let end = CGRect(
            x: useLeft ? dashboard.minX - gap - width : dashboard.maxX + gap,
            y: dashboard.maxY - height,
            width: width,
            height: height
        )
        return (end.offsetBy(dx: useLeft ? 28 : -28, dy: 0), end)
    }
}

@MainActor
final class DashboardPanels: NSObject, NSWindowDelegate {
    private weak var anchor: NSStatusBarButton?
    private let dashboard: DashboardPanel
    private let dashboardContent: NSHostingView<MenuContent>
    private let scroll: NSScrollView
    private let makeSettings: () -> ProviderSettingsView
    private enum DockedContent { case settings, charts, tokenomics }

    private struct DockedPanel {
        let content: DockedContent
        let window: DashboardPanel
        var resizedSize: CGSize?
    }

    private var docked: DockedPanel?
    private var localMonitor: Any?
    private var outsideMonitor: Any?

    init(anchor: NSStatusBarButton, content: MenuContent, makeSettings: @escaping () -> ProviderSettingsView) {
        self.anchor = anchor
        self.makeSettings = makeSettings
        dashboard = DashboardPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        dashboardContent = NSHostingView(rootView: content)
        scroll = NSScrollView()
        super.init()

        dashboard.title = "Frontier Model Token Dashboard"
        dashboard.isOpaque = false
        dashboard.backgroundColor = .clear
        dashboard.hasShadow = true
        dashboard.level = .popUpMenu
        configure(dashboard)

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = dashboardContent
        scroll.frame = background.bounds
        scroll.autoresizingMask = [.width, .height]
        background.addSubview(scroll)
        dashboard.contentView = background
    }

    func toggleDashboard() {
        if dashboard.isVisible {
            dismiss()
        } else {
            showDashboard()
        }
    }

    func toggleSettings() {
        if let docked, docked.content == .settings {
            docked.window.close()
        } else {
            show(.settings)
        }
    }
    func showSettings() { show(.settings) }

    func showCharts() { show(.charts) }

    /// Pressing the OpenAI card opens the same panel, built on Tokenomics.
    func showTokenomics() { show(.tokenomics) }

    private func show(_ content: DockedContent) {
        guard dashboard.isVisible || showDashboard(),
              let visible = anchor?.window?.screen?.visibleFrame else { return }
        if let docked, docked.content == content {
            docked.window.makeKeyAndOrderFront(nil)
            return
        }

        var style: NSWindow.StyleMask = [.titled, .closable, .nonactivatingPanel]
        if content != .settings { style.insert(.resizable) }
        let panel = DashboardPanel(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
        panel.isMovable = false
        panel.delegate = self
        configure(panel)

        let host: NSView
        switch content {
        case .settings:
            panel.title = "Frontier Model Token Dashboard Settings"
            let settingsHost = NSHostingView(rootView: makeSettings())
            settingsHost.sizingOptions = []
            host = settingsHost
        case .charts, .tokenomics:
            panel.title = "Usage & Quota"
            let initialTab: ChartDetailTab = content == .tokenomics ? .tokenomics : .charts
            let chartHost = NSHostingView(rootView: ChartDetailView(initialTab: initialTab, onClose: { [weak panel] in panel?.close() }))
            chartHost.sizingOptions = []
            host = chartHost
        }
        panel.contentView = host

        let next = DockedPanel(content: content, window: panel)
        guard let frames = dockedFrames(for: next, visible: visible) else { return }
        docked?.window.close()
        docked = next
        updateChartMinimumSize(next, frame: frames.end)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.setFrame(reduceMotion ? frames.end : frames.start, display: false)
        panel.alphaValue = reduceMotion ? 1 : 0
        panel.makeKeyAndOrderFront(nil)

        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                panel.animator().setFrame(frames.end, display: true)
                panel.animator().alphaValue = 1
            }
        }
    }

    func relayout() {
        guard dashboard.isVisible, let visible = resizeDashboard(), let docked,
              let frames = dockedFrames(for: docked, visible: visible) else { return }
        if frames.end != docked.window.frame {
            updateChartMinimumSize(docked, frame: frames.end)
            docked.window.setFrame(frames.end, display: true)
        }
    }

    func dismiss() {
        dashboard.orderOut(nil)
        docked?.window.close()
        anchor?.state = .off
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        localMonitor = nil
        outsideMonitor = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === docked?.window else { return }
        docked = nil
        if dashboard.isVisible { dashboard.makeKey() }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === docked?.window else { return }
        docked?.resizedSize = window.frame.size
        relayout()
    }

    @discardableResult
    private func showDashboard() -> Bool {
        guard resizeDashboard() != nil else { return false }
        dashboard.makeKeyAndOrderFront(nil)
        let clip = scroll.contentView
        let top = clip.isFlipped ? 0 : max(0, dashboardContent.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: top))
        scroll.reflectScrolledClipView(clip)
        anchor?.state = .on
        installDismissalMonitors()
        return true
    }

    private func resizeDashboard() -> CGRect? {
        guard let anchor, let window = anchor.window, let screen = window.screen else { return nil }
        dashboardContent.layoutSubtreeIfNeeded()
        let size = dashboardContent.fittingSize
        dashboardContent.frame.size = size
        let anchorRect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let visible = screen.visibleFrame
        let frame = DashboardPanelLayout.dashboardFrame(anchor: anchorRect, visible: visible, height: size.height)
        if frame != dashboard.frame {
            dashboard.setFrame(frame, display: true)
        }
        return visible
    }

    private func dockedFrames(for panel: DockedPanel, visible: CGRect) -> (start: CGRect, end: CGRect)? {
        let preferredSize: CGSize
        switch panel.content {
        case .settings:
            let content = CGRect(origin: .zero, size: DashboardPanelLayout.settingsContentSize)
            preferredSize = panel.window.frameRect(forContentRect: content).size
        case .charts, .tokenomics:
            preferredSize = panel.resizedSize ?? ChartDetailWindowLayout.preferredSize(in: visible)
        }
        return DashboardPanelLayout.dockedFrames(dashboard: dashboard.frame, visible: visible, preferredSize: preferredSize)
    }

    private func updateChartMinimumSize(_ panel: DockedPanel, frame: CGRect) {
        guard panel.content != .settings else { return }
        panel.window.minSize = NSSize(
            width: min(ChartDetailWindowLayout.minimumWidth, frame.width),
            height: min(ChartDetailWindowLayout.minimumHeight, frame.height)
        )
    }

    private func configure(_ panel: NSPanel) {
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    private func installDismissalMonitors() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [clicks, .keyDown]) { [weak self] event in
            guard let self else { return event }
            let inDockedPanel = docked != nil && event.window === docked?.window
            if event.type == .keyDown {
                guard event.keyCode == 53, event.window === dashboard || inDockedPanel else { return event }
                if let docked { docked.window.close() } else { dismiss() }
                return nil
            }
            if event.window !== dashboard && !inDockedPanel && event.window !== anchor?.window {
                dismiss()
            }
            return event
        }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            Task { @MainActor [weak self] in self?.dismiss() }
        }
    }
}

private final class DashboardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
