import XCTest
import SQLite3
@testable import OpencodeWidgetApp
@testable import OpencodeWidgetShared

class MockURLProtocol: URLProtocol {    nonisolated(unsafe) static var responses: [String: (data: Data?, error: Error?, statusCode: Int)] = [:]
    nonisolated(unsafe) static var defaultData: Data?
    nonisolated(unsafe) static var defaultError: Error?
    nonisolated(unsafe) static var defaultStatusCode: Int = 200
    nonisolated(unsafe) static var quotaRequestCount = 0
    nonisolated(unsafe) static var requestedURLs: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let urlStr = request.url?.absoluteString ?? ""
        Self.requestedURLs.append(urlStr)
        if urlStr == OpenAIQuotaFetcher.usageURL.absoluteString { Self.quotaRequestCount += 1 }
        let response: (data: Data?, error: Error?, statusCode: Int)
        if let match = Self.responses[urlStr] {
            response = match
        } else {
            response = (Self.defaultData, Self.defaultError, Self.defaultStatusCode)
        }

        if let error = response.error {
            client?.urlProtocol(self, didFailWithError: error)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let httpResponse = HTTPURLResponse(url: request.url!, statusCode: response.statusCode, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
        if let data = response.data {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class DataFetcherTests: XCTestCase {
    var tempDBPath: String!
    var tempAuthPath: String!
    var tempCachePath: String!

    override func setUp() {
        super.setUp()
        let tmp = FileManager.default.temporaryDirectory
        let id = UUID().uuidString
        tempDBPath = tmp.appendingPathComponent("testdb-\(id).db").path
        tempAuthPath = tmp.appendingPathComponent("testauth-\(id).json").path
        tempCachePath = tmp.appendingPathComponent("testcache-\(id)").path
        try? FileManager.default.removeItem(atPath: tempDBPath)
        try? FileManager.default.removeItem(atPath: tempAuthPath)
        try? FileManager.default.removeItem(atPath: tempCachePath)
        MockURLProtocol.responses = [:]
        MockURLProtocol.defaultData = nil
        MockURLProtocol.defaultError = nil
        MockURLProtocol.defaultStatusCode = 200
        MockURLProtocol.quotaRequestCount = 0
        MockURLProtocol.requestedURLs = []
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tempDBPath)
        try? FileManager.default.removeItem(atPath: tempAuthPath)
        try? FileManager.default.removeItem(atPath: tempCachePath)
        tempDBPath = nil
        tempAuthPath = nil
        tempCachePath = nil
        MockURLProtocol.responses = [:]
        MockURLProtocol.defaultData = nil
        MockURLProtocol.defaultError = nil
        MockURLProtocol.requestedURLs = []
        super.tearDown()
    }

    // MARK: - fetchDeepseekBalance Tests

    func testFetchDeepseekBalanceReturnsBalanceOnSuccess() async {
        let json = """
        {"balance_infos": [{"total_balance": "99.95"}]}
        """
        MockURLProtocol.defaultData = json.data(using: .utf8)
        MockURLProtocol.defaultStatusCode = 200

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let balance = await DataFetcher.fetchDeepseekBalance(apiKey: "test-key", session: session)

        XCTAssertEqual(balance, 99.95)
    }

    func testFetchDeepseekBalanceReturnsNilForInvalidJSON() async {
        MockURLProtocol.defaultData = "not-json".data(using: .utf8)
        MockURLProtocol.defaultStatusCode = 200

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let balance = await DataFetcher.fetchDeepseekBalance(apiKey: "test-key", session: session)

        XCTAssertNil(balance)
    }

    func testFetchDeepseekBalanceReturnsNilForNetworkError() async {
        MockURLProtocol.defaultError = NSError(domain: "test", code: -1, userInfo: nil)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let balance = await DataFetcher.fetchDeepseekBalance(apiKey: "test-key", session: session)

        XCTAssertNil(balance)
    }

    // MARK: - queryUsageFromDB Tests

    func testQueryUsageFromDBReturnsEmptyForEmptyTable() {
        createDB()
        let rows = DataFetcher.queryUsageFromDB(dbPath: tempDBPath)
        XCTAssertTrue(rows.isEmpty)
    }

    func testQueryUsageFromDBAggregatesSingleProvider() {
        createDB()
        insertSession(dayOffset: 0, provider: "deepseek", tokensInput: 100, tokensOutput: 50, cost: 1.5, modelString: "{\"providerID\": \"deepseek\"}")

        let rows = DataFetcher.queryUsageFromDB(dbPath: tempDBPath)

        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].deepseekTokens, 150)
        XCTAssertEqual(rows[0].deepseekCost, 1.5)
        XCTAssertEqual(rows[0].minimaxTokens, 0)
        XCTAssertEqual(rows[0].minimaxCost, 0)
    }

    func testQueryUsageFromDBAggregatesBothProviders() {
        createDB()
        insertSession(dayOffset: 0, provider: "deepseek", tokensInput: 100, tokensOutput: 50, cost: 1.5, modelString: "{\"providerID\": \"deepseek\"}")
        insertSession(dayOffset: 0, provider: "minimax", tokensInput: 200, tokensOutput: 100, cost: 3.0, modelString: "{\"providerID\": \"minimax\"}")

        let rows = DataFetcher.queryUsageFromDB(dbPath: tempDBPath)

        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].deepseekTokens, 150)
        XCTAssertEqual(rows[0].deepseekCost, 1.5)
        XCTAssertEqual(rows[0].minimaxTokens, 300)
        XCTAssertEqual(rows[0].minimaxCost, 3.0)
    }

    func testQueryUsageFromDBReturnsMultipleDays() {
        createDB()
        insertSession(dayOffset: 0, provider: "deepseek", tokensInput: 100, tokensOutput: 0, cost: 1.0, modelString: "{\"providerID\": \"deepseek\"}")
        insertSession(dayOffset: 1, provider: "minimax", tokensInput: 200, tokensOutput: 0, cost: 2.0, modelString: "{\"providerID\": \"minimax\"}")
        insertSession(dayOffset: 2, provider: "deepseek", tokensInput: 300, tokensOutput: 0, cost: 3.0, modelString: "{\"providerID\": \"deepseek\"}")

        let rows = DataFetcher.queryUsageFromDB(dbPath: tempDBPath)

        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.sorted(by: { $0.date < $1.date }), rows)
    }

    func testQueryUsageFromDBExcludesNullModel() {
        createDB()
        insertSession(dayOffset: 0, provider: "deepseek", tokensInput: 100, tokensOutput: 0, cost: 1.0, modelString: nil)

        let rows = DataFetcher.queryUsageFromDB(dbPath: tempDBPath)

        XCTAssertTrue(rows.isEmpty)
    }

    func testQueryUsageFromDBExcludesEmptyModel() {
        createDB()
        insertSession(dayOffset: 0, provider: "deepseek", tokensInput: 100, tokensOutput: 0, cost: 1.0, modelString: "")

        let rows = DataFetcher.queryUsageFromDB(dbPath: tempDBPath)

        XCTAssertTrue(rows.isEmpty)
    }

    // MARK: - fetchMiniMaxUsage Tests

    func testFetchMiniMaxUsageReturnsUsageOnSuccess() async {
        let json = """
        {"modelRemains": [{"currentIntervalTotalCount": 200, "currentIntervalRemainingCount": 145}], "baseResp": {"statusCode": 0}}
        """
        MockURLProtocol.defaultData = json.data(using: .utf8)
        MockURLProtocol.defaultStatusCode = 200

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let usage = await DataFetcher.fetchMiniMaxUsage(apiKey: "test-key", session: session)

        XCTAssertEqual(usage?.totalPrompts, 200)
        XCTAssertEqual(usage?.remainingPrompts, 145)
    }

    func testFetchMiniMaxUsageAggregatesMultipleModels() async {
        let json = """
        {"modelRemains": [
            {"currentIntervalTotalCount": 100, "currentIntervalRemainingCount": 80},
            {"currentIntervalTotalCount": 200, "currentIntervalRemainingCount": 150}
        ], "baseResp": {"statusCode": 0}}
        """
        MockURLProtocol.defaultData = json.data(using: .utf8)
        MockURLProtocol.defaultStatusCode = 200

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let usage = await DataFetcher.fetchMiniMaxUsage(apiKey: "test-key", session: session)

        XCTAssertEqual(usage?.totalPrompts, 300)
        XCTAssertEqual(usage?.remainingPrompts, 230)
    }

    func testFetchMiniMaxUsageReturnsNilForBadJSON() async {
        MockURLProtocol.defaultData = "not-json".data(using: .utf8)
        MockURLProtocol.defaultStatusCode = 200

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let usage = await DataFetcher.fetchMiniMaxUsage(apiKey: "test-key", session: session)

        XCTAssertNil(usage)
    }

    func testFetchMiniMaxUsageReturnsNilForNetworkError() async {
        MockURLProtocol.defaultError = NSError(domain: "test", code: -1, userInfo: nil)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let usage = await DataFetcher.fetchMiniMaxUsage(apiKey: "test-key", session: session)

        XCTAssertNil(usage)
    }

    // MARK: - refreshAll Tests

    func testRefreshAllReturnsCachedDataWithBalanceAndUsage() async throws {
        let authJSON = """
        {"deepseek": {"key": "ds-test-key"}, "minimax": {"key": "mm-test-key"}}
        """
        try authJSON.write(toFile: tempAuthPath, atomically: true, encoding: .utf8)

        createDB()
        insertSession(dayOffset: 0, provider: "deepseek", tokensInput: 100, tokensOutput: 50, cost: 1.5, modelString: "{\"providerID\": \"deepseek\"}")

        let dsJSON = """
        {"balance_infos": [{"total_balance": "42.00"}]}
        """
        let mmJSON = """
        {"modelRemains": [{"currentIntervalTotalCount": 200, "currentIntervalRemainingCount": 145}], "baseResp": {"statusCode": 0}}
        """
        let dsURL = "https://api.deepseek.com/user/balance"
        let mmURL = "https://api.minimax.io/v1/api/openplatform/coding_plan/remains"
        MockURLProtocol.responses = [
            dsURL: (dsJSON.data(using: .utf8), nil, 200),
            mmURL: (mmJSON.data(using: .utf8), nil, 200),
        ]

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let cache = await DataFetcher.refreshAll(dbPath: tempDBPath, authPath: tempAuthPath, session: session, openAIAuthPath: tempAuthPath, cacheSuiteName: tempCachePath, savedBalanceSuiteName: "fixture-\(UUID().uuidString)", openAIQuotaFetcher: { _, _, _ in nil })

        XCTAssertEqual(cache.deepseek.balance, 42.00)
        XCTAssertEqual(cache.minimaxUsage?.remainingPrompts, 145)
        XCTAssertEqual(cache.minimaxUsage?.totalPrompts, 200)
        XCTAssertEqual(cache.dailyUsage.count, 1)
        XCTAssertEqual(cache.dailyUsage[0].deepseekTokens, 150)
    }

    func testRefreshAllReturnsUsageOnlyWhenAuthMissing() async throws {
        createDB()
        insertSession(dayOffset: 0, provider: "deepseek", tokensInput: 100, tokensOutput: 50, cost: 1.5, modelString: "{\"providerID\": \"deepseek\"}")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let cache = await DataFetcher.refreshAll(dbPath: tempDBPath, authPath: tempAuthPath, session: session, openAIAuthPath: tempAuthPath, cacheSuiteName: tempCachePath, savedBalanceSuiteName: "fixture-\(UUID().uuidString)", openAIQuotaFetcher: { _, _, _ in nil })

        XCTAssertNil(cache.deepseek.balance)
        XCTAssertNil(cache.minimax.balance)
        XCTAssertNil(cache.minimaxUsage)
        XCTAssertEqual(cache.dailyUsage.count, 1)
    }

    func testRefreshAllReturnsEmptyCacheWhenNoData() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)

        let cache = await DataFetcher.refreshAll(dbPath: tempDBPath, authPath: tempAuthPath, session: session, openAIAuthPath: tempAuthPath, cacheSuiteName: tempCachePath, savedBalanceSuiteName: "fixture-\(UUID().uuidString)", openAIQuotaFetcher: { _, _, _ in nil })

        XCTAssertNil(cache.deepseek.balance)
        XCTAssertNil(cache.minimax.balance)
        XCTAssertNil(cache.minimaxUsage)
        XCTAssertTrue(cache.dailyUsage.isEmpty)
    }

    func testRefreshAllUsesFetchedOpenAIQuota() async throws {
        let authJSON = "{\"deepseek\": {\"key\": \"ds-test-key\"}, \"minimax\": {\"key\": \"mm-test-key\"}}"
        try authJSON.write(toFile: tempAuthPath, atomically: true, encoding: .utf8)
        let expected = OpenAIQuota(remainingPercent: 97, resetDate: Date(timeIntervalSince1970: 0))

        let cache = await DataFetcher.refreshAll(
            dbPath: tempDBPath,
            authPath: tempAuthPath,
            session: makeSession(),
            openAIAuthPath: "/tmp/test-codex-auth.json",
            cacheSuiteName: tempCachePath,
            savedBalanceSuiteName: "fixture-\(UUID().uuidString)",
            openAIQuotaFetcher: { _, _, _ in expected }
        )

        XCTAssertEqual(cache.openAIQuota, expected)
    }

    func testRefreshAllPreservesCachedOpenAIQuotaWhenFetchFails() async throws {
        let expected = OpenAIQuota(remainingPercent: 97, resetDate: Date(timeIntervalSince1970: 0))
        DataStore.save(cache: WidgetCache(openAIQuota: expected), suiteName: tempCachePath)

        let cache = await DataFetcher.refreshAll(
            dbPath: tempDBPath,
            authPath: tempAuthPath,
            session: makeSession(),
            openAIAuthPath: "/tmp/test-codex-auth.json",
            cacheSuiteName: tempCachePath,
            savedBalanceSuiteName: "fixture-\(UUID().uuidString)",
            openAIQuotaFetcher: { _, _, _ in nil }
        )

        XCTAssertEqual(cache.openAIQuota, expected)
    }

    func testRefreshAllDoesNotPublishChartHistoryBeforeLedgerSeeding() async throws {
        let cachedHour = Date(timeIntervalSince1970: 1_800_000_000)
        DataStore.save(cache: WidgetCache(
            hourlyUsage: [HourlyUsageBucket(hour: cachedHour, openAIInputTokens: 7)],
            deepseekBalanceHistory: [DeepSeekBalanceSnapshot(hour: cachedHour, remainingRM: 45)],
            openAIQuotaHistory: [OpenAIQuotaSnapshot(hour: cachedHour, remainingPercent: 40)]
        ), suiteName: tempCachePath)

        let cache = await DataFetcher.refreshAll(
            dbPath: tempDBPath,
            authPath: tempAuthPath,
            session: makeSession(),
            openAIAuthPath: tempAuthPath,
            cacheSuiteName: tempCachePath,
            savedBalanceSuiteName: "fixture-\(UUID().uuidString)",
            openAIQuotaFetcher: { _, _, _ in nil }
        )

        XCTAssertTrue(cache.hourlyUsage.isEmpty)
        XCTAssertTrue(cache.deepseekBalanceHistory.isEmpty)
        XCTAssertTrue(cache.openAIQuotaHistory.isEmpty)
    }

    func testRefreshAllFetchesDeepSeekWithoutMiniMaxCredential() async {
        createDB()
        insertSession(dayOffset: 0, provider: "deepseek", tokensInput: 100, tokensOutput: 50, cost: 1.5, modelString: "{\"providerID\": \"deepseek\"}")
        MockURLProtocol.responses[DataFetcher.deepseekBalanceURL.absoluteString] = (
            #"{"balance_infos":[{"total_balance":"42.00"}]}"#.data(using: .utf8), nil, 200
        )
        let expectedQuota = OpenAIQuota(remainingPercent: 90, resetDate: Date(timeIntervalSince1970: 1_800_000_000))
        let quotaCalls = RefreshCallCounter()

        let cache = await DataFetcher.refreshAll(
            dbPath: tempDBPath,
            authPath: tempAuthPath,
            session: makeSession(),
            openAIAuthPath: tempAuthPath,
            cacheSuiteName: tempCachePath,
            savedBalanceSuiteName: "fixture-\(UUID().uuidString)",
            credentialResolver: makeResolver(deepseek: "deepseek-only", minimax: nil),
            openAIQuotaFetcher: { _, _, _ in
                await quotaCalls.record()
                return expectedQuota
            }
        )

        XCTAssertEqual(MockURLProtocol.requestedURLs, [DataFetcher.deepseekBalanceURL.absoluteString])
        XCTAssertEqual(cache.deepseek.balance, 42)
        XCTAssertNil(cache.minimax.balance)
        XCTAssertNil(cache.minimaxUsage)
        XCTAssertEqual(cache.dailyUsage, [DailyUsageRow(date: cache.dailyUsage[0].date, deepseekTokens: 150, deepseekCost: 1.5)])
        XCTAssertEqual(cache.openAIQuota, expectedQuota)
        let calls = await quotaCalls.calls
        XCTAssertEqual(calls, 1)
    }

    func testRefreshAllFetchesMiniMaxWithoutDeepSeekCredential() async {
        MockURLProtocol.responses = [
            DataFetcher.minimaxCreditURL.absoluteString: (#"{"available_amount":"12.50"}"#.data(using: .utf8), nil, 200),
            DataFetcher.minimaxUsageURL.absoluteString: (#"{"modelRemains":[{"currentIntervalTotalCount":200,"currentIntervalRemainingCount":145}]}"#.data(using: .utf8), nil, 200),
        ]

        let cache = await DataFetcher.refreshAll(
            dbPath: tempDBPath,
            authPath: tempAuthPath,
            session: makeSession(),
            openAIAuthPath: tempAuthPath,
            cacheSuiteName: tempCachePath,
            savedBalanceSuiteName: "fixture-\(UUID().uuidString)",
            credentialResolver: makeResolver(deepseek: nil, minimax: "minimax-only"),
            openAIQuotaFetcher: { _, _, _ in nil }
        )

        XCTAssertEqual(Set(MockURLProtocol.requestedURLs), [
            DataFetcher.minimaxCreditURL.absoluteString,
            DataFetcher.minimaxUsageURL.absoluteString,
        ])
        XCTAssertEqual(cache.minimaxCredit, 12.5)
        XCTAssertEqual(cache.minimax.balance, 12.5)
        XCTAssertEqual(cache.minimaxUsage, MiniMaxUsage(remainingPrompts: 145, totalPrompts: 200))
        XCTAssertNil(cache.deepseek.balance)
    }

    func testRefreshAllIgnoresAllCardVisibilityPreferences() async {
        createDB()
        insertSession(dayOffset: 0, provider: "deepseek", tokensInput: 100, tokensOutput: 50, cost: 1.5, modelString: "{\"providerID\": \"deepseek\"}")
        let preferenceSuite = "DataFetcherDisplayIsolation-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: preferenceSuite)!
        defer { defaults.removePersistentDomain(forName: preferenceSuite) }
        let preferences = ProviderDisplayPreferences(defaults: defaults)
        let expectedQuota = OpenAIQuota(remainingPercent: 90, resetDate: Date(timeIntervalSince1970: 1_800_000_000))
        MockURLProtocol.responses = [
            DataFetcher.deepseekBalanceURL.absoluteString: (#"{"balance_infos":[{"total_balance":"42.00"}]}"#.data(using: .utf8), nil, 200),
            DataFetcher.minimaxCreditURL.absoluteString: (#"{"available_amount":"12.50"}"#.data(using: .utf8), nil, 200),
            DataFetcher.minimaxUsageURL.absoluteString: (#"{"modelRemains":[{"currentIntervalTotalCount":200,"currentIntervalRemainingCount":145}]}"#.data(using: .utf8), nil, 200),
        ]

        var baseline: RefreshSnapshot?
        for visibilityBits in 0..<8 {
            preferences.setCardVisible(visibilityBits & 1 != 0, for: .deepseek)
            preferences.setCardVisible(visibilityBits & 2 != 0, for: .minimax)
            preferences.setCardVisible(visibilityBits & 4 != 0, for: .openAI)
            MockURLProtocol.requestedURLs = []

            let cache = await DataFetcher.refreshAll(
                dbPath: tempDBPath,
                authPath: tempAuthPath,
                session: makeSession(),
                openAIAuthPath: tempAuthPath,
                cacheSuiteName: tempCachePath,
                savedBalanceSuiteName: "fixture-\(UUID().uuidString)",
                credentialResolver: makeResolver(deepseek: "deepseek", minimax: "minimax"),
                openAIQuotaFetcher: { _, _, _ in expectedQuota }
            )
            let snapshot = RefreshSnapshot(cache: cache, requestedURLs: Set(MockURLProtocol.requestedURLs))
            if let baseline {
                XCTAssertEqual(snapshot, baseline, "Visibility state \(visibilityBits) must not affect collection outputs")
            } else {
                baseline = snapshot
            }
        }
    }

    // MARK: - Helpers

    func testMiniMaxPromptOnlyResponseHasNoMonetaryBalance() async {
        MockURLProtocol.responses[DataFetcher.minimaxUsageURL.absoluteString] = (
            Data(#"{"modelRemains":[{"currentIntervalTotalCount":500,"currentIntervalRemainingCount":250}]}"#.utf8), nil, 200
        )
        let cache = await DataFetcher.refreshAll(
            dbPath: tempDBPath, authPath: tempAuthPath, session: makeSession(),
            cacheSuiteName: tempCachePath, savedBalanceSuiteName: "fixture-\(UUID().uuidString)",
            credentialResolver: makeResolver(deepseek: nil, minimax: "fixture"),
            openAIQuotaFetcher: { _, _, _ in nil }
        )
        XCTAssertNil(cache.minimax.balance)
        XCTAssertNil(cache.minimaxCredit)
        XCTAssertEqual(cache.minimaxUsage?.remainingPrompts, 250)
    }

    func testMergeQuotaKeepsAccountFactsFromTheFreshReading() {
        let fresh = OpenAIQuota(
            remainingPercent: 50,
            planType: "plus",
            creditBalance: 12,
            hasCredits: true,
            approxLocalMessages: 4,
            approxCloudMessages: 5,
            availableModels: ["gpt-6-astra"]
        )
        let merged = DataFetcher.mergeQuota(fresh: fresh, cached: nil)
        XCTAssertEqual(merged?.remainingPercent, 50)
        XCTAssertEqual(merged?.planType, "plus")
        XCTAssertEqual(merged?.creditBalance, 12)
        XCTAssertEqual(merged?.approxLocalMessages, 4)
        XCTAssertEqual(merged?.approxCloudMessages, 5)
        XCTAssertEqual(merged?.availableModels, ["gpt-6-astra"])
    }

    func testRefreshMergesWindowsAsPairsInBothCredentialBranchesWithOneFetch() async throws {
        actor Counter {
            var calls = 0
            func record() { calls += 1 }
        }
        let weekReset = Date(timeIntervalSince1970: 1_800_000_000)
        let fiveReset = weekReset.addingTimeInterval(-100_000)
        let old = OpenAIQuota(remainingPercent: 40, resetDate: weekReset, fiveHourRemainingPercent: 70, fiveHourResetDate: fiveReset)
        let cases: [(OpenAIQuota?, OpenAIQuota)] = [
            (nil, old),
            (OpenAIQuota(remainingPercent: 0), OpenAIQuota(remainingPercent: 0, fiveHourRemainingPercent: 70, fiveHourResetDate: fiveReset)),
            (OpenAIQuota(fiveHourRemainingPercent: 80), OpenAIQuota(remainingPercent: 40, resetDate: weekReset, fiveHourRemainingPercent: 80)),
            (OpenAIQuota(remainingPercent: 90, resetDate: weekReset, fiveHourRemainingPercent: 100, fiveHourResetDate: fiveReset), OpenAIQuota(remainingPercent: 90, resetDate: weekReset, fiveHourRemainingPercent: 100, fiveHourResetDate: fiveReset))
        ]
        for hasAuth in [false, true] {
            if hasAuth {
                try #"{"deepseek":{"key":"fixture"},"minimax":{"key":"fixture"}}"#.write(toFile: tempAuthPath, atomically: true, encoding: .utf8)
            }
            for (fresh, expected) in cases {
                DataStore.save(cache: WidgetCache(openAIQuota: old), suiteName: tempCachePath)
                let count = Counter()
                let result = await DataFetcher.refreshAll(dbPath: tempDBPath, authPath: tempAuthPath, session: makeSession(), openAIAuthPath: tempAuthPath, cacheSuiteName: tempCachePath, savedBalanceSuiteName: "fixture-\(UUID().uuidString)", openAIQuotaFetcher: { _, _, _ in
                    await count.record()
                    return fresh
                })
                XCTAssertEqual(result.openAIQuota, expected)
                XCTAssertEqual(result.openAIWeeklyObservedAt, fresh?.remainingPercent == nil ? nil : result.lastUpdated)
                XCTAssertEqual(result.openAIFiveHourObservedAt, fresh?.fiveHourRemainingPercent == nil ? nil : result.lastUpdated)
                let calls = await count.calls
                XCTAssertEqual(calls, 1)
            }
        }
    }

    func testFirstRunMissingQuotaIsNil() async {
        let result = await DataFetcher.refreshAll(dbPath: tempDBPath, authPath: tempAuthPath, session: makeSession(), openAIAuthPath: tempAuthPath, cacheSuiteName: tempCachePath, savedBalanceSuiteName: "fixture-\(UUID().uuidString)", openAIQuotaFetcher: { _, _, _ in nil })
        XCTAssertNil(result.openAIQuota)
    }

    func testHTTPAuthJSONAndTransportFailuresKeepBothCachedWindows() async throws {
        let codexPath = tempAuthPath + "-codex"
        defer { try? FileManager.default.removeItem(atPath: codexPath) }
        try #"{"tokens":{"access_token":"synthetic-token","account_id":"fixture"}}"#.write(toFile: codexPath, atomically: true, encoding: .utf8)
        let old = OpenAIQuota(remainingPercent: 40, resetDate: Date(timeIntervalSince1970: 1_800_000_000), fiveHourRemainingPercent: 70, fiveHourResetDate: Date(timeIntervalSince1970: 1_799_900_000))
        for hasAuth in [false, true] {
            if hasAuth {
                try #"{"deepseek":{"key":"fixture"},"minimax":{"key":"fixture"}}"#.write(toFile: tempAuthPath, atomically: true, encoding: .utf8)
            }
            for (code, data, error) in [(401, "{}", nil as Error?), (500, "{}", nil), (200, "invalid-json", nil), (200, "{}", URLError(.notConnectedToInternet))] {
                let observedAt = Date(timeIntervalSince1970: 1_700_000_000)
                DataStore.save(cache: WidgetCache(
                    openAIQuota: old, openAIWeeklyObservedAt: observedAt, openAIFiveHourObservedAt: observedAt
                ), suiteName: tempCachePath)
                MockURLProtocol.responses[OpenAIQuotaFetcher.usageURL.absoluteString] = (Data(data.utf8), error, code)
                MockURLProtocol.quotaRequestCount = 0
                let result = await DataFetcher.refreshAll(dbPath: tempDBPath, authPath: tempAuthPath, session: makeSession(), openAIAuthPath: codexPath, cacheSuiteName: tempCachePath, savedBalanceSuiteName: "fixture-\(UUID().uuidString)")
                XCTAssertEqual(result.openAIQuota, old)
                XCTAssertEqual(result.openAIWeeklyObservedAt, observedAt)
                XCTAssertEqual(result.openAIFiveHourObservedAt, observedAt)
                XCTAssertEqual(MockURLProtocol.quotaRequestCount, 1)
            }
        }
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func makeResolver(deepseek: String?, minimax: String?) -> ProviderCredentialResolver {
        ProviderCredentialResolver(store: FixtureCredentialStore(deepseek: deepseek, minimax: minimax), authPath: tempAuthPath)
    }

    private func createDB() {
        var db: OpaquePointer?
        guard sqlite3_open(tempDBPath, &db) == SQLITE_OK, let db = db else {
            XCTFail("Failed to create temp DB at \(tempDBPath ?? "nil")")
            return
        }
        defer { sqlite3_close(db) }

        let createSQL = """
        CREATE TABLE IF NOT EXISTS session (
            time_created INTEGER,
            model TEXT,
            tokens_input INTEGER,
            tokens_output INTEGER,
            cost REAL
        );
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, createSQL, nil, nil, &errMsg) == SQLITE_OK else {
            let msg = errMsg.flatMap { String(cString: $0) } ?? "unknown"
            sqlite3_free(errMsg)
            XCTFail("Failed to create table: \(msg)")
            return
        }
    }

    private func insertSession(dayOffset: Int, provider: String, tokensInput: Int, tokensOutput: Int, cost: Double, modelString: String? = nil) {
        var db: OpaquePointer?
        guard sqlite3_open(tempDBPath, &db) == SQLITE_OK, let db = db else {
            XCTFail("Failed to open temp DB for insert")
            return
        }
        defer { sqlite3_close(db) }

        let timestamp = Int(Date().timeIntervalSince1970) - dayOffset * 86400

        let insertSQL = "INSERT INTO session (time_created, model, tokens_input, tokens_output, cost) VALUES (?, ?, ?, ?, ?);"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, insertSQL, -1, &statement, nil) == SQLITE_OK else {
            XCTFail("Failed to prepare insert")
            return
        }

        sqlite3_bind_int64(statement, 1, sqlite3_int64(timestamp))
        if let model = modelString {
            sqlite3_bind_text(statement, 2, (model as NSString).utf8String, -1, nil)
        } else {
            sqlite3_bind_null(statement, 2)
        }
        sqlite3_bind_int64(statement, 3, sqlite3_int64(tokensInput))
        sqlite3_bind_int64(statement, 4, sqlite3_int64(tokensOutput))
        sqlite3_bind_double(statement, 5, cost)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            XCTFail("Failed to insert row")
            sqlite3_finalize(statement)
            return
        }
        sqlite3_finalize(statement)
    }
}

private actor RefreshCallCounter {
    private(set) var calls = 0

    func record() {
        calls += 1
    }
}

private actor FixtureCredentialStore: ProviderCredentialStore {
    private let deepseek: String?
    private let minimax: String?

    init(deepseek: String?, minimax: String?) {
        self.deepseek = deepseek
        self.minimax = minimax
    }

    func upsert(_ credential: String, for provider: ProviderID) async -> ProviderCredentialStoreError? {
        .invalidCredential
    }

    func read(for provider: ProviderID) async -> ProviderCredentialReadResult {
        switch provider {
        case .deepseek:
            deepseek.map(ProviderCredentialReadResult.value) ?? .notFound
        case .minimax:
            minimax.map(ProviderCredentialReadResult.value) ?? .notFound
        case .openAI:
            .notFound
        }
    }

    func remove(for provider: ProviderID) async -> ProviderCredentialStoreError? {
        nil
    }
}

private struct RefreshSnapshot: Equatable {
    let deepseek: ProviderBalance
    let minimax: ProviderBalance
    let minimaxUsage: MiniMaxUsage?
    let minimaxCredit: Double?
    let dailyUsage: [DailyUsageRow]
    let openAIQuota: OpenAIQuota?
    let hourlyUsage: [HourlyUsageBucket]
    let deepseekBalanceHistory: [DeepSeekBalanceSnapshot]
    let openAIQuotaHistory: [OpenAIQuotaSnapshot]
    let requestedURLs: Set<String>

    init(cache: WidgetCache, requestedURLs: Set<String>) {
        deepseek = cache.deepseek
        minimax = cache.minimax
        minimaxUsage = cache.minimaxUsage
        minimaxCredit = cache.minimaxCredit
        dailyUsage = cache.dailyUsage
        openAIQuota = cache.openAIQuota
        hourlyUsage = cache.hourlyUsage
        deepseekBalanceHistory = cache.deepseekBalanceHistory
        openAIQuotaHistory = cache.openAIQuotaHistory
        self.requestedURLs = requestedURLs
    }
}
