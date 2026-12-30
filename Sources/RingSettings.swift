import AppKit
import ServiceManagement

enum UsageRing: String, CaseIterable {
    case codex, claude, grok, cursor, antigravity

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .grok: return "Grok Bot"
        case .cursor: return "Cursor"
        case .antigravity: return "Antigravity"
        }
    }

    /// Cursor and Grok Bot share one allowance, so at most one of them is enabled, as that allowance's icon.
    static let sharedAllowance: [UsageRing] = [.cursor, .grok]

    var appName: String {
        switch self {
        case .claude: return "Claude Code"
        case .grok, .cursor: return "Cursor or Grok Bot"
        case .codex, .antigravity: return title
        }
    }

    var loginCommand: String? {
        switch self {
        case .codex: return "codex login"
        case .claude: return "claude auth login"
        case .antigravity: return "agy"
        case .grok, .cursor: return nil
        }
    }

    var icon: NSImage? { Self.icons[self] }

    private static let icons = Dictionary(uniqueKeysWithValues: allCases.compactMap { ring in
        ring.loadIcon().map { (ring, $0) }
    })

    private func loadIcon() -> NSImage? {
        let resource: (name: String, extension: String)
        switch self {
        case .codex: resource = ("CodexLogo", "png")
        case .claude: resource = ("ClaudeLogo", "svg")
        case .grok: resource = ("GrokBotLogo", "png")
        case .cursor: resource = ("CursorLogo", "png")
        case .antigravity: resource = ("AntigravityLogo", "png")
        }
        let image = Bundle.main.url(forResource: resource.name, withExtension: resource.extension).flatMap(NSImage.init(contentsOf:))
        image?.isTemplate = [.grok, .cursor, .antigravity].contains(self)
        return image
    }

    func limits(in presentations: [UsageRing: UsagePresentation]) -> BaseLimits {
        presentations[self]?.snapshot?.baseLimits ?? BaseLimits()
    }

    func hasUnstartedWindow(_ bucket: LimitBucket) -> Bool {
        self == .claude && bucket.windowMinutes == 300 && bucket.usedPercent == 0 && bucket.resetAt == nil
    }
}

final class RingSettings {
    private let defaults: UserDefaults
    private let key = "enabledUsageProviders"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var resetNotificationsEnabled: Bool {
        get { defaults.object(forKey: "resetNotificationsEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "resetNotificationsEnabled") }
    }

    var showsRelativeResets: Bool {
        get { defaults.bool(forKey: "showsRelativeResets") }
        set { defaults.set(newValue, forKey: "showsRelativeResets") }
    }

    var paceThresholds: PaceThresholds {
        get {
            func stored(_ key: String, _ fallback: Int) -> Int {
                let value = defaults.object(forKey: key) as? Int ?? fallback
                return min(max(value, PaceThresholds.range.lowerBound), PaceThresholds.range.upperBound)
            }
            return PaceThresholds(warning: stored(warningKey, PaceThresholds.standard.warning),
                                  critical: stored(criticalKey, PaceThresholds.standard.critical))
        }
        set {
            defaults.set(newValue.warning, forKey: warningKey)
            defaults.set(newValue.critical, forKey: criticalKey)
        }
    }

    private let warningKey = "paceWarningThreshold"
    private let criticalKey = "paceCriticalThreshold"

    var enabled: [UsageRing] {
        let selection = storedSelection
        let hidden = UsageRing.sharedAllowance.first { $0 != sharedAllowanceIcon }
        return UsageRing.sharedAllowance.allSatisfy(selection.contains) ? selection.filter { $0 != hidden } : selection
    }

    var sharedAllowanceIcon: UsageRing {
        get {
            if let stored = defaults.string(forKey: sharedIconKey).flatMap(UsageRing.init(rawValue:)),
               UsageRing.sharedAllowance.contains(stored) { return stored }
            let selected = UsageRing.sharedAllowance.filter(storedSelection.contains)
            return selected.count == 1 ? selected[0] : .cursor
        }
        set {
            let isEnabled = enabled.contains(where: UsageRing.sharedAllowance.contains)
            defaults.set(newValue.rawValue, forKey: sharedIconKey)
            if isEnabled { set(newValue, enabled: true) }
        }
    }

    private let sharedIconKey = "sharedAllowanceIcon"

    private var storedSelection: [UsageRing] {
        var values: [String]
        if let stored = defaults.stringArray(forKey: key) {
            values = stored
        } else if let legacy = defaults.stringArray(forKey: "enabledUsageRings") {
            values = UsageRing.allCases.map(\.rawValue).filter { provider in legacy.contains { $0.hasPrefix(provider) } }
        } else {
            return UsageRing.allCases
        }
        // Selections saved before a provider existed did not opt out of it.
        let known = defaults.stringArray(forKey: knownKey) ?? [UsageRing.codex, .claude].map(\.rawValue)
        let added = UsageRing.allCases.map(\.rawValue).filter { !known.contains($0) }
        if defaults.stringArray(forKey: key) == nil || !added.isEmpty { save(values + added) }
        return UsageRing.allCases.filter { (values + added).contains($0.rawValue) }
    }

    private let knownKey = "knownUsageProviders"

    private func save(_ values: [String]) {
        defaults.set(values, forKey: key)
        defaults.set(UsageRing.allCases.map(\.rawValue), forKey: knownKey)
    }

    func set(_ ring: UsageRing, enabled: Bool) {
        var selection = self.enabled
        if UsageRing.sharedAllowance.contains(ring) {
            defaults.set(ring.rawValue, forKey: sharedIconKey)
            selection.removeAll(where: UsageRing.sharedAllowance.contains)
        }
        selection.removeAll { $0 == ring }
        if enabled { selection.append(ring) }
        save(selection.map(\.rawValue))
    }

    func visible(_ presentations: [UsageRing: UsagePresentation]) -> [UsageRing] {
        enabled.filter { presentations[$0]?.hasSignIn == true }
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let settings: RingSettings
    private let formWidth: CGFloat = 360
    private let formInset: CGFloat = 20
    private let contentStack = NSStackView()
    private let loginButton = NSSwitch()
    private let loginReviewButton = InterfaceStyle.button("Review…", target: nil, action: nil)
    private let notificationsButton = NSSwitch()
    private let sharedIcon = InterfaceStyle.icon(nil)
    private let sharedIconPicker = NSSegmentedControl()
    private let warningStepper = NSStepper()
    private let warningValue = NSTextField(labelWithString: "")
    private let warningDetail = NSTextField(wrappingLabelWithString: "")
    private let criticalStepper = NSStepper()
    private let criticalValue = NSTextField(labelWithString: "")
    private let criticalDetail = NSTextField(wrappingLabelWithString: "")
    private let notificationsStatus = NSTextField(wrappingLabelWithString: "")
    private let updateButton = InterfaceStyle.button("Check for Updates…", target: nil, action: nil)
    private lazy var guideButton = QuietButton(title: "Ring guide", target: self, action: #selector(showRingGuide(_:)))
    private let guidePopover = NSPopover()
    var onChange: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?

    init(settings: RingSettings) {
        self.settings = settings
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 540),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Uso Settings"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        configureControls()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 20
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let providerRows = UsageRing.allCases.enumerated().filter { $0.element != .grok }.map { index, provider in
            let toggle = NSSwitch()
            toggle.target = self
            toggle.action = #selector(toggleRing(_:))
            toggle.controlSize = .small
            toggle.tag = index
            toggle.state = settings.enabled.contains(provider) ? .on : .off
            if provider == .cursor { return sharedAllowanceRow(toggle: toggle) }
            toggle.setAccessibilityLabel("Show \(provider.title) in menu bar")
            toggle.toolTip = "Show \(provider.title) usage in the menu bar."
            return settingRow(title: provider.title, detail: nil, icon: InterfaceStyle.icon(provider.icon), control: toggle)
        }
        contentStack.addArrangedSubview(section("Menu bar", rows: providerRows, footer: nil, accessory: guideButton))

        contentStack.addArrangedSubview(section("Pace colors", rows: [
            settingRow(title: "Yellow", detail: warningDetail, icon: colorDot(.warning),
                       control: thresholdControl(warningValue, warningStepper)),
            settingRow(title: "Red", detail: criticalDetail, icon: colorDot(.critical),
                       control: thresholdControl(criticalValue, criticalStepper)),
        ], footer: nil, accessory: nil))

        let notificationRow = settingRow(title: "Limit reset alerts",
                                         detail: nil,
                                         icon: symbolIcon("bell.badge"), control: notificationsButton)
        InterfaceStyle.styleDetail(notificationsStatus, width: formWidth)
        notificationsStatus.isHidden = true
        contentStack.addArrangedSubview(section("Notifications", rows: [notificationRow], footer: notificationsStatus, accessory: nil))

        let loginControls = NSStackView(views: [loginReviewButton, loginButton])
        loginControls.spacing = 10
        loginControls.detachesHiddenViews = true
        let loginRow = settingRow(title: "Open at login", detail: nil,
                                  icon: symbolIcon("power"), control: loginControls)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let updateRow = settingRow(title: "Software updates",
                                   detail: NSTextField(wrappingLabelWithString: version.map { "Version \($0)" } ?? "Development build"),
                                   icon: symbolIcon("arrow.triangle.2.circlepath"), control: updateButton)
        contentStack.addArrangedSubview(section("General", rows: [loginRow, updateRow], footer: nil, accessory: nil))

        if let content = window.contentView {
            content.addSubview(contentStack)
            NSLayoutConstraint.activate([
                contentStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: formInset),
                contentStack.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            ])
        }
        updateLoginStatus()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configureControls() {
        loginButton.target = self
        loginButton.controlSize = .small
        loginButton.action = #selector(toggleStartAtLogin(_:))
        loginButton.setAccessibilityLabel("Open Uso at login")
        loginReviewButton.target = self
        loginReviewButton.action = #selector(reviewLoginItemsPressed)
        loginReviewButton.isHidden = true
        notificationsButton.target = self
        notificationsButton.controlSize = .small
        notificationsButton.action = #selector(toggleNotifications(_:))
        notificationsButton.state = settings.resetNotificationsEnabled ? .on : .off
        notificationsButton.setAccessibilityLabel("Notify about usage resets")
        notificationsButton.setAccessibilityHelp("Notify when a provider has more usage available, or when new Codex reset credits arrive.")
        sharedIconPicker.segmentCount = UsageRing.sharedAllowance.count
        sharedIconPicker.trackingMode = .selectOne
        sharedIconPicker.controlSize = .small
        sharedIconPicker.target = self
        sharedIconPicker.action = #selector(sharedIconChanged(_:))
        sharedIconPicker.setAccessibilityLabel("Cursor and Grok Bot icon")
        for (stepper, label) in [(warningStepper, "Yellow threshold, percent ahead of pace"), (criticalStepper, "Red threshold, percent ahead of pace")] {
            stepper.minValue = Double(PaceThresholds.range.lowerBound)
            stepper.maxValue = Double(PaceThresholds.range.upperBound)
            stepper.valueWraps = false
            stepper.controlSize = .small
            stepper.target = self
            stepper.action = #selector(thresholdChanged(_:))
            stepper.setAccessibilityLabel(label)
        }
        updateThresholdControls()
        updateButton.target = self
        updateButton.action = #selector(checkForUpdatesPressed)
        updateButton.isEnabled = false
        guideButton.image = InterfaceStyle.symbol("questionmark.circle", size: 11)
        guideButton.imagePosition = .imageLeading
        guideButton.imageHugsTitle = true
    }

    private func sharedAllowanceRow(toggle: NSSwitch) -> NSView {
        let selected = settings.sharedAllowanceIcon
        toggle.action = #selector(toggleSharedAllowance(_:))
        toggle.state = settings.enabled.contains(selected) ? .on : .off
        toggle.setAccessibilityLabel("Show Cursor and Grok Bot usage in menu bar")
        toggle.toolTip = "Show Cursor and Grok Bot usage in the menu bar."
        for (index, provider) in UsageRing.sharedAllowance.enumerated() {
            let image = provider.icon?.copy() as? NSImage
            image?.size = NSSize(width: 14, height: 14)
            image?.accessibilityDescription = provider.title
            sharedIconPicker.setImage(image, forSegment: index)
            sharedIconPicker.setWidth(30, forSegment: index)
            sharedIconPicker.setToolTip("Show as \(provider.title)", forSegment: index)
            sharedIconPicker.setSelected(provider == selected, forSegment: index)
        }
        sharedIcon.image = selected.icon
        let controls = NSStackView(views: [sharedIconPicker, toggle])
        controls.spacing = 10
        return settingRow(title: "Cursor and Grok Bot", detail: NSTextField(labelWithString: "Shared allowance. Pick its icon."),
                          icon: sharedIcon, control: controls)
    }

    @objc private func sharedIconChanged(_ sender: NSSegmentedControl) {
        settings.sharedAllowanceIcon = UsageRing.sharedAllowance[sender.selectedSegment]
        sharedIcon.image = settings.sharedAllowanceIcon.icon
        onChange?()
    }

    @objc private func toggleSharedAllowance(_ sender: NSSwitch) {
        settings.set(settings.sharedAllowanceIcon, enabled: sender.state == .on)
        onChange?()
    }

    private func thresholdControl(_ value: NSTextField, _ stepper: NSStepper) -> NSView {
        value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        value.setAccessibilityElement(false)
        let stack = NSStackView(views: [value, stepper])
        stack.spacing = 6
        return stack
    }

    private func colorDot(_ band: UsagePaceBand) -> NSImageView {
        InterfaceStyle.icon(NSImage(size: NSSize(width: 16, height: 16), flipped: false) { bounds in
            PacePalette.color(for: band).setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3)).fill()
            return true
        })
    }

    private func symbolIcon(_ name: String) -> NSImageView {
        InterfaceStyle.icon(InterfaceStyle.symbol(name, size: 13), tint: InterfaceStyle.secondaryText)
    }

    private func updateThresholdControls() {
        let thresholds = settings.paceThresholds
        warningStepper.integerValue = thresholds.warning
        criticalStepper.integerValue = thresholds.critical
        warningValue.stringValue = "\(thresholds.warning)%"
        criticalValue.stringValue = "\(thresholds.critical)%"
        warningDetail.stringValue = thresholds.warningDescription
        criticalDetail.stringValue = thresholds.criticalDescription
    }

    @objc private func thresholdChanged(_ sender: NSStepper) {
        var thresholds = settings.paceThresholds
        if sender === warningStepper {
            thresholds.warning = sender.integerValue
            thresholds.critical = max(thresholds.critical, thresholds.warning)
        } else {
            thresholds.critical = sender.integerValue
            thresholds.warning = min(thresholds.warning, thresholds.critical)
        }
        settings.paceThresholds = thresholds
        updateThresholdControls()
        onChange?()
    }

    func present() {
        updateLoginStatus()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func updateUpdaterAvailability(_ canCheck: Bool) {
        updateButton.isEnabled = canCheck
    }

    func updateNotificationStatus(_ text: String?) {
        notificationsButton.state = settings.resetNotificationsEnabled ? .on : .off
        let message = text ?? ""
        guard notificationsStatus.stringValue != message else { return }
        notificationsStatus.stringValue = message
        notificationsStatus.isHidden = message.isEmpty
        resizeToFitContent()
    }

    private func section(_ title: String, rows: [NSView], footer: NSTextField?, accessory: NSView?) -> NSView {
        let heading = InterfaceStyle.label(title, size: 11, weight: .semibold, color: InterfaceStyle.secondaryText)
        let headingRow = InterfaceStyle.row([heading], trailing: accessory.map { [$0] } ?? [], width: formWidth)
        let ruledRows = rows.flatMap { [InterfaceStyle.hairline(width: formWidth), $0] }
        let stack = NSStackView(views: [headingRow] + ruledRows + (footer.map { [$0] } ?? []))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.detachesHiddenViews = true
        return stack
    }

    private func settingRow(title: String, detail: NSTextField?, icon: NSImageView, control: NSView) -> NSView {
        if let detail {
            detail.font = .systemFont(ofSize: 11)
            detail.textColor = InterfaceStyle.secondaryText
        }
        let text = NSStackView(views: [InterfaceStyle.title(title)] + (detail.map { [$0] } ?? []))
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = InterfaceStyle.row([icon, text], trailing: [control], width: formWidth)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 22).isActive = true
        return row
    }

    private func resizeToFitContent() {
        guard let window else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let size = NSSize(width: formWidth + formInset * 2, height: ceil(contentStack.fittingSize.height) + 28)
        if window.contentView?.frame.size != size { window.setContentSize(size) }
    }

    @objc private func toggleNotifications(_ sender: NSSwitch) {
        settings.resetNotificationsEnabled = sender.state == .on
        onChange?()
    }

    @objc private func checkForUpdatesPressed() { onCheckForUpdates?() }

    @objc private func reviewLoginItemsPressed() { SMAppService.openSystemSettingsLoginItems() }

    func windowDidBecomeKey(_ notification: Notification) {
        updateLoginStatus()
    }

    private func updateLoginStatus() {
        loginReviewButton.isHidden = true
        if !legacyLoginItems.isEmpty || SMAppService.mainApp.status == .enabled {
            loginButton.state = .on
            loginButton.toolTip = "Opens automatically when you sign in."
        } else if SMAppService.mainApp.status == .requiresApproval {
            loginButton.state = .on
            loginButton.toolTip = "Approval required in System Settings."
            loginReviewButton.isHidden = false
        } else {
            loginButton.state = .off
            loginButton.toolTip = "Open Uso automatically when you sign in."
        }
        resizeToFitContent()
    }

    @objc private func showRingGuide(_ sender: NSButton) {
        if guidePopover.isShown { guidePopover.close(); return }
        let heading = InterfaceStyle.title("Reading the rings")
        let limits = BaseLimits(fiveHour: LimitBucket(usedPercent: 20, windowMinutes: 300, resetAt: Date().addingTimeInterval(14400).timeIntervalSince1970),
                                weekly: LimitBucket(usedPercent: 20, windowMinutes: 10080, resetAt: Date().addingTimeInterval(483840).timeIntervalSince1970))
        let rings = NSImageView(image: RingRenderer.statusImage(limits: [limits]))
        rings.imageScaling = .scaleProportionallyUpOrDown
        rings.setAccessibilityLabel("\(BaseLimitRole.weekly.title) on the outer ring, \(BaseLimitRole.fiveHour.title) on the inner ring")
        NSLayoutConstraint.activate([
            rings.widthAnchor.constraint(equalToConstant: 44),
            rings.heightAnchor.constraint(equalToConstant: 44),
        ])
        let ringLabels = NSStackView(views: [NSTextField(labelWithString: "Outer ring · \(BaseLimitRole.weekly.title)"), NSTextField(labelWithString: "Inner ring · \(BaseLimitRole.fiveHour.title)")])
        ringLabels.orientation = .vertical
        ringLabels.alignment = .leading
        ringLabels.spacing = 3
        let ringRow = NSStackView(views: [rings, ringLabels])
        ringRow.spacing = 12
        let explanation = InterfaceStyle.wrappingDetail("Colors compare your usage with the time elapsed in each window.", width: 286)
        let stack = NSStackView(views: [heading, ringRow, explanation])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        let thresholds = settings.paceThresholds
        for (title, detail, color) in [
            ("Green · On pace", thresholds.warning == 0 ? "Within the allowance for the time elapsed." : "Up to \(thresholds.warning)% ahead of pace.", PacePalette.textColor(for: .healthy)),
            ("Yellow · Slightly over pace", "\(thresholds.warningDescription).", PacePalette.textColor(for: .warning)),
            ("Red · Over pace or exhausted", "\(thresholds.criticalDescription), or no usage left.", PacePalette.textColor(for: .critical)),
            ("Gray · Pace unavailable", "Timing information is not available.", InterfaceStyle.secondaryText),
        ] {
            let label = InterfaceStyle.label(title, size: 12, weight: .medium, color: color)
            let description = InterfaceStyle.wrappingDetail(detail, width: 286)
            let row = NSStackView(views: [label, description])
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 3
            stack.addArrangedSubview(row)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: 286).isActive = true
        let controller = NSViewController()
        controller.view = NSView()
        controller.view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: controller.view.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor, constant: -20),
        ])
        controller.preferredContentSize = NSSize(width: 326, height: ceil(stack.fittingSize.height) + 40)
        guidePopover.behavior = .transient
        guidePopover.contentViewController = controller
        guidePopover.contentSize = controller.preferredContentSize
        guidePopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxX)
    }

    private var legacyLoginItems: [URL] {
        [BundleIdentityMigration.legacyIdentifier, BundleIdentityMigration.currentIdentifier].compactMap { identifier in
            let url = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents/\(identifier).plist")
            guard let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  plist["Label"] as? String == identifier,
                  plist["RunAtLoad"] as? Bool == true,
                  let arguments = plist["ProgramArguments"] as? [String],
                  arguments == ["/Applications/Uso.app/Contents/MacOS/Uso"] else { return nil }
            return url
        }
    }

    @objc private func toggleStartAtLogin(_ sender: NSSwitch) {
        do {
            if sender.state == .off {
                if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                    try SMAppService.mainApp.unregister()
                }
                // Removing the old installer plist prevents future logins without stopping this running app.
                for url in legacyLoginItems { try FileManager.default.removeItem(at: url) }
                UserDefaults.standard.removeObject(forKey: BundleIdentityMigration.pendingLoginItemKey)
            } else if SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else if sender.state == .on {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            UserDefaults.standard.set(sender.state == .on, forKey: "openAtLogin")
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t update the login preference"
            alert.informativeText = error.localizedDescription
            if let window { alert.beginSheetModal(for: window) }
        }
        updateLoginStatus()
    }

    @objc private func toggleRing(_ sender: NSSwitch) {
        settings.set(UsageRing.allCases[sender.tag], enabled: sender.state == .on)
        onChange?()
    }
}
