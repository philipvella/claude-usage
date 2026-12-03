# Claude + Codex Usage – macOS Menu Bar App

A lightweight native macOS menu bar app that shows your **Claude** and **ChatGPT / Codex** plan usage as a pie chart with a percentage. It refreshes automatically every 5 minutes.

```
  ◔ 42%      ← the pie fills clockwise from 0% to 100%
```

Written in Swift with AppKit and WebKit. No Electron and no third-party dependencies.

---

## Features

- **Menu bar pie chart**: fills from 0 to 100% of the selected usage limit, with the percentage next to it.
- **Two accounts in one menu**: Claude (5-hour, weekly, model-specific limits) and ChatGPT / Codex (5-hour, weekly, and any extra limits the plan exposes), each with its reset time.
- **Colour warnings**: the pie follows the light/dark menu bar normally, turns **orange at 80%** and **red at 95%**.
- **Auto refresh**: every 5 minutes, and again when your Mac wakes from sleep.
- **Choose what the menu bar shows**: pick any limit from either provider.
- **Web sign-in**: sign in once per provider in a built-in browser window and you stay signed in.
- **No API keys**: Codex usage is read through the same ChatGPT web session the website uses.
- **Launch at Login** toggle.
- **Menu bar only**: no Dock icon.

## Requirements

- macOS 13 (Ventura) or later
- Xcode or the Xcode Command Line Tools (Swift 5.9+), needed to build
- A claude.ai account and/or a ChatGPT account with Codex access (Plus, Pro, Business, Edu, Enterprise…)

You do **not** need the Codex CLI installed, and you do not need an OpenAI API key.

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
| Claude and ChatGPT sign-in sessions | `~/Library/WebKit/<bundle-id>/WebsiteData` |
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
2. To add ChatGPT / Codex, open the menu and choose **Sign In to ChatGPT / Codex…**. Sign in on the ChatGPT page; the window closes once the session cookie is set.
3. The pie and percentage appear in the menu bar. Click the icon to open the menu:

| Menu item | What it does |
|---|---|
| *Usage rows* | Each provider's limits, % used and when they reset |
| **Refresh Now** (⌘R) | Fetch usage immediately |
| **Open Claude Usage on claude.ai** | Opens the official Claude usage page |
| **Open Codex Usage on chatgpt.com** | Opens the official Codex usage page |
| **Show in Menu Bar ›** | Pick which limit (from either provider) the pie shows |
| **Launch at Login** | Start automatically when you log in |
| **Sign In to… / Sign Out of…** | Connect or disconnect either account |
| **Paste Claude Session Key…** | Manual fallback Claude sign-in (see below) |

### If web sign-in doesn't work

Google sign-in sometimes refuses to run inside built-in browsers. You can:

- use **email login** and type in the code that is emailed to you, or
- for Claude, use **Paste Session Key…**: in a browser where you're signed in to claude.ai, open Developer Tools → Application/Storage → Cookies → `https://claude.ai` and copy the value of the `sessionKey` cookie.

ChatGPT / Codex has no separate manual-token option: its bearer token is short-lived and is always minted from the ChatGPT web session. If the ChatGPT login page refuses to load, update macOS/WebKit or sign in to ChatGPT in Safari first and retry.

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
```

- Sign-in uses each provider's own login page in a `WKWebView`. The session cookies stay in the app's own WebKit data store on your Mac.
- Claude usage comes from `https://claude.ai/api/organizations/{org}/usage`, the same endpoint the claude.ai **Settings → Usage** page uses. The parser handles any field with a `utilization` value, so new limit types show up automatically.
- Codex usage comes from ChatGPT's internal `GET /backend-api/wham/usage` endpoint. The ChatGPT web session cookie is exchanged for a short-lived bearer token via `/api/auth/session`, then the token is sent to that endpoint. The response's window duration determines the label (5-hour, daily, weekly, monthly), so it adapts to Plus/Pro plan differences.
- Neither endpoint is a documented public API. They are the same private endpoints the web apps use and may change without notice.

### Project structure

```
Sources/ClaudeUsage/
├── main.swift                    # App entry point (menu-bar-only app)
├── AppDelegate.swift             # Status item, menu, 5-minute timer, both providers
├── Provider.swift                # Provider metadata + session-cookie detection
├── UsageModels.swift             # Shared usage window/error types
├── ClaudeUsageService.swift      # Claude cookies + usage API + parsing
├── CodexUsageService.swift       # ChatGPT session token exchange + Codex usage API + parsing
├── LoginWindowController.swift   # Web sign-in window (either provider)
└── PieIcon.swift                 # Draws the pie chart icon
build.sh                          # Builds, signs, installs and updates the .app
```

## Privacy & security

- Your credentials and session cookies **never leave your Mac**. They are only sent to `claude.ai` or `chatgpt.com`.
- The Codex bearer token is minted from your ChatGPT web session and kept in memory only; it is not written to disk.
- No analytics or telemetry, and no third-party servers.
- **Sign Out** deletes the provider's cookies and website data.
- Never commit or share a Claude `sessionKey` or a ChatGPT session cookie. They give full access to your account.

## Disclaimer

This is an **unofficial** project and is not affiliated with Anthropic or OpenAI. It uses undocumented web endpoints that may change or stop working at any time.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Menu bar shows `!` | Open the menu to see the error. Signing in again usually fixes it. |
| "Not signed in" under a provider | Use **Sign In to…** for that provider. |
| "Session expired – please sign in again" | The web session expired; sign in again. |
| "Request blocked by Cloudflare" | Sign in again through the web window to refresh cookies. |
| Codex shows no data but ChatGPT works in the browser | Make sure the account has Codex access, and sign in through the app's ChatGPT window rather than pasting a token from elsewhere. |
| Launch at Login does nothing | Make sure the app is in `/Applications` (`./build.sh install`). |
| Icon doesn't appear | The menu bar may be full. Quit some menu bar apps or use a menu bar manager. |

## License

Released under the [MIT License](LICENSE).
