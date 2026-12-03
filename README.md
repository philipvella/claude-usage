# Claude + Codex + DeepSeek Usage – macOS Menu Bar App

A lightweight native macOS menu bar app that shows your **Claude**, **ChatGPT / Codex** and **DeepSeek** account usage in one place. Claude and Codex draw their plan limits as a pie chart with a percentage. DeepSeek has no quota windows, so it shows the prepaid balance and spend instead, and its rows get a pie derived from the last 30 days' spend. It refreshes automatically every 5 minutes.

```
  ◔ 42%      ← the pie fills clockwise from 0% to 100%
```

Written in Swift with AppKit and WebKit. No Electron and no third-party dependencies.

---

## Features

- **Menu bar pie chart**: fills from 0 to 100% of the selected usage limit, with the percentage next to it. For DeepSeek, the balance and spend rows show a pie plus the selected amount, filled by the share of the last 30 days' credit used.
- **Three accounts in one menu**: Claude (5-hour, weekly, model-specific limits), ChatGPT / Codex (5-hour, weekly, and any extra limits the plan exposes) and DeepSeek (credit balance, spend today, spend over the last 30 days). Claude and Codex rows show when the window resets.
- **Colour warnings**: the pie follows the light/dark menu bar normally, turns **orange at 80%** and **red at 95%**.
- **Auto refresh**: every 5 minutes, and again when your Mac wakes from sleep.
- **Choose what the menu bar shows**: pick any row from any provider.
- **Web sign-in**: sign in once per provider in a built-in browser window and you stay signed in.
- **No API keys**: Codex usage is read through the same ChatGPT web session the website uses, and DeepSeek through the Platform web session.
- **Launch at Login** toggle.
- **Menu bar only**: no Dock icon.

## Requirements

- macOS 13 (Ventura) or later
- Xcode or the Xcode Command Line Tools (Swift 5.9+), needed to build
- A claude.ai account and/or a ChatGPT account with Codex access (Plus, Pro, Business, Edu, Enterprise…), and/or a DeepSeek Platform account

You do **not** need the Codex CLI installed, and you do not need an OpenAI or DeepSeek API key.

## Install and update

First time:

```bash
git clone https://github.com/philipvella/claude-usage.git
cd claude-usage
./build.sh install
```

This builds the app, copies **Claude Usage.app** to `/Applications` and launches it.

To upgrade an existing install:

```bash
git pull
./build.sh update
```

`update` quits the running app, swaps in the new binary and Info.plist, re-signs and verifies the bundle, then relaunches it. It refuses to run if nothing is installed (use `install`) or if the installed app has a different bundle identifier, since that would point the app at a different set of settings. If macOS drops the Launch at Login registration after the re-sign, toggle **Launch at Login** once more.

Both commands keep your configuration as long as you keep the same bundle identifier, because none of it lives inside the app bundle:

| What | Where |
|---|---|
| Menu bar selection, cached Claude org id | `~/Library/Preferences/<bundle-id>.plist` |
| Claude, ChatGPT and DeepSeek sign-in sessions | `~/Library/WebKit/<bundle-id>/WebsiteData` |
| Launch at Login registration | Registered by macOS against the bundle id |

Only **Sign Out** in the app deletes the saved sessions.

To build without installing:

```bash
./build.sh            # output: build/Claude Usage.app
```

To use your own bundle identifier:

```bash
BUNDLE_ID=com.yourname.ClaudeUsage ./build.sh install
```

`INSTALL_DIR`, `VERSION` and `BUILD_NUMBER` can also be overridden; `./build.sh --help` lists them.

> The app is ad-hoc signed. If macOS Gatekeeper blocks it, right-click the app → **Open** once.

## Usage

1. **First launch:** a window opens on the claude.ai login page. Sign in as you normally would. The window closes by itself once sign-in succeeds.
2. To add ChatGPT / Codex or DeepSeek, open the menu and choose **Sign In to ChatGPT / Codex…** or **Sign In to DeepSeek…**. Sign in on the provider's page; the window closes by itself once the session is established.
3. The selected figure appears in the menu bar — a pie and percentage for Claude/Codex, or a pie and the selected amount for DeepSeek. Click the icon to open the menu:

| Menu item | What it does |
|---|---|
| *Usage rows* | Each provider's limits, % used and reset time — or, for DeepSeek, balance and spend |
| **Refresh Now** (⌘R) | Fetch usage immediately |
| **Open Claude Usage on claude.ai** | Opens the official Claude usage page |
| **Open Codex Usage on chatgpt.com** | Opens the official Codex usage page |
| **Open DeepSeek Usage on platform.deepseek.com** | Opens the DeepSeek Platform usage page |
| **Show in Menu Bar ›** | Pick which row (limit, balance or spend) the menu bar shows |
| **Launch at Login** | Start automatically when you log in |
| **Sign In to… / Sign Out of…** | Connect or disconnect any account |
| **Paste Claude Session Key…** | Manual fallback Claude sign-in (see below) |

### What the DeepSeek pie means

DeepSeek doesn't publish a quota, so there is no real percentage to read. The DeepSeek rows' pie estimates how much of the last 30 days' credit you've used:

```
30-day spend ÷ (30-day spend + current balance)
```

It fills clockwise like the other pies and turns orange at 80% and red at 95%, so a small balance relative to recent spend is easy to spot. A top-up counts as new credit, which makes this a rough gauge rather than a bill; the exact balance and spend are always shown as money.

### If web sign-in doesn't work

Google sign-in sometimes refuses to run inside built-in browsers. You can:

- use **email login** and type in the code that is emailed to you, or
- for Claude, use **Paste Session Key…**: in a browser where you're signed in to claude.ai, open Developer Tools → Application/Storage → Cookies → `https://claude.ai` and copy the value of the `sessionKey` cookie.

ChatGPT / Codex and DeepSeek have no separate manual-token option: their sessions are minted by the web app. If a login page refuses to load, update macOS/WebKit or sign in to that provider in Safari first and retry.

DeepSeek's Platform is behind an AWS WAF challenge. The embedded browser solves it automatically; accept the cookie banner, then log in with email/password. Google sign-in may be refused inside embedded browsers.

## How it works

```
Claude
  WKWebView ── sign in ──▶ claude.ai
             ◀─ sessionKey cookie ─┐
                                   └─ GET /api/organizations/{org}/usage
                                      ◀─ { five_hour, seven_day, … utilization % }

ChatGPT / Codex
  WKWebView ── sign in ──▶ chatgpt.com
             ◀─ session cookie ────┐
                                   ├─ GET /api/auth/session
                                   │  ◀─ { accessToken }
                                   └─ GET /backend-api/wham/usage
                                      ◀─ { rate_limit: { primary_window, secondary_window } }

DeepSeek
  WKWebView ── sign in ──▶ platform.deepseek.com
             ◀─ localStorage.userToken ─┐
                                        ├─ GET /api/v0/users/get_user_summary
                                        │  ◀─ { normal_wallets, bonus_wallets }  (paid + granted credit)
                                        └─ GET /api/v0/usage/by_api_key/{amount,cost}
                                           ◀─ daily token + cost buckets (last 30 days)
```

- Sign-in uses each provider's own login page in a `WKWebView`. The session cookies stay in the app's own WebKit data store on your Mac. DeepSeek keeps its Platform session in `localStorage` instead of a cookie; the app reads that token from the same web data store and holds it in memory only.
- Claude usage comes from `https://claude.ai/api/organizations/{org}/usage`, the same endpoint the claude.ai **Settings → Usage** page uses. The parser handles any field with a `utilization` value, so new limit types show up automatically.
- Codex usage comes from ChatGPT's internal `GET /backend-api/wham/usage` endpoint. The ChatGPT web session cookie is exchanged for a short-lived bearer token via `/api/auth/session`, then the token is sent to that endpoint. The response's window duration determines the label (5-hour, daily, weekly, monthly), so it adapts to Plus/Pro plan differences.
- DeepSeek usage comes from the Platform dashboard's private endpoints: `get_user_summary` for the prepaid/granted wallet balances, and `usage/by_api_key/{amount,cost}` for token and cost buckets. DeepSeek does not publish a quota window, so there is no real percentage or reset time. The DeepSeek rows draw a derived pie from 30-day spend and the remaining balance (see above), while each row still shows its balance or spend as money.
- None of these endpoints is a documented public API. They are the same private endpoints the web apps use and may change without notice.

### Project structure

```
Sources/ClaudeUsage/
├── main.swift                    # App entry point (menu-bar-only app)
├── AppDelegate.swift             # Status item, menu, 5-minute timer, all providers
├── Provider.swift                # Provider metadata + session detection
├── UsageModels.swift             # Shared usage window/error types
├── ClaudeUsageService.swift      # Claude cookies + usage API + parsing
├── CodexUsageService.swift       # ChatGPT session token exchange + Codex usage API + parsing
├── DeepSeekUsageService.swift    # Platform web token + balance/spend API + parsing
├── LoginWindowController.swift   # Web sign-in window (any provider)
└── PieIcon.swift                 # Draws the pie chart icon
build.sh                          # Builds, signs, installs and updates the .app
```

## Privacy & security

- Your credentials and session cookies **never leave your Mac**. They are only sent to `claude.ai`, `chatgpt.com` or `platform.deepseek.com`.
- The Codex bearer token and the DeepSeek Platform token are kept in memory only; they are not written to disk. DeepSeek's token is read back from the app's WebKit storage when the app starts.
- No analytics or telemetry, and no third-party servers.
- **Sign Out** deletes the provider's cookies and website data.
- Never commit or share a Claude `sessionKey`, a ChatGPT session cookie or a DeepSeek Platform token. They give full access to your account.

## Disclaimer

This is an **unofficial** project and is not affiliated with Anthropic, OpenAI or DeepSeek. It uses undocumented web endpoints that may change or stop working at any time.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Menu bar shows `!` | Open the menu to see the error. Signing in again usually fixes it. |
| "Not signed in" under a provider | Use **Sign In to…** for that provider. |
| "Session expired – please sign in again" | The web session expired; sign in again. |
| "Request blocked by Cloudflare" | Sign in again through the web window to refresh cookies. |
| Codex shows no data but ChatGPT works in the browser | Make sure the account has Codex access, and sign in through the app's ChatGPT window rather than pasting a token from elsewhere. |
| DeepSeek shows "Not signed in" after signing in | The Platform token lives in browser storage; sign in again from the menu and leave the window open until it closes by itself. |
| DeepSeek login shows a cookie banner or WAF check | Accept the banner and wait a moment; the embedded browser solves the challenge automatically. |
| Launch at Login does nothing | Make sure the app is in `/Applications` (`./build.sh install`). |
| Icon doesn't appear | The menu bar may be full. Quit some menu bar apps or use a menu bar manager. |

## License

Released under the [MIT License](LICENSE).
