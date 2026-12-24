import SwiftUI

enum TerminalSidebar {
    case tabs, files

    static let tabsWidthKey = "terminal.verticalTabWidth"

    var defaultWidth: Double { self == .tabs ? 192 : 280 }
    var minimumWidth: Double { self == .tabs ? 144 : 224 }
    var maximumWidth: Double { self == .tabs ? 280 : 480 }

    func normalizedWidth(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return defaultWidth }
        return min(max(value, minimumWidth), maximumWidth)
    }
}

struct TerminalSidebarWidths: Equatable {
    var tabs: Double
    var files: Double

    static let divider = 1.0

    subscript(_ sidebar: TerminalSidebar) -> Double {
        sidebar == .tabs ? tabs : files
    }

    static func budget(
        in width: Double, tabsVisible: Bool, filesVisible: Bool, splitReserve: Double = 0
    ) -> Double {
        guard width.isFinite, width > 0 else { return 0 }
        // Protect a usable terminal before assigning the sidebars any width.
        let terminalReserve = max(splitReserve, min(320, max(240, width * 0.45)))
        let dividers = (tabsVisible ? divider : 0) + (filesVisible ? divider : 0)
        return max(0, width - terminalReserve - dividers)
    }

    static func fit(
        tabs: Double?, files: Double?, in width: Double,
        splitReserve: Double = 0, mostRecentlyOpened: TerminalSidebar = .files
    ) -> Self {
        let budget = budget(in: width, tabsVisible: tabs != nil, filesVisible: files != nil, splitReserve: splitReserve)
        if tabs != nil, files != nil,
           budget < TerminalSidebar.tabs.minimumWidth + TerminalSidebar.files.minimumWidth,
           budget < Self.budget(in: width, tabsVisible: true, filesVisible: true) {
            // Decide from the full requested layout so hiding a sidebar cannot change the threshold.
            let older = mostRecentlyOpened == .tabs ? TerminalSidebar.files : .tabs
            return fit(tabs: older == .tabs ? nil : tabs, files: older == .files ? nil : files,
                       in: width, splitReserve: splitReserve)
        }
        let preferred = Self(
            tabs: tabs.map(TerminalSidebar.tabs.normalizedWidth) ?? 0,
            files: files.map(TerminalSidebar.files.normalizedWidth) ?? 0)
        let desired = preferred.tabs + preferred.files
        guard desired > budget else { return preferred }

        let minimum = Self(
            tabs: tabs == nil ? 0 : TerminalSidebar.tabs.minimumWidth,
            files: files == nil ? 0 : TerminalSidebar.files.minimumWidth)
        let totalMinimum = minimum.tabs + minimum.files
        if budget < totalMinimum {
            // Extremely narrow windows can render below the drag minimum without changing preferences.
            return Self(tabs: budget * minimum.tabs / totalMinimum, files: budget * minimum.files / totalMinimum)
        }

        let fraction = (budget - totalMinimum) / (desired - totalMinimum)
        return Self(tabs: minimum.tabs + (preferred.tabs - minimum.tabs) * fraction,
                    files: minimum.files + (preferred.files - minimum.files) * fraction)
    }

    static func resizePreference(
        for sidebar: TerminalSidebar, from current: Double, to requested: Double,
        otherPreference: Double?, in width: Double, splitReserve: Double = 0
    ) -> Double? {
        let other = sidebar == .tabs ? TerminalSidebar.files : .tabs
        let otherMinimum = otherPreference == nil ? 0 : other.minimumWidth
        let otherExtra = otherPreference.map { other.normalizedWidth($0) - otherMinimum } ?? 0
        let budget = budget(in: width, tabsVisible: sidebar == .tabs || otherPreference != nil,
                            filesVisible: sidebar == .files || otherPreference != nil, splitReserve: splitReserve)
        let extraBudget = budget - sidebar.minimumWidth - otherMinimum
        guard extraBudget > 0 else { return nil }

        let maxExtra = sidebar.maximumWidth - sidebar.minimumWidth
        let maxDisplayedExtra = min(maxExtra, extraBudget * maxExtra / (maxExtra + otherExtra))
        let displayedExtra = min(max(0, requested - sidebar.minimumWidth), maxDisplayedExtra)
        guard abs(sidebar.minimumWidth + displayedExtra - current) > 0.001 else { return nil }

        // Invert fit's shared compression so the divider tracks the pointer.
        // The other sidebar keeps its preference and uses the same fit in the preview and after release.
        let preferredExtra = displayedExtra + otherExtra <= extraBudget || otherExtra == 0
            ? displayedExtra
            : displayedExtra * otherExtra / (extraBudget - displayedExtra)
        return sidebar.normalizedWidth(sidebar.minimumWidth + preferredExtra)
    }
}

/// Keeps the terminal and file browser mounted while changing sidebar widths.
struct TerminalSidebarsLayout<Tabs: View, Files: View, Terminal: View>: View {
    @Environment(\.terminalSidebarAppearance) private var appearance
    var tabsVisible: Bool
    var filesVisible: Bool
    var splitReserve: Double = 0
    @Binding var tabsPreference: Double
    @Binding var filesPreference: Double
    let tabs: Tabs
    let files: Files
    let terminal: Terminal

    @State private var drag: ResizeDrag?
    @State private var mostRecentlyOpened: TerminalSidebar = .files

    private struct ResizeDrag {
        let sidebar: TerminalSidebar
        let preferredWidth: Double
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let fitted = fittedWidths(in: width)
            let widths = drag.map { fittedWidths(in: width, applying: $0) } ?? fitted
            let terminalStart = widths.tabs > 0 ? widths.tabs + TerminalSidebarWidths.divider : 0
            let filesStart = widths.files > 0 ? width - widths.files - TerminalSidebarWidths.divider : width
            ZStack(alignment: .topLeading) {
                terminal.frame(width: max(0, filesStart - terminalStart), height: height).offset(x: terminalStart)
                if tabsVisible {
                    tabs.frame(width: widths.tabs, height: height).clipped()
                        .allowsHitTesting(widths.tabs > 0).accessibilityHidden(widths.tabs == 0)
                }
                if filesVisible {
                    files.frame(width: widths.files, height: height).clipped()
                        .allowsHitTesting(widths.files > 0).accessibilityHidden(widths.files == 0).offset(x: width - widths.files)
                }
                if widths.tabs > 0 {
                    resizeHandle(.tabs, start: fitted.tabs, width: widths.tabs, available: width, otherVisible: fitted.files > 0)
                        .position(x: terminalStart - 0.5, y: height / 2)
                }
                if widths.files > 0 {
                    resizeHandle(.files, start: fitted.files, width: widths.files, available: width, otherVisible: fitted.tabs > 0)
                        .position(x: filesStart + 0.5, y: height / 2)
                }
            }
            .frame(width: width, height: height)
            .coordinateSpace(name: "terminalSidebars")
            .onChange(of: width) { _ in drag = nil }
        }
        .onChange(of: splitReserve) { _ in drag = nil }
        .onChange(of: tabsVisible) { visible in
            if visible { mostRecentlyOpened = .tabs }
            drag = nil
        }
        .onChange(of: filesVisible) { visible in
            if visible { mostRecentlyOpened = .files }
            drag = nil
        }
    }

    private func fittedWidths(in width: Double, applying resize: ResizeDrag? = nil) -> TerminalSidebarWidths {
        let tabsWidth = resize?.sidebar == .tabs ? (resize?.preferredWidth ?? tabsPreference) : tabsPreference
        let filesWidth = resize?.sidebar == .files ? (resize?.preferredWidth ?? filesPreference) : filesPreference
        return TerminalSidebarWidths.fit(tabs: tabsVisible ? tabsWidth : nil, files: filesVisible ? filesWidth : nil,
                                         in: width, splitReserve: splitReserve, mostRecentlyOpened: mostRecentlyOpened)
    }

    private func resizeHandle(
        _ sidebar: TerminalSidebar, start: Double, width: Double, available: Double, otherVisible: Bool
    ) -> some View {
        let otherPreference = otherVisible ? (sidebar == .tabs ? filesPreference : tabsPreference) : nil
        return ZStack {
            Color.clear.contentShape(Rectangle())
            Rectangle()
                .fill(appearance?.border ?? Color.primary.opacity(0.12))
                .frame(width: TerminalSidebarWidths.divider)
                .background {
                    // The divider has its own layout space, so it needs the sidebar tint beneath the line.
                    if let appearance { Color(nsColor: appearance.background) }
                }
        }
        .frame(width: 9)
        .backport.pointerStyle(.resizeLeftRight)
        .onHover { hovered in
            if #available(macOS 15, *) { return }
            if hovered { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("terminalSidebars"))
            .onChanged { gesture in
                let change = sidebar == .tabs ? gesture.translation.width : -gesture.translation.width
                drag = TerminalSidebarWidths.resizePreference(
                    for: sidebar, from: start, to: start + change, otherPreference: otherPreference, in: available, splitReserve: splitReserve
                ).map { ResizeDrag(sidebar: sidebar, preferredWidth: $0) }
            }
            .onEnded { _ in
                if let drag, drag.sidebar == sidebar { save(drag.preferredWidth, for: sidebar) }
                drag = nil
            })
        .onTapGesture(count: 2) { save(sidebar.defaultWidth, for: sidebar) }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(sidebar == .tabs ? "verticalTabsWidth" : "fileBrowserWidth")
        .accessibilityLabel(sidebar == .tabs ? Text("Vertical tab bar width") : Text("File browser width"))
        .accessibilityValue(Text(verbatim: String(Int(width))))
        .accessibilityHint(sidebar == .tabs
            ? Text("Drag to resize the tab bar. Double-click to reset its width.")
            : Text("Drag to resize the file browser. Double-click to reset its width."))
        .accessibilityAdjustableAction { direction in
            let change: Double
            switch direction {
            case .increment: change = 10
            case .decrement: change = -10
            @unknown default: return
            }
            if let preference = TerminalSidebarWidths.resizePreference(
                for: sidebar, from: width, to: width + change, otherPreference: otherPreference, in: available, splitReserve: splitReserve
            ) {
                save(preference, for: sidebar)
            }
        }
    }

    private func save(_ width: Double, for sidebar: TerminalSidebar) {
        switch sidebar {
        case .tabs: tabsPreference = width
        case .files: filesPreference = width
        }
    }
}
