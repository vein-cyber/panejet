import AppKit
import Combine
import SwiftUI

struct FileBrowserAppearance {
    let background: NSColor
    let colorScheme: ColorScheme

    var text: Color { colorScheme == .light ? Color(white: 0.10) : Color(white: 0.95) }
    var secondaryText: Color { colorScheme == .light ? Color(white: 0.30) : Color(white: 0.75) }
    var selection: Color { text.opacity(colorScheme == .light ? 0.12 : 0.16) }
    var border: Color { text.opacity(0.18) }

    static var windowGlassAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    init(color: Color, opacity: Double, usesWindowGlass: Bool, forceOpaque: Bool) {
        let color = NSColor(color)
        colorScheme = color.isLightColor ? .light : .dark
        // Glass is already painted once by TerminalViewContainer. Adding a
        // second tint here would make the sidebar darker/more opaque.
        if usesWindowGlass && !forceOpaque {
            background = .clear
        } else {
            let alpha = forceOpaque ? 1 : (opacity.isFinite ? min(max(opacity, 0), 1) : 1)
            background = color.withAlphaComponent(alpha)
        }
    }
}

private struct TerminalSidebarAppearanceKey: EnvironmentKey {
    static let defaultValue: FileBrowserAppearance? = nil
}

extension EnvironmentValues {
    var terminalSidebarAppearance: FileBrowserAppearance? {
        get { self[TerminalSidebarAppearanceKey.self] }
        set { self[TerminalSidebarAppearanceKey.self] = newValue }
    }
}

/// Apply the same colors to both sidebars while leaving the terminal's own rendering intact.
struct TerminalSidebarStyle: ViewModifier {
    @Environment(\.terminalSidebarAppearance) private var appearance

    func body(content: Content) -> some View {
        if let appearance {
            content
                .background(Color(nsColor: appearance.background))
                .foregroundStyle(appearance.text)
                .environment(\.colorScheme, appearance.colorScheme)
        } else {
            content
        }
    }
}

/// Observes the focused terminal's colors on theme reload and OSC background changes.
struct TerminalSidebarSurfaceAppearance: ViewModifier {
    var surface: Ghostty.SurfaceView?
    var forceOpaque: Bool
    var fallback: FileBrowserAppearance
    @State private var revision = 0

    private var appearance: FileBrowserAppearance {
        // Read the invalidation state even when SwiftUI evaluates the same surface reference.
        _ = revision
        guard let surface else { return fallback }
        let config = surface.derivedConfig
        return FileBrowserAppearance(
            color: surface.backgroundColor ?? config.backgroundColor,
            opacity: config.backgroundOpacity,
            usesWindowGlass: config.backgroundBlur.isGlassStyle && FileBrowserAppearance.windowGlassAvailable,
            forceOpaque: forceOpaque || surface.window?.styleMask.contains(.fullScreen) == true)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.terminalSidebarAppearance, appearance)
            .onReceive(surface?.objectWillChange.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) {
                revision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) {
                if ($0.object as? NSWindow) === surface?.window { revision &+= 1 }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) {
                if ($0.object as? NSWindow) === surface?.window { revision &+= 1 }
            }
    }
}
