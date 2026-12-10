import Foundation
import SQLite3
#if canImport(OpencodeWidgetShared)
import OpencodeWidgetShared
#endif

enum DataFetcher {
    static let deepseekBalanceURL = URL(string: "https://api.deepseek.com/user/balance")!
    static let minimaxUsageURL = URL(string: "https://api.minimax.io/v1/api/openplatform/coding_plan/remains")!
    static let minimaxCreditURL = URL(string: "https://platform.minimax.io/account/query_balance")!
    static let openAIUsageURL = OpenAIQuotaFetcher.usageURL

    static func fetchMiniMaxCredit(apiKey: String, session: URLSession = .shared) async -> Double? {
        var request = URLRequest(url: minimaxCreditURL)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10

        guard let data = try? await session.data(for: request).0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let amountStr = json["available_amount"] as? String,
              let balance = Double(amountStr), balance.isFinite, balance >= 0 else {
            return nil
        }
        return balance
    }

    static func fetchDeepseekBalance(apiKey: String, session: URLSession = .shared) async -> Double? {
        var request = URLRequest(url: deepseekBalanceURL)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10

        guard let data = try? await session.data(for: request).0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let infos = json["balance_infos"] as? [[String: Any]],
              let first = infos.first,
              let balanceStr = first["total_balance"] as? String,
              let balance = Double(balanceStr) else {
            return nil
        }
        return balance
    }

    static func fetchMiniMaxUsage(apiKey: String, session: URLSession = .shared) async -> MiniMaxUsage? {
        var request = URLRequest(url: minimaxUsageURL)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10

        guard let data = try? await session.data(for: request).0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modelRemains = json["modelRemains"] as? [[String: Any]] else {
            return nil
        }

        let totalCount = modelRemains.compactMap { $0["currentIntervalTotalCount"] as? Int }.reduce(0, +)
        let remainingCount = modelRemains.compactMap { $0["currentIntervalRemainingCount"] as? Int }.reduce(0, +)

        return MiniMaxUsage(remainingPrompts: remainingCount, totalPrompts: totalCount)
    }

    static func queryUsageFromDB(dbPath: String = "\(NSHomeDirectory())/.local/share/opencode/opencode.db") -> [DailyUsageRow] {
        var db: OpaquePointer?
        guard sqlite3_open(dbPath, &db) == SQLITE_OK else {
            sqlite3_close(db)
            return []
        }

        let query = """
        SELECT
          date(time_created, 'unixepoch') as day,
          json_extract(model, '$.providerID') as provider,
          SUM(tokens_input + tokens_output) as total_tokens,
          SUM(cost) as total_cost
        FROM session
        WHERE model IS NOT NULL AND model != ''
          AND time_created > strftime('%s', 'now', '-6 days')
        GROUP BY day, provider
        ORDER BY day
        """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return []
        }

        var rowsByDate: [String: DailyUsageRow] = [:]

        while sqlite3_step(statement) == SQLITE_ROW {
            guard let dayPtr = sqlite3_column_text(statement, 0),
                  let providerPtr = sqlite3_column_text(statement, 1) else { continue }
            let day = String(cString: dayPtr)
            let provider = String(cString: providerPtr)
            let tokens = Int(sqlite3_column_int64(statement, 2))
            let cost = sqlite3_column_double(statement, 3)

            var row = rowsByDate[day] ?? DailyUsageRow(date: day)
            if provider == "deepseek" {
                row.deepseekTokens += tokens
                row.deepseekCost += cost
            } else if provider == "minimax" {
                row.minimaxTokens += tokens
                row.minimaxCost += cost
            }
            rowsByDate[day] = row
        }

        sqlite3_finalize(statement)
        sqlite3_close(db)

        return rowsByDate.values.sorted { $0.date < $1.date }
    }

    static func readSavedMiniMaxBalance(suiteName: String = DataStore.defaultSuiteName) -> Double? {
        let defaults = UserDefaults(suiteName: suiteName)
        guard let str = defaults?.string(forKey: "minimaxBalance"),
              !str.isEmpty else { return nil }
        return Double(str.replacingOccurrences(of: "$", with: ""))
    }

    static func readSavedMiniMaxCredit(suiteName: String = DataStore.defaultSuiteName) -> Double? {
        let defaults = UserDefaults(suiteName: suiteName)
        let val = defaults?.double(forKey: "minimaxCredit") ?? 0
        return val > 0 ? val : nil
    }

    static func refreshAll(
        dbPath: String = "\(NSHomeDirectory())/.local/share/opencode/opencode.db",
        authPath: String = "\(NSHomeDirectory())/.local/share/opencode/auth.json",
        session: URLSession = .shared,
        openAIAuthPath: String = "\(NSHomeDirectory())/.codex/auth.json",
        cacheSuiteName: String = DataStore.defaultSuiteName,
        cacheFileName: String = DataStore.defaultFileName,
        savedBalanceSuiteName: String = DataStore.defaultSuiteName,
        credentialResolver: ProviderCredentialResolver? = nil,
        openAIQuotaFetcher: @escaping @Sendable (String, URLSession, URL) async -> OpenAIQuota? = { authPath, session, endpoint in
            await OpenAIQuotaFetcher.fetch(authPath: authPath, session: session, endpoint: endpoint)
        }
    ) async -> WidgetCache {
        let usage = queryUsageFromDB(dbPath: dbPath)
        let previousCache = DataStore.load(suiteName: cacheSuiteName, fileName: cacheFileName)
        let previousQuota = previousCache?.openAIQuota
        let fetchedOpenAIQuotaTask = Task {
            await openAIQuotaFetcher(openAIAuthPath, session, openAIUsageURL)
        }
        let resolver = credentialResolver ?? ProviderCredentialResolver(authPath: authPath)

        async let deepseekKey = resolver.resolve(.deepseek)
        async let minimaxKey = resolver.resolve(.minimax)
        let (resolvedDeepseekKey, resolvedMiniMaxKey) = await (deepseekKey, minimaxKey)

        async let dsBalance = fetchDeepseekBalance(apiKey: resolvedDeepseekKey, session: session)
        async let mmCredit = fetchMiniMaxCredit(apiKey: resolvedMiniMaxKey, session: session)
        async let mmUsage = fetchMiniMaxUsage(apiKey: resolvedMiniMaxKey, session: session)

        let (deepseekBalance, minimaxCredit, minimaxUsage) = await (dsBalance, mmCredit, mmUsage)
        let openAIQuota = await fetchedOpenAIQuotaTask.value
        let refreshedAt = Date()

        let minimaxCreditVal = minimaxCredit
            ?? readSavedMiniMaxCredit(suiteName: savedBalanceSuiteName)
            ?? readSavedMiniMaxBalance(suiteName: savedBalanceSuiteName)

        return WidgetCache(
            lastUpdated: refreshedAt,
            deepseek: ProviderBalance(balance: deepseekBalance, currency: "USD"),
            minimax: ProviderBalance(balance: minimaxCreditVal, currency: "USD"),
            minimaxUsage: minimaxUsage,
            minimaxCredit: minimaxCreditVal,
            minimaxCreditFetched: minimaxCredit != nil || (resolvedMiniMaxKey == nil && minimaxCreditVal != nil) ? Date() : nil,
            dailyUsage: usage,
            openAIQuota: mergeQuota(fresh: openAIQuota, cached: previousQuota),
            openAIWeeklyObservedAt: validQuotaPercent(openAIQuota?.remainingPercent) ? refreshedAt : previousCache?.openAIWeeklyObservedAt,
            openAIFiveHourObservedAt: validQuotaPercent(openAIQuota?.fiveHourRemainingPercent) ? refreshedAt : previousCache?.openAIFiveHourObservedAt,
            hourlyUsage: [],
            deepseekBalanceHistory: [],
            openAIQuotaHistory: []
        )
    }

    private static func fetchDeepseekBalance(apiKey: String?, session: URLSession) async -> Double? {
        guard let apiKey else { return nil }
        return await fetchDeepseekBalance(apiKey: apiKey, session: session)
    }

    private static func fetchMiniMaxCredit(apiKey: String?, session: URLSession) async -> Double? {
        guard let apiKey else { return nil }
        return await fetchMiniMaxCredit(apiKey: apiKey, session: session)
    }

    private static func fetchMiniMaxUsage(apiKey: String?, session: URLSession) async -> MiniMaxUsage? {
        guard let apiKey else { return nil }
        return await fetchMiniMaxUsage(apiKey: apiKey, session: session)
    }

    private static func validQuotaPercent(_ percent: Double?) -> Bool {
        guard let percent else { return false }
        return percent.isFinite && (0...100).contains(percent)
    }

    /// A fresh percent owns its reset, including nil. Never attach a stale
    /// reset from another observation to an otherwise valid new reading.
    static func mergeQuota(fresh: OpenAIQuota?, cached: OpenAIQuota?) -> OpenAIQuota? {
        guard fresh != nil || cached != nil else { return nil }
        let weekly = validQuotaPercent(fresh?.remainingPercent) ? fresh : cached
        let fiveHour = validQuotaPercent(fresh?.fiveHourRemainingPercent) ? fresh : cached
        // Account facts are not per-window; the freshest response owns them.
        let account = fresh ?? cached
        return OpenAIQuota(
            remainingPercent: weekly?.remainingPercent, resetDate: weekly?.resetDate,
            fiveHourRemainingPercent: fiveHour?.fiveHourRemainingPercent, fiveHourResetDate: fiveHour?.fiveHourResetDate,
            planType: account?.planType,
            creditBalance: account?.creditBalance,
            hasCredits: account?.hasCredits,
            unlimitedCredits: account?.unlimitedCredits,
            approxLocalMessages: account?.approxLocalMessages,
            approxCloudMessages: account?.approxCloudMessages,
            availableModels: account?.availableModels
        )
    }
}
