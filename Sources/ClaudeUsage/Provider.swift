import Foundation

/// The services whose plan usage the app can display.
enum Provider: String, CaseIterable {
    case claude
    case codex

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "ChatGPT / Codex"
        }
    }

    /// Short name used in compact menu rows, the menu bar tooltip and selection IDs.
    var shortName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }

    var loginURL: URL {
        switch self {
        case .claude: return URL(string: "https://claude.ai/login")!
        case .codex: return URL(string: "https://chatgpt.com/auth/login")!
        }
    }

    var usagePageURL: URL {
        switch self {
        case .claude: return URL(string: "https://claude.ai/settings/usage")!
        case .codex: return URL(string: "https://chatgpt.com/codex/settings/usage")!
        }
    }

    var cookieDomainSuffix: String {
        switch self {
        case .claude: return "claude.ai"
        case .codex: return "chatgpt.com"
        }
    }

    /// True when the cookie store holds the web session cookie this provider needs.
    func hasSessionCookie(_ cookies: [HTTPCookie]) -> Bool {
        let own = cookies.filter { $0.domain.hasSuffix(cookieDomainSuffix) }
        switch self {
        case .claude:
            return own.contains { $0.name == "sessionKey" && !$0.value.isEmpty }
        case .codex:
            // NextAuth may split a large session cookie into .0/.1/... chunks.
            return own.contains {
                !$0.value.isEmpty
                    && ($0.name.hasPrefix("__Secure-next-auth.session-token")
                        || $0.name.hasPrefix("__Host-next-auth.session-token"))
            }
        }
    }
}

enum Browser {
    /// A normal Safari user agent: both web apps show their standard pages to it
    /// and it keeps API requests looking like the browser that created the cookies.
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
}
