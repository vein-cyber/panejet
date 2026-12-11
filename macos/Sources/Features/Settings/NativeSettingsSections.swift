import Foundation

struct NativeSettingsSection: Identifiable {
    enum Category: String, CaseIterable, Identifiable {
        case appearance, window, terminal, shortcuts, files, application

        var id: Self { self }

        var artwork: String {
            switch self {
            case .appearance: "settings-colors"
            case .files: "folder"
            default: "settings-\(rawValue)"
            }
        }

        var title: String {
            switch self {
            case .appearance: String(localized: "Appearance")
            case .window: String(localized: "Windows & Tabs")
            case .terminal: String(localized: "Terminal")
            case .shortcuts: String(localized: "Shortcuts")
            case .files: String(localized: "File Management")
            case .application: String(localized: "Application")
            }
        }
    }

    struct Repeated: Identifiable {
        let id: String
        let title: String
        let example: String
    }

    let category: Category
    let title: String
    let keys: [String]
    let repeated: [Repeated]
    let note: String?
    var id: String { "\(category.rawValue)/\(keys.first ?? repeated.first?.id ?? title)" }

    init(_ category: Category, _ title: String, _ keys: String = "", note: String? = nil, repeated: [Repeated] = []) {
        self.category = category
        self.title = title
        self.keys = keys.split(separator: " ").map(String.init)
        self.repeated = repeated
        self.note = note
    }

    static let all: [Self] = [
        .init(.window, String(localized: "Opening and Closing Windows"),
              "initial-window window-save-state maximize quit-after-last-window-closed"),
        .init(.window, String(localized: "Quick Terminal"),
              "quick-terminal-position quick-terminal-screen quick-terminal-autohide quick-terminal-animation-duration"),
        .init(.terminal, String(localized: "Shell Integration"), "shell-integration wait-after-command"),
        .init(.terminal, String(localized: "Command Notifications"), "desktop-notifications notify-on-command-finish"),
        .init(.terminal, String(localized: "Display"), "progress-style"),
        .init(.terminal, String(localized: "Protocol & Compatibility"), "title-report vt-window-resize-allowed"),
        .init(.terminal, String(localized: "Clipboard Access"), "clipboard-read clipboard-write"),
        .init(.terminal, String(localized: "Copy and Paste"),
              "copy-on-select clipboard-trim-trailing-spaces clipboard-paste-protection clipboard-paste-bracketed-safe selection-clear-on-copy"),
        .init(.window, String(localized: "Tabs and Splits"),
              "window-new-tab-position window-close-tab-focus window-inherit-working-directory " +
              "tab-inherit-working-directory split-inherit-working-directory window-inherit-font-size unfocused-split-opacity"),
        .init(.window, String(localized: "Title Bar"),
              "macos-titlebar-style title macos-titlebar-proxy-icon macos-window-shadow macos-window-buttons window-title-font-family"),
        .init(.window, String(localized: "Layout"),
              "window-decoration window-padding-x window-padding-y window-padding-balance scrollbar"),
        .init(.window, String(localized: "Sizing & Resizing"), "window-width window-height window-step-resize resize-overlay",
              note: String(localized: "Set both the initial width and height to choose a window size in terminal cells.")),
        .init(.appearance, String(localized: "Theme"), "theme background-opacity background-opacity-cells " +
              "faint-opacity minimum-contrast"),
        .init(.appearance, String(localized: "Fonts"), "font-size font-thicken font-thicken-strength", repeated: [
            .init(id: "font-feature", title: String(localized: "Font Features"), example: "-liga"),
        ]),
        .init(.appearance, String(localized: "Font Families"),
              note: String(localized: "Ghostty includes JetBrains Mono Nerd Font. Additional families are tried in the order shown."), repeated: [
            .init(id: "font-family", title: String(localized: "Regular Font Family"), example: "JetBrains Mono"),
            .init(id: "font-family-bold", title: String(localized: "Bold Font Family"), example: "JetBrains Mono"),
            .init(id: "font-family-italic", title: String(localized: "Italic Font Family"), example: "JetBrains Mono"),
            .init(id: "font-family-bold-italic", title: String(localized: "Bold Italic Font Family"), example: "JetBrains Mono"),
        ]),
        .init(.appearance, String(localized: "Window Appearance"), "window-theme"),
        .init(.appearance, String(localized: "Font Styles"), "font-style font-style-bold font-style-italic font-style-bold-italic",
              note: String(localized: "Enter a style name such as Heavy, or enter false to disable that style.")),
        .init(.appearance, String(localized: "Font Variations"), repeated: [
            .init(id: "font-variation", title: String(localized: "Regular Font Variation"), example: "wght=500"),
            .init(id: "font-variation-bold", title: String(localized: "Bold Font Variation"), example: "wght=700"),
            .init(id: "font-variation-italic", title: String(localized: "Italic Font Variation"), example: "wght=500"),
            .init(id: "font-variation-bold-italic", title: String(localized: "Bold Italic Font Variation"), example: "wght=700"),
        ]),
        .init(.appearance, String(localized: "Base Colors"),
              "background foreground selection-background selection-foreground",
              note: String(localized: "Colors set here override the corresponding colors in the selected theme.")),
        .init(.appearance, String(localized: "Cursor"), "cursor-color cursor-text cursor-opacity cursor-style cursor-style-blink"),
        .init(.appearance, String(localized: "Color Palette"), "palette-generate palette-harmonious", repeated: [
            .init(id: "palette", title: String(localized: "Palette Overrides"), example: "4=#80a0ff"),
        ]),
        .init(.terminal, String(localized: "Pointer and Focus"),
              "cursor-click-to-move mouse-hide-while-typing focus-follows-mouse selection-clear-on-typing"),
        .init(.terminal, String(localized: "Mouse Buttons"),
              "mouse-reporting mouse-shift-capture right-click-action middle-click-action"),
        .init(.terminal, String(localized: "Secure Input"), "macos-auto-secure-input macos-secure-input-indication"),
    ] + NativeSettingsCatalog.groups.map(\.section)

    private static let settings = Dictionary(uniqueKeysWithValues: NativeSetting.all.map { ($0.id, $0) })

    var settings: [NativeSetting] { keys.compactMap { Self.settings[$0] } }

    private static let commonKeys: Set<String> = [
        "theme", "window-theme", "background-opacity", "font-size", "font-family", "cursor-style",
        "initial-window", "window-save-state", "maximize", "window-new-tab-position", "macos-titlebar-style",
        "window-inherit-working-directory", "tab-inherit-working-directory", "split-inherit-working-directory",
        "confirm-close-surface", "command", "working-directory", "shell-integration", "scrollback-limit-lines",
        "copy-on-select", "clipboard-trim-trailing-spaces", "clipboard-paste-protection", "auto-update",
    ]

    struct Rows {
        let settings: [NativeSetting]
        let repeated: [Repeated]

        var ids: [String] { settings.map(\.id) + repeated.map(\.id) }
        var isEmpty: Bool { settings.isEmpty && repeated.isEmpty }
    }

    func matching(_ query: String) -> Rows {
        if query.isEmpty || [category.title, title, note ?? ""].contains(where: { $0.localizedStandardContains(query) }) {
            return Rows(settings: settings, repeated: repeated)
        }
        return Rows(settings: settings.filter { $0.matches(query) }, repeated: repeated.filter { field in
            [field.id, field.id.replacingOccurrences(of: "-", with: " "), field.title,
             NativeSetting.activationHint(for: field.id) ?? ""].contains { $0.localizedStandardContains(query) }
        })
    }

    static func isCommon(_ id: String) -> Bool { commonKeys.contains(id) }

    static func results(
        for category: Category, query: String, showsAdvanced: Bool
    ) -> (visible: [(section: Self, rows: Rows)], hidden: [String]) {
        var visible: [(section: Self, rows: Rows)] = []
        var hidden: [String] = []
        for section in all where !query.isEmpty || section.category == category {
            let matches = section.matching(query)
            let rows = showsAdvanced ? matches : Rows(settings: matches.settings.filter { isCommon($0.id) },
                                                     repeated: matches.repeated.filter { isCommon($0.id) })
            if !rows.isEmpty { visible.append((section, rows)) }
            if !query.isEmpty && !showsAdvanced { hidden += matches.ids.filter { !isCommon($0) } }
        }
        return (visible, hidden)
    }
}
