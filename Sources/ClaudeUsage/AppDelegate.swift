import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let refreshInterval: TimeInterval = 5 * 60
    private static let displayKeyDefaults = "menuBarWindowKey"
    private static let defaultSelection = "claude:five_hour"

    /// Shown instead of a pie for providers that report money, not a percentage.
    private static let amountIcon: NSImage? = {
        let image = NSImage(systemSymbolName: "creditcard", accessibilityDescription: "Balance")
        image?.isTemplate = true
        return image
    }()

    private let claudeService = ClaudeUsageService()
    private let codexService = CodexUsageService()
    private let deepSeekService = DeepSeekUsageService()

    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var loginController: LoginWindowController?
    private var loginProvider: Provider?

    private var windows: [Provider: [UsageWindow]] = [:]
    private var errors: [Provider: Error] = [:]
    private var signedIn: [Provider: Bool] = [:]
    private var refreshing: Set<Provider> = []
    private var lastUpdated: Date?

    private var displaySelection: String {
        get {
            let raw = UserDefaults.standard.string(forKey: Self.displayKeyDefaults) ?? Self.defaultSelection
            // Older versions stored just "five_hour" (Claude only).
            return raw.contains(":") ? raw : "claude:\(raw)"
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.displayKeyDefaults) }
    }

    private var allWindows: [UsageWindow] {
        Provider.allCases.flatMap { windows[$0] ?? [] }
    }

    private var selectedWindow: UsageWindow? {
        let selection = displaySelection
        return allWindows.first { $0.selectionID == selection }
    }

    private var isRefreshing: Bool { !refreshing.isEmpty }

    private func service(_ provider: Provider) -> any UsageProviderService {
        switch provider {
        case .claude: return claudeService
        case .codex: return codexService
        case .deepseek: return deepSeekService
        }
    }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeft
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        updateStatusButton()

        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer?.tolerance = 15

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }

        Task {
            for provider in Provider.allCases {
                signedIn[provider] = await service(provider).isSignedIn()
            }
            if signedIn.values.contains(true) {
                refresh()
            } else {
                // Keep the original first-run behaviour: offer the Claude login.
                // ChatGPT / Codex can be connected from the menu at any time.
                showLogin(for: .claude)
            }
            updateStatusButton()
        }
    }

    // MARK: Refresh

    @objc private func refreshNow() { refresh() }

    private func refresh() {
        for provider in Provider.allCases {
            refresh(provider)
        }
    }

    private func refresh(_ provider: Provider) {
        guard !refreshing.contains(provider) else { return }
        refreshing.insert(provider)
        updateStatusButton()

        Task {
            do {
                windows[provider] = try await service(provider).fetch()
                errors[provider] = nil
                signedIn[provider] = true
            } catch {
                errors[provider] = error
                if let usageError = error as? UsageError {
                    switch usageError {
                    case .notSignedIn, .unauthorized:
                        signedIn[provider] = false
                        windows[provider] = nil
                    default:
                        signedIn[provider] = await service(provider).isSignedIn()
                    }
                } else {
                    signedIn[provider] = await service(provider).isSignedIn()
                }
            }

            refreshing.remove(provider)
            if refreshing.isEmpty, !allWindows.isEmpty {
                lastUpdated = Date()
            }
            updateStatusButton()
        }
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        let window = selectedWindow ?? allWindows.first
        if let window, let amount = window.amountText {
            // Money rows show the amount; the balance row also gets a pie
            // derived from how much of the last 30 days' credit was used.
            button.image = window.piePercent.map { PieIcon.image(percent: $0) } ?? Self.amountIcon
            button.title = " \(amount)"
            if let percent = window.piePercent.map({ Int($0.rounded()) }) {
                button.toolTip = "\(window.provider.shortName) – \(window.label): \(amount) "
                    + "(\(percent)% of last 30 days' credit used)"
            } else {
                button.toolTip = "\(window.provider.shortName) – \(window.label): \(amount)"
            }
        } else if let window {
            let percent = Int(window.utilization.rounded())
            button.image = PieIcon.image(percent: window.utilization)
            button.title = " \(percent)%"
            button.toolTip = "\(window.provider.shortName) – \(window.label): \(percent)%"
        } else {
            button.image = PieIcon.image(percent: nil)
            button.title = errors.isEmpty ? "" : " !"
            button.toolTip = statusTooltip
        }
        button.appearsDisabled = isRefreshing && allWindows.isEmpty
    }

    private var statusTooltip: String {
        for provider in Provider.allCases {
            if let error = errors[provider] {
                return "\(provider.shortName): \(error.localizedDescription)"
            }
        }
        return isRefreshing ? "Refreshing…" : "Usage"
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        addUsageSections(to: menu)

        if let lastUpdated {
            let item = NSMenuItem(title: "Updated \(Self.relative(lastUpdated))", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(
            withTitle: isRefreshing ? "Refreshing…" : "Refresh Now",
            action: #selector(refreshNow),
            keyEquivalent: "r"
        ).target = self

        addOpenUsageItems(to: menu)

        if allWindows.count > 1 {
            addDisplayMenu(to: menu)
        }

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        login.target = self
        menu.addItem(login)

        menu.addItem(.separator())

        for provider in Provider.allCases where signedIn[provider] != true {
            let item = NSMenuItem(
                title: "Sign In to \(provider.displayName)…",
                action: #selector(signInProvider(_:)),
                keyEquivalent: ""
            )
            item.representedObject = provider.rawValue
            item.target = self
            menu.addItem(item)
        }

        for provider in Provider.allCases where signedIn[provider] == true {
            let item = NSMenuItem(
                title: "Sign Out of \(provider.displayName)",
                action: #selector(signOutProvider(_:)),
                keyEquivalent: ""
            )
            item.representedObject = provider.rawValue
            item.target = self
            menu.addItem(item)
        }

        if signedIn[.claude] != true {
            menu.addItem(
                withTitle: "Paste Claude Session Key…",
                action: #selector(pasteSessionKey),
                keyEquivalent: ""
            ).target = self
        }

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Claude Usage", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func addUsageSections(to menu: NSMenu) {
        for (index, provider) in Provider.allCases.enumerated() {
            if index > 0 { menu.addItem(.separator()) }

            let header = NSMenuItem(title: provider.displayName, action: nil, keyEquivalent: "")
            header.attributedTitle = NSAttributedString(
                string: provider.displayName,
                attributes: [
                    .font: NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            )
            header.isEnabled = false
            menu.addItem(header)

            let providerWindows = windows[provider] ?? []
            if !providerWindows.isEmpty {
                for window in providerWindows {
                    menu.addItem(usageMenuItem(for: window))
                }
                if let error = errors[provider], signInPrompt(for: error) == nil {
                    menu.addItem(errorMenuItem(for: error))
                }
            } else if let error = errors[provider] {
                if let prompt = signInPrompt(for: error) {
                    menu.addItem(signInMenuItem(for: provider, title: prompt))
                } else {
                    menu.addItem(errorMenuItem(for: error))
                }
            } else {
                let item = NSMenuItem(
                    title: isRefreshing ? "Loading…" : "No data yet",
                    action: nil,
                    keyEquivalent: ""
                )
                item.isEnabled = false
                menu.addItem(item)
            }
        }
    }

    private func usageMenuItem(for window: UsageWindow) -> NSMenuItem {
        if let amount = window.amountText {
            let item = NSMenuItem(
                title: "\(window.label): \(amount)",
                action: #selector(noop),
                keyEquivalent: ""
            )
            item.image = window.piePercent.map { PieIcon.image(percent: $0, size: 14) } ?? Self.amountIcon
            item.target = self

            var details: [String] = []
            if let percent = window.piePercent.map({ Int($0.rounded()) }) {
                details.append("\(percent)% credit used (30d)")
            }
            if let detail = window.detail {
                details.append(detail)
            }
            if !details.isEmpty {
                let text = details.joined(separator: " · ")
                if #available(macOS 14.4, *) {
                    item.subtitle = text
                } else {
                    item.title += "  ·  \(text)"
                }
            }
            return item
        }

        let percent = Int(window.utilization.rounded())
        let item = NSMenuItem(title: "\(window.label): \(percent)%", action: nil, keyEquivalent: "")
        item.image = PieIcon.image(percent: window.utilization, size: 14)
        if let reset = window.resetsAt {
            let text = "Resets \(Self.relative(reset))"
            if #available(macOS 14.4, *) {
                item.subtitle = text
            } else {
                item.title += "  ·  \(text)"
            }
        }
        item.isEnabled = true
        item.target = self
        item.action = #selector(noop)
        return item
    }

    private func errorMenuItem(for error: Error) -> NSMenuItem {
        let item = NSMenuItem(title: "⚠︎ \(error.localizedDescription)", action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func signInMenuItem(for provider: Provider, title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(signInProvider(_:)), keyEquivalent: "")
        item.representedObject = provider.rawValue
        item.target = self
        return item
    }

    /// A clickable sign-in prompt for errors that re-authentication fixes.
    private func signInPrompt(for error: Error) -> String? {
        guard let usageError = error as? UsageError else { return nil }
        switch usageError {
        case .notSignedIn: return "Not signed in — Sign In…"
        case .unauthorized: return "Session expired — Sign In…"
        default: return nil
        }
    }

    private func addOpenUsageItems(to menu: NSMenu) {
        for provider in Provider.allCases {
            let title: String
            switch provider {
            case .claude: title = "Open Claude Usage on claude.ai"
            case .codex: title = "Open Codex Usage on chatgpt.com"
            case .deepseek: title = "Open DeepSeek Usage on platform.deepseek.com"
            }
            let item = NSMenuItem(title: title, action: #selector(openUsagePage(_:)), keyEquivalent: "")
            item.representedObject = provider.rawValue
            item.target = self
            menu.addItem(item)
        }
    }

    private func addDisplayMenu(to menu: NSMenu) {
        let submenu = NSMenu()
        for window in allWindows {
            let item = NSMenuItem(
                title: "\(window.provider.shortName) – \(window.label)",
                action: #selector(selectDisplayWindow(_:)),
                keyEquivalent: ""
            )
            item.representedObject = window.selectionID
            item.state = window.selectionID == displaySelection ? .on : .off
            item.target = self
            submenu.addItem(item)
        }
        let parent = NSMenuItem(title: "Show in Menu Bar", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        menu.addItem(parent)
    }

    @objc private func noop() {}

    @objc private func selectDisplayWindow(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? String else { return }
        displaySelection = selection
        updateStatusButton()
    }

    @objc private func openUsagePage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let provider = Provider(rawValue: raw) else { return }
        NSWorkspace.shared.open(provider.usagePageURL)
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    // MARK: Auth

    private func showLogin(for provider: Provider) {
        if let loginController, loginProvider == provider {
            loginController.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        loginController?.close()

        let controller = LoginWindowController(provider: provider, dataStore: service(provider).dataStore)
        if provider == .deepseek {
            controller.onToken = { [weak self] token in self?.deepSeekService.acceptToken(token) }
        }
        controller.onSuccess = { [weak self] in
            guard let self else { return }
            self.errors[provider] = nil
            self.signedIn[provider] = true
            self.refresh(provider)
        }
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller, self.loginController === controller else { return }
            self.loginController = nil
            self.loginProvider = nil
        }
        loginController = controller
        loginProvider = provider
        controller.start()
    }

    @objc private func signInProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let provider = Provider(rawValue: raw) else { return }
        showLogin(for: provider)
    }

    @objc private func signOutProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let provider = Provider(rawValue: raw) else { return }
        Task {
            await service(provider).signOut()
            windows[provider] = nil
            errors[provider] = UsageError.notSignedIn
            signedIn[provider] = false
            if allWindows.isEmpty { lastUpdated = nil }
            updateStatusButton()
        }
    }

    @objc private func pasteSessionKey() {
        let alert = NSAlert()
        alert.messageText = "Paste Claude session key"
        alert.informativeText = "Use this if web sign-in doesn't work (e.g. Google SSO). In a browser signed in to claude.ai, open Developer Tools → Storage/Application → Cookies → https://claude.ai and copy the value of “sessionKey”."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "sk-ant-sid01-…"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        Task {
            await claudeService.setManualSessionKey(key)
            errors[.claude] = nil
            signedIn[.claude] = true
            refresh(.claude)
        }
    }

    // MARK: Helpers

    private static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: date, relativeTo: Date())
    }
}
