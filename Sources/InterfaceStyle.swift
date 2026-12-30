import AppKit

/// Type, color, and control styles shared by the usage menu and Settings.
enum InterfaceStyle {
    static let iconSize: CGFloat = 16

    static let secondaryText = dynamicColor(light: NSColor(calibratedWhite: 0, alpha: 0.62), dark: NSColor(calibratedWhite: 1, alpha: 0.66))

    static func dynamicColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }

    static func title(_ text: String) -> NSTextField {
        label(text, size: 13, weight: .semibold, color: .labelColor)
    }

    static func detail(_ text: String, color: NSColor = secondaryText) -> NSTextField {
        label(text, size: 11, weight: .regular, color: color)
    }

    static func wrappingDetail(_ text: String, width: CGFloat) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        styleDetail(field, width: width)
        return field
    }

    static func styleDetail(_ field: NSTextField, width: CGFloat) {
        field.font = .systemFont(ofSize: 11)
        field.textColor = secondaryText
        field.preferredMaxLayoutWidth = width
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        field.setContentCompressionResistancePriority(.required, for: .vertical)
    }

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    static func icon(_ image: NSImage?, tint: NSColor = .labelColor) -> NSImageView {
        let view = NSImageView()
        view.image = image
        view.contentTintColor = tint
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: iconSize),
            view.heightAnchor.constraint(equalToConstant: iconSize),
        ])
        return view
    }

    static func symbol(_ name: String, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    }

    static func hairline(width: CGFloat) -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.widthAnchor.constraint(equalToConstant: width).isActive = true
        return box
    }

    static func row(_ leading: [NSView], trailing: [NSView] = [], spacing: CGFloat = 8, width: CGFloat) -> NSStackView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let row = NSStackView(views: leading + [spacer] + trailing)
        row.alignment = .centerY
        row.spacing = spacing
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        return row
    }

    static func button(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return button
    }
}

/// A borderless button that brightens under the pointer.
final class QuietButton: NSButton {
    private var isHovered = false { didSet { updateTint() } }

    init(title: String, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        font = .systemFont(ofSize: 11)
        updateTint()
    }

    convenience init(symbol: String, label: String, target: AnyObject?, action: Selector) {
        self.init(title: "", target: target, action: action)
        image = InterfaceStyle.symbol(symbol, size: 13)
        imagePosition = .imageOnly
        setAccessibilityLabel(label)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    // Borderless buttons pad their title; without this the text sits inside the column edge.
    override var alignmentRectInsets: NSEdgeInsets {
        imagePosition == .imageOnly ? NSEdgeInsetsZero : NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        // The menu replaces its views on every update, so the pointer may already be inside.
        isHovered = window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }

    override func mouseExited(with event: NSEvent) { isHovered = false }

    private func updateTint() { contentTintColor = isHovered ? .labelColor : InterfaceStyle.secondaryText }
}
