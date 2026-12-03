import Foundation
import WebKit

struct UsageWindow {
    let provider: Provider
    /// Provider-relative key, e.g. `five_hour` or `primary`.
    let key: String
    let label: String
    let utilization: Double   // 0...100
    let resetsAt: Date?

    /// Providers without quota windows (DeepSeek) report money instead of a
    /// percentage. When `amount` is set the menu bar shows the formatted amount.
    var amount: Double? = nil
    var currency: String? = nil
    /// Optional 0...100 slice for a money row. DeepSeek has no quota, so its
    /// balance row derives this from recent spend to keep the pie meaningful.
    /// `utilization` remains the provider's real quota percentage.
    var piePercent: Double? = nil
    /// Secondary line, e.g. the paid/granted split or a token count.
    var detail: String? = nil

    /// Stable ID stored in UserDefaults when choosing what the menu bar shows.
    var selectionID: String { "\(provider.rawValue):\(key)" }

    var amountText: String? {
        guard let amount else { return nil }
        return Self.currencyString(amount, code: currency ?? "USD")
    }

    static func currencyString(_ value: Double, code: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = Locale(identifier: "en_US")
        formatter.currencyCode = code
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: value)) ?? "\(code) \(String(format: "%.2f", value))"
    }
}

enum UsageError: LocalizedError {
    case notSignedIn
    case unauthorized
    case blocked
    case http(Int)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Not signed in"
        case .unauthorized: return "Session expired – please sign in again"
        case .blocked: return "Request blocked by Cloudflare – try signing in again"
        case .http(let code): return "HTTP error \(code)"
        case .badResponse: return "Unexpected response from the server"
        }
    }
}

@MainActor
protocol UsageProviderService: AnyObject {
    var provider: Provider { get }
    var dataStore: WKWebsiteDataStore { get }

    func isSignedIn() async -> Bool
    func fetch() async throws -> [UsageWindow]
    func signOut() async
}
