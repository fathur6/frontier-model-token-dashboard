import SwiftUI
import AppKit
#if canImport(OpencodeWidgetShared)
import OpencodeWidgetShared
#endif

@Observable
@MainActor
class MenuBarState {
    static let shared = MenuBarState()
    var deepseekBalance: Double?
    var minimaxCredit: Double?
    var minimaxUsage: MiniMaxUsage?
    var openAIQuota: OpenAIQuota?
    var openAIWeeklyObservedAt: Date?
    var openAIFiveHourObservedAt: Date?
    var openAIEstimatedCost: Double?
    var usageHistoryWarning: String?
    var availableUpdate: UpdateInfo?
    var hourlyUsage: [HourlyUsageBucket] = []
    var deepseekBalanceHistory: [DeepSeekBalanceSnapshot] = []
    var openAIQuotaHistory: [OpenAIQuotaSnapshot] = []
    var tokenomics: TokenomicsEstimate?
    var usageSummary: UsageWindowSummary?
    var usageShares: [UsageWindow.Share] = []
    var lastUpdated: Date?
    private let estimatedCost: @MainActor (Date) -> Double?

    init(estimatedCost: @escaping @MainActor (Date) -> Double? = { resetDate in
        QuotaLedgerService.shared.activeOpenAIEstimatedCost(resetDate: resetDate)
    }) {
        self.estimatedCost = estimatedCost
    }

    func update(with cache: WidgetCache) {
        deepseekBalance = cache.deepseek.balance
        minimaxCredit = cache.minimaxCredit
        minimaxUsage = cache.minimaxUsage
        openAIQuota = cache.openAIQuota
        openAIWeeklyObservedAt = cache.openAIWeeklyObservedAt
        openAIFiveHourObservedAt = cache.openAIFiveHourObservedAt
        if let resetDate = cache.openAIQuota?.resetDate {
            openAIEstimatedCost = estimatedCost(resetDate)
        } else { openAIEstimatedCost = nil }
        hourlyUsage = cache.hourlyUsage
        usageHistoryWarning = cache.usageHistoryWarning
        deepseekBalanceHistory = cache.deepseekBalanceHistory
        openAIQuotaHistory = cache.openAIQuotaHistory
        lastUpdated = cache.lastUpdated
    }
}

@main
struct OpencodeWidgetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            ProviderSettingsView(
                preferences: ProviderPresentationContext.preferences,
                onCredentialsChanged: { appDelegate.requestRefresh() }
            )
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { appDelegate.showSettings() }
                    .keyboardShortcut(",")
            }
        }
    }
}

@MainActor
private enum ProviderPresentationContext {
    static let preferences = ProviderDisplayPreferences()
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    var refreshTimer: Timer?
    private var panels: DashboardPanels?
    private var defaultsObserver: NSObjectProtocol?
    private var isPrimaryInstance = true
    private var refreshInProgress = false
    private var refreshQueued = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A predecessor that is still shutting down must not strand this launch
        // without a menu bar item.
        guard SingleInstanceGuard.waitUntilSoleInstance(timeout: 2) else {
            isPrimaryInstance = false
            NSApp.terminate(nil)
            return
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A duplicate launch must not touch the menu bar or the shared cache.
        guard isPrimaryInstance else { return }

        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon()
        buildMenu()

        // Card visibility is stored in UserDefaults, so react to any change made
        // from the Settings window without waiting for the next data refresh.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateStatusIcon()
                self?.panels?.relayout()
            }
        }

        refreshData()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshData()
            }
        }
    }

    private func loadIcon(_ name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Resources") else { return nil }
        return NSImage(contentsOf: url)
    }

    private func updateStatusIcon() {
        // Called from a defaults observer as well, so tolerate early calls.
        guard statusItem != nil else { return }

        let state = MenuBarState.shared
        let visibleCards = ProviderCardLayout.visibleCards(preferences: ProviderPresentationContext.preferences)

        var icons: [NSImage] = []
        if visibleCards.contains(.deepseek), let icon = loadIcon("deepseek") { icons.append(icon) }
        if visibleCards.contains(.minimax), let icon = loadIcon("minimax") { icons.append(icon) }

        guard !icons.isEmpty else {
            // Every balance card is hidden but the menu must stay reachable.
            let fallback = NSImage(
                systemSymbolName: "chart.line.uptrend.xyaxis",
                accessibilityDescription: "Frontier Model Token Dashboard"
            )
            fallback?.isTemplate = true
            statusItem.button?.image = fallback
            statusItem.button?.imagePosition = .imageOnly
            return
        }

        let size: CGFloat = 14
        let gap: CGFloat = 2
        let totalWidth = size * CGFloat(icons.count) + gap * CGFloat(icons.count - 1)
        let img = NSImage(size: NSSize(width: totalWidth, height: size))
        img.lockFocus()
        for (index, icon) in icons.enumerated() {
            icon.draw(in: NSRect(x: (size + gap) * CGFloat(index), y: 0, width: size, height: size))
        }
        img.unlockFocus()
        img.isTemplate = state.deepseekBalance != nil || state.minimaxCredit != nil || state.minimaxUsage != nil

        statusItem.button?.image = img
        statusItem.button?.imagePosition = .imageOnly
    }

    private func buildMenu() {
        guard let button = statusItem.button else { return }
        let preferences = ProviderPresentationContext.preferences
        panels = DashboardPanels(
            anchor: button,
            content: MenuContent(
                preferences: preferences,
                onRefresh: { [weak self] in self?.refreshData() },
                onSettings: { [weak self] in self?.panels?.toggleSettings() },
                onOpenCharts: { [weak self] in self?.panels?.showCharts() },
                onOpenTokenomics: { [weak self] in self?.panels?.showTokenomics() }
            ),
            makeSettings: { [weak self] in
                ProviderSettingsView(preferences: preferences, onCredentialsChanged: { [weak self] in
                    self?.requestRefresh()
                })
            }
        )
        button.target = self
        button.action = #selector(toggleDashboard)
    }

    @objc private func toggleDashboard() {
        panels?.toggleDashboard()
    }

    func showSettings() {
        panels?.showSettings()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        panels?.relayout()
    }

    /// Invoked after a provider credential is saved or removed so the menu shows
    /// the new state immediately instead of waiting for the 900s refresh timer.
    func requestRefresh() {
        refreshData()
    }

    private func refreshData() {
        guard !refreshInProgress else {
            refreshQueued = true
            return
        }
        refreshInProgress = true
        Task { [weak self] in
            guard let self else { return }
            defer {
                refreshInProgress = false
                if refreshQueued {
                    refreshQueued = false
                    refreshData()
                }
            }
            let cache = await DataFetcher.refreshAll()
            let usage = await Task.detached { LocalUsageReader().fetch() }.value
            QuotaLedgerService.shared.recordRefresh(cache: cache, usage: usage)
            await QuotaLedgerService.shared.runMonthlyReportIfDue()
            let seeded = QuotaLedgerService.shared.seededCache(from: cache)
            DataStore.save(cache: seeded)
            updateMenuState(with: seeded)
            updateStatusIcon()
            await UpdateService.shared.publishAvailability()
            panels?.relayout()
        }
    }

    private func updateMenuState(with cache: WidgetCache) {
        MenuBarState.shared.update(with: cache)
        MenuBarState.shared.tokenomics = QuotaLedgerService.shared.tokenomicsEstimate(cache: cache)
        MenuBarState.shared.usageSummary = QuotaLedgerService.shared.usageSummary(cache: cache)
        MenuBarState.shared.usageShares = QuotaLedgerService.shared.usageShares(cache: cache)
    }
}

@MainActor
struct MenuContent: View {
    @State private var menuState = MenuBarState.shared
    @State private var chartOffsetHours = 0
    @State private var preferences: ProviderDisplayPreferences

    private let onRefresh: () -> Void
    private let onSettings: () -> Void
    private let onOpenCharts: () -> Void
    private let onOpenTokenomics: () -> Void

    init(
        preferences: ProviderDisplayPreferences,
        onRefresh: @escaping () -> Void,
        onSettings: @escaping () -> Void,
        onOpenCharts: @escaping () -> Void,
        onOpenTokenomics: @escaping () -> Void
    ) {
        _preferences = State(initialValue: preferences)
        self.onRefresh = onRefresh
        self.onSettings = onSettings
        self.onOpenCharts = onOpenCharts
        self.onOpenTokenomics = onOpenTokenomics
    }

    enum FooterAction: String {
        case refresh = "Refresh"
        case settings = "Settings"
        case quit = "Quit"
    }

    static let footerActions: [FooterAction] = [.refresh, .settings, .quit]

    static func visibleCards(preferences: ProviderDisplayPreferences) -> [ProviderID] {
        ProviderCardLayout.visibleCards(preferences: preferences)
    }

    static func quotaText(_ quota: OpenAIQuota?) -> String {
        remainingText(quota?.remainingPercent)
    }

    static func remainingText(_ percent: Double?) -> String {
        guard let percent, percent.isFinite, (0...100).contains(percent) else { return "Quota unavailable" }
        return String(format: "%.0f%% remaining", percent)
    }

    struct QuotaRow: Identifiable {
        var id: String { label }
        let label: String
        let remainingPercent: Double?
        let resetDate: Date?
        let cycleHours: Double
    }

    static func quotaRows(_ quota: OpenAIQuota?) -> [QuotaRow] {
        [QuotaRow(label: "5h", remainingPercent: quota?.fiveHourRemainingPercent, resetDate: quota?.fiveHourResetDate, cycleHours: 5),
         QuotaRow(label: "Weekly", remainingPercent: quota?.remainingPercent, resetDate: quota?.resetDate, cycleHours: 168)]
    }

    static func resetText(_ date: Date?) -> String {
        guard let date else { return "" }
        return "Resets " + date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    static func quotaStatusText(
        _ row: QuotaRow, observedAt: Date?, refreshedAt: Date?, now: Date
    ) -> String {
        guard row.remainingPercent != nil else { return "" }
        if let reset = row.resetDate, reset <= now {
            return "Reset passed · awaiting refresh"
        }
        let scheduledReset = resetText(row.resetDate)
        guard let observedAt, observedAt == refreshedAt, now.timeIntervalSince(observedAt) <= 30 * 60 else {
            return scheduledReset.isEmpty ? "Stale · awaiting refresh" : "Stale · " + scheduledReset
        }
        return scheduledReset
    }

    static func miniMaxPromptText(_ quota: MiniMaxUsage?) -> String {
        guard let quota, quota.totalPrompts > 0, (0...quota.totalPrompts).contains(quota.remainingPrompts) else {
            return "Prompts unavailable"
        }
        return quota.remainingPrompts.formatted() + " prompts left"
    }

    /// One MiniMax value as it will appear on the card.
    struct MiniMaxRow: Equatable {
        enum Style: Equatable {
            /// The primary figure, rendered as a headline.
            case value
            /// A secondary figure, rendered under the primary one.
            case detail
        }

        let text: String
        let style: Style
    }

    /// Builds the MiniMax card lines for the selected display mode.
    ///
    /// API credit and Coding Plan prompts are separate MiniMax products, so a
    /// mode that would show a figure the account does not have is only rendered
    /// as an explicit "unavailable" when the user asked for that figure alone.
    /// In `both`, a missing figure is simply omitted instead of adding noise.
    static func miniMaxRows(
        mode: ProviderDisplayPreferences.MiniMaxDisplayMode,
        credit: Double?,
        usage: MiniMaxUsage?
    ) -> [MiniMaxRow] {
        let hasCredit = credit.map { $0.isFinite } ?? false
        let hasPlan = miniMaxPromptText(usage) != "Prompts unavailable"
        var rows: [MiniMaxRow] = []

        switch mode {
        case .credit:
            if let credit, credit.isFinite {
                rows.append(MiniMaxRow(text: String(format: "$%.2f credit", credit), style: .value))
                rows.append(MiniMaxRow(text: String(format: "≈ RM%.2f", credit * Self.usdToMYR), style: .detail))
            } else {
                rows.append(MiniMaxRow(text: "Credit unavailable", style: .detail))
            }

        case .plan:
            rows.append(MiniMaxRow(text: miniMaxPromptText(usage), style: .value))

        case .both:
            if hasCredit, let credit {
                rows.append(MiniMaxRow(text: String(format: "$%.2f credit", credit), style: .value))
                rows.append(MiniMaxRow(text: String(format: "≈ RM%.2f", credit * Self.usdToMYR), style: .detail))
            }
            if hasPlan {
                rows.append(MiniMaxRow(text: miniMaxPromptText(usage), style: .detail))
            }
            if rows.isEmpty {
                rows.append(MiniMaxRow(text: "Unavailable", style: .detail))
            }
        }

        return rows
    }

    static func estimatedCostText(_ cost: Double?) -> String {
        guard let cost, cost.isFinite else { return "Est. unavailable" }
        return String(format: "Est. $%.2f", cost)
    }

    static func elapsedText(resetDate: Date?, now: Date = Date()) -> String? {
        guard let resetDate else { return nil }
        let hours = QuotaResetTimeline(resetDate: resetDate).elapsedHours(at: now)
        return String(format: "%.0fh of 168h", hours)
    }

    static func previousOffset(current: Int, historyCount: Int) -> Int {
        min(current + ChartWindow.stepHours, ChartWindow.maximumOffset(for: historyCount))
    }

    static func nextOffset(current: Int) -> Int {
        max(0, current - ChartWindow.stepHours)
    }

    var body: some View {
        let historyCount = menuState.hourlyUsage.count
        let newestHour = menuState.hourlyUsage.last?.hour ?? Date()
        let chartRange = ChartWindow.range(endingAt: newestHour, offsetHours: chartOffsetHours)
        let usageBuckets = menuState.hourlyUsage.filter { chartRange.contains($0.hour) }
        let balanceSnapshots = menuState.deepseekBalanceHistory.filter { chartRange.contains($0.hour) }
        let openAISnapshots = menuState.openAIQuotaHistory.filter { chartRange.contains($0.hour) }
        let visibleCards = Self.visibleCards(preferences: preferences)

        VStack(spacing: 0) {
            if visibleCards.contains(.deepseek) || visibleCards.contains(.minimax) {
                HStack(spacing: 8) {
                    if visibleCards.contains(.deepseek) {
                        balanceCard(title: "DeepSeek", balance: menuState.deepseekBalance) {
                            NSWorkspace.shared.open(URL(string: "https://platform.deepseek.com/usage")!)
                        }
                    }
                    if visibleCards.contains(.minimax) {
                        miniMaxCard {
                            NSWorkspace.shared.open(URL(string: "https://platform.minimax.io/console/recharge-records?operation=RECHARGE&type=SUCCESS")!)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
            }

            if visibleCards.contains(.openAI) {
                Button(action: onOpenTokenomics) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("OpenAI").font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Text(Self.estimatedCostText(menuState.openAIEstimatedCost))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        ForEach(Self.quotaRows(menuState.openAIQuota)) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.label).font(.caption).foregroundColor(.secondary)
                                Text(Self.remainingText(row.remainingPercent))
                                    .font(.headline).fontWeight(.semibold).monospacedDigit()
                                QuotaResetBar(remainingPercent: row.remainingPercent, resetDate: row.resetDate, cycleHours: row.cycleHours)
                                    .padding(.top, 2)
                                TimelineView(.periodic(from: .now, by: 60)) { context in
                                    let observedAt = row.cycleHours == 5
                                        ? menuState.openAIFiveHourObservedAt : menuState.openAIWeeklyObservedAt
                                    Text(Self.quotaStatusText(
                                        row, observedAt: observedAt, refreshedAt: menuState.lastUpdated, now: context.date
                                    ))
                                    .font(.caption2).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .background(Color.primary.opacity(0.06))
                .cornerRadius(6)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .help("Open Tokenomics")
            }

            HStack {
                Button {
                    chartOffsetHours = Self.previousOffset(current: chartOffsetHours, historyCount: historyCount)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.plain)
                .disabled(chartOffsetHours == ChartWindow.maximumOffset(for: historyCount))

                Spacer()

                Button {
                    chartOffsetHours = Self.nextOffset(current: chartOffsetHours)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.plain)
                .disabled(chartOffsetHours == 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            Button(action: onOpenCharts) {
                UsageHistoryChart(buckets: usageBuckets, xDomain: chartRange, showsExpandHint: true)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .help("Click to open the large Usage + Quota charts")
            .padding(.horizontal, 12)
            .padding(.top, 4)

            if let warning = menuState.usageHistoryWarning {
                Text(warning).font(.caption2).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.top, 4)
            }

            if let update = menuState.availableUpdate {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle")
                    Text("v\(update.version) available")
                    Spacer()
                    Button("Update") { NSWorkspace.shared.open(update.releaseURL) }
                        .buttonStyle(.plain)
                    Button {
                        UpdateService.shared.skip(version: update.version)
                        menuState.availableUpdate = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .font(.caption2)
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .help(update.notes.isEmpty ? "Open the release page" : update.notes)
            }

            Button(action: onOpenCharts) {
                RemainingQuotaChart(
                    deepseekSnapshots: balanceSnapshots,
                    openAISnapshots: openAISnapshots,
                    hourlyUsage: usageBuckets,
                    xDomain: chartRange,
                    showsExpandHint: true
                )
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .help("Click to open the large Usage + Quota charts")
            .padding(.horizontal, 12)
            .padding(.top, 8)

            Divider().padding(.vertical, 8)

            VStack(spacing: 2) {
                Button("Refresh", action: onRefresh)
                    .buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 4).keyboardShortcut("r")
                Divider()
                Button("Settings", action: onSettings)
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                Divider()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 4).keyboardShortcut("q")
                Divider()
                versionLabel
                    .padding(.top, 2)
            }
            .padding(.bottom, 6)
        }
        .frame(width: DashboardPanelLayout.dashboardWidth)
        .onChange(of: menuState.hourlyUsage) { _, history in
            chartOffsetHours = min(chartOffsetHours, ChartWindow.maximumOffset(for: history.count))
        }
    }

    /// Version readout in the same compact monospaced style Aman uses in Hermes:
    /// `# v1.5.3 (build 9)`, switching to `# v1.5.3 (update)` when a release is waiting.
    @ViewBuilder
    private var versionLabel: some View {
        if let update = menuState.availableUpdate {
            Button {
                NSWorkspace.shared.open(update.releaseURL)
            } label: {
                Text("# v\(AppVersion.short) (update)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.green)
            }
            .buttonStyle(.plain)
            .help("Open the v\(update.version) release page")
        } else {
            Text("# v\(AppVersion.short) (build \(AppVersion.build))")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private static let usdToMYR: Double = 4.5

    private func miniMaxCard(action: @escaping () -> Void) -> some View {
        let rows = Self.miniMaxRows(
            mode: preferences.miniMaxDisplayMode(),
            credit: menuState.minimaxCredit,
            usage: menuState.minimaxUsage
        )
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MiniMax").font(.caption).foregroundColor(.secondary)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    switch row.style {
                    case .value:
                        Text(row.text)
                            .font(.headline).fontWeight(.semibold).monospacedDigit()
                    case .detail:
                        Text(row.text)
                            .font(.caption2).foregroundColor(.secondary).monospacedDigit()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .buttonStyle(.plain)
        .background(Color.primary.opacity(0.06))
        .cornerRadius(6)
    }

    private func balanceCard(title: String, balance: Double?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundColor(.secondary)
                if let balance {
                    Text(String(format: "$%.2f", balance))
                        .font(.headline).fontWeight(.semibold).monospacedDigit()
                    Text(String(format: "RM%.2f", balance * Self.usdToMYR))
                        .font(.caption2).foregroundColor(.secondary).monospacedDigit()
                } else {
                    Text("--").font(.headline).fontWeight(.semibold).monospacedDigit()
                    Text("RM--").font(.caption2).foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .buttonStyle(.plain)
        .background(Color.primary.opacity(0.06))
        .cornerRadius(6)
    }
}
