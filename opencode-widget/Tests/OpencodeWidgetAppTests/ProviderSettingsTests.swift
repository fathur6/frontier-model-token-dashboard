import Foundation
import XCTest
@testable import OpencodeWidgetApp
@testable import OpencodeWidgetShared

@MainActor
final class ProviderSettingsTests: XCTestCase {
    /// A path that never exists, so a developer's real OpenCode auth file cannot
    /// leak into a test that is not about legacy fallback.
    static var isolatedAuthPath: String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-settings-no-auth-\(UUID().uuidString).json").path
    }

    private func writeLegacyAuth(_ keys: [String: String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-settings-auth-\(UUID().uuidString).json")
        var payload: [String: Any] = [:]
        for (provider, key) in keys { payload[provider] = ["key": key, "type": "api"] }
        try Data(try JSONSerialization.data(withJSONObject: payload)).write(to: url)
        return url
    }

    func testFooterShowsSettingsBetweenRefreshAndQuit() {
        XCTAssertEqual(MenuContent.footerActions.map(\.rawValue), ["Refresh", "Settings", "Quit"])
    }

    func testSettingsSlideLeftBesideDashboardOnItsDisplay() throws {
        let visible = CGRect(x: -1920, y: 40, width: 1920, height: 1010)
        let anchor = CGRect(x: -380, y: 1050, width: 30, height: 28)
        let dashboard = DashboardPanelLayout.dashboardFrame(anchor: anchor, visible: visible, height: 700)
        let frames = try XCTUnwrap(DashboardPanelLayout.dockedFrames(
            dashboard: dashboard, visible: visible, preferredSize: CGSize(width: 440, height: 632)
        ))

        XCTAssertEqual(dashboard.midX, anchor.midX)
        XCTAssertEqual(frames.end.maxX, dashboard.minX - DashboardPanelLayout.gap)
        XCTAssertEqual(frames.end.maxY, dashboard.maxY)
        XCTAssertEqual(frames.end.size, CGSize(width: 440, height: 632))
        XCTAssertGreaterThan(frames.start.minX, frames.end.minX)
        XCTAssertTrue(visible.contains(frames.end))
    }

    func testSettingsUseAvailableSideAndStayOnCompactDisplay() throws {
        let visible = CGRect(x: 0, y: 0, width: 550, height: 450)
        let anchor = CGRect(x: 40, y: 450, width: 30, height: 28)
        let dashboard = DashboardPanelLayout.dashboardFrame(anchor: anchor, visible: visible, height: 700)
        let frames = try XCTUnwrap(DashboardPanelLayout.dockedFrames(
            dashboard: dashboard, visible: visible, preferredSize: CGSize(width: 440, height: 632)
        ))

        XCTAssertEqual(frames.end.minX, dashboard.maxX + DashboardPanelLayout.gap)
        XCTAssertLessThan(frames.start.minX, frames.end.minX)
        XCTAssertFalse(frames.end.intersects(dashboard))
        XCTAssertTrue(visible.contains(dashboard))
        XCTAssertTrue(visible.contains(frames.end))
    }

    func testVisibleCardsFollowInjectedPreferencesImmediatelyAndSupportChartsOnly() {
        let suiteName = "ProviderSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = ProviderDisplayPreferences(defaults: defaults)

        preferences.setCardVisible(false, for: .minimax)
        XCTAssertEqual(MenuContent.visibleCards(preferences: preferences), [.deepseek, .openAI])

        for provider in ProviderID.allCases {
            preferences.setCardVisible(false, for: provider)
        }
        XCTAssertEqual(MenuContent.visibleCards(preferences: preferences), [])
    }

    func testIndependentValidSavesRouteToTheirOwnProviderAndRetainOnlyStatus() async {
        let store = FakeCredentialStore()
        let validator = FakeProviderValidator(results: [.deepseek: true, .minimax: true])
        let coordinator = ProviderSetupCoordinator(validator: validator, credentialStore: store, authPath: Self.isolatedAuthPath)

        await coordinator.save(candidate: "deepseek-test-secret", for: .deepseek)
        await coordinator.save(candidate: "minimax-test-secret", for: .minimax)

        let deepseekValue = await store.value(for: .deepseek)
        let minimaxValue = await store.value(for: .minimax)
        let validatedProviders = await validator.recordedProviders()
        XCTAssertEqual(deepseekValue, "deepseek-test-secret")
        XCTAssertEqual(minimaxValue, "minimax-test-secret")
        XCTAssertEqual(validatedProviders, [.deepseek, .minimax])
        XCTAssertEqual(coordinator.status(for: .deepseek), .saved)
        XCTAssertEqual(coordinator.status(for: .minimax), .saved)
        XCTAssertFalse(coordinator.statusText(for: .deepseek).contains("deepseek-test-secret"))
        XCTAssertFalse(coordinator.statusText(for: .minimax).contains("minimax-test-secret"))
    }

    func testFailedValidationPreservesExistingCredentialAndSameKeyReplacementIsStable() async {
        let store = FakeCredentialStore(values: [.deepseek: "working-secret"])
        let failedValidator = FakeProviderValidator(results: [.deepseek: false])
        let coordinator = ProviderSetupCoordinator(validator: failedValidator, credentialStore: store, authPath: Self.isolatedAuthPath)

        await coordinator.save(candidate: "invalid-replacement", for: .deepseek)

        let valueAfterFailure = await store.value(for: .deepseek)
        XCTAssertEqual(valueAfterFailure, "working-secret")
        XCTAssertEqual(coordinator.status(for: .deepseek), .validationFailed)
        XCTAssertFalse(coordinator.statusText(for: .deepseek).contains("invalid-replacement"))

        let stableValidator = FakeProviderValidator(results: [.deepseek: true])
        let stableCoordinator = ProviderSetupCoordinator(validator: stableValidator, credentialStore: store, authPath: Self.isolatedAuthPath)
        await stableCoordinator.save(candidate: "working-secret", for: .deepseek)

        let stableValue = await store.value(for: .deepseek)
        XCTAssertEqual(stableValue, "working-secret")
        XCTAssertEqual(stableCoordinator.status(for: .deepseek), .saved)
    }

    func testDelayedValidationCannotOverwriteNewerSuccessfulSaveForTheSameProvider() async {
        let store = FakeCredentialStore()
        let validator = DelayedProviderValidator()
        let coordinator = ProviderSetupCoordinator(validator: validator, credentialStore: store, authPath: Self.isolatedAuthPath)

        let firstSave = Task { @MainActor in
            await coordinator.save(candidate: "first-secret", for: .deepseek)
        }
        await validator.waitForFirstRequest()

        await coordinator.save(candidate: "second-secret", for: .deepseek)
        await validator.finishFirstRequest()
        await firstSave.value

        let finalValue = await store.value(for: .deepseek)
        XCTAssertEqual(finalValue, "second-secret")
        XCTAssertEqual(coordinator.status(for: .deepseek), .saved)
        XCTAssertFalse(coordinator.statusText(for: .deepseek).contains("first-secret"))
        XCTAssertFalse(coordinator.statusText(for: .deepseek).contains("second-secret"))
    }

    func testRemovalIsScopedToSelectedProvider() async {
        let store = FakeCredentialStore(values: [.deepseek: "deepseek-secret", .minimax: "minimax-secret"])
        let coordinator = ProviderSetupCoordinator(
            validator: FakeProviderValidator(results: [:]),
            credentialStore: store
        )

        await coordinator.removeCredential(for: .deepseek)

        let removedValue = await store.value(for: .deepseek)
        let retainedValue = await store.value(for: .minimax)
        XCTAssertNil(removedValue)
        XCTAssertEqual(retainedValue, "minimax-secret")
        XCTAssertEqual(coordinator.status(for: .deepseek), .removed)
    }

    func testCodexStatusUsesAvailabilityOnlyAndCopyWritesExactFixedCommand() throws {
        let authPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-status-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: authPath) }

        try "{\"tokens\": {\"access_token\": \"codex-test-token\"}}".write(to: authPath, atomically: true, encoding: .utf8)
        XCTAssertTrue(AuthReader.hasUsableCodexSession(authPath: authPath.path))

        try "{\"tokens\": {\"access_token\": \"\"}}".write(to: authPath, atomically: true, encoding: .utf8)
        XCTAssertFalse(AuthReader.hasUsableCodexSession(authPath: authPath.path))
        try "{ malformed".write(to: authPath, atomically: true, encoding: .utf8)
        XCTAssertFalse(AuthReader.hasUsableCodexSession(authPath: authPath.path))

        let pasteboard = FakePasteboard()
        let coordinator = ProviderSetupCoordinator(
            validator: FakeProviderValidator(results: [:]),
            credentialStore: FakeCredentialStore(),
            pasteboardWriter: pasteboard,
            codexAvailability: { false }
        )

        XCTAssertEqual(coordinator.codexStatus, .notConnected)
        coordinator.copyCodexLoginCommand()

        XCTAssertEqual(pasteboard.lastCopiedValue, "codex login")
        XCTAssertFalse(coordinator.codexStatusText.contains("codex-test-token"))
    }


    // MARK: - Credential source reporting

    func testLegacyAuthFileCredentialIsReportedWithItsRealSource() async throws {
        let authPath = try writeLegacyAuth(["deepseek": "legacy-deepseek-key", "minimax": "legacy-minimax-key"])
        defer { try? FileManager.default.removeItem(at: authPath) }
        let coordinator = ProviderSetupCoordinator(
            validator: FakeProviderValidator(results: [:]),
            credentialStore: FakeCredentialStore(),
            authPath: authPath.path
        )

        await coordinator.loadStoredStatuses()

        XCTAssertEqual(coordinator.status(for: .deepseek), .saved)
        XCTAssertEqual(coordinator.statusText(for: .deepseek), "Configured · OpenCode auth.json")
        XCTAssertEqual(coordinator.credentialOrigin(for: .deepseek), .openCodeAuthFile)
        XCTAssertEqual(coordinator.statusText(for: .minimax), "Configured · OpenCode auth.json")
    }

    func testWidgetKeychainCredentialWinsOverTheLegacyFile() async throws {
        let authPath = try writeLegacyAuth(["deepseek": "legacy-deepseek-key", "minimax": "legacy-minimax-key"])
        defer { try? FileManager.default.removeItem(at: authPath) }
        let store = FakeCredentialStore(values: [.deepseek: "widget-deepseek-key"])
        let coordinator = ProviderSetupCoordinator(
            validator: FakeProviderValidator(results: [:]),
            credentialStore: store,
            authPath: authPath.path
        )

        await coordinator.loadStoredStatuses()

        XCTAssertEqual(coordinator.statusText(for: .deepseek), "Configured")
        XCTAssertEqual(coordinator.credentialOrigin(for: .deepseek), .widgetKeychain)
        XCTAssertEqual(coordinator.statusText(for: .minimax), "Configured · OpenCode auth.json")
    }

    func testSavingFromSettingsReportsTheWidgetAsTheSource() async throws {
        let authPath = try writeLegacyAuth([:])
        defer { try? FileManager.default.removeItem(at: authPath) }
        let coordinator = ProviderSetupCoordinator(
            validator: FakeProviderValidator(results: [.deepseek: true]),
            credentialStore: FakeCredentialStore(),
            authPath: authPath.path
        )

        await coordinator.save(candidate: "widget-deepseek-key", for: .deepseek)

        XCTAssertEqual(coordinator.status(for: .deepseek), .saved)
        XCTAssertEqual(coordinator.statusText(for: .deepseek), "Configured")
        XCTAssertEqual(coordinator.credentialOrigin(for: .deepseek), .widgetKeychain)
    }

    func testMissingEverywhereStillReportsNotConfigured() async throws {
        let authPath = try writeLegacyAuth([:])
        defer { try? FileManager.default.removeItem(at: authPath) }
        let coordinator = ProviderSetupCoordinator(
            validator: FakeProviderValidator(results: [:]),
            credentialStore: FakeCredentialStore(),
            authPath: authPath.path
        )

        await coordinator.loadStoredStatuses()

        XCTAssertEqual(coordinator.status(for: .minimax), .idle)
        XCTAssertEqual(coordinator.statusText(for: .minimax), "Not configured")
        XCTAssertNil(coordinator.credentialOrigin(for: .minimax))
    }

    func testMiniMaxKeyValidatesWhenOnlyTheBalanceEndpointAnswers() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        MockURLProtocol.responses = [
            DataFetcher.minimaxCreditURL.absoluteString: (Data(#"{"available_amount":"14.20"}"#.utf8), nil, 200),
            DataFetcher.minimaxUsageURL.absoluteString: (Data(#"{"error":"no coding plan"}"#.utf8), nil, 400)
        ]
        defer { MockURLProtocol.responses = [:] }

        let validator = DataFetcherProviderSetupValidator(session: session)
        let valid = await validator.validate(candidate: "minimax-balance-only-key", for: .minimax)

        XCTAssertTrue(valid, "a balance-only MiniMax account must still validate its key")
    }

    func testStoredKeychainCredentialIsReportedAsConfiguredWhenSettingsOpens() async {
        let store = FakeCredentialStore(values: [.deepseek: "deepseek-secret"])
        let coordinator = ProviderSetupCoordinator(
            validator: FakeProviderValidator(results: [:]),
            credentialStore: store,
            authPath: Self.isolatedAuthPath
        )

        XCTAssertEqual(coordinator.status(for: .deepseek), .idle)

        await coordinator.loadStoredStatuses()

        XCTAssertEqual(coordinator.status(for: .deepseek), .saved)
        XCTAssertEqual(coordinator.statusText(for: .deepseek), "Configured")
        XCTAssertEqual(coordinator.status(for: .minimax), .idle)
        XCTAssertEqual(coordinator.statusText(for: .minimax), "Not configured")
    }

    func testStoredStatusStaysIdleAndNeverExposesTheSecret() async {
        let store = FakeCredentialStore()
        let coordinator = ProviderSetupCoordinator(
            validator: FakeProviderValidator(results: [:]),
            credentialStore: store,
            authPath: Self.isolatedAuthPath
        )

        await coordinator.loadStoredStatuses()

        XCTAssertEqual(coordinator.status(for: .deepseek), .idle)
        let readCalls = await store.recordedReadCalls()
        XCTAssertTrue(readCalls.contains(.deepseek))
    }

    func testLaunchWaitsForAShuttingDownPredecessorInsteadOfGivingUp() {
        var duplicateChecks = [true, true, false]
        var sleeps: [TimeInterval] = []
        var clock = Date(timeIntervalSince1970: 1_800_000_000)

        let becameSole = SingleInstanceGuard.waitUntilSoleInstance(
            timeout: 2,
            pollInterval: 0.1,
            now: { clock },
            sleep: { sleeps.append($0); clock = clock.addingTimeInterval($0) },
            isDuplicate: {
                defer { if !duplicateChecks.isEmpty { duplicateChecks.removeFirst() } }
                return duplicateChecks.first ?? false
            }
        )

        XCTAssertTrue(becameSole)
        XCTAssertEqual(sleeps, [0.1, 0.1])
    }

    func testLaunchGivesUpOnlyAfterTheTimeout() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)

        let becameSole = SingleInstanceGuard.waitUntilSoleInstance(
            timeout: 0.3,
            pollInterval: 0.1,
            now: { clock },
            sleep: { clock = clock.addingTimeInterval($0) },
            isDuplicate: { true }
        )

        XCTAssertFalse(becameSole)
    }

    func testLaunchStartsImmediatelyWhenNoOtherInstanceExists() {
        var slept = false

        let becameSole = SingleInstanceGuard.waitUntilSoleInstance(
            timeout: 2,
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            sleep: { _ in slept = true },
            isDuplicate: { false }
        )

        XCTAssertTrue(becameSole)
        XCTAssertFalse(slept, "a clean launch must not wait")
    }

    func testDuplicateLaunchIsDetectedOnlyWhenAnotherLiveInstanceExists() {
        typealias Identity = SingleInstanceGuard.ProcessIdentity
        let current: pid_t = 42

        XCTAssertFalse(
            SingleInstanceGuard.isDuplicate(currentProcessIdentifier: current, otherProcesses: [])
        )
        XCTAssertFalse(
            SingleInstanceGuard.isDuplicate(
                currentProcessIdentifier: current,
                otherProcesses: [Identity(processIdentifier: current, isTerminated: false)]
            )
        )
        XCTAssertFalse(
            SingleInstanceGuard.isDuplicate(
                currentProcessIdentifier: current,
                otherProcesses: [Identity(processIdentifier: 7, isTerminated: true)]
            )
        )
        XCTAssertTrue(
            SingleInstanceGuard.isDuplicate(
                currentProcessIdentifier: current,
                otherProcesses: [
                    Identity(processIdentifier: current, isTerminated: false),
                    Identity(processIdentifier: 7, isTerminated: false),
                ]
            )
        )
    }
}

private actor FakeCredentialStore: ProviderCredentialStore {
    private var values: [ProviderID: String]
    private(set) var readCalls: [ProviderID] = []

    init(values: [ProviderID: String] = [:]) {
        self.values = values
    }

    func upsert(_ credential: String, for provider: ProviderID) async -> ProviderCredentialStoreError? {
        values[provider] = credential
        return nil
    }

    func read(for provider: ProviderID) async -> ProviderCredentialReadResult {
        readCalls.append(provider)
        return values[provider].map(ProviderCredentialReadResult.value) ?? .notFound
    }

    func remove(for provider: ProviderID) async -> ProviderCredentialStoreError? {
        values[provider] = nil
        return nil
    }

    func value(for provider: ProviderID) -> String? {
        values[provider]
    }

    func recordedReadCalls() -> [ProviderID] {
        readCalls
    }
}

private actor FakeProviderValidator: ProviderSetupValidator {
    let results: [ProviderID: Bool]
    private(set) var providers: [ProviderID] = []

    init(results: [ProviderID: Bool]) {
        self.results = results
    }

    func validate(candidate: String, for provider: ProviderID) async -> Bool {
        providers.append(provider)
        return results[provider] ?? false
    }

    func recordedProviders() -> [ProviderID] {
        providers
    }
}

private actor DelayedProviderValidator: ProviderSetupValidator {
    private var firstRequestStarted = false
    private var firstRequestWaiter: CheckedContinuation<Void, Never>?
    private var firstRequestCompletion: CheckedContinuation<Bool, Never>?

    func validate(candidate: String, for provider: ProviderID) async -> Bool {
        guard candidate == "first-secret" else { return true }
        firstRequestStarted = true
        firstRequestWaiter?.resume()
        firstRequestWaiter = nil
        return await withCheckedContinuation { continuation in
            firstRequestCompletion = continuation
        }
    }

    func waitForFirstRequest() async {
        if firstRequestStarted { return }
        await withCheckedContinuation { continuation in
            firstRequestWaiter = continuation
        }
    }

    func finishFirstRequest() {
        firstRequestCompletion?.resume(returning: true)
        firstRequestCompletion = nil
    }
}

@MainActor
private final class FakePasteboard: ProviderPasteboardWriter {
    var lastCopiedValue: String?

    func copy(_ value: String) {
        lastCopiedValue = value
    }
}
