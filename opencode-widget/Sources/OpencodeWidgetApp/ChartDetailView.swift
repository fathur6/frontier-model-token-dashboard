import SwiftUI
import Charts
#if canImport(OpencodeWidgetShared)
import OpencodeWidgetShared
#endif

// MARK: - Pure helpers

enum ChartDetailDomain {
    /// Full retained history, padded to at least one hour so a single sample
    /// still renders a sensible axis.
    static func range(
        for hours: [Date],
        fallbackEnd: Date = Date(),
        fallbackHours: Int = 24
    ) -> ClosedRange<Date> {
        let valid = hours.filter { $0.timeIntervalSinceReferenceDate.isFinite }
        guard let first = valid.min(), let last = valid.max() else {
            return fallbackEnd.addingTimeInterval(-Double(fallbackHours) * 3_600)...fallbackEnd
        }
        guard last.timeIntervalSince(first) >= 3_600 else {
            return first...first.addingTimeInterval(3_600)
        }
        return first...last
    }
}

enum ChartDetailLookup {
    static func nearestHour(to target: Date, in hours: [Date], tolerance: TimeInterval = 3_600) -> Date? {
        nearestItem(to: target, in: hours, hour: { $0 }, tolerance: tolerance)
    }

    static func nearestItem<T>(
        to target: Date,
        in items: [T],
        hour: (T) -> Date,
        tolerance: TimeInterval = 3_600
    ) -> T? {
        guard target.timeIntervalSinceReferenceDate.isFinite else { return nil }
        var best: T?
        var bestDelta = Double.infinity
        for item in items {
            let delta = abs(hour(item).timeIntervalSince(target))
            guard delta.isFinite else { continue }
            if delta < bestDelta {
                best = item
                bestDelta = delta
            }
        }
        guard bestDelta <= tolerance else { return nil }
        return best
    }
}

struct ChartDetailTooltipRow: Identifiable, Equatable, Sendable {
    var id: String { label }
    let label: String
    let value: String
}

struct ChartDetailTooltipContent: Equatable, Sendable {
    let title: String
    let rows: [ChartDetailTooltipRow]
}

enum ChartDetailTooltipFormat {
    static func tokenText(_ value: Double) -> String {
        let safe = value.isFinite ? max(0, value) : 0
        if safe < 1_000 {
            return "\(Int(safe.rounded())) tokens"
        }
        let compact = safe.formatted(.number.notation(.compactName).precision(.fractionLength(1)))
        let trimmed = compact.replacingOccurrences(of: ".0", with: "")
        return "\(trimmed) tokens"
    }

    static func usdText(_ value: Double) -> String {
        let safe = value.isFinite ? max(0, value) : 0
        return String(format: "$%.2f", safe)
    }

    static func percentText(_ value: Double) -> String {
        let safe = value.isFinite ? min(100, max(0, value)) : 0
        return String(format: "%.0f%% remaining", safe)
    }

    static func dateText(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    static func rangeText(_ range: ClosedRange<Date>) -> String {
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated)
        let start = range.lowerBound.formatted(style)
        let end = range.upperBound.formatted(style)
        return start == end ? start : "\(start) – \(end)"
    }
}

enum ChartDetailTooltip {
    static func usage(hour: Date, bucket: HourlyUsageBucket?) -> ChartDetailTooltipContent? {
        guard let bucket else { return nil }
        return ChartDetailTooltipContent(
            title: ChartDetailTooltipFormat.dateText(hour),
            rows: [
                ChartDetailTooltipRow(
                    label: "DeepSeek",
                    value: ChartDetailTooltipFormat.tokenText(Double(bucket.deepseekInputTokens))
                ),
                ChartDetailTooltipRow(
                    label: "OpenAI",
                    value: ChartDetailTooltipFormat.tokenText(Double(bucket.openAIInputTokens))
                )
            ]
        )
    }

    static func quota(
        hour: Date,
        deepseek: DeepSeekBalanceSnapshot?,
        openAI: OpenAIQuotaSnapshot?,
        consumption: HourlyUsageBucket?
    ) -> ChartDetailTooltipContent {
        let missing = "—"
        let rows = [
            ChartDetailTooltipRow(
                label: "DeepSeek",
                value: deepseek.map {
                    ChartDetailTooltipFormat.usdText($0.remainingRM / DeepSeekBalanceHistory.usdToMYR)
                } ?? missing
            ),
            ChartDetailTooltipRow(
                label: "OpenAI",
                value: openAI.map {
                    ChartDetailTooltipFormat.percentText($0.remainingPercent)
                } ?? missing
            ),
            ChartDetailTooltipRow(
                label: "Consumption",
                value: consumption.map {
                    let tokens = Double(max(Int64(0), $0.deepseekInputTokens))
                        + Double(max(Int64(0), $0.openAIInputTokens))
                    return ChartDetailTooltipFormat.tokenText(tokens)
                } ?? missing
            )
        ]
        return ChartDetailTooltipContent(title: ChartDetailTooltipFormat.dateText(hour), rows: rows)
    }
}

// MARK: - Combined detail view

/// One floating window with Quota on the left and Usage on the right. Hovering a
/// line shows that hour's values; hovering the consumption bars reports the bar's
/// token total. Both charts share one time window and pan together.
enum ChartDetailTab: String, CaseIterable, Identifiable {
    case charts = "Charts"
    case tokenomics = "Tokenomics"
    var id: String { rawValue }
}

struct ChartDetailView: View {
    var onClose: () -> Void = {}

    @State private var menuState: MenuBarState
    @State private var hoveredQuota: HoverState?
    @State private var hoveredUsage: HoverState?
    /// Seeded by whoever opens the panel, so the card and the charts can each
    /// land on their own tab without relying on cross-view observation.
    @State private var tab: ChartDetailTab
    @State private var windowEnd: Date?
    @State private var isFollowingLatest = true
    @State private var panAnchor: Date?

    private struct HoverState: Equatable {
        let hour: Date
        /// Pointer position inside the chart's coordinate space (not the window).
        let x: CGFloat
    }

    init(
        state: MenuBarState = .shared,
        initialTab: ChartDetailTab = .charts,
        onClose: @escaping () -> Void = {}
    ) {
        self.onClose = onClose
        _menuState = State(initialValue: state)
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            switch tab {
            case .charts:
                if isEmpty {
                    emptyState
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) {
                            quotaCard
                            usageCard
                        }
                        .frame(minWidth: 680)

                        ScrollView {
                            VStack(spacing: 14) {
                                quotaCard.frame(height: 230)
                                usageCard.frame(height: 230)
                            }
                        }
                    }
                }
            case .tokenomics:
                TokenomicsPanel(
                    estimate: menuState.tokenomics,
                    usage: menuState.usageSummary,
                    account: menuState.openAIQuota,
                    shares: menuState.usageShares
                )
            }

            footer
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onExitCommand(perform: onClose)
        .onChange(of: menuState.hourlyUsage) { _, _ in clearHover() }
        .onChange(of: menuState.deepseekBalanceHistory) { _, _ in clearHover() }
        .onChange(of: menuState.openAIQuotaHistory) { _, _ in clearHover() }
    }

    // MARK: Chrome

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Frontier Dashboard")
                    .font(.title3.weight(.semibold))
                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)

            Picker("View", selection: $tab) {
                ForEach(ChartDetailTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 210)
            .fixedSize()

            Button("Close", action: onClose)
                .buttonStyle(.borderless)
        }
    }

    private var subtitleText: String {
        switch tab {
        case .charts:
            return "\(rangeText) · hover a point or bar to inspect it"
        case .tokenomics:
            return "Credit economics at \(TokenomicsFormat.usd(SolCreditModel.usdPerCredit)) per credit · 168 h window"
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.draw")
                .font(.system(size: 9))
            Text("Drag either chart or use the arrows to pan · Esc closes")
                .font(.caption2)
            Spacer(minLength: 8)
            if tab == .charts, canPan {
                Button { shiftWindow(byHours: -24) } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                .help("Earlier")

                Button("Latest") {
                    isFollowingLatest = true
                    windowEnd = nil
                    clearHover()
                }
                .buttonStyle(.borderless)
                .font(.caption2)
                .disabled(isFollowingLatest)

                Button { shiftWindow(byHours: 24) } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(.borderless)
                .disabled(isFollowingLatest)
                .help("Later")
            }
        }
        .foregroundStyle(.secondary)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("No history yet")
                .font(.headline)
            Text("History fills in as the widget refreshes.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Cards

    private var quotaCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Quota")
                    .font(.headline)
                Spacer(minLength: 8)
                legend(name: "DeepSeek", color: .blue)
                legend(name: "OpenAI", color: .green)
                legend(name: "Consumption", color: .gray)
            }

            if menuState.deepseekBalanceHistory.isEmpty && menuState.openAIQuotaHistory.isEmpty {
                Text("Unavailable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                quotaChart
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.primary.opacity(0.06))
        .cornerRadius(8)
    }

    private var usageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Usage")
                    .font(.headline)
                Spacer(minLength: 8)
                legend(name: "DeepSeek", color: .blue)
                legend(name: "OpenAI", color: .green)
            }

            usageChart
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.primary.opacity(0.06))
        .cornerRadius(8)
    }

    private func legend(name: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(name)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Data

    private var isEmpty: Bool {
        menuState.hourlyUsage.isEmpty
            && menuState.deepseekBalanceHistory.isEmpty
            && menuState.openAIQuotaHistory.isEmpty
    }

    private var fullDomain: ClosedRange<Date> {
        ChartDetailDomain.range(
            for: menuState.deepseekBalanceHistory.map(\.hour)
                + menuState.openAIQuotaHistory.map(\.hour)
                + menuState.hourlyUsage.map(\.hour)
        )
    }

    private var visible: ClosedRange<Date> {
        visibleDomain(in: fullDomain)
    }

    private var canPan: Bool {
        fullDomain.upperBound.timeIntervalSince(fullDomain.lowerBound) > ChartDetailWindowLayout.visibleDomainSeconds
    }

    private var rangeText: String {
        ChartDetailTooltipFormat.rangeText(visible)
    }

    private func visibleDomain(in full: ClosedRange<Date>) -> ClosedRange<Date> {
        let upper = currentWindowEnd(in: full)
        let lower = max(full.lowerBound, upper.addingTimeInterval(-ChartDetailWindowLayout.visibleDomainSeconds))
        return lower...max(lower.addingTimeInterval(60), upper)
    }

    private func currentWindowEnd(in full: ClosedRange<Date>) -> Date {
        guard !isFollowingLatest, let windowEnd else { return full.upperBound }
        return min(full.upperBound, max(full.lowerBound, windowEnd))
    }

    private func pan(by translation: CGFloat, plotWidth: CGFloat, full: ClosedRange<Date>) {
        guard plotWidth > 0, translation.isFinite else { return }
        let base = panAnchor ?? currentWindowEnd(in: full)
        if panAnchor == nil { panAnchor = base }
        let hoursPerPoint = ChartDetailWindowLayout.visibleHours / Double(plotWidth)
        let deltaHours = -Double(translation) * hoursPerPoint
        setWindowEnd(base.addingTimeInterval(deltaHours * 3_600), full: full)
    }

    private func shiftWindow(byHours hours: Double) {
        setWindowEnd(currentWindowEnd(in: fullDomain).addingTimeInterval(hours * 3_600), full: fullDomain)
    }

    private func setWindowEnd(_ end: Date, full: ClosedRange<Date>) {
        let clamped = ChartDetailWindowLayout.clampedWindowEnd(end, in: full)
        isFollowingLatest = clamped >= full.upperBound
        windowEnd = clamped
        clearHover()
    }

    private func clearHover() {
        hoveredQuota = nil
        hoveredUsage = nil
    }

    // MARK: Usage chart

    private var usageChart: some View {
        let buckets = menuState.hourlyUsage
        let projection = UsageHistoryChartProjection(buckets: buckets, xDomain: visible)
        let hoveredBucket = hoveredUsage.flatMap {
            ChartDetailLookup.nearestItem(to: $0.hour, in: buckets, hour: \.hour)
        }

        return Chart {
            ForEach(projection.series, id: \.provider) { series in
                ForEach(series.points) { point in
                    LineMark(
                        x: .value("Hour", point.hour),
                        y: .value("Input tokens", point.plotTokens),
                        series: .value("Provider", series.provider.rawValue)
                    )
                    .foregroundStyle(by: .value("Provider", series.provider.rawValue))
                    .interpolationMethod(.linear)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }

            if let hoveredBucket {
                RuleMark(x: .value("Hour", hoveredBucket.hour))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))

                PointMark(
                    x: .value("Hour", hoveredBucket.hour),
                    y: .value("DeepSeek tokens", Double(hoveredBucket.deepseekInputTokens))
                )
                .foregroundStyle(Color.blue)
                .symbolSize(70)

                PointMark(
                    x: .value("Hour", hoveredBucket.hour),
                    y: .value(
                        "OpenAI tokens",
                        Double(hoveredBucket.openAIInputTokens)
                            / projection.openAIMaxTokens * projection.deepseekMaxTokens
                    )
                )
                .foregroundStyle(Color.green)
                .symbolSize(70)
            }
        }
        .chartForegroundStyleScale([
            UsageChartProvider.deepseek.rawValue: Color.blue,
            UsageChartProvider.openAI.rawValue: Color.green
        ])
        .chartLegend(.hidden)
        .chartXScale(domain: visible)
        .chartYScale(domain: projection.yDomain)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        VStack(spacing: 1) {
                            Text(date.formatted(.dateTime.day()))
                                .font(.system(size: 10, design: .monospaced))
                            Text(monthLabel(for: date))
                                .font(.system(size: 9, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: projection.axisTicks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel {
                    if let tokens = value.as(Double.self) {
                        Text(tokens.formatted(.number.notation(.compactName).precision(.fractionLength(0))))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color.blue)
                    }
                }
            }
            if projection.showsOpenAIScale {
                AxisMarks(position: .trailing, values: projection.axisTicks) { value in
                    AxisValueLabel {
                        if let plot = value.as(Double.self) {
                            Text(
                                projection.openAITokens(atPlotValue: plot)
                                    .formatted(.number.notation(.compactName).precision(.fractionLength(0)))
                            )
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color.green)
                        }
                    }
                }
            }
        }
        .chartOverlay { proxy in
            interactionOverlay(
                proxy: proxy,
                hover: $hoveredUsage,
                fullDomain: fullDomain,
                snap: { ChartDetailLookup.nearestHour(to: $0, in: buckets.map(\.hour)) },
                tooltip: { hour in
                    ChartDetailTooltip.usage(
                        hour: hour,
                        bucket: ChartDetailLookup.nearestItem(to: hour, in: buckets, hour: \.hour)
                    )
                }
            )
        }
    }

    // MARK: Quota chart

    private var quotaChart: some View {
        let deepseekSnapshots = menuState.deepseekBalanceHistory
        let openAISnapshots = menuState.openAIQuotaHistory
        let buckets = menuState.hourlyUsage
        let projection = RemainingQuotaChartProjection(
            deepseekSnapshots: deepseekSnapshots,
            openAISnapshots: openAISnapshots,
            hourlyUsage: buckets,
            xDomain: visible
        )
        let hours = Array(Set(
            deepseekSnapshots.map(\.hour) + openAISnapshots.map(\.hour) + buckets.map(\.hour)
        )).sorted()
        let hoveredHour = hoveredQuota.flatMap { ChartDetailLookup.nearestHour(to: $0.hour, in: hours) }

        return Chart {
            ForEach(projection.consumption) { point in
                BarMark(
                    x: .value("Hour", point.hour),
                    yStart: .value("Zero", 0),
                    yEnd: .value("Combined input tokens", point.y)
                )
                .foregroundStyle(
                    hoveredHour == point.hour
                        ? Color.primary.opacity(0.55)
                        : Color.gray.opacity(0.35)
                )
            }

            ForEach(projection.deepseekPoints) { point in
                LineMark(
                    x: .value("Hour", point.hour),
                    y: .value("Remaining", point.y),
                    series: .value("Series", point.series)
                )
                .foregroundStyle(by: .value("Series", point.series))
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }

            ForEach(projection.openAIPoints) { point in
                LineMark(
                    x: .value("Hour", point.hour),
                    y: .value("Remaining", point.y),
                    series: .value("Series", point.series)
                )
                .foregroundStyle(by: .value("Series", point.series))
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }

            if let hoveredHour {
                RuleMark(x: .value("Hour", hoveredHour))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))

                if let deepseek = ChartDetailLookup.nearestItem(
                    to: hoveredHour, in: deepseekSnapshots, hour: \.hour
                ) {
                    PointMark(
                        x: .value("Hour", deepseek.hour),
                        y: .value(
                            "DeepSeek remaining",
                            (deepseek.remainingRM / DeepSeekBalanceHistory.usdToMYR) / projection.usdAxisMax
                        )
                    )
                    .foregroundStyle(Color.blue)
                    .symbolSize(70)
                }

                if let openAI = ChartDetailLookup.nearestItem(
                    to: hoveredHour, in: openAISnapshots, hour: \.hour
                ) {
                    PointMark(
                        x: .value("Hour", openAI.hour),
                        y: .value("OpenAI remaining", openAI.remainingPercent / projection.percentAxisMax)
                    )
                    .foregroundStyle(Color.green)
                    .symbolSize(70)
                }
            }
        }
        .chartForegroundStyleScale([
            "DeepSeek": Color.blue,
            "OpenAI": Color.green
        ])
        .chartLegend(.hidden)
        .chartXScale(domain: visible)
        .chartYScale(domain: projection.plotYDomain)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        VStack(spacing: 1) {
                            Text(date.formatted(.dateTime.day()))
                                .font(.system(size: 10, design: .monospaced))
                            Text(monthLabel(for: date))
                                .font(.system(size: 9, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel {
                    if let plot = value.as(Double.self) {
                        Text(ChartDetailTooltipFormat.usdText(plot * projection.usdAxisMax))
                            .font(.system(size: 10, design: .monospaced))
                    }
                }
            }
        }
        .chartOverlay { proxy in
            interactionOverlay(
                proxy: proxy,
                hover: $hoveredQuota,
                fullDomain: fullDomain,
                snap: { ChartDetailLookup.nearestHour(to: $0, in: hours) },
                tooltip: { hour in
                    ChartDetailTooltip.quota(
                        hour: hour,
                        deepseek: ChartDetailLookup.nearestItem(to: hour, in: deepseekSnapshots, hour: \.hour),
                        openAI: ChartDetailLookup.nearestItem(to: hour, in: openAISnapshots, hour: \.hour),
                        consumption: ChartDetailLookup.nearestItem(to: hour, in: buckets, hour: \.hour)
                    )
                }
            )
        }
    }

    // MARK: Interaction

    private func interactionOverlay(
        proxy: ChartProxy,
        hover: Binding<HoverState?>,
        fullDomain: ClosedRange<Date>,
        snap: @escaping (Date) -> Date?,
        tooltip: @escaping (Date) -> ChartDetailTooltipContent?
    ) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let plotFrame = proxy.plotFrame else {
                                hover.wrappedValue = nil
                                return
                            }
                            let plot = geometry[plotFrame]
                            guard let date = proxy.value(atX: location.x - plot.minX, as: Date.self),
                                  let snapped = snap(date) else {
                                hover.wrappedValue = nil
                                return
                            }
                            hover.wrappedValue = HoverState(hour: snapped, x: location.x)
                        case .ended:
                            hover.wrappedValue = nil
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                guard let plotFrame = proxy.plotFrame else { return }
                                pan(
                                    by: value.translation.width,
                                    plotWidth: geometry[plotFrame].width,
                                    full: fullDomain
                                )
                            }
                            .onEnded { _ in panAnchor = nil }
                    )

                if let current = hover.wrappedValue, let content = tooltip(current.hour) {
                    ChartDetailTooltipCard(title: content.title, rows: content.rows)
                        .offset(x: tooltipX(current.x, width: geometry.size.width), y: 8)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.08), value: hover.wrappedValue)
        }
    }

    private func tooltipX(_ x: CGFloat, width: CGFloat) -> CGFloat {
        let cardWidth: CGFloat = 200
        let upper = max(4, width - cardWidth - 4)
        return min(max(4, x - cardWidth / 2), upper)
    }

    /// Month context appears once per calendar month so a week view is not a wall
    /// of repeated month names.
    private func monthLabel(for date: Date) -> String {
        Calendar.current.component(.day, from: date) == 1
            ? date.formatted(.dateTime.month(.abbreviated))
            : " "
    }
}

// MARK: - Tooltip card

struct ChartDetailTooltipCard: View {
    let title: String
    let rows: [ChartDetailTooltipRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)

            ForEach(rows) { row in
                HStack(spacing: 10) {
                    Text(row.label)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(row.value)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                }
            }
        }
        .padding(8)
        .frame(width: 200, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.primary.opacity(0.15), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }
}
