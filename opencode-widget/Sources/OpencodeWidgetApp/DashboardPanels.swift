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

    static func settingsFrames(dashboard: CGRect, visible: CGRect, preferredSize: CGSize)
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
    private var settings: DashboardPanel?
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
        if settings?.isVisible == true {
            settings?.close()
            return
        }
        showSettings()
    }

    func showSettings() {
        guard dashboard.isVisible || showDashboard() else { return }
        guard let visible = anchor?.window?.screen?.visibleFrame else { return }
        if let settings, settings.isVisible {
            settings.makeKeyAndOrderFront(nil)
            return
        }

        let panel = DashboardPanel(contentRect: CGRect(origin: .zero, size: DashboardPanelLayout.settingsContentSize),
                                   styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Frontier Model Token Dashboard Settings"
        panel.isMovable = false
        panel.delegate = self
        configure(panel)
        let host = NSHostingView(rootView: makeSettings())
        host.sizingOptions = []
        panel.contentView = host
        guard let frames = settingsFrames(for: panel, visible: visible) else { return }
        settings = panel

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
        guard dashboard.isVisible, let visible = resizeDashboard(), let settings, settings.isVisible,
              let frames = settingsFrames(for: settings, visible: visible) else { return }
        if frames.end != settings.frame {
            settings.setFrame(frames.end, display: true)
        }
    }

    func dismiss() {
        dashboard.orderOut(nil)
        settings?.close()
        anchor?.state = .off
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        localMonitor = nil
        outsideMonitor = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === settings else { return }
        settings = nil
        if dashboard.isVisible { dashboard.makeKey() }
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

    private func settingsFrames(for panel: NSWindow, visible: CGRect) -> (start: CGRect, end: CGRect)? {
        let preferredFrame = panel.frameRect(forContentRect: CGRect(origin: .zero, size: DashboardPanelLayout.settingsContentSize))
        return DashboardPanelLayout.settingsFrames(dashboard: dashboard.frame, visible: visible, preferredSize: preferredFrame.size)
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
            let inSettings = settings != nil && event.window === settings
            if event.type == .keyDown {
                guard event.keyCode == 53, event.window === dashboard || inSettings else { return event }
                if let settings, settings.isVisible { settings.close() } else { dismiss() }
                return nil
            }
            if event.window !== dashboard && !inSettings && event.window !== anchor?.window {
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
