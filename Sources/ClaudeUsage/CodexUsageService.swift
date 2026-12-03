import Foundation
import WebKit

/// Reads ChatGPT/Codex plan usage the same way the ChatGPT web app and Codex CLI
/// do: the web session cookie is exchanged for a short-lived bearer token, which
/// is then sent to the internal `wham/usage` endpoint.
@MainActor
final class CodexUsageService: UsageProviderService {
    let provider = Provider.codex
    let dataStore = WKWebsiteDataStore.default()

    private static let base = URL(string: "https://chatgpt.com")!

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    // MARK: Cookies

    func chatGPTCookies() async -> [HTTPCookie] {
        let all = await dataStore.httpCookieStore.allCookies()
        return all.filter { $0.domain.hasSuffix(provider.cookieDomainSuffix) }
    }

    func isSignedIn() async -> Bool {
        provider.hasSessionCookie(await chatGPTCookies())
    }

    func signOut() async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await dataStore.dataRecords(ofTypes: types)
        let chatGPT = records.filter {
            $0.displayName.contains("chatgpt.com") || $0.displayName.contains("openai")
        }
        await dataStore.removeData(ofTypes: types, for: chatGPT)
        for cookie in await chatGPTCookies() {
            await dataStore.httpCookieStore.deleteCookie(cookie)
        }
    }

    // MARK: Fetching

    func fetch() async throws -> [UsageWindow] {
        let cookies = await chatGPTCookies()
        guard provider.hasSessionCookie(cookies) else { throw UsageError.notSignedIn }

        do {
            return try await fetchOnce(cookieHeader: Self.cookieHeader(cookies))
        } catch UsageError.unauthorized {
            // The web session can rotate its access token; mint a fresh one once.
            let freshCookies = await chatGPTCookies()
            guard provider.hasSessionCookie(freshCookies) else { throw UsageError.notSignedIn }
            return try await fetchOnce(cookieHeader: Self.cookieHeader(freshCookies))
        }
    }

    private func fetchOnce(cookieHeader: String) async throws -> [UsageWindow] {
        let token = try await accessToken(cookieHeader: cookieHeader)
        return try await fetchUsage(token: token, cookieHeader: cookieHeader)
    }

    private func accessToken(cookieHeader: String) async throws -> String {
        let data = try await get(
            "/api/auth/session",
            cookieHeader: cookieHeader,
            bearer: nil,
            accountID: nil
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["accessToken"] as? String,
              !token.isEmpty else {
            throw UsageError.unauthorized
        }
        return token
    }

    private func fetchUsage(token: String, cookieHeader: String) async throws -> [UsageWindow] {
        let data = try await get(
            "/backend-api/wham/usage",
            cookieHeader: cookieHeader,
            bearer: token,
            accountID: Self.accountID(from: token)
        )
        return try Self.parseUsage(data)
    }

    private func get(
        _ path: String,
        cookieHeader: String?,
        bearer: String?,
        accountID: String?
    ) async throws -> Data {
        guard let url = URL(string: path, relativeTo: Self.base) else { throw UsageError.badResponse }
        var req = URLRequest(url: url)
        req.setValue(Browser.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("https://chatgpt.com/", forHTTPHeaderField: "Referer")
        if path.hasPrefix("/backend-api") {
            req.setValue("https://chatgpt.com", forHTTPHeaderField: "Origin")
            req.setValue("https://chatgpt.com/codex/settings/usage", forHTTPHeaderField: "Referer")
        }
        if let cookieHeader, !cookieHeader.isEmpty {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        if let bearer, !bearer.isEmpty {
            req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if let accountID, !accountID.isEmpty {
            req.setValue(accountID, forHTTPHeaderField: "chatgpt-account-id")
        }

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw UsageError.badResponse }
        switch http.statusCode {
        case 200..<300:
            return data
        case 401:
            throw UsageError.unauthorized
        case 403:
            let body = String(data: data, encoding: .utf8) ?? ""
            if body.contains("Just a moment") || body.contains("cf-chl") || body.contains("Cloudflare") {
                throw UsageError.blocked
            }
            if body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
                throw UsageError.http(403)
            }
            throw UsageError.blocked
        default:
            throw UsageError.http(http.statusCode)
        }
    }

    private static func cookieHeader(_ cookies: [HTTPCookie]) -> String {
        cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// The ChatGPT access token is a JWT; the account ID lives in the
    /// `https://api.openai.com/auth` claim. Sending it selects the right account
    /// for users who belong to more than one workspace.
    static func accountID(from token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let auth = json["https://api.openai.com/auth"] as? [String: Any],
              let accountID = auth["chatgpt_account_id"] as? String,
              !accountID.isEmpty else {
            return nil
        }
        return accountID
    }

    // MARK: Parsing

    private struct Payload: Decodable {
        let planType: String?
        let rateLimit: RateLimitDetails?
        let additionalRateLimits: [AdditionalRateLimit]?
        let codeReviewRateLimit: RateLimitDetails?

        enum CodingKeys: String, CodingKey {
            case planType = "plan_type"
            case rateLimit = "rate_limit"
            case additionalRateLimits = "additional_rate_limits"
            case codeReviewRateLimit = "code_review_rate_limit"
        }
    }

    private struct AdditionalRateLimit: Decodable {
        let limitName: String?
        let meteredFeature: String?
        let rateLimit: RateLimitDetails?

        enum CodingKeys: String, CodingKey {
            case limitName = "limit_name"
            case meteredFeature = "metered_feature"
            case rateLimit = "rate_limit"
        }
    }

    private struct RateLimitDetails: Decodable {
        let primaryWindow: Window?
        let secondaryWindow: Window?

        enum CodingKeys: String, CodingKey {
            case primaryWindow = "primary_window"
            case secondaryWindow = "secondary_window"
        }
    }

    private struct Window: Decodable {
        let usedPercent: Double?
        let limitWindowSeconds: Int?
        let resetAfterSeconds: Int?
        let resetAt: Int?

        enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case limitWindowSeconds = "limit_window_seconds"
            case resetAfterSeconds = "reset_after_seconds"
            case resetAt = "reset_at"
        }
    }

    static func parseUsage(_ data: Data) throws -> [UsageWindow] {
        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw UsageError.badResponse
        }

        var windows: [UsageWindow] = []
        appendWindows(from: payload.rateLimit, keyPrefix: nil, name: nil, to: &windows)

        for (index, extra) in (payload.additionalRateLimits ?? []).enumerated() {
            let trimmed = extra.limitName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = trimmed.isEmpty ? "Additional limit" : trimmed
            appendWindows(
                from: extra.rateLimit,
                keyPrefix: "extra_\(slug(name))_\(index)",
                name: name,
                to: &windows
            )
        }

        appendWindows(
            from: payload.codeReviewRateLimit,
            keyPrefix: "code_review",
            name: "Code review",
            to: &windows
        )

        guard !windows.isEmpty else { throw UsageError.badResponse }
        return windows
    }

    private static func appendWindows(
        from details: RateLimitDetails?,
        keyPrefix: String?,
        name: String?,
        to windows: inout [UsageWindow]
    ) {
        guard let details else { return }
        if let window = details.primaryWindow,
           let parsed = makeWindow(window, key: keyPrefix ?? "primary", name: name) {
            windows.append(parsed)
        }
        if let window = details.secondaryWindow,
           let parsed = makeWindow(
               window,
               key: keyPrefix.map { "\($0)_secondary" } ?? "secondary",
               name: name
           ) {
            windows.append(parsed)
        }
    }

    private static func makeWindow(_ window: Window, key: String, name: String?) -> UsageWindow? {
        guard let used = window.usedPercent else { return nil }

        let resetsAt: Date?
        if let seconds = window.resetAt, seconds > 0 {
            resetsAt = Date(timeIntervalSince1970: TimeInterval(seconds))
        } else if let after = window.resetAfterSeconds, after > 0 {
            resetsAt = Date().addingTimeInterval(TimeInterval(after))
        } else {
            resetsAt = nil
        }

        let base = windowLabel(seconds: window.limitWindowSeconds)
        return UsageWindow(
            provider: .codex,
            key: key,
            label: name.map { "\($0) – \(base)" } ?? base,
            utilization: used,
            resetsAt: resetsAt
        )
    }

    /// Codex reports the duration rather than naming the window, and plans differ:
    /// Plus currently has a weekly window, Pro has 5-hour + weekly.
    static func windowLabel(seconds: Int?) -> String {
        guard let seconds, seconds > 0 else { return "Usage limit" }
        switch seconds {
        case 18_000: return "5-hour limit"
        case 86_400: return "Daily limit"
        case 604_800: return "Weekly limit"
        case 2_592_000: return "Monthly limit"
        default:
            if seconds % 86_400 == 0 { return "\(seconds / 86_400)-day limit" }
            if seconds % 3_600 == 0 { return "\(seconds / 3_600)-hour limit" }
            return "\(max(1, seconds / 60))-minute limit"
        }
    }

    private static func slug(_ string: String) -> String {
        let mapped = string.lowercased().map { character -> Character in
            character.isLetter || character.isNumber ? character : "_"
        }
        let slug = String(mapped).split(separator: "_").joined(separator: "_")
        return slug.isEmpty ? "limit" : slug
    }
}
