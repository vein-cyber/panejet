import Foundation
import GhosttyKit

struct NativeSetting: Identifiable {
    struct Choice: Identifiable {
        let id: String
        let title: String

        init(_ id: String, _ title: String) {
            self.id = id
            self.title = title
        }
    }

    enum Format {
        case float, double, unsigned, padding, toggle, automaticToggle, choice, color, terminalColor, theme
        case text, literal, mixed, file, directory
    }

    let id: String
    let title: String
    private let format: Format
    let help: String?
    let choices: [Choice]

    init(
        _ id: String, _ title: String,
        format: Format = .choice, help: String? = nil, choices: [Choice] = []
    ) {
        self.id = id
        self.title = title
        self.format = format
        self.help = help
        switch format {
        case .toggle: self.choices = Self.onOff
        case .automaticToggle: self.choices = [Self.automatic] + Self.onOff
        default: self.choices = choices
        }
    }

    var defaultValue: String { Self.defaults[id, default: ""] }
    var isTheme: Bool { format == .theme }
    var isToggle: Bool { format == .toggle }
    var isColor: Bool { format == .color || format == .terminalColor }
    var allowsCustomChoice: Bool { format == .mixed }
    var isPath: Bool { format == .file || format == .directory }
    var isDirectory: Bool { format == .directory }

    struct NumericAdjustment {
        let range: ClosedRange<Double>
        let step: Double
        let unit: String

        init(_ range: ClosedRange<Double>, step: Double, unit: String = "") {
            self.range = range
            self.step = step
            self.unit = unit
        }

        func adjusted(_ value: String, fallback: String, increasing: Bool) -> String {
            let locale = Locale(identifier: "en_US_POSIX")
            let current = Double(value).flatMap { $0.isFinite ? $0 : nil } ?? Double(fallback) ?? range.lowerBound
            let direction = increasing ? step : -step
            let proposed = min(max(current + direction, range.lowerBound), range.upperBound)
            let next = increasing ? max(current, proposed) : min(current, proposed)
            if next == current {
                return Double(value) == current ? value : String(describing: current)
            }
            if next > range.lowerBound, next < range.upperBound,
               let decimal = Decimal(string: Double(value) == current ? value : fallback, locale: locale),
               let increment = Decimal(string: String(direction), locale: locale),
               decimal != .nan {
                return NSDecimalNumber(decimal: decimal + increment).stringValue
            }
            let text = String(describing: next)
            return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        }
    }

    var numericAdjustment: NumericAdjustment? {
        switch id {
        case "font-size": .init(0.5...Double(Float.greatestFiniteMagnitude), step: 0.5, unit: "pt")
        case "background-opacity", "cursor-opacity", "faint-opacity", "bell-audio-volume": .init(0...1, step: 0.01)
        case "unfocused-split-opacity": .init(0.15...1, step: 0.01)
        case "font-thicken-strength": .init(0...255, step: 1)
        case "minimum-contrast": .init(1...21, step: 0.1)
        case "quick-terminal-animation-duration": .init(0...Double.greatestFiniteMagnitude, step: 0.05, unit: "s")
        case "background-image-opacity": .init(0...Double(Float.greatestFiniteMagnitude), step: 0.05)
        case "abnormal-command-exit-runtime", "click-repeat-interval": .init(0...Double(UInt32.max), step: 1, unit: "ms")
        case "window-width", "window-height": .init(0...Double(UInt32.max), step: 1)
        default: nil
        }
    }

    var prefersSlider: Bool {
        ["background-opacity", "cursor-opacity", "faint-opacity", "unfocused-split-opacity", "bell-audio-volume"].contains(id)
    }

    func matches(_ query: String) -> Bool {
        [id, id.replacingOccurrences(of: "-", with: " "), title, help ?? "", Self.activationHint(for: id) ?? ""]
            .contains { $0.localizedStandardContains(query) }
    }

    static func activationHint(for key: String) -> String? {
        switch key {
        case "background-opacity", "initial-window":
            String(localized: "Takes effect after restarting PaneJet.")
        case "quick-terminal-position":
            String(localized: "If you have already opened the quick terminal, restart PaneJet.")
        case "macos-titlebar-style", "macos-window-buttons", "maximize", "fullscreen",
             "window-width", "window-height", "window-position-x", "window-position-y":
            String(localized: "Applies to new windows after saving.")
        case "command", "env", "input", "font-codepoint-map", "grapheme-width-method",
             "scrollback-limit-bytes", "scrollback-limit-lines", "window-padding-x", "window-padding-y", "window-vsync":
            String(localized: "Applies to new terminals after saving.")
        default:
            nil
        }
    }

    func normalized(_ input: String) -> String {
        let value = format == .literal ? input : input.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return defaultValue }

        switch format {
        case .float:
            return Float(value).map { Self.decimal($0) } ?? value
        case .double:
            return Double(value).map { Self.decimal($0) } ?? value
        case .unsigned:
            return UInt32(value).map { String($0) } ?? value
        case .color, .terminalColor:
            let hex = value.hasPrefix("#") ? String(value.dropFirst()) : value
            if hex.count == 6, UInt32(hex, radix: 16) != nil { return "#\(hex.lowercased())" }
        case .padding:
            let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            let numbers = parts.compactMap { UInt32($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.count == parts.count, let first = numbers.first else { return value }
            if numbers.count == 1 { return String(first) }
            if numbers.count == 2 { return first == numbers[1] ? String(first) : "\(first),\(numbers[1])" }
        case .toggle, .automaticToggle:
            if ["1", "t", "T"].contains(value) { return "true" }
            if ["0", "f", "F"].contains(value) { return "false" }
        case .choice:
            // Legacy files keep their value and still load through Ghostty. If
            // the setting is edited, the corresponding appearance is Transparent.
            if id == "macos-titlebar-style" && value == "tabs" { return "transparent" }
            if id == "copy-on-select" && value == "true" { return "primary" }
            if id == "copy-on-select" && value == "false" { return "none" }
        case .theme, .text, .literal, .mixed, .file, .directory:
            break
        }
        return value
    }

    private static func decimal(_ value: some BinaryFloatingPoint) -> String {
        let text = String(describing: value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    private static let automatic = Choice("", String(localized: "Automatic"))
    private static let onOff = [Choice("true", String(localized: "On")), Choice("false", String(localized: "Off"))]
    private static let clipboardAccess = [
        Choice("allow", String(localized: "Allow")),
        Choice("ask", String(localized: "Ask")),
        Choice("deny", String(localized: "Deny")),
    ]

    static let defaults: [String: String] = {
        guard let config = ghostty_config_new() else { return [:] }
        defer { ghostty_config_free(config) }
        let text = Ghostty.AllocatedString(ghostty_config_format(config)).string
        return text.split(separator: "\n").reduce(into: [:]) { values, line in
            guard let delimiter = line.range(of: " = ") else { return }
            values[String(line[..<delimiter.lowerBound])] = String(line[delimiter.upperBound...])
        }
    }()

    static let all: [Self] = [
        .init("initial-window", String(localized: "Open a Window on Launch"), format: .toggle),
        .init("quit-after-last-window-closed", String(localized: "Quit After Closing the Last Window"),
              format: .toggle),
        .init("cursor-style", String(localized: "Cursor Style"), choices: [
            .init("block", String(localized: "Block")),
            .init("bar", String(localized: "Bar")),
            .init("underline", String(localized: "Underline")),
            .init("block_hollow", String(localized: "Hollow Block")),
        ]),
        .init("cursor-style-blink", String(localized: "Blink Cursor"), format: .automaticToggle,
              help: String(localized: "In Automatic mode, the cursor blinks by default and terminal apps can control it.")),
        .init("cursor-opacity", String(localized: "Cursor Opacity"), format: .double,
              help: String(localized: "Enter a value from 0 to 1.")),
        .init("cursor-click-to-move", String(localized: "Option-Click to Move the Cursor"), format: .toggle),
        .init("shell-integration", String(localized: "Shell Integration"), choices: [
            .init("detect", String(localized: "Automatic")), .init("none", String(localized: "Off")),
            .init("bash", "Bash"), .init("elvish", "Elvish"), .init("fish", "fish"),
            .init("nushell", "Nushell"), .init("zsh", "Zsh"),
        ]),
        .init("clipboard-read", String(localized: "Clipboard Read Access"), choices: clipboardAccess),
        .init("clipboard-write", String(localized: "Clipboard Write Access"), choices: clipboardAccess),
        .init("clipboard-paste-protection", String(localized: "Paste Protection"), format: .toggle),
        .init("clipboard-trim-trailing-spaces", String(localized: "Trim Trailing Spaces When Copying"), format: .toggle),
        .init("copy-on-select", String(localized: "Copy on Selection"), choices: [
            .init("none", String(localized: "Off")),
            .init("primary", String(localized: "Ghostty Selection")),
            .init("clipboard", String(localized: "System Clipboard")),
            .init("both", String(localized: "Both")),
        ]),
        .init("window-padding-x", String(localized: "Horizontal Padding"), format: .padding,
              help: String(localized: "Enter one value or two separated by a comma, in points.")),
        .init("window-padding-y", String(localized: "Vertical Padding"), format: .padding,
              help: String(localized: "Enter one value or two separated by a comma, in points.")),
        .init("window-inherit-font-size", String(localized: "Inherit Font Size"), format: .toggle),
        .init("window-inherit-working-directory", String(localized: "Inherit Working Directory"), format: .toggle),
        .init("maximize", String(localized: "Maximize New Windows"), format: .toggle),
        .init("window-step-resize", String(localized: "Resize in Character Cells"), format: .toggle),
        .init("window-save-state", String(localized: "Restore Windows at Launch"), choices: [
            .init("default", String(localized: "System")), .init("never", String(localized: "Never")),
            .init("always", String(localized: "Always")),
        ]),
        .init("window-new-tab-position", String(localized: "New Tab Position"), choices: [
            .init("current", String(localized: "After the Current Tab")), .init("end", String(localized: "At the End")),
        ]),
        .init("window-close-tab-focus", String(localized: "Tab to Focus After Closing"), choices: [
            .init("left", String(localized: "Left Tab")), .init("right", String(localized: "Right Tab")),
        ]),
        .init("theme", String(localized: "Theme"), format: .theme,
              help: String(localized: "Choose a built-in theme or enter a theme name or path.")),
        .init("background", String(localized: "Background Color"), format: .color),
        .init("foreground", String(localized: "Text Color"), format: .color),
        .init("background-opacity", String(localized: "Background Opacity"), format: .double,
              help: String(localized: "Enter a value from 0 to 1.")),
        .init("background-opacity-cells", String(localized: "Apply Opacity to Colored Cells"), format: .toggle),
        .init("font-style", String(localized: "Regular Font Style")),
        .init("font-style-bold", String(localized: "Bold Font Style")),
        .init("font-style-italic", String(localized: "Italic Font Style")),
        .init("font-style-bold-italic", String(localized: "Bold Italic Font Style")),
        .init("font-size", String(localized: "Font Size"), format: .float,
              help: String(localized: "In points. Decimal values such as 13.5 are supported.")),
        .init("font-thicken", String(localized: "Thicken Font Strokes"), format: .toggle),
        .init("font-thicken-strength", String(localized: "Font Stroke Strength"), format: .unsigned,
              help: String(localized: "Enter a value from 0 to 255.")),
        .init("mouse-hide-while-typing", String(localized: "Hide Pointer While Typing"), format: .toggle),
        .init("focus-follows-mouse", String(localized: "Focus Follows Pointer"), format: .toggle),
        .init("mouse-reporting", String(localized: "Allow Mouse Reporting"), format: .toggle),
        .init("right-click-action", String(localized: "Right-Click Action"), choices: [
            .init("context-menu", String(localized: "Show Context Menu")), .init("copy", String(localized: "Copy")),
            .init("paste", String(localized: "Paste")), .init("copy-or-paste", String(localized: "Copy or Paste")),
            .init("ignore", String(localized: "Ignore")),
        ]),
        .init("macos-titlebar-style", String(localized: "Title Bar Style"), choices: [
            .init("native", String(localized: "System")),
            .init("transparent", String(localized: "Transparent")),
            .init("hidden", String(localized: "Hidden")),
        ]),
        .init("macos-window-shadow", String(localized: "Window Shadow"), format: .toggle),
        .init("macos-window-buttons", String(localized: "Window Buttons"), choices: [
            .init("visible", String(localized: "Visible")), .init("hidden", String(localized: "Hidden")),
        ]),
        .init("macos-auto-secure-input", String(localized: "Automatic Secure Input"), format: .toggle),
        .init("macos-secure-input-indication", String(localized: "Show Secure Input Indicator"), format: .toggle),
        .init("title", String(localized: "Fixed Window Title")),
        .init("desktop-notifications", String(localized: "Desktop Notifications"), format: .toggle),
        .init("wait-after-command", String(localized: "Wait After the Command Exits"), format: .toggle),
        .init("quick-terminal-autohide", String(localized: "Automatically Hide the Quick Terminal"), format: .toggle),
        .init("quick-terminal-animation-duration", String(localized: "Quick Terminal Animation Duration"), format: .double),
        .init("quick-terminal-position", String(localized: "Quick Terminal Position"), choices: [
            .init("top", String(localized: "Top")),
            .init("bottom", String(localized: "Bottom")),
            .init("left", String(localized: "Left")),
            .init("right", String(localized: "Right")),
            .init("center", String(localized: "Center")),
        ]),
        .init("quick-terminal-screen", String(localized: "Quick Terminal Screen"), choices: [
            .init("main", String(localized: "Main Display")),
            .init("mouse", String(localized: "Display with Pointer")),
            .init("macos-menu-bar", String(localized: "Display with Menu Bar")),
        ]),
        .init("title-report", String(localized: "Allow Terminal Title Queries"), format: .toggle),
        .init("progress-style", String(localized: "Show Terminal Progress"), format: .toggle),
        .init("vt-window-resize-allowed", String(localized: "Allow Terminal Apps to Resize the Window"), format: .toggle),
        .init("notify-on-command-finish", String(localized: "Notify When Commands Finish"), choices: [
            .init("never", String(localized: "Never")),
            .init("unfocused", String(localized: "When Unfocused")),
            .init("always", String(localized: "Always")),
        ]),
        .init("clipboard-paste-bracketed-safe", String(localized: "Trust Bracketed Paste"), format: .toggle),
        .init("window-title-font-family", String(localized: "Window Title Font")),
        .init("tab-inherit-working-directory", String(localized: "Tabs Inherit Working Directory"), format: .toggle),
        .init("split-inherit-working-directory", String(localized: "Splits Inherit Working Directory"), format: .toggle),
        .init("window-theme", String(localized: "Window Appearance"),
              help: String(localized: "Automatic follows the terminal background. System follows macOS. Transparent title bars and title-bar tabs follow the terminal theme."), choices: [
            .init("auto", String(localized: "Automatic")),
            .init("system", String(localized: "System")),
            .init("light", String(localized: "Light")),
            .init("dark", String(localized: "Dark")),
        ]),
        .init("window-decoration", String(localized: "Window Decorations"), choices: [
            .init("auto", String(localized: "Automatic")),
            .init("none", String(localized: "Off")),
        ]),
        .init("window-padding-balance", String(localized: "Balance Window Padding"), choices: [
            .init("false", String(localized: "Off")),
            .init("true", String(localized: "On")),
            .init("equal", String(localized: "Equal")),
        ]),
        .init("window-width", String(localized: "Initial Width in Columns"), format: .unsigned),
        .init("window-height", String(localized: "Initial Height in Rows"), format: .unsigned),
        .init("resize-overlay", String(localized: "Show Size While Resizing"), choices: [
            .init("after-first", String(localized: "After the First Resize")),
            .init("always", String(localized: "Always")),
            .init("never", String(localized: "Never")),
        ]),
        .init("scrollbar", String(localized: "Scroll Bar"), choices: [
            .init("system", String(localized: "System")),
            .init("never", String(localized: "Never")),
        ]),
        .init("unfocused-split-opacity", String(localized: "Inactive Split Opacity"), format: .double),
        .init("faint-opacity", String(localized: "Faint Text Opacity"), format: .double),
        .init("minimum-contrast", String(localized: "Minimum Contrast"), format: .double),
        .init("palette-generate", String(localized: "Generate Missing Palette Colors"), format: .toggle),
        .init("palette-harmonious", String(localized: "Harmonious Palette"), format: .toggle),
        .init("selection-clear-on-typing", String(localized: "Clear Selection When Typing"), format: .toggle),
        .init("selection-clear-on-copy", String(localized: "Clear Selection When Copying"), format: .toggle),
        .init("selection-background", String(localized: "Selection Background"), format: .terminalColor),
        .init("selection-foreground", String(localized: "Selection Text Color"), format: .terminalColor),
        .init("cursor-color", String(localized: "Cursor Color"), format: .terminalColor),
        .init("cursor-text", String(localized: "Text Color Under Cursor"), format: .terminalColor),
        .init("mouse-shift-capture", String(localized: "Shift Key Mouse Capture"), choices: [
            .init("false", String(localized: "Off")),
            .init("true", String(localized: "On")),
            .init("never", String(localized: "Never")),
            .init("always", String(localized: "Always")),
        ]),
        .init("middle-click-action", String(localized: "Middle-Click Action"), choices: [
            .init("primary-paste", String(localized: "Paste Selection")),
            .init("clipboard-paste", String(localized: "Paste")),
            .init("ignore", String(localized: "Ignore")),
        ]),
        .init("macos-titlebar-proxy-icon", String(localized: "Window Title Proxy Icon"), choices: [
            .init("visible", String(localized: "Visible")),
            .init("hidden", String(localized: "Hidden")),
        ]),
    ] + NativeSettingsCatalog.groups.flatMap(\.settings)
}
