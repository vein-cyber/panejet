import AppKit
import SwiftUI

enum TerminalTabBarPosition: String {
    case top, left

    static let key = "terminal.tabBarPosition"

    static func preferred(in defaults: UserDefaults = .ghostty) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .top
    }
}

@MainActor
final class VerticalTabListModel: ObservableObject {
    struct Tab: Identifiable, Equatable {
        let id: ObjectIdentifier
        let title: String
        let isSelected: Bool
        let shortcut: String?
        let color: TerminalTabColor
    }

    @Published private(set) var tabs: [Tab] = []
    @Published var showsShortcutHints = false
    private weak var window: NSWindow?
    private weak var group: NSWindowTabGroup?
    private var groupObservations: [NSKeyValueObservation] = []
    private var titleObservations: [NSKeyValueObservation] = []
    private var refreshScheduled = false

    func attach(to window: NSWindow?) {
        self.window = window
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    private func refresh() {
        let currentGroup = window?.tabGroup
        if group !== currentGroup || currentGroup == nil {
            group = currentGroup
            groupObservations = []
            if let currentGroup {
                groupObservations = [
                    currentGroup.observe(\.windows) { [weak self] _, _ in
                        Task { @MainActor in self?.scheduleRefresh() }
                    },
                    currentGroup.observe(\.selectedWindow) { [weak self] _, _ in
                        Task { @MainActor in self?.scheduleRefresh() }
                    },
                ]
            }
        }
        let windows = currentGroup?.windows ?? window.map { [$0] } ?? []
        let selected = currentGroup?.selectedWindow ?? window
        let next = windows.map {
            Tab(id: ObjectIdentifier($0), title: $0.title, isSelected: $0 === selected,
                shortcut: ($0 as? TerminalWindow)?.keyEquivalent,
                color: ($0 as? TerminalWindow)?.tabColor ?? .none)
        }
        if next.map(\.id) != tabs.map(\.id) {
            titleObservations = windows.map {
                $0.observe(\.title) { [weak self] _, _ in
                    Task { @MainActor in self?.scheduleRefresh() }
                }
            }
        }
        if tabs != next { tabs = next }
    }

    func contextMenu(for id: ObjectIdentifier) -> NSMenu? {
        guard let host = window as? TerminalWindow, let target = tabWindow(for: id) else { return nil }
        return host.verticalTabContextMenu(for: target)
    }

    private func tabWindow(for id: ObjectIdentifier) -> NSWindow? {
        let windows = window?.tabGroup?.windows ?? window.map { [$0] } ?? []
        return windows.first { ObjectIdentifier($0) == id }
    }

    func select(_ id: ObjectIdentifier) -> NSWindow? {
        guard let target = tabWindow(for: id) else { return nil }
        window?.tabGroup?.selectedWindow = target
        target.makeKeyAndOrderFront(nil)
        return target
    }

    func rename(_ id: ObjectIdentifier, to title: String) {
        let controller = tabWindow(for: id)?.windowController as? TerminalController
        controller?.titleOverride = title.isEmpty ? nil : title
    }
}

struct VerticalTabList: View {
    @Environment(\.terminalSidebarAppearance) private var appearance
    @ObservedObject var model: VerticalTabListModel
    @State private var hoveredTab: ObjectIdentifier?
    @State private var editingTab: ObjectIdentifier?
    weak var controller: TerminalController?

    var body: some View {
        VStack(spacing: 6) {
            ScrollView {
                ScrollViewReader { proxy in
                    LazyVStack(spacing: 3) {
                        ForEach(model.tabs) { tab in
                            row(tab).id(tab.id)
                        }
                    }
                    .padding(.horizontal, 6)
                    .onChange(of: model.tabs.first(where: \.isSelected)?.id) { id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
        }
    }

    private func row(_ tab: VerticalTabListModel.Tab) -> some View {
        let isHovered = hoveredTab == tab.id
        let rowSpacing: CGFloat = 2
        let closeButtonWidth: CGFloat = 22
        return HStack(spacing: rowSpacing) {
            if editingTab == tab.id {
                VerticalTabTitleField(title: tab.title, color: appearance?.text) { title, restoreFocus in
                    guard editingTab == tab.id else { return }
                    editingTab = nil
                    if let title { model.rename(tab.id, to: title) }
                    if restoreFocus, let focusedSurface = controller?.focusedSurface {
                        controller?.window?.makeFirstResponder(focusedSurface)
                    }
                }
                .padding(.leading, 7)
                .frame(height: 28)
            } else {
                titleButton(tab)
            }
            if let shortcut = tab.shortcut {
                Text(verbatim: shortcut)
                    .font(.caption2).lineLimit(1)
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
                    .accessibilityIdentifier("verticalTabShortcutHint")
                    .opacity(model.showsShortcutHints ? 1 : 0)
                    .accessibilityHidden(!model.showsShortcutHints)
                    .allowsHitTesting(false)
            }
            Button {
                close(tab)
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    .frame(width: closeButtonWidth, height: 24).contentShape(Rectangle())
            }
            .foregroundStyle(.secondary)
            .help("Close Tab").accessibilityLabel("Close Tab")
            .accessibilityIdentifier("verticalTabClose")
            .opacity(isHovered ? 1 : 0)
            .allowsHitTesting(isHovered)
            .accessibilityHidden(!isHovered)
        }
        .buttonStyle(.plain)
        .background(tab.isSelected ? appearance?.selection ?? Color.primary.opacity(0.12) : .clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .background {
            VerticalTabRowAnchor(closeButtonInset: closeButtonWidth + rowSpacing) { [weak model] in
                editingTab == tab.id ? nil : model?.contextMenu(for: tab.id)
            } rename: {
                beginRenaming(tab)
            }
            .frame(height: 28)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                hoveredTab = tab.id
            } else if hoveredTab == tab.id {
                hoveredTab = nil
            }
        }
    }

    private func titleButton(_ tab: VerticalTabListModel.Tab) -> some View {
        let title = tab.title.isEmpty ? String(localized: "Terminal") : tab.title
        return Button {
            _ = model.select(tab.id)
        } label: {
            HStack(spacing: 5) {
                if let color = tab.color.displayColor {
                    Circle().fill(Color(nsColor: color)).frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: title)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(verbatim: title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(title)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 7).frame(height: 28)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(tab.isSelected ? .isSelected : [])
        .accessibilityIdentifier("verticalTab")
        .accessibilityAction(named: Text("Close Tab")) { close(tab) }
    }

    private func beginRenaming(_ tab: VerticalTabListModel.Tab) -> Bool {
        guard editingTab == nil else { return false }
        editingTab = tab.id
        return true
    }

    private func close(_ tab: VerticalTabListModel.Tab) {
        let target = model.select(tab.id)?.windowController as? TerminalController
        target?.closeTab(nil)
    }
}

private struct VerticalTabTitleField: NSViewRepresentable {
    let title: String
    let color: Color?
    let onFinish: (String?, Bool) -> Void

    func makeNSView(context: Context) -> Field {
        let field = Field(frame: .zero)
        field.delegate = field
        field.stringValue = title
        field.isEditable = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.setAccessibilityLabel(String(localized: "Rename Tab…"))
        field.setAccessibilityIdentifier("verticalTabTitleEditor")
        field.onFinish = onFinish
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.textColor = color.map(NSColor.init) ?? .labelColor
    }

    final class Field: NSTextField, NSTextFieldDelegate {
        var onFinish: ((String?, Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window,
                      window.makeFirstResponder(self) else { return }
                currentEditor()?.selectAll(nil)
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                finish(with: textView.string, restoreFocus: true)
            case #selector(NSResponder.cancelOperation(_:)):
                finish(with: nil, restoreFocus: true)
            default:
                return false
            }
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            finish(with: stringValue, restoreFocus: false)
        }

        private func finish(with title: String?, restoreFocus: Bool) {
            let completion = onFinish
            onFinish = nil
            completion?(title, restoreFocus)
        }
    }
}

/// Connects AppKit's context click and double-click events to a SwiftUI tab row.
struct VerticalTabRowAnchor: NSViewRepresentable {
    let closeButtonInset: CGFloat
    let menu: () -> NSMenu?
    let rename: () -> Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.makeMenu = menu
        view.rename = rename
        view.closeButtonInset = closeButtonInset
    }

    final class Anchor: NSView {
        var makeMenu: (() -> NSMenu?)?
        var rename: (() -> Bool)?
        var closeButtonInset: CGFloat = 0
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    static func showMenu(for event: NSEvent, in root: NSView) -> Bool {
        guard let anchor = anchor(at: event.locationInWindow, in: root),
              let menu = anchor.makeMenu?() else { return false }
        NSMenu.popUpContextMenu(menu, with: event, for: anchor)
        return true
    }

    static func rename(at point: NSPoint, in root: NSView) -> Bool {
        guard let anchor = anchor(at: point, in: root),
              anchor.convert(point, from: nil).x < anchor.bounds.maxX - anchor.closeButtonInset
        else { return false }
        return anchor.rename?() ?? false
    }

    private static func anchor(at point: NSPoint, in view: NSView) -> Anchor? {
        if let anchor = view as? Anchor {
            let localPoint = anchor.convert(point, from: nil)
            // SwiftUI can report the scroll viewport as the hosted view's visible rect.
            return anchor.bounds.intersection(anchor.visibleRect).contains(localPoint) ? anchor : nil
        }
        for child in view.subviews {
            if let match = anchor(at: point, in: child) { return match }
        }
        return nil
    }
}
