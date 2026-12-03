import Foundation

/// The services whose plan usage the app can display.
enum Provider: String, CaseIterable {
    case claude
    case codex
    case deepseek

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "ChatGPT / Codex"
        case .deepseek: return "DeepSeek"
        }
    }

    /// Short name used in compact menu rows, the menu bar tooltip and selection IDs.
    var shortName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .deepseek: return "DeepSeek"
        }
    }

    var loginURL: URL {
        switch self {
        case .claude: return URL(string: "https://claude.ai/login")!
        case .codex: return URL(string: "https://chatgpt.com/auth/login")!
        case .deepseek: return URL(string: "https://platform.deepseek.com/sign_in")!
        }
    }

    var usagePageURL: URL {
        switch self {
        case .claude: return URL(string: "https://claude.ai/settings/usage")!
        case .codex: return URL(string: "https://chatgpt.com/codex/settings/usage")!
        case .deepseek: return URL(string: "https://platform.deepseek.com/usage")!
        }
    }

    var cookieDomainSuffix: String {
        switch self {
        case .claude: return "claude.ai"
        case .codex: return "chatgpt.com"
        case .deepseek: return "deepseek.com"
        }
    }

    /// DeepSeek's Platform keeps its session token in `localStorage`, not in a
    /// cookie, so it is read from web storage instead of the cookie store.
    var usesWebStorageToken: Bool { self == .deepseek }

    /// True when the cookie store holds the web session cookie this provider needs.
    func hasSessionCookie(_ cookies: [HTTPCookie]) -> Bool {
        guard !usesWebStorageToken else { return false }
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
        case .deepseek:
            return false
        }
    }
}

/// Parses the `userToken` value the DeepSeek Platform web app stores in
/// localStorage. It is normally `{"value":"<token>","__version":"0"}`, but a
/// bare token is accepted too.
enum WebStorageToken {
    static func parse(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("{") {
            guard let data = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data),
                  let dict = object as? [String: Any],
                  let value = dict["value"] as? String else { return nil }
            let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return token.isEmpty ? nil : token
        }

        return trimmed
    }
}

enum Browser {
    /// A normal Safari user agent: the web apps show their standard pages to it
    /// and it keeps API requests looking like the browser that created the session.
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
}
