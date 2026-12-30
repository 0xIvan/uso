import AppKit
import Foundation
import Sparkle

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let showsSettings: Bool
    private let client: UsageClient
    private let claudeClient = ClaudeUsageClient()
    private let grokClient = GrokUsageClient()
    private let cursorClient = CursorUsageClient()
    private let antigravityClient = AntigravityUsageClient()
    private let settings = RingSettings()
    private let resetNotifications = ResetNotifications()
    private lazy var settingsController = SettingsWindowController(settings: settings)
    private var lastRefresh: [UsageRing: Date] = [:]
    // One serial queue per provider: a slow sign-in renewal or Keychain prompt must not delay the others.
    private let workerQueues = Dictionary(uniqueKeysWithValues: UsageRing.allCases.map {
        ($0, DispatchQueue(label: "com.ivan.uso.refresh.\($0.rawValue)", qos: .utility))
    })
    private var isMenuOpen = false
    private var isUsingReset = false
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let menuItem = NSMenuItem()
    private let menuController = MenuContentViewController()
    private var refreshTimer: Timer?
    private var wakeObservation: NSObjectProtocol?
    private var appearanceObservation: NSKeyValueObservation?
    private let updaterController = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    private var updaterObservation: NSKeyValueObservation?
    private var presentations = Dictionary(uniqueKeysWithValues: UsageRing.allCases.map { ($0, UsagePresentation.notLoaded) })

    init(codexHome: URL, showsSettings: Bool = false) {
        self.showsSettings = showsSettings
        client = UsageClient(codexHome: codexHome)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        do {
            try BundleIdentityMigration.restoreLoginItem()
        } catch {
            fputs("Uso: could not restore the login item: \(error.localizedDescription)\n", stderr)
        }
        observeAppearance()
        configureStatusItem()
        configureMenu()
        resetNotifications.onStatusChange = { [weak self] text in
            self?.settingsController.updateNotificationStatus(text)
        }
        updaterObservation = updaterController.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let canCheck = updater.canCheckForUpdates
            DispatchQueue.main.async { [weak self] in
                self?.settingsController.updateUpdaterAvailability(canCheck)
            }
        }
        updaterController.startUpdater()
        if showsSettings { settingsController.present() }
        wakeObservation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh(.wake)
        }
        refresh(.scheduled)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: RefreshTrigger.interval, repeats: true) { [weak self] _ in
            self?.refresh(.scheduled)
        }
        refreshTimer?.tolerance = 30
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        if let wakeObservation { NSWorkspace.shared.notificationCenter.removeObserver(wakeObservation) }
        appearanceObservation?.invalidate()
        updaterObservation?.invalidate()
    }

    private func observeAppearance() {
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) {
            [weak self] application, _ in
            let isDark = application.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let resourceName = isDark ? "AppIcon-dark" : "AppIcon-light"
            guard let url = Bundle.main.url(forResource: resourceName, withExtension: "png"),
                  let image = NSImage(contentsOf: url) else {
                return
            }
            application.applicationIconImage = image
            if self?.isMenuOpen == true { self?.updateMenu() }
        }
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else {
            return
        }
        button.image = RingRenderer.statusImage(limits: [])
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel("Uso usage")
        statusItem.isVisible = true
    }

    private func configureMenu() {
        menu.autoenablesItems = false
        menu.delegate = self
        menuItem.isEnabled = true
        menuItem.view = menuController.view
        menu.addItem(menuItem)
        statusItem.menu = menu

        menuController.onRefresh = { [weak self] in
            self?.refresh(.menu)
        }
        menuController.onSettings = { [weak self] in
            guard let self else { return }
            self.menu.cancelTracking()
            self.settingsController.present()
        }
        menuController.onUseReset = { [weak self] in
            guard let self else { return }
            self.menu.cancelTracking()
            DispatchQueue.main.async { self.confirmReset() }
        }
        menuController.onToggleResetStyle = { [weak self] in
            guard let self else { return }
            self.settings.showsRelativeResets.toggle()
            self.updateMenu()
        }
        settingsController.onChange = { [weak self] in self?.settingsDidChange() }
        settingsController.onCheckForUpdates = { [weak self] in
            guard let self, self.updaterController.updater.canCheckForUpdates else { return }
            self.updaterController.checkForUpdates(nil)
        }
        menuController.onQuit = {
            NSApp.terminate(nil)
        }
    }

    private func settingsDidChange() {
        let enabled = settings.enabled
        for provider in UsageRing.allCases where !enabled.contains(provider) {
            presentations[provider] = .notLoaded
        }
        refresh(.settingsChanged)
    }

    private func refresh(_ trigger: RefreshTrigger) {
        let due = trigger.due(enabled: settings.enabled, presentations: presentations, lastRefresh: lastRefresh, now: Date())
        for provider in due {
            presentations[provider]?.isRefreshing = true
            lastRefresh[provider] = Date()
        }
        updateInterface()

        for provider in due {
            workerQueues[provider]?.async { [weak self] in
                guard let self, self.settings.enabled.contains(provider) else { return }
                let result = self.load(provider, trigger: trigger)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.settings.enabled.contains(provider) else { return }
                    self.presentations[provider] = UsageSnapshotPolicy.resolve(result: result)
                    self.updateInterface()
                }
            }
        }
    }

    private func load(_ provider: UsageRing, trigger: RefreshTrigger) -> UsageLoadResult {
        switch provider {
        case .codex: return client.load()
        case .claude: return claudeClient.load()
        case .grok: return grokClient.load(retryingDeclinedKeychain: trigger.retriesDeclinedKeychain)
        case .cursor: return cursorClient.load()
        case .antigravity: return antigravityClient.load()
        }
    }

    private func updateInterface() {
        precondition(Thread.isMainThread)
        resetNotifications.synchronize(settings: settings, presentations: presentations)
        let rings = settings.visible(presentations)
        let image = RingRenderer.statusImage(limits: rings.map { $0.limits(in: presentations) }, icons: rings.map(\.icon),
                                             thresholds: settings.paceThresholds)
        statusItem.length = image.size.width
        statusItem.button?.image = image
        statusItem.button?.setAccessibilityValue(accessibilitySummary(rings))
        if isMenuOpen { updateMenu() }
    }

    private func updateMenu() {
        menuController.update(presentations, enabled: settings.enabled, thresholds: settings.paceThresholds,
                              showsRelativeResets: settings.showsRelativeResets)
    }

    private func accessibilitySummary(_ rings: [UsageRing]) -> String {
        rings.flatMap { ring in
            let limits = ring.limits(in: presentations)
            return [(BaseLimitRole.fiveHour, limits.fiveHour), (.weekly, limits.weekly)].compactMap { role, bucket in
                bucket.map { "\(ring.title) \(role.title(for: $0)) \(UsageFormatting.percent($0.remainingPercent)) remaining" }
            }
        }.joined(separator: ", ")
    }

    // MARK: - Codex resets

    private func confirmReset() {
        guard !isUsingReset, let snapshot = presentations[.codex]?.snapshot,
              snapshot.availableResetCount ?? 0 > 0 else { return }
        isUsingReset = true
        let reset = snapshot.availableResets?.first
        var details = ["This refills your Codex limits now and can’t be undone."]
        let limits = snapshot.baseLimits
        let remaining = [(BaseLimitRole.fiveHour, limits.fiveHour), (.weekly, limits.weekly)].compactMap { role, bucket in
            bucket.map { "\(role.title(for: $0)) \(UsageFormatting.percent($0.remainingPercent))" }
        }
        if !remaining.isEmpty { details.append("Remaining: \(remaining.joined(separator: ", ")).") }
        if let expiry = reset?.expiresAt { details.append("This reset expires \(expiry.formatted(date: .abbreviated, time: .shortened)).") }
        guard ask("Use a Codex reset?", details.joined(separator: "\n"), action: "Use Reset") else {
            isUsingReset = false
            return
        }
        redeem(ResetRedemption(creditID: reset?.id, accountIdentifier: snapshot.accountIdentifier))
    }

    private func redeem(_ redemption: ResetRedemption) {
        presentations[.codex]?.isRefreshing = true
        updateInterface()
        workerQueues[.codex]?.async { [weak self] in
            guard let outcome = self?.client.redeem(redemption) else { return }
            DispatchQueue.main.async { self?.finishReset(redemption, outcome: outcome) }
        }
    }

    private func finishReset(_ redemption: ResetRedemption, outcome: ResetOutcome) {
        presentations[.codex]?.isRefreshing = false
        switch outcome {
        case .used:
            break
        case .nothingToReset:
            ask("Your Codex usage doesn’t need a reset", "Nothing was used. Your reset is still available.")
        case .noCredit:
            ask("That Codex reset is no longer available", "Uso will refresh your available resets.")
        case .unconfirmed:
            if ask("Couldn’t confirm the Codex reset", "Trying again won’t use a second reset.", action: "Try Again") {
                redeem(redemption)
                return
            }
        }
        isUsingReset = false
        refresh(.resetUsed)
    }

    @discardableResult
    private func ask(_ title: String, _ detail: String, action: String? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action ?? "OK")
        if action != nil { alert.addButton(withTitle: "Cancel") }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}

extension AppDelegate: NSMenuDelegate {
    // Building the menu on demand keeps closed refreshes cheap and its pace figures current.
    func menuNeedsUpdate(_ menu: NSMenu) { updateMenu() }

    func menuWillOpen(_ menu: NSMenu) { isMenuOpen = true }

    func menuDidClose(_ menu: NSMenu) { isMenuOpen = false }
}
