import Foundation
import WebKit

/// Reads DeepSeek's credit balance and spend from the same private Platform
/// endpoints the dashboard's Usage page calls.
///
/// DeepSeek has no 5-hour/weekly quota windows: the account is prepaid, so the
/// rows are money (balance, spend today, spend over 30 days) rather than a
/// percentage of a limit. The session is a `userToken` in the Platform's
/// localStorage instead of a cookie, so it is read out of the app's persistent
/// web data store and kept in memory only.
@MainActor
final class DeepSeekUsageService: UsageProviderService {
    let provider = Provider.deepseek
    let dataStore = WKWebsiteDataStore.default()

    private static let base = URL(string: "https://platform.deepseek.com")!

    private var cachedToken: String?

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    // MARK: Session

    /// Called by the login window as soon as the Platform writes its token.
    func acceptToken(_ token: String) {
        cachedToken = token
    }

    func isSignedIn() async -> Bool {
        if cachedToken != nil { return true }
        // Never spin up a hidden web view for an account that was never used.
        guard await hasPlatformData() else { return false }
        return await platformToken() != nil
    }

    private func hasPlatformData() async -> Bool {
        let records = await dataStore.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        return records.contains { $0.displayName.contains("deepseek") }
    }

    /// Reads `localStorage.userToken` from platform.deepseek.com in the app's
    /// web data store. Cached in memory between refreshes, and re-read once if
    /// the server rejects it.
    private func platformToken(forceReload: Bool = false) async -> String? {
        if forceReload { cachedToken = nil }
        if let cachedToken { return cachedToken }
        let token = await DeepSeekTokenReader(dataStore: dataStore).read()
        if let token { cachedToken = token }
        return token
    }

    func signOut() async {
        cachedToken = nil
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await dataStore.dataRecords(ofTypes: types)
        let deepseek = records.filter { $0.displayName.contains("deepseek") }
        await dataStore.removeData(ofTypes: types, for: deepseek)
        let cookies = await dataStore.httpCookieStore.allCookies()
            .filter { $0.domain.hasSuffix(provider.cookieDomainSuffix) }
        for cookie in cookies {
            await dataStore.httpCookieStore.deleteCookie(cookie)
        }
    }

    // MARK: Fetching

    func fetch() async throws -> [UsageWindow] {
        guard let token = await platformToken() else { throw UsageError.notSignedIn }
        do {
            return try await fetchOnce(token: token)
        } catch UsageError.unauthorized {
            guard let fresh = await platformToken(forceReload: true) else { throw UsageError.notSignedIn }
            return try await fetchOnce(token: fresh)
        }
    }

    private func fetchOnce(token: String) async throws -> [UsageWindow] {
        let balance = try await fetchBalance(token: token)
        var windows = [balance]
        do {
            let spend = try await fetchSpend(token: token, fallbackCurrency: balance.currency)
            windows.append(contentsOf: spend)

            // DeepSeek has no quota, so the pie is derived: of the credit
            // available over the last 30 days (what was spent plus what is
            // left), how much has been used? Use the same gauge on every
            // DeepSeek row so whichever row is pinned to the menu bar keeps
            // the pie.
            if let period = spend.first(where: { $0.key == "last_30_days" }),
               let spent = period.amount,
               period.currency == balance.currency,
               let used = Self.creditUsedPercent(balance: balance.amount ?? 0, spent: spent) {
                for index in windows.indices {
                    windows[index].piePercent = used
                }
            }
        } catch UsageError.unauthorized {
            throw UsageError.unauthorized
        } catch {
            // Balance is the headline number; detailed spend is optional and
            // may legitimately be unavailable on some accounts.
        }
        return windows
    }

    /// Estimates how much of the last 30 days' credit has been used. The
    /// denominator assumes the balance at the start of the period was the
    /// current balance plus what has been spent since; top-ups can make this
    /// an over-estimate of the starting credit and an under-estimate of usage.
    static func creditUsedPercent(balance: Double, spent: Double) -> Double? {
        guard spent > 0 || balance > 0 else { return nil }
        guard balance > 0 else { return 100 }
        guard spent > 0 else { return 0 }
        let total = balance + spent
        guard total > 0 else { return nil }
        return min(max(spent / total * 100, 0), 100)
    }

    // MARK: Balance

    private func fetchBalance(token: String) async throws -> UsageWindow {
        let data = try await get("/api/v0/users/get_user_summary", token: token)
        let payload: UserSummaryPayload
        do {
            payload = try JSONDecoder().decode(UserSummaryPayload.self, from: data)
        } catch {
            throw UsageError.badResponse
        }
        try Self.checkEnvelope(code: payload.code, bizCode: payload.data?.bizCode)
        guard let summary = payload.data?.bizData else { throw UsageError.badResponse }

        let paid = Self.totals(summary.normalWallets)
        let granted = Self.totals(summary.bonusWallets)
        let currencies = Set(paid.keys).union(granted.keys)
        guard !currencies.isEmpty else { throw UsageError.badResponse }

        let code = Self.preferredCurrency(currencies, paid: paid, granted: granted)
        let paidValue = paid[code] ?? 0
        let grantedValue = granted[code] ?? 0
        let total = paidValue + grantedValue

        let detail: String
        if total <= 0 {
            detail = "No credit — top up at platform.deepseek.com"
        } else {
            detail = "Paid \(UsageWindow.currencyString(paidValue, code: code)) · "
                + "Granted \(UsageWindow.currencyString(grantedValue, code: code))"
        }

        return UsageWindow(
            provider: provider,
            key: "balance",
            label: "Balance",
            utilization: 0,
            resetsAt: nil,
            amount: total,
            currency: code,
            detail: detail
        )
    }

    private static func totals(_ wallets: [Wallet]?) -> [String: Double] {
        var result: [String: Double] = [:]
        for wallet in wallets ?? [] {
            result[wallet.currency, default: 0] += wallet.balance
        }
        return result
    }

    private static func preferredCurrency(
        _ currencies: Set<String>,
        paid: [String: Double],
        granted: [String: Double]
    ) -> String {
        let total: (String) -> Double = { (paid[$0] ?? 0) + (granted[$0] ?? 0) }
        if currencies.contains("USD"), total("USD") > 0 { return "USD" }
        let funded = currencies.filter { total($0) > 0 }
        if let best = funded.max(by: { total($0) < total($1) }) { return best }
        return currencies.contains("USD") ? "USD" : currencies.sorted()[0]
    }

    // MARK: Spend

    private func fetchSpend(token: String, fallbackCurrency: String?) async throws -> [UsageWindow] {
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current

        let startOfToday = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
        let end = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let startSeconds = Int(start.timeIntervalSince1970)
        let endSeconds = Int(end.timeIntervalSince1970)
        let offset = TimeZone.current.secondsFromGMT(for: now)

        let query = "start=\(startSeconds)&end=\(endSeconds)&tz=\(offset)"
        async let amountRequest = get("/api/v0/usage/by_api_key/amount?\(query)", token: token)
        async let costRequest = get("/api/v0/usage/by_api_key/cost?\(query)", token: token)
        let (amountData, costData) = try await (amountRequest, costRequest)

        let amountPayload: AmountPayload
        let costPayload: CostPayload
        do {
            amountPayload = try JSONDecoder().decode(AmountPayload.self, from: amountData)
            costPayload = try JSONDecoder().decode(CostPayload.self, from: costData)
        } catch {
            // A WAF page or a changed schema: hide the spend rows rather than
            // claim that nothing was spent.
            throw UsageError.badResponse
        }
        try Self.checkEnvelope(code: amountPayload.code, bizCode: amountPayload.data?.bizCode)
        try Self.checkEnvelope(code: costPayload.code, bizCode: costPayload.data?.bizCode)

        var tokens = 0
        var requests = 0
        var todayTokens = 0
        for series in amountPayload.data?.bizData?.series ?? [] {
            for bucket in series.buckets ?? [] {
                guard bucket.time >= startSeconds, bucket.time < endSeconds else { continue }
                let bucketTokens = Self.tokens(in: bucket)
                let bucketRequests = Self.requests(in: bucket)
                tokens += bucketTokens
                requests += bucketRequests
                if bucket.time >= Int(startOfToday.timeIntervalSince1970) {
                    todayTokens += bucketTokens
                }
            }
        }

        let blocks = costPayload.data?.bizData?.data ?? []
        let block = Self.preferredCostBlock(blocks)
        var costByDay: [Date: Double] = [:]
        for series in block?.series ?? [] {
            for bucket in series.buckets ?? [] {
                guard bucket.time >= startSeconds, bucket.time < endSeconds else { continue }
                let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(bucket.time)))
                costByDay[day, default: 0] += bucket.cost?.doubleValue ?? 0
            }
        }

        let currency = block?.currency?.trimmingCharacters(in: .whitespacesAndNewlines)
        let spendCurrency = (currency?.isEmpty == false ? currency : nil) ?? fallbackCurrency ?? "USD"
        let todayCost = costByDay[startOfToday] ?? 0
        let periodCost = costByDay.values.reduce(0, +)

        return [
            UsageWindow(
                provider: provider,
                key: "today",
                label: "Today",
                utilization: 0,
                resetsAt: nil,
                amount: todayCost,
                currency: spendCurrency,
                detail: "\(todayTokens.formatted()) tokens"
            ),
            UsageWindow(
                provider: provider,
                key: "last_30_days",
                label: "Last 30 days",
                utilization: 0,
                resetsAt: nil,
                amount: periodCost,
                currency: spendCurrency,
                detail: "\(tokens.formatted()) tokens · \(requests.formatted()) requests"
            ),
        ]
    }

    private static func tokens(in bucket: AmountPayload.Bucket) -> Int {
        (bucket.usage ?? [:]).reduce(0) { total, entry in
            entry.key.uppercased() == "REQUEST" ? total : total + entry.value.intValue
        }
    }

    private static func requests(in bucket: AmountPayload.Bucket) -> Int {
        (bucket.usage ?? [:]).reduce(0) { total, entry in
            entry.key.uppercased() == "REQUEST" ? total + entry.value.intValue : total
        }
    }

    private static func preferredCostBlock(_ blocks: [CostPayload.CurrencyBlock]) -> CostPayload.CurrencyBlock? {
        func spend(_ block: CostPayload.CurrencyBlock) -> Double {
            (block.series ?? []).reduce(0) { total, series in
                total + (series.buckets ?? []).reduce(0) { $0 + ($1.cost?.doubleValue ?? 0) }
            }
        }
        return blocks.first { $0.currency == "USD" && spend($0) > 0 }
            ?? blocks.first { spend($0) > 0 }
            ?? blocks.first { $0.currency == "USD" }
            ?? blocks.first
    }

    // MARK: HTTP

    private func get(_ path: String, token: String) async throws -> Data {
        guard let url = URL(string: path, relativeTo: Self.base) else { throw UsageError.badResponse }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(Browser.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("web", forHTTPHeaderField: "x-client-platform")
        req.setValue("https://platform.deepseek.com", forHTTPHeaderField: "Origin")
        req.setValue("https://platform.deepseek.com/usage", forHTTPHeaderField: "Referer")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw UsageError.badResponse }
        switch http.statusCode {
        case 200..<300:
            try Self.throwIfUnauthorized(data)
            return data
        case 401, 403:
            throw UsageError.unauthorized
        default:
            throw UsageError.http(http.statusCode)
        }
    }

    private static func throwIfUnauthorized(_ data: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let code = object["code"] as? Int, code == 40002 || code == 40003 {
            throw UsageError.unauthorized
        }
        if let nested = object["data"] as? [String: Any],
           let bizCode = nested["biz_code"] as? Int,
           bizCode == 40002 || bizCode == 40003 {
            throw UsageError.unauthorized
        }
    }

    private static func checkEnvelope(code: Int?, bizCode: Int?) throws {
        for value in [code, bizCode] {
            guard let value else { continue }
            if value == 40002 || value == 40003 { throw UsageError.unauthorized }
            if value != 0 { throw UsageError.badResponse }
        }
    }

    // MARK: Payloads

    private struct UserSummaryPayload: Decodable {
        let code: Int?
        let data: UserSummaryData?
    }

    private struct UserSummaryData: Decodable {
        let bizCode: Int?
        let bizData: UserSummary?

        enum CodingKeys: String, CodingKey {
            case bizCode = "biz_code"
            case bizData = "biz_data"
        }
    }

    private struct UserSummary: Decodable {
        let normalWallets: [Wallet]?
        let bonusWallets: [Wallet]?

        enum CodingKeys: String, CodingKey {
            case normalWallets = "normal_wallets"
            case bonusWallets = "bonus_wallets"
        }
    }

    private struct Wallet: Decodable {
        let balance: Double
        let currency: String

        enum CodingKeys: String, CodingKey { case balance, currency }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            currency = try container.decode(String.self, forKey: .currency)
            if let value = try? container.decode(Double.self, forKey: .balance) {
                balance = value
            } else if let text = try? container.decode(String.self, forKey: .balance),
                      let value = Double(text) {
                balance = value
            } else {
                throw DecodingError.typeMismatch(
                    Double.self,
                    .init(codingPath: decoder.codingPath, debugDescription: "Expected a numeric balance")
                )
            }
        }
    }

    private struct AmountPayload: Decodable {
        let code: Int?
        let data: AmountData?

        struct AmountData: Decodable {
            let bizCode: Int?
            let bizData: AmountBiz?

            enum CodingKeys: String, CodingKey {
                case bizCode = "biz_code"
                case bizData = "biz_data"
            }
        }

        struct AmountBiz: Decodable {
            let series: [Series]?
        }

        struct Series: Decodable {
            let buckets: [Bucket]?
        }

        struct Bucket: Decodable {
            let time: Int
            let usage: [String: Scalar]?
        }
    }

    private struct CostPayload: Decodable {
        let code: Int?
        let data: CostData?

        struct CostData: Decodable {
            let bizCode: Int?
            let bizData: CostBiz?

            enum CodingKeys: String, CodingKey {
                case bizCode = "biz_code"
                case bizData = "biz_data"
            }
        }

        struct CostBiz: Decodable {
            let data: [CurrencyBlock]?
        }

        struct CurrencyBlock: Decodable {
            let currency: String?
            let series: [Series]?
        }

        struct Series: Decodable {
            let buckets: [Bucket]?
        }

        struct Bucket: Decodable {
            let time: Int
            let cost: Scalar?
        }
    }

    /// DeepSeek sends numbers as JSON strings in some payloads and as numbers in
    /// others, so decode either.
    private struct Scalar: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                value = "0"
            } else if let text = try? container.decode(String.self) {
                value = text
            } else if let int = try? container.decode(Int.self) {
                value = String(int)
            } else if let double = try? container.decode(Double.self) {
                value = String(double)
            } else {
                throw DecodingError.typeMismatch(
                    String.self,
                    .init(codingPath: decoder.codingPath, debugDescription: "Expected a scalar usage value")
                )
            }
        }

        var doubleValue: Double { Double(value) ?? 0 }
        var intValue: Int { Int(doubleValue) }
    }
}

/// Loads `platform.deepseek.com` in an off-screen web view so the Platform's
/// `userToken` can be read from localStorage with the app's own web session.
@MainActor
private final class DeepSeekTokenReader: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var continuation: CheckedContinuation<String?, Never>?
    private var timeout: Task<Void, Never>?
    private var finished = false
    private var polling = false

    init(dataStore: WKWebsiteDataStore) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), configuration: config)
        super.init()
        webView.customUserAgent = Browser.userAgent
        webView.navigationDelegate = self
    }

    func read() async -> String? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            webView.load(URLRequest(url: URL(string: "https://platform.deepseek.com/")!))
            timeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                self?.finish(nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // The first load can be the WAF challenge page; the SPA behind it may
        // write `userToken` only once it boots, so keep asking for a while.
        guard !polling else { return }
        polling = true
        poll(attempts: 12)
    }

    private func poll(attempts: Int) {
        guard !finished else { return }
        webView.evaluateJavaScript("localStorage.getItem('userToken')") { [weak self] value, _ in
            Task { @MainActor in
                guard let self, !self.finished else { return }
                if let token = WebStorageToken.parse(value as? String ?? "") {
                    self.finish(token)
                } else if attempts > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        self.poll(attempts: attempts - 1)
                    }
                } else {
                    self.polling = false
                    self.finish(nil)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(nil)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        finish(nil)
    }

    private func finish(_ token: String?) {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        timeout = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        continuation?.resume(returning: token)
        continuation = nil
    }
}
