import Foundation
import WebKit

struct UsageWindow {
    let provider: Provider
    /// Provider-relative key, e.g. `five_hour` or `primary`.
    let key: String
    let label: String
    let utilization: Double   // 0...100
    let resetsAt: Date?

    /// Stable ID stored in UserDefaults when choosing what the menu bar shows.
    var selectionID: String { "\(provider.rawValue):\(key)" }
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
