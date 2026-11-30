import AppKit
import SwiftUI
#if canImport(OpencodeWidgetShared)
import OpencodeWidgetShared
#endif

@MainActor
struct ProviderSettingsView: View {
    @State private var preferences: ProviderDisplayPreferences
    @State private var coordinator: ProviderSetupCoordinator
    @State private var expandedProviders: Set<ProviderID> = []
    @State private var candidateKeys: [ProviderID: String] = [:]
    @State private var reportEnabled: Bool
    @State private var reportRecipient: String

    private let monthlyReportStore: MonthlyReportStore
    private let onCredentialsChanged: @MainActor () -> Void

    @MainActor
    init(
        preferences: ProviderDisplayPreferences,
        monthlyReportStore: MonthlyReportStore = .shared,
        onCredentialsChanged: @escaping @MainActor () -> Void = {}
    ) {
        self.init(
            preferences: preferences,
            coordinator: ProviderSetupCoordinator(),
            monthlyReportStore: monthlyReportStore,
            onCredentialsChanged: onCredentialsChanged
        )
    }

    @MainActor
    init(
        preferences: ProviderDisplayPreferences,
        coordinator: ProviderSetupCoordinator,
        monthlyReportStore: MonthlyReportStore = .shared,
        onCredentialsChanged: @escaping @MainActor () -> Void = {}
    ) {
        let report = monthlyReportStore.load()
        _preferences = State(initialValue: preferences)
        _coordinator = State(initialValue: coordinator)
        _reportEnabled = State(initialValue: report.isEnabled)
        _reportRecipient = State(initialValue: report.recipient)
        self.monthlyReportStore = monthlyReportStore
        self.onCredentialsChanged = onCredentialsChanged
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Providers")
                    .font(.title2.weight(.semibold))
                Text("Choose cards for the menu and securely configure provider access.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                ForEach(ProviderID.allCases, id: \.self) { provider in
                    providerRow(provider)
                    if provider != .openAI {
                        Divider()
                    }
                }

                Divider()
                monthlyReportSection
            }
            .padding(20)
        }
        .frame(minWidth: 440, idealWidth: 440, maxWidth: 440, minHeight: 600, idealHeight: 600, maxHeight: 900)
        .scrollIndicators(.visible)
        .background(SettingsWindowSizer())
        // The app is an LSUIElement accessory, so the window can otherwise open
        // behind whatever app is frontmost and look like nothing happened.
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
        .task { await coordinator.loadStoredStatuses() }
    }

    @ViewBuilder
    private func providerRow(_ provider: ProviderID) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title(for: provider))
                        .font(.headline)
                    Text(statusText(for: provider))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Show card", isOn: visibilityBinding(for: provider))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityLabel("Show \(title(for: provider)) card")
            }

            switch provider {
            case .deepseek, .minimax:
                HStack(spacing: 8) {
                    Button(expandedProviders.contains(provider) ? "Hide setup" : "Configure") {
                        toggleSetup(for: provider)
                    }
                    .buttonStyle(.bordered)

                    Button("Remove", role: .destructive) {
                        Task {
                            await coordinator.removeCredential(for: provider)
                            guard coordinator.status(for: provider) == .removed else { return }
                            candidateKeys[provider] = ""
                            onCredentialsChanged()
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(coordinator.isSaving(provider))
                }

                if expandedProviders.contains(provider) {
                    VStack(alignment: .leading, spacing: 8) {
                        SecureField("API key", text: candidateBinding(for: provider))
                            .textFieldStyle(.roundedBorder)
                            .disabled(coordinator.isSaving(provider))

                        HStack(spacing: 8) {
                            Button {
                                let candidate = candidateKeys[provider, default: ""]
                                Task {
                                    await coordinator.save(candidate: candidate, for: provider)
                                    guard coordinator.status(for: provider) == .saved else { return }
                                    // Never keep a stored secret visible in the field.
                                    candidateKeys[provider] = ""
                                    onCredentialsChanged()
                                }
                            } label: {
                                if coordinator.isSaving(provider) {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Validate & Save")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(candidateKeys[provider, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || coordinator.isSaving(provider))

                            Text(coordinator.statusText(for: provider))
                                .font(.caption)
                                .foregroundStyle(statusColor(for: coordinator.status(for: provider)))
                        }
                    }
                }
            case .openAI:
                Text("ChatGPT Plus quota requires a Codex session. Copy the command, run it yourself, then reopen Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("Copy codex login") {
                        coordinator.copyCodexLoginCommand()
                    }
                    .buttonStyle(.bordered)
                    Text("Copies a command only; it never starts authentication.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Monthly report

    private var monthlyReportSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Monthly report")
                .font(.title2.weight(.semibold))
            Text("On the last day of each month the widget emails that month's hourly quota records as a CSV. Enter the address that should receive it.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Toggle("Email the monthly report", isOn: reportEnabledBinding)
                .toggleStyle(.switch)

            TextField("you@example.com", text: reportRecipientBinding)
                .textFieldStyle(.roundedBorder)
                .disabled(!reportEnabled)
                .accessibilityLabel("Monthly report recipient email")

            reportStatus
        }
    }

    @ViewBuilder
    private var reportStatus: some View {
        if !reportEnabled {
            Text("Monthly email is off. No report will be sent.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if trimmedReportRecipient.isEmpty {
            Text("Add your email address to start receiving the monthly report.")
                .font(.caption)
                .foregroundStyle(.orange)
        } else if !MonthlyReportRecipient.isValid(trimmedReportRecipient) {
            Text("Enter a valid email address, for example name@example.com.")
                .font(.caption)
                .foregroundStyle(.red)
        } else {
            Text("The report will be emailed to \(trimmedReportRecipient).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var trimmedReportRecipient: String {
        reportRecipient.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var reportEnabledBinding: Binding<Bool> {
        Binding(
            get: { reportEnabled },
            set: { value in
                reportEnabled = value
                persistReportSettings(enabled: value)
            }
        )
    }

    private var reportRecipientBinding: Binding<String> {
        Binding(
            get: { reportRecipient },
            set: { value in
                reportRecipient = value
                persistReportSettings(recipient: value)
            }
        )
    }

    private func persistReportSettings(recipient: String? = nil, enabled: Bool? = nil) {
        monthlyReportStore.save(
            MonthlyReportSettings(
                isEnabled: enabled ?? reportEnabled,
                recipient: recipient ?? reportRecipient
            )
        )
    }

    private func visibilityBinding(for provider: ProviderID) -> Binding<Bool> {
        Binding(
            get: { preferences.isCardVisible(provider) },
            set: { preferences.setCardVisible($0, for: provider) }
        )
    }

    private func candidateBinding(for provider: ProviderID) -> Binding<String> {
        Binding(
            get: { candidateKeys[provider, default: ""] },
            set: { candidateKeys[provider] = $0 }
        )
    }

    private func toggleSetup(for provider: ProviderID) {
        if expandedProviders.contains(provider) {
            expandedProviders.remove(provider)
            candidateKeys[provider] = ""
        } else {
            expandedProviders.insert(provider)
        }
    }

    private func title(for provider: ProviderID) -> String {
        switch provider {
        case .deepseek: "DeepSeek"
        case .minimax: "MiniMax"
        case .openAI: "OpenAI"
        }
    }

    private func statusText(for provider: ProviderID) -> String {
        provider == .openAI ? coordinator.codexStatusText : coordinator.statusText(for: provider)
    }

    private func statusColor(for status: ProviderSetupStatus) -> Color {
        switch status {
        case .saved, .removed:
            .secondary
        case .validationFailed, .storageFailed:
            .red
        case .idle, .validating:
            .secondary
        }
    }
}

/// Grows the Settings window once it appears so the Monthly report section is
/// visible, and anchors it under the menu bar instead of the saved low position.
private struct SettingsWindowSizer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowSizerView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowSizerView: NSView {
        private var didPosition = false

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { didPosition = false }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !didPosition, let window else { return }
            didPosition = true
            // Run after the Settings scene restores its saved frame; otherwise the
            // restoration overwrites the placement applied here.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.place(window)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak window] in
                    guard let self, let window else { return }
                    self.place(window)
                }
            }
        }

        private func place(_ window: NSWindow) {
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? window.screen
            let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1_440, height: 900)
            let width = min(440, visible.width - 24)
            let height = min(600, visible.height - 24)
            window.setContentSize(NSSize(width: width, height: height))

            // Top-left of the visible frame, 8 pt under the menu bar.
            var frame = window.frame
            frame.origin.x = visible.minX + 16
            frame.origin.y = visible.maxY - 8 - frame.height
            window.setFrame(frame, display: true)
        }
    }
}
