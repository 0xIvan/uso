import AppKit

final class MenuContentViewController: NSViewController {
    var onRefresh: (() -> Void)?
    var onSettings: (() -> Void)?
    var onQuit: (() -> Void)?
    var onUseReset: (() -> Void)?
    var onToggleResetStyle: (() -> Void)?

    private var presentations = Dictionary(uniqueKeysWithValues: UsageRing.allCases.map { ($0, UsagePresentation.loading) })
    private var enabled = UsageRing.allCases
    private var thresholds = PaceThresholds.standard
    private var showsRelativeResets = false
    private let menuWidth: CGFloat = 320
    private let contentWidth: CGFloat = 288

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: menuWidth, height: 210))
        rebuild()
    }

    func update(_ presentations: [UsageRing: UsagePresentation], enabled: [UsageRing], thresholds: PaceThresholds = .standard,
                showsRelativeResets: Bool = false) {
        self.presentations = presentations
        self.enabled = enabled
        self.thresholds = thresholds
        self.showsRelativeResets = showsRelativeResets
        guard isViewLoaded else {
            return
        }
        rebuild()
    }

    private func rebuild() {
        view.subviews.forEach { $0.removeFromSuperview() }

        var blocks: [NSView] = UsageRing.allCases.compactMap { provider in
            presentations[provider].flatMap { $0.hasSignIn ? providerBlock(provider, $0) : nil }
        }
        if blocks.isEmpty {
            if enabled.isEmpty {
                blocks = [InterfaceStyle.wrappingDetail("All providers are off. Turn one on in Settings.", width: contentWidth)]
            } else if isRefreshing {
                blocks = [InterfaceStyle.wrappingDetail("Checking signed-in providers…", width: contentWidth)]
            } else {
                blocks = enabled.map(signInRow)
            }
        }

        let header = headerView()
        let content = column([header] + blocks.flatMap { [InterfaceStyle.hairline(width: contentWidth), $0] }, spacing: 11)
        content.setCustomSpacing(6, after: header)
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            content.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
        ])

        view.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: menuWidth, height: ceil(content.fittingSize.height) + 12)
        view.frame.size = preferredContentSize
    }

    private var signedInPresentations: [UsagePresentation] {
        UsageRing.allCases.compactMap { presentations[$0] }.filter(\.hasSignIn)
    }

    private var isRefreshing: Bool {
        presentations.values.contains(where: \.isRefreshing)
    }

    private var statusText: String {
        if isRefreshing { return "Refreshing…" }
        let signedIn = signedInPresentations
        if let updated = signedIn.compactMap(\.snapshot).filter(\.hasAnyData).map(\.updatedAt).max() {
            return "Updated \(UsageFormatting.updated(updated))"
        }
        if enabled.isEmpty { return "Uso" }
        if signedIn.isEmpty { return "Not signed in" }
        return signedIn.contains { $0.issue != nil && $0.issue != .noData } ? "Offline" : "Uso"
    }

    private func headerView() -> NSView {
        let refresh = QuietButton(symbol: "arrow.clockwise", label: "Refresh", target: self, action: #selector(refreshPressed))
        refresh.isEnabled = !isRefreshing
        let settings = QuietButton(symbol: "gearshape", label: "Settings", target: self, action: #selector(settingsPressed))
        let quit = QuietButton(symbol: "power", label: "Quit Uso", target: self, action: #selector(quitPressed))
        // Wider than the content so the last glyph, not its click area, lines up with the text below.
        return InterfaceStyle.row([InterfaceStyle.detail(statusText)], trailing: [refresh, settings, quit], spacing: 4, width: contentWidth + 5)
    }

    // MARK: - Providers

    private func providerBlock(_ provider: UsageRing, _ presentation: UsagePresentation) -> NSView {
        let heading = [InterfaceStyle.icon(provider.icon), InterfaceStyle.title(provider.title)]
        guard let snapshot = presentation.snapshot, snapshot.hasAnyData else {
            let state = emptyState(for: provider, presentation: presentation)
            return column([
                InterfaceStyle.row(heading, trailing: [InterfaceStyle.detail(state.title, color: .labelColor)], spacing: 7, width: contentWidth),
                InterfaceStyle.wrappingDetail(state.detail, width: contentWidth),
            ], spacing: 4)
        }

        var limits = [(BaseLimitRole.weekly, snapshot.baseLimits.weekly), (.fiveHour, snapshot.baseLimits.fiveHour)].compactMap { role, bucket in
            bucket.map { (name: role.title(for: $0), bucket: $0) }
        }
        if provider == .codex {
            limits += MenuLimitFilter.visibleAdditionalLimits(snapshot.additionalLimits).map { ($0.name, $0.bucket) }
        }
        var rows = limits.enumerated().map { index, limit in
            limitView(limit.name, limit.bucket, provider: provider, heading: index == 0 ? heading : [])
        }
        if rows.isEmpty { rows.append(InterfaceStyle.row(heading, spacing: 7, width: contentWidth)) }
        if provider == .codex, let count = snapshot.availableResetCount, count > 0 {
            rows.append(resetsRow(count, resets: snapshot.availableResets))
        }
        return column(rows, spacing: 9)
    }

    private func limitView(_ name: String, _ bucket: LimitBucket, provider: UsageRing, heading: [NSView]) -> NSView {
        let isExhausted = bucket.remainingPercent <= 0
        let nameLabel = InterfaceStyle.detail(name)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let remaining = InterfaceStyle.label(
            isExhausted ? "Limit reached" : "\(UsageFormatting.percent(bucket.remainingPercent)) left",
            size: heading.isEmpty ? 12 : 13,
            weight: heading.isEmpty ? .medium : .semibold,
            color: isExhausted ? PacePalette.textColor(for: .critical) : .labelColor
        )
        let top = InterfaceStyle.row(heading + [nameLabel], trailing: [remaining], spacing: 7, width: contentWidth)

        let pace = isExhausted ? nil : UsagePaceCalculator.calculate(bucket: bucket)
        let paceLabel = pace.map { pace -> NSTextField in
            let band = thresholds.band(for: pace)
            return InterfaceStyle.detail(UsageFormatting.pace(pace), color: band == .healthy ? InterfaceStyle.secondaryText : PacePalette.textColor(for: band))
        }
        let bottom = InterfaceStyle.row(paceLabel.map { [$0] } ?? [], trailing: [resetView(bucket, provider: provider)], width: contentWidth)
        guard !isExhausted else { return column([top, bottom], spacing: 3) }

        let bar = UsageBarView(name: "\(provider.title) \(name)", remainingPercent: bucket.remainingPercent,
                               onPaceRemainingPercent: pace.map { 100 - $0.expectedUsedPercent },
                               color: PacePalette.color(for: bucket, thresholds: thresholds))
        bar.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        return column([top, bar, bottom], spacing: 3)
    }

    private func resetView(_ bucket: LimitBucket, provider: UsageRing) -> NSView {
        if provider.hasUnstartedWindow(bucket) { return InterfaceStyle.detail("Window not started") }
        guard let date = UsageFormatting.resetDate(bucket.resetAt) else { return InterfaceStyle.detail("Reset time unavailable") }
        let includesDate = bucket.windowMinutes ?? 0 >= 1_440
        return resetStyleButton(showsRelativeResets
            ? "Resets \(UsageFormatting.countdown(to: date))"
            : "Resets \(UsageFormatting.dateTime(date, includesDate: includesDate))")
    }

    private func resetsRow(_ count: Int, resets: [AvailableReset]?) -> NSView {
        let summary = "\(count) reset\(count == 1 ? "" : "s") · "
        let details: NSView
        if let expiry = resets?.first?.expiresAt {
            let when = showsRelativeResets ? UsageFormatting.countdown(to: expiry) : UsageFormatting.dayOrTime(expiry)
            details = resetStyleButton("\(summary)\(count == 1 ? "expires" : "next expires") \(when)")
        } else {
            details = InterfaceStyle.detail("\(summary)expiry unavailable")
        }
        let use = InterfaceStyle.button("Use reset…", target: self, action: #selector(useResetPressed))
        use.isEnabled = presentations[.codex]?.isRefreshing != true
        use.setAccessibilityLabel("Use a Codex reset")
        return InterfaceStyle.row([details], trailing: [use], width: contentWidth)
    }

    private func resetStyleButton(_ title: String) -> NSButton {
        let button = QuietButton(title: title, target: self, action: #selector(resetStylePressed))
        button.setAccessibilityHelp(showsRelativeResets ? "Show dates" : "Show time remaining")
        return button
    }

    private func emptyState(for provider: UsageRing, presentation: UsagePresentation) -> (title: String, detail: String) {
        if presentation.isRefreshing { return ("Loading usage…", "Checking \(provider.title) usage.") }
        switch presentation.issue {
        case .notSignedIn:
            return ("Not signed in", "Sign in to \(provider.title) to make usage available.")
        case .noData:
            return ("No usage data", "\(provider.title) did not report any recognized limits.")
        case .unavailable:
            return ("Usage temporarily unavailable", "Uso will retry automatically. You can also click Refresh.")
        case .rateLimited:
            return ("Usage temporarily unavailable", "\(provider.title) rate limited the request. Uso will retry in five minutes.")
        case .signInExpired:
            return ("Log in again", provider == .codex
                ? "Could not fetch Codex usage. Sign in to Codex, then refresh."
                : "Could not fetch \(provider.title) usage. Open \(provider.appName) to renew its sign-in, then refresh.")
        case nil:
            return ("No usage data", "Refresh to check again.")
        }
    }

    private func signInRow(_ provider: UsageRing) -> NSView {
        let copy = provider.loginCommand.map { _ in InterfaceStyle.button("Copy command", target: self, action: #selector(copyLoginCommand(_:))) }
        copy?.tag = UsageRing.allCases.firstIndex(of: provider) ?? 0
        copy?.setAccessibilityLabel("Copy \(provider.title) login command")
        let instruction = provider.loginCommand.map { "run \($0)" } ?? "open \(provider.appName) and sign in"
        let textWidth = contentWidth - InterfaceStyle.iconSize - 16 - (copy.map { $0.fittingSize.width + 8 } ?? 0)
        let text = InterfaceStyle.wrappingDetail("\(provider.title): \(instruction)", width: textWidth)
        return InterfaceStyle.row([InterfaceStyle.icon(provider.icon), text], trailing: copy.map { [$0] } ?? [], width: contentWidth)
    }

    private func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    // MARK: - Actions

    @objc private func refreshPressed() { onRefresh?() }

    @objc private func useResetPressed() { onUseReset?() }

    @objc private func resetStylePressed() { onToggleResetStyle?() }

    @objc private func settingsPressed() { onSettings?() }

    @objc private func quitPressed() { onQuit?() }

    @objc private func copyLoginCommand(_ sender: NSButton) {
        let provider = UsageRing.allCases[sender.tag]
        guard let command = provider.loginCommand else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        sender.title = "Copied"
        sender.setAccessibilityLabel("\(provider.title) login command copied")
    }
}

/// Remaining usage, with a marker where it would be when exactly on pace.
private final class UsageBarView: NSView {
    private let remainingPercent: Double
    private let onPaceRemainingPercent: Double?
    private let color: NSColor

    init(name: String, remainingPercent: Double, onPaceRemainingPercent: Double?, color: NSColor) {
        self.remainingPercent = remainingPercent
        self.onPaceRemainingPercent = onPaceRemainingPercent
        self.color = color
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(name)
        setAccessibilityValue("\(UsageFormatting.percent(remainingPercent)) left"
            + (onPaceRemainingPercent.map { "; on pace is \(UsageFormatting.percent($0)) left" } ?? ""))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 12)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let track = NSRect(x: 0, y: 3, width: bounds.width, height: 6)
        let trackPath = NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3)
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        trackPath.fill()

        NSGraphicsContext.saveGraphicsState()
        trackPath.addClip()
        color.setFill()
        let fill = NSRect(x: 0, y: track.minY, width: track.width * remainingPercent / 100, height: track.height)
        NSBezierPath(roundedRect: fill, xRadius: 3, yRadius: 3).fill()
        NSGraphicsContext.restoreGraphicsState()

        if let onPaceRemainingPercent {
            let x = min(max(track.width * onPaceRemainingPercent / 100, 1), track.width - 1)
            NSColor.labelColor.setFill()
            NSRect(x: x - 1, y: 0, width: 2, height: bounds.height).fill()
        }
    }
}
