import SwiftUI
import GhosttyKit
import os

/// This delegate is notified of actions and property changes regarding the terminal view. This
/// delegate is optional and can be used by a TerminalView caller to react to changes such as
/// titles being set, cell sizes being changed, etc.
protocol TerminalViewDelegate: AnyObject {
    /// Called when the currently focused surface changed. This can be nil.
    func focusedSurfaceDidChange(to: Ghostty.SurfaceView?)

    /// The URL of the pwd should change.
    func pwdDidChange(to: URL?)

    /// The cell size changed.
    func cellSizeDidChange(to: NSSize)

    /// Perform an action. At the time of writing this is only triggered by the command palette.
    func performAction(_ action: String, on: Ghostty.SurfaceView)

    /// A split tree operation
    func performSplitAction(_ action: TerminalSplitOperation)
}

/// The view model is a required implementation for TerminalView callers. This contains
/// the main state between the TerminalView caller and SwiftUI. This abstraction is what
/// allows AppKit to own most of the data in SwiftUI.
protocol TerminalViewModel: ObservableObject {
    /// The tree of terminal surfaces (splits) within the view. This is mutated by TerminalView
    /// and children. This should be @Published.
    var surfaceTree: SplitTree<Ghostty.SurfaceView> { get set }

    /// The command palette state.
    var commandPaletteIsShowing: Bool { get set }

    /// Optional native file browser, independent for each terminal window/tab.
    var fileBrowserIsShowing: Bool { get set }
    var isBackgroundOpaque: Bool { get }

    /// The pill overlay should be visible.
    var pillOverlayIsVisible: Bool { get }
}

/// The main terminal view. This terminal view supports splits.
struct TerminalView<ViewModel: TerminalViewModel>: View {
    @ObservedObject var ghostty: Ghostty.App

    // The required view model
    @ObservedObject var viewModel: ViewModel

    // An optional delegate to receive information about terminal changes.
    weak var delegate: (any TerminalViewDelegate)?

    /// The most recently focused surface, equal to `focusedSurface` when it is non-nil.
    @State private var lastFocusedSurface: Weak<Ghostty.SurfaceView>?

    private var activeSurface: Ghostty.SurfaceView? { lastFocusedSurface?.value ?? focusedSurface }
    private var terminalController: TerminalController? { viewModel as? TerminalController }
    @State private var sshContext: TerminalSSHContext = .local
    @State private var sshSurfaceID: UUID?
    @State private var sshExited = false

    @StateObject private var fileBrowser = FileBrowserModel()
    @AppStorage(FileBrowserPreferences.widthKey, store: .ghostty)
    private var fileBrowserWidth = TerminalSidebar.files.defaultWidth
    @AppStorage(TerminalSidebar.tabsWidthKey, store: .ghostty)
    private var verticalTabsWidth = TerminalSidebar.tabs.defaultWidth

    // This seems like a crutch after switching from SwiftUI to AppKit lifecycle.
    @FocusState private var focused: Bool

    // Various state values sent back up from the currently focused terminals.
    @FocusedValue(\.ghosttySurfaceView) private var focusedSurface
    @FocusedValue(\.ghosttySurfacePwd) private var surfacePwd
    @FocusedValue(\.ghosttySurfaceCellSize) private var cellSize

    // The pwd of the focused surface as a URL
    private var pwdURL: URL? {
        guard let surfacePwd, surfacePwd != "" else { return nil }
        return URL(fileURLWithPath: surfacePwd)
    }

    var body: some View {
        switch ghostty.readiness {
        case .loading:
            Text("Loading")
        case .error:
            ErrorView()
        case .ready:
            ZStack {
                VStack(spacing: 0) {
                    // If we're running in debug mode we show a warning so that users
                    // know that performance will be degraded.
                    if Ghostty.info.mode == GHOSTTY_BUILD_MODE_DEBUG || Ghostty.info.mode == GHOSTTY_BUILD_MODE_RELEASE_SAFE {
                        DebugBuildWarningView()
                    }

                    paneLayout
                }
                // Ignore safe area to extend up in to the titlebar region if we have the "hidden" titlebar style
                .ignoresSafeArea(.container, edges: ghostty.config.macosTitlebarStyle == .hidden ? .top : [])

                if let surfaceView = lastFocusedSurface?.value {
                    TerminalCommandPaletteView(
                        surfaceView: surfaceView,
                        isPresented: $viewModel.commandPaletteIsShowing,
                        ghosttyConfig: ghostty.config,
                        updateViewModel: (NSApp.delegate as? AppDelegate)?.updateViewModel) { action in
                        self.delegate?.performAction(action, on: surfaceView)
                    }
                }

                // Show the pill (updates and other prompts) above all else.
                if viewModel.pillOverlayIsVisible {
                    PillOverlay()
                }
            }
            .frame(maxWidth: .greatestFiniteMagnitude, maxHeight: .greatestFiniteMagnitude)
            .onChange(of: viewModel.fileBrowserIsShowing) { if !$0 { fileBrowser.disconnect() } }
            .onDisappear { fileBrowser.disconnect() }
            .task(id: SSHObservation(surfaceID: activeSurface?.id, filesVisible: viewModel.fileBrowserIsShowing)) {
                guard terminalController != nil || viewModel.fileBrowserIsShowing else { return }
                if viewModel.fileBrowserIsShowing { fileBrowser.observeSurface(activeSurface?.id) }
                while !Task.isCancelled {
                    let surface = activeSurface
                    let id = surface?.id
                    let group = surface?.surfaceModel?.foregroundPID
                    let session = surface?.sshSession
                    let exited = session != nil && surface?.processExited == true
                    let (context, foregroundProcess) = await Task.detached(priority: .utility) {
                        let context = exited ? TerminalSSHContext.unsupported :
                            TerminalSSHDetector.context(foregroundGroup: group, session: session)
                        let foregroundProcess = session == nil && context.host == nil
                            ? TerminalTabTitle.foregroundProcess(group: group) : nil
                        return (context, foregroundProcess)
                    }.value
                    guard !Task.isCancelled else { return }
                    if id == activeSurface?.id, group == surface?.surfaceModel?.foregroundPID {
                        sshContext = context
                        sshSurfaceID = id
                        sshExited = exited
                        let report = surface?.surfaceModel?.remoteDirectoryReport
                        if let surface {
                            let currentReport = report.flatMap { report in
                                group.flatMap(UInt64.init(exactly:)) == report.foregroundGroup ? report : nil
                            }
                            terminalController?.observeTabTitle(
                                for: surface, context: context, report: currentReport, foregroundProcess: foregroundProcess)
                        }
                        if viewModel.fileBrowserIsShowing {
                            fileBrowser.observeTerminal(
                                context, directory: surface?.pwd.map { URL(fileURLWithPath: $0) },
                                remoteDirectory: report, foregroundGroup: group)
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
    }

    private struct SSHObservation: Equatable {
        let surfaceID: UUID?
        let filesVisible: Bool
    }

    private var paneLayout: some View {
        let config = ghostty.config
        let appearance = FileBrowserAppearance(
            color: config.backgroundColor, opacity: config.backgroundOpacity,
            usesWindowGlass: config.backgroundBlur.isGlassStyle && FileBrowserAppearance.windowGlassAvailable,
            forceOpaque: viewModel.isBackgroundOpaque)
        return terminalAndSidebars
            .modifier(TerminalSidebarSurfaceAppearance(
                surface: lastFocusedSurface?.value ?? focusedSurface,
                forceOpaque: viewModel.isBackgroundOpaque, fallback: appearance))
    }

    private var splitWidthReserve: Double {
        let tree = viewModel.surfaceTree
        guard tree.zoomed == nil, let root = tree.root else { return 0 }
        let padding = ghostty.config.horizontalWindowPadding
        func reserve(_ node: SplitTree<Ghostty.SurfaceView>.Node) -> (width: Double, horizontal: Bool) {
            switch node {
            case .leaf(let surface):
                let availableCellWidth = surface.cellSize.width
                let cellWidth = availableCellWidth > 0 ? availableCellWidth : (cellSize?.width ?? 8)
                return (20 * cellWidth + padding, false)
            case .split(let split):
                let left = reserve(split.left)
                let right = reserve(split.right)
                if split.direction == .vertical {
                    return (max(left.width, right.width), left.horizontal || right.horizontal)
                }
                // SplitView floors the leading pane to whole points and removes its divider.
                let ratio = min(max(split.ratio, 0.001), 0.999)
                return (max((left.width + 1.5) / ratio, (right.width + 0.5) / (1 - ratio)), true)
            }
        }
        let required = reserve(root)
        return required.horizontal ? ceil(required.width) : 0
    }

    private var terminalAndSidebars: some View {
        TerminalSidebarsLayout(
            tabsVisible: terminalController?.isLeftSidebarVisible == true,
            filesVisible: viewModel.fileBrowserIsShowing,
            splitReserve: splitWidthReserve,
            tabsPreference: $verticalTabsWidth,
            filesPreference: $fileBrowserWidth,
            tabs: verticalTabsPane,
            files: fileBrowserPane,
            terminal: VStack(spacing: 0) {
                terminalActions
                terminalPane
            })
    }

    @AppStorage(SSHConnectionPreferences.favoritesKey, store: .ghostty)
    private var automaticConnectionFavorites = false

    @ViewBuilder private var verticalTabsPane: some View {
        if let controller = terminalController {
            GeometryReader { geometry in
                VStack(spacing: 4) {
                    HStack {
                        Text("Tabs").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button { controller.newTab(nil) } label: { Image(systemName: "plus") }
                            .buttonStyle(.borderless)
                            .help("New Tab").accessibilityLabel("New Tab")
                            .accessibilityIdentifier("verticalTabAdd")
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    VerticalTabList(model: controller.verticalTabList, controller: controller)
                    if automaticConnectionFavorites && geometry.size.width >= 150 && geometry.size.height >= 340 {
                        SSHFavoriteTiles(store: .shared, connect: controller.openSSHSession)
                    }
                }
            }
            .modifier(TerminalSidebarStyle())
        }
    }

    @ViewBuilder private var terminalActions: some View {
        if let controller = terminalController {
            let session = activeSurface?.sshSession
            let context = activeSurface?.id == sshSurfaceID ? sshContext : .local
            let host = session?.connection.host ?? context.host
            if let host {
                HStack(spacing: 7) {
                    Circle().fill((session?.color ?? .none).tint).frame(width: 7, height: 7)
                    Text(verbatim: host).lineLimit(1).truncationMode(.middle)
                        .accessibilityIdentifier("sshActiveHost")
                    if let surface = activeSurface, session != nil {
                        if activeSurface?.id == sshSurfaceID && sshExited {
                            Text("Disconnected").foregroundStyle(.secondary)
                            Button("Reconnect") { controller.reconnectSSH(surface) }
                                .accessibilityIdentifier("sshReconnect")
                        } else if context.host == nil {
                            Text("Connecting…").foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .padding(.horizontal, 10)
                .frame(minHeight: 26)
                .background(.regularMaterial)
            }
        }
    }

    private var fileBrowserPane: some View {
        let controller = viewModel as? BaseTerminalController
        let hasTitlebarAction = (controller?.window as? TerminalWindow).map {
            $0.supportsFileBrowserAccessory && $0.styleMask.contains(.titled)
        } ?? false
        let browser = FileBrowserView(
            model: fileBrowser,
            closeWithoutTitlebar: hasTitlebarAction ? nil : {
                viewModel.fileBrowserIsShowing = false
                if let surface = lastFocusedSurface?.value { surface.window?.makeFirstResponder(surface) }
            })
        return browser.modifier(TerminalSidebarStyle())
    }

    private var terminalPane: some View {
        TerminalSplitTreeView(tree: viewModel.surfaceTree, action: { delegate?.performSplitAction($0) })
            .environmentObject(ghostty)
            .ghosttyLastFocusedSurface(lastFocusedSurface)
            .focused($focused)
            .onAppear { self.focused = true }
            .onChange(of: focusedSurface) { newValue in
                if newValue != nil {
                    lastFocusedSurface = .init(newValue)
                    self.delegate?.focusedSurfaceDidChange(to: newValue)
                }
            }
            .onChange(of: pwdURL) { newValue in
                self.delegate?.pwdDidChange(to: newValue)
            }
            .onChange(of: cellSize) { newValue in
                guard let size = newValue else { return }
                self.delegate?.cellSizeDidChange(to: size)
            }
            .frame(idealWidth: lastFocusedSurface?.value?.initialSize?.width,
                   idealHeight: lastFocusedSurface?.value?.initialSize?.height)
    }
}

private struct PillOverlay: View {
    var body: some View {
        if let appDelegate = NSApp.delegate as? AppDelegate {
            VStack {
                Spacer()

                HStack {
                    Spacer()
                    PillHost(center: appDelegate.pillCenter)
                        .padding(.bottom, 9)
                        .padding(.trailing, 9)
                }
            }
        }
    }
}

struct DebugBuildWarningView: View {
    @State private var isPopover = false

    var body: some View {
        HStack {
            Spacer()

            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.yellow)

            Text("You're running a debug build of PaneJet! Performance will be degraded.")
                .padding(.all, 8)
                .popover(isPresented: $isPopover, arrowEdge: .bottom) {
                    Text("""
                    Debug builds of PaneJet are very slow and you may experience
                    performance problems. Debug builds are only recommended during
                    development.
                    """)
                    .padding(.all)
                }

            Spacer()
        }
        .background(Color(.windowBackgroundColor))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Debug build warning")
        .accessibilityValue("Debug builds of PaneJet are very slow and you may experience performance problems. Debug builds are only recommended during development.")
        .accessibilityAddTraits(.isStaticText)
        .onTapGesture {
            isPopover = true
        }
    }
}
