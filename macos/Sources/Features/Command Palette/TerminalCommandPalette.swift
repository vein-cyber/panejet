import SwiftUI
import GhosttyKit

private let simplifiedChinese = Bundle.main.path(forResource: "zh-Hans", ofType: "lproj").flatMap(Bundle.init(path:))

func sortedTerminalPaletteOptions(_ options: [CommandOption]) -> [CommandOption] {
    options.sorted { lhs, rhs in
        let lhsTitle = lhs.title.replacingOccurrences(of: ":", with: "\t")
        let rhsTitle = rhs.title.replacingOccurrences(of: ":", with: "\t")
        let comparison = lhsTitle.localizedCaseInsensitiveCompare(rhsTitle)
        if comparison != .orderedSame {
            return comparison == .orderedAscending
        }
        if let lhsKey = lhs.sortKey, let rhsKey = rhs.sortKey {
            return lhsKey < rhsKey
        }
        return false
    }
}

struct TerminalCommandPaletteView: View {
    /// The surface that this command palette represents.
    let surfaceView: Ghostty.SurfaceView

    /// Set this to true to show the view, this will be set to false if any actions
    /// result in the view disappearing.
    @Binding var isPresented: Bool

    /// The configuration so we can lookup keyboard shortcuts.
    @ObservedObject var ghosttyConfig: Ghostty.Config

    /// The update view model for showing update commands.
    var updateViewModel: UpdateViewModel?

    /// The callback when an action is submitted.
    var onAction: ((String) -> Void)

    var body: some View {
        ZStack {
            if isPresented {
                GeometryReader { geometry in
                    VStack {
                        Spacer().frame(height: geometry.size.height * 0.05)

                        ResponderChainInjector(responder: surfaceView)
                            .frame(width: 0, height: 0)

                        CommandPaletteView(
                            isPresented: $isPresented,
                            backgroundColor: ghosttyConfig.backgroundColor,
                            options: commandOptions
                        )
                        .zIndex(1) // Ensure it's on top

                        Spacer()
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                }
            }
        }
        .onChange(of: isPresented) { newValue in
            // When the command palette disappears we need to send focus back to the
            // surface view we were overlaid on top of. There's probably a better way
            // to handle the first responder state here but I don't know it.
            if !newValue {
                // Has to be on queue because onChange happens on a user-interactive
                // thread and Xcode is mad about this call on that.
                DispatchQueue.main.async {
                    let window = surfaceView.window
                    guard (window?.windowController as? TerminalController)?.isSSHConnectionsShowing != true else { return }
                    window?.makeFirstResponder(surfaceView)
                }
            }
        }
    }

    /// All commands available in the command palette, combining update and terminal options.
    private var commandOptions: [CommandOption] {
        var options: [CommandOption] = []
        // Updates always appear first
        options.append(contentsOf: updateOptions)

        // Sort the rest. We replace ":" with a character that sorts before space
        // so that "Foo:" sorts before "Foo Bar:". Use sortKey as a tie-breaker
        // for stable ordering when titles are equal.
        options.append(contentsOf: sortedTerminalPaletteOptions(jumpOptions + terminalOptions + quickConnectOptions))
        return options
    }

    /// Commands for installing or canceling available updates.
    private var updateOptions: [CommandOption] {
        var options: [CommandOption] = []

        guard let updateViewModel else {
            return options
        }

        if updateViewModel.state.isInstallable {
            // We override the update available one only because we want to properly
            // convey it'll go all the way through.
            let title: String
            if case .updateAvailable = updateViewModel.state {
                title = String(localized: "Update PaneJet and Restart")
            } else {
                title = updateViewModel.text
            }

            options.append(CommandOption(
                title: title,
                description: updateViewModel.description,
                leadingIcon: updateViewModel.iconName ?? "shippingbox.fill",
                badge: updateViewModel.badge,
                emphasis: true
            ) {
                (NSApp.delegate as? AppDelegate)?.updateController.viewModel.state.confirm()
            })
        }

        if updateViewModel.state.isCancellable {
            options.append(CommandOption(
                title: String(localized: "Cancel or Skip Update"),
                description: String(localized: "Dismiss the current update process")
            ) {
                updateViewModel.state.cancel()
            })
        }

        return options
    }

    /// Match the source title as well as the action so custom labels stay intact.
    private static let menuCommands: [String: (source: String, key: String)] = [
        "new_tab": ("New Tab", "uTG-Vz-hJU.title"),
        "new_split:left": ("Split Left", "Ppv-GP-lQU.title"),
        "new_split:right": ("Split Right", "VUR-Ld-nLx.title"),
        "new_split:up": ("Split Up", "Ggp-7N-GbX.title"),
        "new_split:down": ("Split Down", "UDZ-4y-6xL.title"),
        "prompt_surface_title": ("Change Terminal Title…", "24I-xg-qIq.title"),
        "prompt_tab_title": ("Change Tab Title…", "iac-lh-Cl7.title"),
        "goto_split:previous": ("Focus Split: Previous", "Lic-px-1wg.title"),
        "goto_split:next": ("Focus Split: Next", "bD7-ei-wKU.title"),
        "goto_split:left": ("Focus Split: Left", "cTK-oy-KuV.title"),
        "goto_split:right": ("Focus Split: Right", "upj-mc-L7X.title"),
        "goto_split:up": ("Focus Split: Up", "0yU-hC-8xF.title"),
        "goto_split:down": ("Focus Split: Down", "QDz-d9-CBr.title"),
        "close_surface": ("Close Terminal", "DVo-aG-piG.title"),
        "close_tab:this": ("Close Tab", "Obb-Mk-j8J.title"),
        "close_window": ("Close Window", "W5w-UZ-crk.title"),
    ]

    private var terminalOptions: [CommandOption] {
        var shownMenuActions = Set<String>()
        return ghosttyConfig.commandPaletteEntries.filter(\.isSupported).compactMap { command in
            var title = command.title
            var searchTerms = [command.sourceTitle]
            if let menu = Self.menuCommands[command.action], command.sourceTitle == menu.source {
                guard shownMenuActions.insert(command.action).inserted else { return nil }
                title = Bundle.main.localizedString(forKey: menu.key, value: title, table: "MainMenu")
                if let chinese = simplifiedChinese?.localizedString(forKey: menu.key, value: nil, table: "MainMenu") {
                    searchTerms.append(chinese)
                }
                switch command.actionKey {
                case "prompt_surface_title", "prompt_tab_title": searchTerms.append("改名")
                case "goto_split": searchTerms.append("聚焦分屏")
                default: break
                }
            }
            return CommandOption(
                title: title,
                description: command.description,
                symbols: ghosttyConfig.keyboardShortcut(for: command.action)?.keyList,
                searchTerms: searchTerms
            ) {
                onAction(command.action)
            }
        }
    }

    private var quickConnectOptions: [CommandOption] {
        guard let controller = surfaceView.window?.windowController as? TerminalController else { return [] }
        return [CommandOption(
            title: String(localized: "Quick Connect…"),
            leadingIcon: "link",
            searchTerms: ["Quick Connect", "快速连接", "SSH"]
        ) { [weak controller, weak surfaceView] in
            controller?.showSSHConnections(returnFocusTo: surfaceView)
        }]
    }

    /// Commands for jumping to other terminal surfaces.
    private var jumpOptions: [CommandOption] {
        var seen: Set<UUID> = [surfaceView.id]
        typealias Target = (surface: Ghostty.SurfaceView, title: String, color: TerminalTabColor?)
        let targets = TerminalController.all.flatMap { controller -> [Target] in
            guard let window = controller.window else { return [] }
            let color = (window as? TerminalWindow)?.tabColor
            return controller.surfaceTree.compactMap { surface in
                guard seen.insert(surface.id).inserted else { return nil }
                let title = [surface.titleOverride, controller.titleOverride, surface.title, window.title]
                    .compactMap { $0 }.first { !$0.isEmpty } ?? String(localized: "Untitled")
                return (surface, title, color)
            }
        }
        let counts = Dictionary(grouping: targets, by: \.title).mapValues(\.count)
        var occurrences: [String: Int] = [:]
        return targets.map { surface, title, color in
            let displayTitle: String
            if counts[title, default: 0] > 1 {
                occurrences[title, default: 0] += 1
                displayTitle = String(localized: "\(title) (Pane \(occurrences[title, default: 0]))")
            } else {
                displayTitle = title
            }
            let pwd = surface.pwd?.abbreviatedPath
            return CommandOption(
                title: String(localized: "Focus: \(displayTitle)"),
                subtitle: pwd.flatMap { displayTitle.contains($0) ? nil : $0 },
                leadingIcon: "rectangle.on.rectangle",
                leadingColor: color?.displayColor.map { Color($0) },
                sortKey: ObjectIdentifier(surface),
                searchTerms: ["Focus: \(displayTitle)", "聚焦：\(displayTitle)"]
            ) {
                NotificationCenter.default.post(name: Ghostty.Notification.ghosttyPresentTerminal, object: surface)
            }
        }
    }

}

/// This is done to ensure that the given view is in the responder chain.
private struct ResponderChainInjector: NSViewRepresentable {
    let responder: NSResponder

    func makeNSView(context: Context) -> NSView {
        let dummy = NSView()
        DispatchQueue.main.async {
            dummy.nextResponder = responder
        }
        return dummy
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
