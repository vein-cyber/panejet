import AppKit

/// A window-level action, not a tab: it remains available when the sidebar is closed.
final class SidebarTitlebarAccessory: NSTitlebarAccessoryViewController {
    /// Keep the action clear of the native window corner; the inner gap is independent.
    static let outerInset: CGFloat = 16
    static let accessorySpacing: CGFloat = 12
    static let rowHeight: CGFloat = 32
    private static let connectionSpacing: CGFloat = 4
    let button: TitlebarAccessoryButton
    private(set) var connectionButton: TitlebarAccessoryButton?
    private let action: () -> Void
    private let connect: ((NSButton) -> Void)?
    private let kind: Kind
    private weak var trackedButton: NSButton?

    enum Kind {
        case files, tabs
    }

    init(kind: Kind = .files, connect: ((NSButton) -> Void)? = nil, action: @escaping () -> Void) {
        self.kind = kind
        self.action = action
        self.connect = connect
        button = TitlebarAccessoryButton(title: "", target: nil, action: nil)
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = kind == .files ? .right : .left
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        // Keep native toggle/accessibility behavior without the accent-colored bezel.
        (button.cell as? NSButtonCell)?.highlightsBy = []
        (button.cell as? NSButtonCell)?.showsStateBy = []
        button.target = self
        button.action = #selector(toggle)
        button.setAccessibilityIdentifier(kind == .files ? "fileBrowserToggle" : "verticalTabsToggle")
        button.image = NSImage(systemSymbolName: kind == .files ? "sidebar.right" : "sidebar.left", accessibilityDescription: nil)
        let leading: CGFloat = kind == .files ? Self.accessorySpacing : 4
        let trailing: CGFloat = kind == .files ? Self.outerInset : 8
        let width = button.fittingSize.width + leading + trailing
        // AppKit sizes this transparent container to its native titlebar row.
        view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: Self.rowHeight))
        view.addSubview(button)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            button.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: leading),
            button.widthAnchor.constraint(equalToConstant: button.fittingSize.width),
            button.heightAnchor.constraint(equalToConstant: FileBrowserButtonLayout.height),
        ])
        if connect != nil {
            let connection = TitlebarAccessoryButton(title: "", target: self, action: #selector(showConnections(_:)))
            connection.setButtonType(.momentaryChange)
            connection.isBordered = false
            connection.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
            connection.setAccessibilityIdentifier("showSSHConnections")
            let label = String(localized: "Quick Connect")
            connection.setAccessibilityLabel(label)
            connection.setAccessibilityHelp(label)
            connection.toolTip = label
            connection.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(connection)
            NSLayoutConstraint.activate([
                connection.leadingAnchor.constraint(equalTo: button.trailingAnchor, constant: Self.connectionSpacing),
                connection.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                connection.widthAnchor.constraint(equalToConstant: connection.fittingSize.width),
                connection.heightAnchor.constraint(equalTo: button.heightAnchor),
            ])
            connectionButton = connection
            syncConnectionVisibility()
            syncConnectionState(isOpen: false)
        }
        sync(isVisible: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @discardableResult
    func syncConnectionVisibility() -> Bool {
        guard let connectionButton else { return false }
        let defaults = UserDefaults.ghostty
        let key = SSHConnectionPreferences.buttonKey
        let visible = defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
        let width = 12 + button.fittingSize.width +
            (visible ? Self.connectionSpacing + connectionButton.fittingSize.width : 0)
        guard visible == connectionButton.isHidden || view.frame.width != width else { return false }
        connectionButton.isHidden = !visible
        view.setFrameSize(NSSize(width: width, height: Self.rowHeight))
        return true
    }

    func sync(isVisible: Bool) {
        button.state = isVisible ? .on : .off
        button.isActive = isVisible
        button.setAccessibilityValue(NSNumber(value: isVisible))
        let hint: String
        switch kind {
        case .files:
            hint = isVisible ? String(localized: "Hide file browser") : String(localized: "Show file browser")
            button.setAccessibilityLabel(String(localized: "File Browser"))
        case .tabs:
            hint = isVisible ? String(localized: "Hide Left Sidebar") : String(localized: "Show Left Sidebar")
            button.setAccessibilityLabel(hint)
        }
        button.toolTip = hint
        button.setAccessibilityHelp(hint)
    }

    func syncConnectionState(isOpen: Bool) {
        connectionButton?.isActive = isOpen
        connectionButton?.setAccessibilityValue(NSNumber(value: isOpen))
    }

    /// Embedded AppKit tabs can sit in front of the accessory's hit-test view.
    /// Route clicks over this control only, and activate on release inside it.
    func handleTitlebarMouseEvent(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown || event.type == .leftMouseUp else { return false }
        let tracked = trackedButton
        trackedButton = nil
        guard let window = button.window, event.window === window,
              !isHidden else { return tracked != nil }

        // AppKit's titlebar alignment can report a slightly taller AX frame
        // than the icon's button. Use the full height of its titlebar slot.
        let hit = [button, connectionButton].compactMap { $0 }.first { control in
            guard control.isEnabled, !control.isHiddenOrHasHiddenAncestor else { return false }
            let rect = control.bounds.insetBy(dx: 0, dy: (FileBrowserButtonLayout.height - Self.rowHeight) / 2)
            return rect.contains(control.convert(event.locationInWindow, from: nil))
        }
        if event.type == .leftMouseDown {
            trackedButton = hit
            return hit != nil
        }
        if let tracked, tracked === hit { tracked.performClick(nil) }
        return tracked != nil
    }

    @objc private func toggle() { action() }
    @objc private func showConnections(_ sender: NSButton) { connect?(sender) }
}

/// Compact icon-only action, independent of NSButtonCell's bezel insets.
struct FileBrowserButtonLayout {
    static let iconSize: CGFloat = 14
    static let height: CGFloat = 24
    static let size = NSSize(width: 28, height: height)
    let icon: NSRect

    init(bounds: NSRect) {
        icon = NSRect(x: bounds.midX - Self.iconSize / 2, y: bounds.midY - Self.iconSize / 2,
                      width: Self.iconSize, height: Self.iconSize)
    }
}

final class TitlebarAccessoryButton: NSButton {
    var isActive = false {
        didSet { needsDisplay = true }
    }

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    private var tracking: NSTrackingArea?
    private var isHovered = false {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize { FileBrowserButtonLayout.size }
    override var fittingSize: NSSize { intrinsicContentSize }

    // NSButton's accessory bezel has invisible alignment insets. Our custom
    // drawing has no such bezel: constraints must describe the actual bounds,
    // or a 24-point height constraint produces a taller, edge-clipped button.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        isHovered = window.map { $0.isKeyWindow && bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        // Always reveal the titlebar beneath the icon, including on/pressed states.
        let layout = FileBrowserButtonLayout(bounds: bounds)
        let configuration = NSImage.SymbolConfiguration(pointSize: FileBrowserButtonLayout.iconSize, weight: .regular)
        if let image = image?.withSymbolConfiguration(configuration), image.size.width > 0, image.size.height > 0 {
            let scale = min(layout.icon.width / image.size.width, layout.icon.height / image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let rect = NSRect(x: layout.icon.midX - size.width / 2, y: layout.icon.midY - size.height / 2,
                              width: size.width, height: size.height)
            let emphasized = isActive || (isHovered && window?.isKeyWindow == true)
            let foreground: NSColor = !isEnabled ? .disabledControlTextColor : emphasized ? .labelColor : .secondaryLabelColor
            let tinted = image.withSymbolConfiguration(.init(hierarchicalColor: foreground)) ?? image
            tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: isFlipped, hints: nil)
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}
