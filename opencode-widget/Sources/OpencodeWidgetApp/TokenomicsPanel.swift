import SwiftUI
import Charts
#if canImport(OpencodeWidgetShared)
import OpencodeWidgetShared
#endif

// MARK: - Formatting

enum TokenomicsFormat {
    static func credits(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "—" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = value < 100 ? 1 : 0
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.0f", value)
    }

    static func tokens(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "—" }
        if value >= 1_000_000_000 { return String(format: "%.2fB", value / 1_000_000_000) }
        if value >= 1_000_000 { return String(format: "%.2fM", value / 1_000_000) }
        if value >= 1_000 { return String(format: "%.1fK", value / 1_000) }
        return String(format: "%.0f", value)
    }

    static func percent(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return String(format: "%.2f%%", value)
    }

    static func ratio(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return String(format: "%.3f×", value)
    }

    static func usd(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        return String(format: "$%.2f", value)
    }
}

// MARK: - Panel

/// Credit economics for the ChatGPT Plus weekly quota.
///
/// Credit figures alone are opaque, so every tile also states what that value is
/// worth at the purchased rate (500 credits for USD 20).
struct TokenomicsPanel: View {
    let estimate: TokenomicsEstimate?
    let usage: UsageWindowSummary?
    let account: OpenAIQuota?
    let shares: [UsageWindow.Share]

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        Group {
            if let estimate {
                content(estimate)
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func content(_ estimate: TokenomicsEstimate) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("CHATGPT PLUS · GPT-6.2 SOL")
                    .font(.caption2.weight(.medium))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: columns, spacing: 10) {
                    TokenomicsTile(
                        title: "Weekly Credit Equivalent",
                        value: TokenomicsFormat.credits(estimate.weeklyCreditEquivalent.value),
                        detail: "cr / week",
                        usd: "\(TokenomicsFormat.usd(estimate.weeklyQuotaUSD)) / week",
                        provenance: estimate.weeklyCreditEquivalent.provenance,
                        note: estimate.weeklyCreditEquivalent.note
                    )
                    TokenomicsTile(
                        title: "Weekly Token Capacity",
                        value: TokenomicsFormat.tokens(estimate.weeklyTokenCapacity.value),
                        detail: "tokens · \(estimate.distribution.summary) mix",
                        usd: "\(TokenomicsFormat.usd(estimate.usdPerMillionTokens)) / 1M tokens",
                        provenance: estimate.weeklyTokenCapacity.provenance,
                        note: estimate.weeklyTokenCapacity.note
                    )
                    TokenomicsTile(
                        title: "Credit-to-Quota Parity",
                        value: TokenomicsFormat.percent(estimate.creditToQuotaParity.value),
                        companion: TokenomicsFormat.usd(estimate.weeklyQuotaUSD),
                        companionCaption: "week ≈",
                        detail: "\(TokenomicsFormat.credits(estimate.purchasedCredits)) credits = \(TokenomicsFormat.usd(estimate.parityUSD))",
                        usd: "",
                        provenance: estimate.creditToQuotaParity.provenance,
                        note: estimate.creditToQuotaParity.note
                    )
                    TokenomicsTile(
                        title: "Quota Window Ratio",
                        value: TokenomicsFormat.ratio(estimate.quotaWindowRatio.value),
                        detail: "one 5 h window",
                        usd: "≈ \(TokenomicsFormat.usd(estimate.fiveHourUSD)) per 5 h",
                        provenance: estimate.quotaWindowRatio.provenance,
                        note: estimate.quotaWindowRatio.note
                    )
                }

                usageSection(usage)
                accountSection(account)
                calibration(estimate)
                rateFooter
                Link("Open ChatGPT usage ↗", destination: URL(string: "https://chatgpt.com/usage")!)
                    .font(.caption2)
            }
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder
    private func accountSection(_ account: OpenAIQuota?) -> some View {
        if let account {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("ACCOUNT · OPENAI")
                        .font(.caption2.weight(.medium))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text("live")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.08))
                        .clipShape(Capsule())
                }
                Text(accountLine(account))
                    .font(.caption2)
                if let models = account.availableModels, !models.isEmpty {
                    Text("Models: " + models.joined(separator: ", "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func accountLine(_ account: OpenAIQuota) -> String {
        var parts: [String] = []
        if let plan = account.planType, !plan.isEmpty {
            parts.append(plan.prefix(1).uppercased() + plan.dropFirst())
        }
        if account.unlimitedCredits == true {
            parts.append("unlimited credits")
        } else if let balance = account.creditBalance {
            let usd = balance * SolCreditModel.usdPerCredit
            parts.append("\(TokenomicsFormat.credits(balance)) credits (\(TokenomicsFormat.usd(usd)))")
        }
        if let local = account.approxLocalMessages, let cloud = account.approxCloudMessages {
            parts.append("≈ \(local) local / \(cloud) cloud messages")
        }
        return parts.isEmpty ? "No account details returned." : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func usageSection(_ usage: UsageWindowSummary?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("USAGE · THIS WEEK")
                    .font(.caption2.weight(.medium))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text("local telemetry")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Capsule())
            }

            if let usage, !usage.isEmpty {
                HStack(alignment: .center, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 20) {
                            figure(TokenomicsFormat.tokens(usage.totalTokens), "tokens processed")
                            figure("\(usage.activeHours) / \(usage.windowHours) h", "active hours")
                            figure(TokenomicsFormat.tokens(usage.averagePerActiveHour), "per active hour")
                            Spacer(minLength: 0)
                        }
                        if let peak = usage.peakHour {
                            Text("Peak \(TokenomicsFormat.tokens(usage.peakTokens)) at \(peakLabel(peak))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !shares.isEmpty {
                        Spacer(minLength: 8)
                        sourceDonut
                    }
                }
            } else {
                Text("No local tokens recorded in this window yet.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text("Source: Codex, OpenCode and Hermes token logs — not ChatGPT account analytics.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var sourceDonut: some View {
        HStack(alignment: .center, spacing: 12) {
            Chart(shares) { share in
                SectorMark(
                    angle: .value("Tokens", share.tokens),
                    innerRadius: .ratio(0.62),
                    angularInset: 1.5
                )
                .cornerRadius(2)
                .foregroundStyle(by: .value("Source", sourceName(share.id)))
            }
            .chartLegend(.hidden)
            .chartForegroundStyleScale(
                domain: shares.map { sourceName($0.id) },
                range: shares.map { sourceColor($0.id) }
            )
            .frame(width: 116, height: 116)
            .overlay {
                VStack(spacing: 0) {
                    Text("7 days").font(.system(size: 11, weight: .semibold))
                    Text("by source").font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("Token distribution by source")

            VStack(alignment: .leading, spacing: 3) {
                ForEach(shares) { share in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(sourceColor(share.id))
                            .frame(width: 7, height: 7)
                        Text(sourceName(share.id))
                            .font(.caption2)
                        Spacer(minLength: 10)
                        Text(String(format: "%.1f%%", share.percent))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 168)
                }
            }
        }
    }

    private func sourceName(_ id: String) -> String {
        switch id {
        case "openCode": return "OpenCode"
        case "codex": return "Codex"
        case "hermes": return "Hermes"
        default: return id
        }
    }

    private func sourceColor(_ id: String) -> Color {
        switch id {
        case "openCode": return .blue
        case "codex": return .green
        case "hermes": return .orange
        default: return .gray
        }
    }

    private func figure(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(caption)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
    }

    private func peakLabel(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    private func calibration(_ estimate: TokenomicsEstimate) -> some View {        VStack(alignment: .leading, spacing: 4) {
            Text("Calibration")
                .font(.caption.weight(.semibold))
            statusRow("Published credit rates", "verified")
            statusRow(
                "5-hour / weekly ratio",
                estimate.quotaWindowRatio.provenance == .measured ? "measured" : "baseline"
            )
            statusRow(
                "Account token telemetry",
                estimate.weeklyCreditEquivalent.provenance == .modelled ? "in use" : "required"
            )
            statusRow(
                "Weekly credit equivalence",
                estimate.weeklyCreditEquivalent.provenance.label
            )
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func statusRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption2.weight(.medium))
                .monospacedDigit()
        }
    }

    private var rateFooter: some View {
        Text(
            "500 credits = \(TokenomicsFormat.usd(SolCreditModel.usdPerPack)) · "
            + "\(TokenomicsFormat.usd(SolCreditModel.usdPerCredit)) per credit · "
            + "input 50 / cached 2.5 / output 250 credits per 1M tokens"
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private var placeholder: some View {
        VStack(spacing: 6) {
            Image(systemName: "function")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text("Tokenomics needs one refresh")
                .font(.headline)
            Text("Credit rates and quota readings fill in after the next data refresh.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Tile

private struct TokenomicsTile: View {
    let title: String
    let value: String
    var companion: String? = nil
    var companionCaption: String? = nil
    let detail: String
    let usd: String
    let provenance: TokenomicsProvenance
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(provenance.label)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Capsule())
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(value)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let companion {
                    Spacer(minLength: 6)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(companion)
                            .font(.system(size: 26, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if let companionCaption {
                            Text(companionCaption)
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if !usd.isEmpty {
                Text(usd)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help(note)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value), \(detail), \(usd), \(provenance.label)")
    }
}
