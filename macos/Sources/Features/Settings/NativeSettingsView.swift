import AppKit
import Combine
import GhosttyKit
import SwiftUI

final class SettingsController: NSWindowController {
    static let shared = SettingsController()

    private let model = NativeSettingsModel()
    private var appearanceObservation: AnyCancellable?

    private init() {
        let display = NSScreen.main?.visibleFrame.size ?? NSSize(width: 920, height: 780)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: min(900, display.width), height: min(760, display.height - 20)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        super.init(window: window)

        window.contentView = NSHostingView(rootView: NativeSettingsView(model: model))
        window.contentMinSize = NSSize(width: 760, height: 520)
        window.title = String(localized: "PaneJet Settings")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.center()
        window.setFrameAutosaveName("GhosttyCNSettingsWindow")
        appearanceObservation = model.$appearance.sink { [weak window] appearance in
            window?.appearance = NSAppearance(named: appearance.scheme == .dark ? .darkAqua : .aqua)
            window?.backgroundColor = NSColor(appearance.background)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(for ghostty: Ghostty.App) {
        model.open(for: ghostty)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

final class NativeSettingsModel: ObservableObject {
    struct ActiveShortcut {
        private static let commonActions: Set<String> = [
            "new_window", "new_tab", "close_surface", "close_tab", "close_window",
            "previous_tab", "next_tab", "toggle_fullscreen", "toggle_quick_terminal", "toggle_command_palette",
            "new_split", "copy_to_clipboard", "paste_from_clipboard", "start_search",
            "increase_font_size", "decrease_font_size", "reset_font_size",
        ]

        enum Group: CaseIterable {
            case global, window, application, tabsAndSplits, terminal, other

            var title: String {
                switch self {
                case .global: String(localized: "Global Shortcuts")
                case .window: String(localized: "Window")
                case .tabsAndSplits: String(localized: "Tabs and Splits")
                case .application: String(localized: "Application")
                case .terminal: String(localized: "Terminal")
                case .other: String(localized: "Other Shortcuts")
                }
            }
        }

        var entries: [String]
        var disabled = false
        var label: String { entries.joined(separator: "\n") }

        var identity: String {
            var keys = trigger[...]
            var table = ""
            if let slash = keys.firstIndex(of: "/"), slash != keys.startIndex,
               !keys[..<slash].contains(where: { $0 == "+" || $0 == ">" }) {
                table = String(keys[...slash])
                keys = keys[keys.index(after: slash)...]
            }
            let flags = ["global:", "all:", "unconsumed:", "performable:"]
            while let flag = flags.first(where: { keys.hasPrefix($0) }) { keys = keys.dropFirst(flag.count) }
            return table + keys
        }

        var trigger: String {
            guard let first = entries.first, let equals = Self.delimiter(in: first) else { return label }
            return String(first[..<equals])
        }

        var actions: [String] {
            entries.compactMap { entry in
                Self.delimiter(in: entry).map { String(entry[entry.index(after: $0)...]) }
            }
        }

        var group: Group {
            let flags = trigger.components(separatedBy: ":").dropLast()
            if flags.contains("global") { return .global }
            guard let action = actions.first?.split(separator: ":").first else { return .other }
            let words = action.split(separator: "_")
            if words.contains("tab") || words.contains("split") { return .tabsAndSplits }
            if action.contains("window") || action == "close_surface" || action == "toggle_fullscreen" { return .window }
            if ["quit", "open_config", "reload_config", "toggle_command_palette", "toggle_quick_terminal"].contains(action) {
                return .application
            }
            if ["clipboard", "font_size", "scroll", "screen", "selection", "search", "prompt"].contains(where: action.contains) {
                return .terminal
            }
            return .other
        }

        var isCommon: Bool {
            guard actions.count == 1, !trigger.contains(">"), let action = actions.first?.split(separator: ":").first else {
                return false
            }
            return Self.commonActions.contains(String(action))
        }

        var displayTrigger: String {
            let flags = ["global:", "all:", "unconsumed:", "performable:"]
            var key = trigger[...]
            while let prefix = flags.first(where: { key.hasPrefix($0) }) { key = key.dropFirst(prefix.count) }
            return key.split(separator: ">").map { chord in
                let parts = chord.split(separator: "+", omittingEmptySubsequences: false)
                let modifiers = [("ctrl", "⌃"), ("alt", "⌥"), ("shift", "⇧"), ("super", "⌘")]
                let namedKeys = ["arrow_left": "←", "arrow_right": "→", "arrow_up": "↑", "arrow_down": "↓",
                                 "enter": "↵", "escape": "Esc", "backspace": "⌫", "tab": "⇥", "space": "␣",
                                 "copy": String(localized: "Dedicated Copy Key"),
                                 "paste": String(localized: "Dedicated Paste Key")]
                let other = parts.last.map(String.init) ?? ""
                let functionKey = other.first == "f" && Int(other.dropFirst()) != nil
                let key = chord == "+" || chord.hasSuffix("++") ? "+" :
                    namedKeys[other] ?? (other.count == 1 || functionKey ? other.uppercased() : other)
                let activeModifiers = parts.dropLast().filter { !$0.isEmpty }
                let otherPrefixes = activeModifiers.filter { part in !modifiers.contains { $0.0 == part } }
                let symbols = modifiers.filter { activeModifiers.contains(Substring($0.0)) }.map(\.1).joined()
                return otherPrefixes.map { "\($0)+" }.joined() + symbols + key
            }.joined(separator: "  ›  ")
        }

        var displayActions: [String] {
            actions.map { NativeShortcutAction.title(for: $0) }
        }

        func matches(_ text: String) -> Bool {
            ([label, trigger.replacingOccurrences(of: "super+", with: "cmd+"), displayTrigger, group.title] + displayActions +
                (disabled ? [String(localized: "Shortcut Disabled")] : []))
                .contains { $0.localizedStandardContains(text) }
        }

        private static func delimiter(in entry: String) -> String.Index? {
            entry.indices.first { index in
                guard entry[index] == "=" else { return false }
                let next = entry.index(after: index)
                return next == entry.endIndex || !["+", "="].contains(entry[next])
            }
        }
    }

    @Published private(set) var snapshot: NativeSettingsConfig?
    @Published private var draft: [String: String] = [:]
    @Published private(set) var error: String?
    @Published private(set) var saved = false
    @Published private(set) var appearance = NativeSettingsAppearance()
    @Published private(set) var themePreview: NativeSettingsAppearance?
    @Published private var themePreviewScheme: ColorScheme?
    @Published private(set) var activeShortcuts: [ActiveShortcut] = []
    @Published private(set) var disabledShortcuts: [ActiveShortcut] = []
    @Published private var repeated: [String: [NativeSettingsConfig.Entry]] = [:]

    var shortcuts: [NativeSettingsConfig.Entry] {
        get { entries(for: "keybind") }
        set { setEntries(newValue, for: "keybind") }
    }

    func entries(for key: String) -> [NativeSettingsConfig.Entry] { repeated[key, default: []] }

    func setEntries(_ entries: [NativeSettingsConfig.Entry], for key: String) { repeated[key] = entries }

    private weak var ghostty: Ghostty.App?
    private var configurationObservation: AnyCancellable?
    private var effectiveConfig: Ghostty.Config?
    private var shortcutOverlay: [String] = []

    var hasChanges: Bool { !changes.isEmpty || !repeatableChanges.isEmpty }

    var displayedShortcuts: [ActiveShortcut] {
        let enabled = Set(activeShortcuts.map(\.identity))
        return (activeShortcuts + disabledShortcuts.filter { !enabled.contains($0.identity) })
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    private var repeatableChanges: [String: [NativeSettingsConfig.Entry]] {
        guard let snapshot else { return [:] }
        return repeated.reduce(into: [:]) { result, pair in
            let entries = pair.value.filter { $0.originalIndex != nil || !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
            if entries.map(\.value) != snapshot.repeatedValues[pair.key, default: []] {
                result[pair.key] = entries
            }
        }
    }

    private var changes: [String: String] {
        guard let snapshot else { return [:] }
        return NativeSetting.all.reduce(into: [:]) { changes, setting in
            guard let edited = draft[setting.id] else { return }
            let original = setting.normalized(snapshot.values[setting.id, default: ""])
            let value = setting.normalized(edited)
            if value != original { changes[setting.id] = value == setting.defaultValue ? "" : value }
        }
    }

    func value(for setting: NativeSetting) -> String {
        draft[setting.id] ?? setting.normalized(snapshot?.values[setting.id] ?? "")
    }

    func setValue(_ value: String, for setting: NativeSetting) {
        draft[setting.id] = value
        if setting.isTheme { themePreview = NativeSettingsPreview.themeAppearance(value, scheme: previewColorScheme) }
    }

    func localValue(_ key: String) -> String? { draft[key] ?? snapshot?.values[key] }

    var previewColorScheme: ColorScheme {
        if let themePreviewScheme { return themePreviewScheme }
        return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    func showThemePreview(for scheme: ColorScheme) {
        themePreviewScheme = scheme
        themePreview = NativeSettingsPreview.themeAppearance(localValue("theme") ?? "", scheme: scheme)
    }

    func selectPreviewTheme(_ name: String) {
        guard let setting = NativeSetting.all.first(where: \.isTheme) else { return }
        let value = NativeSettingsPreview.replacingTheme(value(for: setting), with: name, scheme: previewColorScheme)
        setValue(value, for: setting)
    }

    func isModified(_ setting: NativeSetting) -> Bool {
        setting.normalized(value(for: setting)) != setting.defaultValue
    }

    func reset(_ setting: NativeSetting) {
        setValue(setting.defaultValue, for: setting)
    }

    enum ShortcutError: LocalizedError {
        case empty
        case conflict

        var errorDescription: String? {
            switch self {
            case .empty: String(localized: "Enter a key combination and a Ghostty action.")
            case .conflict: String(localized: "These keys conflict with an existing shortcut. Choose another combination or disable that shortcut first.")
            }
        }
    }

    /// Stage a Ghostty keybind override against the current effective configuration.
    func changeShortcut(_ previous: ActiveShortcut?, trigger: String, actions: [String]) throws {
        let trigger = trigger.trimmingCharacters(in: .whitespaces)
        let actions = actions.map { $0.trimmingCharacters(in: .whitespaces) }
        guard !trigger.isEmpty, !actions.isEmpty, actions.allSatisfy({ !$0.isEmpty }),
              ActiveShortcut(entries: ["\(trigger)=ignore"]).trigger == trigger else { throw ShortcutError.empty }
        if let previous, !previous.disabled, trigger == previous.trigger, actions == ["unbind"] {
            try disableShortcut(previous)
            return
        }
        let replacement = ["\(trigger)=\(actions[0])"] + actions.dropFirst().map { "chain=\($0)" }
        if let previous, previous.disabled, replacement == previous.entries,
           let entryIndex = shortcuts.lastIndex(where: { $0.originalIndex == nil && $0.disabledBinding == previous.entries }),
           let ruleIndex = shortcutOverlay.lastIndex(of: shortcuts[entryIndex].value) {
            var remaining = shortcutOverlay
            remaining.remove(at: ruleIndex)
            let projected = try previewShortcuts(remaining)
            let existing = Set(activeShortcuts.map(\.label))
            if existing.isSubset(of: Set(projected.map(\.label))), projected.contains(where: { $0.label == previous.label }) {
                shortcutOverlay = remaining
                shortcuts.remove(at: entryIndex)
                disabledShortcuts.removeAll { $0.identity == previous.identity }
                activeShortcuts = projected
                return
            }
        }
        try stageShortcut(previous, replacement: replacement)
    }

    func disableShortcut(_ shortcut: ActiveShortcut) throws {
        try stageShortcut(shortcut, replacement: [], rememberDisabled: true)
    }

    private func stageShortcut(_ previous: ActiveShortcut?, replacement: [String], rememberDisabled: Bool = false) throws {
        guard snapshot != nil else { throw NativeSettingsConfig.EditError.validationUnavailable }
        var rules: [String] = []
        if let previous, !previous.disabled, ActiveShortcut(entries: replacement).trigger != previous.trigger {
            rules.append("\(previous.trigger)=unbind")
        }
        rules += replacement
        let projected = try previewShortcuts(shortcutOverlay + rules)
        let oldLabels = Set(activeShortcuts.map(\.label))
        let newLabels = Set(projected.map(\.label))
        let removed = oldLabels.subtracting(newLabels)
        let allowed = previous.map { Set([$0.label]) } ?? []
        guard removed.isSubset(of: allowed) else { throw ShortcutError.conflict }
        guard oldLabels != newLabels else { return }
        shortcutOverlay += rules
        shortcuts += rules.map { .init(originalIndex: nil, value: $0, disabledBinding: rememberDisabled ? previous?.entries : nil) }
        if let previous, rememberDisabled {
            disabledShortcuts.removeAll { $0.identity == previous.identity }
            disabledShortcuts.append(.init(entries: previous.entries, disabled: true))
        }
        activeShortcuts = projected
    }

    func open(for ghostty: Ghostty.App) {
        if self.ghostty !== ghostty {
            configurationObservation = ghostty.$config.sink { [weak self] config in
                self?.updateAppearanceAndShortcuts(config)
            }
        }
        self.ghostty = ghostty
        if !hasChanges { reload() }
    }

    private func updateAppearanceAndShortcuts(_ config: Ghostty.Config) {
        appearance = NativeSettingsAppearance(config)
        effectiveConfig = config
        if let theme = localValue("theme") {
            themePreview = NativeSettingsPreview.themeAppearance(theme, scheme: previewColorScheme)
        }
        activeShortcuts = (try? previewShortcuts(shortcutOverlay)) ?? Self.readShortcuts(config)
    }

    private func previewShortcuts(_ rules: [String]) throws -> [ActiveShortcut] {
        guard let effectiveConfig, let pointer = effectiveConfig.config else {
            throw NativeSettingsConfig.EditError.validationUnavailable
        }
        guard !rules.isEmpty else { return Self.readShortcuts(effectiveConfig) }
        guard rules.allSatisfy({ entry in
            entry.utf8.count + 10 < 4094 && !entry.utf8.contains { $0 == 0 || $0 == 10 || $0 == 13 }
        }) else { throw NativeSettingsConfig.EditError.invalidValue("keybind") }
        let preview = Ghostty.Config(clone: pointer)
        try NativeSettingsConfig.validateWithGhostty(rules.map { "keybind = \($0)" }.joined(separator: "\n"), config: preview)
        return Self.readShortcuts(preview)
    }

    private static func readShortcuts(_ config: Ghostty.Config) -> [ActiveShortcut] {
        guard let pointer = config.config else { return [] }
        let text = Ghostty.AllocatedString(ghostty_config_keybinds(pointer)).string
        let prefix = "keybind = "
        let groups = text.split(separator: "\n").reduce(into: [ActiveShortcut]()) { shortcuts, line in
            guard line.hasPrefix(prefix), line.count > prefix.count else { return }
            let entry = String(line.dropFirst(prefix.count))
            if entry.hasPrefix("chain="), !shortcuts.isEmpty {
                shortcuts[shortcuts.count - 1].entries.append(entry)
            } else {
                shortcuts.append(.init(entries: [entry]))
            }
        }
        return groups.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    func reload() {
        if hasChanges, let snapshot {
            do {
                try snapshot.assertUnchanged()
                error = nil
            } catch NativeSettingsConfig.EditError.changedOnDisk {
                error = String(localized: "The configuration changed on disk. Revert unsaved changes before reloading.")
            } catch {
                self.error = String(localized: "Could not read the configuration: \(error.localizedDescription)")
            }
            return
        }

        snapshot = nil
        draft = [:]
        repeated = [:]
        themePreview = nil
        shortcutOverlay = []
        activeShortcuts = effectiveConfig.map(Self.readShortcuts) ?? []
        disabledShortcuts = []
        saved = false
        guard let url = ghostty?.configFileURL else {
            error = String(localized: "The configuration path is unavailable.")
            return
        }
        do {
            load(try NativeSettingsConfig(url: url))
            error = nil
        } catch {
            self.error = String(localized: "Could not read the configuration: \(error.localizedDescription)")
        }
    }

    func discardChanges() {
        guard let snapshot else { return }
        activeShortcuts = effectiveConfig.map(Self.readShortcuts) ?? []
        load(snapshot)
        error = nil
        saved = false
    }

    func save() {
        guard hasChanges, let snapshot, let ghostty else { return }
        do {
            guard ghostty.configFileURL == snapshot.url else {
                throw NativeSettingsConfig.EditError.changedOnDisk
            }
            let expectedShortcuts = shortcutOverlay.isEmpty ? nil : Set(activeShortcuts.map(\.label))
            load(try snapshot.save(changes: changes, repeated: repeatableChanges))
            ghostty.reloadConfig()
            if let expectedShortcuts, expectedShortcuts != Set(activeShortcuts.map(\.label)) {
                error = String(localized: "Shortcuts were saved. The active shortcuts differ because another configuration source takes precedence.")
            } else {
                error = nil
            }
            saved = true
        } catch {
            self.error = String(localized: "Could not save the configuration: \(error.localizedDescription)")
        }
    }

    func openConfigFile() {
        ghostty?.openConfigFile()
    }

    func restore(_ version: NativeSettingsBackups.Version) throws {
        guard let snapshot, let ghostty, ghostty.configFileURL == snapshot.url else {
            throw NativeSettingsConfig.EditError.changedOnDisk
        }
        load(try snapshot.restore(version))
        ghostty.reloadConfig()
        error = nil
        saved = true
    }

    private func load(_ config: NativeSettingsConfig) {
        snapshot = config
        draft = [:]
        themePreview = config.values["theme"].flatMap {
            NativeSettingsPreview.themeAppearance($0, scheme: previewColorScheme)
        }
        shortcutOverlay = []
        repeated = config.repeatedValues.mapValues { values in
            values.enumerated().map { .init(originalIndex: $0.offset, value: $0.element) }
        }
        disabledShortcuts = Self.readDisabledShortcuts(from: config)
    }

    private static func readDisabledShortcuts(from config: NativeSettingsConfig) -> [ActiveShortcut] {
        let rules = config.repeatedValues["keybind", default: []]
        var disabled: [String: ActiveShortcut] = [:]
        for (index, rule) in rules.enumerated() {
            if rule.isEmpty || rule == "clear" { disabled.removeAll() }
            let unbind = ActiveShortcut(entries: [rule], disabled: true)
            guard unbind.actions == ["unbind"] else { continue }
            let candidate: ActiveShortcut
            if let entries = config.disabledShortcutHistory[index], ActiveShortcut(entries: entries).trigger == unbind.trigger {
                candidate = .init(entries: entries, disabled: true)
            } else {
                candidate = recoverDisabledShortcut(unbind, earlierRules: rules[..<index])
            }
            disabled[candidate.identity] = candidate
        }
        return Array(disabled.values)
    }

    private static func recoverDisabledShortcut(_ unbind: ActiveShortcut, earlierRules: ArraySlice<String>) -> ActiveShortcut {
        let config = Ghostty.Config(config: ghostty_config_new())
        if !earlierRules.isEmpty {
            try? NativeSettingsConfig.validateWithGhostty(earlierRules.map { "keybind = \($0)" }.joined(separator: "\n"), config: config)
        }
        let earlier = readShortcuts(config)
        try? NativeSettingsConfig.validateWithGhostty("keybind = \(unbind.label)", config: config)
        let remaining = Set(readShortcuts(config).map(\.label))
        let removed = earlier.filter { !remaining.contains($0.label) }
        if removed.count == 1, let binding = removed.first {
            return .init(entries: binding.entries, disabled: true)
        }
        // Normalize old aliases even when the previous action came from another source.
        try? NativeSettingsConfig.validateWithGhostty("keybind = clear\nkeybind = \(unbind.trigger)=ignore", config: config)
        if let normalized = readShortcuts(config).first {
            return .init(entries: ["\(normalized.trigger)=unbind"], disabled: true)
        }
        return unbind
    }
}

private struct NativeSettingsView: View {
    private typealias Category = NativeSettingsSection.Category

    private enum FileSetting: String, CaseIterable, Identifiable {
        case defaultVisible, showsHidden

        var id: String { rawValue }

        var title: String {
            switch self {
            case .defaultVisible: String(localized: "Show file browser in new windows")
            case .showsHidden: String(localized: "Show hidden files")
            }
        }

        func matches(_ query: String) -> Bool {
            [title, Category.files.title, String(localized: "File Browser")].contains { $0.localizedStandardContains(query) }
        }
    }

    @ObservedObject var model: NativeSettingsModel
    @AppStorage("nativeSettings.showAdvanced", store: .ghostty) private var showsAdvanced = false
    @AppStorage(FileBrowserPreferences.defaultVisibleKey, store: .ghostty) private var fileBrowserDefaultVisible = false
    @AppStorage(FileBrowserPreferences.showsHiddenKey, store: .ghostty) private var fileBrowserShowsHidden = false
    @AppStorage(SSHConnectionPreferences.buttonKey, store: .ghostty) private var showConnectionButton = true
    @AppStorage(SSHConnectionPreferences.favoritesKey, store: .ghostty) private var automaticConnectionFavorites = false
    @State private var category: Category = .appearance
    @State private var search = ""
    @State private var shortcutFilter = ""
    @State private var back: [Category] = []
    @State private var forward: [Category] = []
    @State private var revealedMatch: String?
    @State private var showBackups = false
    @State private var chooseTheme = false
    @State private var shortcutEditor: NativeShortcutEditor.Target?

    private var theme: NativeSettingsAppearance { model.appearance }
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matchingShortcuts: [NativeSettingsModel.ActiveShortcut] {
        if query.isEmpty && category != .shortcuts { return [] }
        let filter = query.isEmpty ? shortcutFilter.trimmingCharacters(in: .whitespacesAndNewlines) : query
        let matchesCategory = !query.isEmpty &&
            [Category.shortcuts.title, "keybind"].contains { $0.localizedStandardContains(query) }
        return model.displayedShortcuts.filter { filter.isEmpty || matchesCategory || $0.matches(filter) }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(theme.rule).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                header
                settings
                if model.error != nil || model.saved || model.hasChanges {
                    Rectangle().fill(theme.rule).frame(height: 1)
                    footer
                }
            }
            .background(theme.background)
        }
        .ignoresSafeArea(.container, edges: .top)
        .foregroundStyle(theme.foreground)
        .tint(theme.accent)
        .environment(\.colorScheme, theme.scheme)
        .onChange(of: query) { _ in revealedMatch = nil }
        .onChange(of: showsAdvanced) { enabled in
            if !enabled { revealedMatch = nil }
        }
        .sheet(isPresented: $chooseTheme) {
            NativeThemePicker(appearance: theme,
                              selected: NativeSettingsPreview.themeName(model.localValue("theme") ?? "", scheme: model.previewColorScheme)) { name in
                model.selectPreviewTheme(name)
                chooseTheme = false
            }
        }
        .sheet(isPresented: $showBackups) {
            NativeSettingsBackupPicker(model: model)
        }
        .sheet(item: $shortcutEditor) { target in
            NativeShortcutEditor(target: target, model: model)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                Button {
                    if let previous = back.popLast() {
                        forward.append(category)
                        category = previous
                        search = ""
                    }
                } label: { navigationIcon("back", size: 16).frame(width: 28, height: 28) }
                .foregroundStyle(back.isEmpty ? theme.secondary.opacity(0.55) : theme.foreground)
                .disabled(back.isEmpty)
                .accessibilityLabel("Previous Section")
                Rectangle().fill(theme.rule).frame(width: 1, height: 14).accessibilityHidden(true)
                Button {
                    if let next = forward.popLast() {
                        back.append(category)
                        category = next
                        search = ""
                    }
                } label: { navigationIcon("forward", size: 16).frame(width: 28, height: 28) }
                .foregroundStyle(forward.isEmpty ? theme.secondary.opacity(0.55) : theme.foreground)
                .disabled(forward.isEmpty)
                .accessibilityLabel("Next Section")
            }
            .buttonStyle(.plain)
            .background(theme.control, in: Capsule())

            Text(query.isEmpty ? category.title : String(localized: "Search Results"))
                .font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Toggle("Show Advanced Settings", isOn: $showsAdvanced)
                .toggleStyle(.switch)
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Show Advanced Settings")
                .accessibilityIdentifier("settings.showAdvanced")
            Menu {
                Button("Open Configuration File", action: model.openConfigFile)
                    .help(model.snapshot?.url.path ?? "")
                Button("Reload from Disk", action: model.reload)
                Button("Restore Configuration from Backup…") { showBackups = true }
                    .disabled(model.snapshot == nil)
            } label: {
                configurationActionsIcon
                    .resizable()
                    .scaledToFit()
                    .frame(width: 19, height: 19)
                    .frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Configuration Actions")
            .accessibilityIdentifier("settings.configurationActions")
        }
        .padding(.horizontal, 19)
        .frame(height: 54)
    }

    private var configurationActionsIcon: Image {
        guard let source = NSImage(named: "settings-more") else { return Image("settings-more") }
        let color = NSColor(theme.secondary)
        // The borderless menu can display the asset without the SwiftUI label tint.
        let tinted = NSImage(size: source.size, flipped: false) { bounds in
            source.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
            color.setFill()
            bounds.fill(using: .sourceAtop)
            return true
        }
        return Image(nsImage: tinted).renderingMode(.original)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            searchField("Search Settings", text: $search, identifier: "settings.search").padding(.horizontal, 12)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Category.allCases) { item in
                        sidebarItem(item)
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.top, 58)
        .frame(width: 202)
        .background(theme.sidebar)
    }

    private func searchField(_ title: LocalizedStringKey, text: Binding<String>, identifier: String) -> some View {
        HStack(spacing: 8) {
            navigationIcon("search", size: 16).foregroundStyle(theme.secondary)
            TextField(title, text: text, prompt: Text(title).foregroundColor(theme.secondary))
                .textFieldStyle(.plain)
                .accessibilityIdentifier(identifier)
            if !text.wrappedValue.isEmpty {
                Button { text.wrappedValue = "" } label: { navigationIcon("clear", size: 15) }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.secondary)
                    .accessibilityLabel("Clear Search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(theme.control, in: Capsule())
    }

    private func navigationIcon(_ name: String, size: CGFloat) -> some View {
        Image("settings-\(name)")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private func sidebarItem(_ item: Category) -> some View {
        let selected = query.isEmpty && item == category
        return Button {
            if category != item {
                back.append(category)
                forward.removeAll()
                category = item
            }
            search = ""
        } label: {
            HStack(spacing: 10) {
                (item == .files ? Image(systemName: item.artwork) : Image(item.artwork))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 21, height: 21)
                    .accessibilityHidden(true)
                Text(item.title).font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background(selected ? theme.selection : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.category.\(item.rawValue)")
    }

    private var settings: some View {
        let results = NativeSettingsSection.results(for: category, query: query, showsAdvanced: showsAdvanced)
        let files = FileSetting.allCases.filter { query.isEmpty ? category == .files : $0.matches(query) }
        let shortcuts = matchingShortcuts
        let visibleShortcuts = showsAdvanced ? shortcuts : shortcuts.filter(\.isCommon)
        let hiddenShortcuts = query.isEmpty || showsAdvanced ? [] : shortcuts.filter { !$0.isCommon }
        let hiddenCount = results.hidden.count + hiddenShortcuts.count
        let firstHiddenMatch = results.hidden.first ?? hiddenShortcuts.first.map(shortcutID)
        let showShortcuts = query.isEmpty ? category == .shortcuts : !visibleShortcuts.isEmpty
        let showConnections = query.isEmpty ? category == .window : [
            String(localized: "Connection Management"), String(localized: "Quick Connect"),
            String(localized: "Show Quick Connect Button"),
            String(localized: "Favorite Connections"),
        ].contains { $0.localizedStandardContains(query) }
        let hasResults = !results.visible.isEmpty || !files.isEmpty || showShortcuts || showConnections

        return VStack(alignment: .leading, spacing: 0) {
            if hiddenCount > 0 {
                Button {
                    revealedMatch = firstHiddenMatch
                    showsAdvanced = true
                } label: {
                    Label("Show Matching Advanced Settings (\(hiddenCount))", systemImage: "chevron.down.circle")
                }
                .accessibilityIdentifier("settings.revealAdvanced")
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }

            if hasResults {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            Color.clear.frame(height: 0).id("settings.top").accessibilityHidden(true)
                                .padding(.bottom, -22)
                            if showShortcuts { shortcutSettings(visibleShortcuts) }
                            if showConnections { connectionSettings }
                            ForEach(results.visible, id: \.section.id) { result in
                                sectionPanel(result.section, rows: result.rows)
                                    .disabled(model.snapshot == nil)
                            }
                            if !files.isEmpty { fileSettings(files) }

                            if !results.visible.isEmpty || showShortcuts {
                                Text("The settings editor shows local values and built-in defaults. Included files and launch arguments can override these values.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.secondary)
                                    .padding(.horizontal, 4)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 10)
                        .padding(.bottom, 22)
                    }
                    .id(category)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if query.isEmpty && category == .appearance {
                            NativeSettingsPreview(model: model, kind: .terminal)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 8)
                                .background(theme.background)
                        }
                    }
                    .onAppear { scrollToRevealedMatch(using: proxy) }
                    .onChange(of: revealedMatch) { _ in scrollToRevealedMatch(using: proxy) }
                    .onChange(of: query) { _ in proxy.scrollTo("settings.top", anchor: .top) }
                }
            } else if hiddenCount == 0 {
                Text("No settings found.")
                    .foregroundStyle(theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var connectionSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connection Management").font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("settings.connectionManagement")
            card {
                LabeledContent("Show Quick Connect Button") {
                    Toggle("Show Quick Connect Button", isOn: $showConnectionButton).labelsHidden()
                        .accessibilityIdentifier("settings.connections.showButton")
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                rowRule
                LabeledContent("Favorite Connections") {
                    Picker("Favorite Connections", selection: $automaticConnectionFavorites) {
                        Text("Button Only").tag(false)
                        Text("Automatic").tag(true)
                    }
                    .labelsHidden()
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
            }
        }
    }

    private func scrollToRevealedMatch(using proxy: ScrollViewProxy) {
        if showsAdvanced, let revealedMatch {
            proxy.scrollTo(revealedMatch, anchor: .top)
        }
    }

    private func fileSettings(_ fields: [FileSetting]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(query.isEmpty ? String(localized: "File Browser") :
                    "\(Category.files.title)  /  \(String(localized: "File Browser"))")
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            card {
                ForEach(fields) { field in
                    if field != fields.first { rowRule }
                    LabeledContent(field.title) {
                        switch field {
                        case .defaultVisible:
                            Toggle(field.title, isOn: $fileBrowserDefaultVisible).labelsHidden()
                        case .showsHidden:
                            Toggle(field.title, isOn: $fileBrowserShowsHidden).labelsHidden()
                        }
                    }
                    .accessibilityIdentifier("settings.files.\(field.id)")
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
            }
            if query.isEmpty {
                Text("The file browser follows the active terminal when its working directory is available.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondary)
            }
        }
    }

    private func sectionPanel(_ section: NativeSettingsSection, rows: NativeSettingsSection.Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(query.isEmpty ? section.title : "\(section.category.title)  /  \(section.title)")
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let note = section.note {
                Text(note).font(.system(size: 12)).foregroundStyle(theme.secondary)
            }

            card {
                sectionRows(section, rows: rows)
            }
        }
    }

    @ViewBuilder
    private func sectionRows(_ section: NativeSettingsSection, rows: NativeSettingsSection.Rows) -> some View {
        if section.keys.first == "background-blur" {
            NativeSettingsBackgroundPreview(model: model)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
            rowRule
        } else if section.keys.first == "cursor-color" {
            sectionPreview(.cursor)
        } else if section.keys.first == "font-size" ||
                    (!query.isEmpty && rows.ids.contains { $0.hasPrefix("font-") || $0.hasPrefix("adjust-") }) {
            sectionPreview(.typography)
        } else if section.keys.first == "theme" && !query.isEmpty {
            sectionPreview(.terminal)
        }
        ForEach(rows.settings) { setting in
            if setting.id != rows.settings.first?.id { rowRule }
            if setting.id == "macos-icon" {
                HStack(spacing: 10) {
                    NativeAppIconPreview(model: model, icon: model.value(for: setting))
                        .padding(.leading, 12)
                        .padding(.vertical, 12)
                    row(for: setting)
                }
                .id(setting.id)
            } else {
                row(for: setting)
                    .id(setting.id)
            }
        }
        ForEach(rows.repeated) { field in
            if !rows.settings.isEmpty || field.id != rows.repeated.first?.id { rowRule }
            repeatedRow(field)
                .accessibilityIdentifier("settings.option.\(field.id)")
                .id(field.id)
        }
    }

    private func sectionPreview(_ kind: NativeSettingsPreview.Kind) -> some View {
        Group {
            NativeSettingsPreview(model: model, kind: kind)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
            rowRule
        }
    }

    private func repeatedRow(_ field: NativeSettingsSection.Repeated) -> some View {
        let values = Binding(
            get: { model.entries(for: field.id) },
            set: { model.setEntries($0, for: field.id) })
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(field.title).font(.system(size: 13, weight: .semibold))
                Spacer()
                if values.wrappedValue.isEmpty {
                    Text("Use Built-in Default").font(.system(size: 12)).foregroundStyle(theme.secondary)
                }
                Button {
                    values.wrappedValue.append(.init(originalIndex: nil, value: ""))
                } label: {
                    Image(systemName: "plus.circle").font(.system(size: 15))
                }
                .accessibilityLabel(String(localized: "Add Entry for \(field.title)"))
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
            }

            if let hint = NativeSetting.activationHint(for: field.id) {
                Text(hint).font(.system(size: 12)).foregroundStyle(theme.secondary)
            }

            ForEach(values) { $entry in
                HStack {
                    entryField {
                        TextField(field.title, text: $entry.value, prompt: Text(field.example)).labelsHidden()
                    }
                    Button {
                        values.wrappedValue.removeAll { $0.id == entry.id }
                    } label: { Image(systemName: "minus.circle") }
                    .accessibilityLabel("Remove Entry")
                    .foregroundStyle(theme.secondary)
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func shortcutID(_ shortcut: NativeSettingsModel.ActiveShortcut) -> String {
        "shortcut/\(shortcut.identity)"
    }

    private func shortcutSettings(_ active: [NativeSettingsModel.ActiveShortcut]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if query.isEmpty {
                searchField("Filter Shortcuts", text: $shortcutFilter, identifier: "settings.shortcutFilter")
            }
            HStack {
                Text("Select a key combination to edit its binding.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondary)
                Spacer()
                Button {
                    shortcutEditor = .init(binding: nil)
                } label: { Label("Add Shortcut", systemImage: "plus") }
                    .accessibilityIdentifier("settings.addShortcut")
                    .disabled(model.snapshot == nil)
            }
            if active.isEmpty {
                Text(model.displayedShortcuts.isEmpty ? String(localized: "There are no active shortcuts.") :
                    String(localized: "No matching shortcuts."))
                    .font(.system(size: 13))
                    .foregroundStyle(theme.secondary)
                    .padding(.vertical, 10)
            } else {
                let groups = Dictionary(grouping: active, by: \.group)
                ForEach(NativeSettingsModel.ActiveShortcut.Group.allCases, id: \.self) { group in
                    if let shortcuts = groups[group] {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(group.title).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
                            card {
                                ForEach(shortcuts.indices, id: \.self) { index in
                                    if index > 0 { rowRule }
                                    shortcutRow(shortcuts[index])
                                        .id(shortcutID(shortcuts[index]))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func shortcutRow(_ shortcut: NativeSettingsModel.ActiveShortcut) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(shortcut.actions == ["unbind"] ? String(localized: "Shortcut") : shortcut.displayActions.joined(separator: ", "))
                    .font(.system(size: 13, weight: .medium))
                if shortcut.disabled {
                    Text("Shortcut Disabled").font(.system(size: 11)).foregroundStyle(theme.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                shortcutEditor = .init(binding: shortcut)
            } label: {
                HStack(spacing: 6) {
                    Text(shortcut.displayTrigger).lineLimit(2)
                    if shortcut.disabled {
                        Image(systemName: "arrow.counterclockwise").foregroundStyle(theme.accent)
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .frame(minWidth: 96, maxWidth: 184, minHeight: 26)
                .padding(.horizontal, 6)
                .background(theme.control, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .disabled(model.snapshot == nil)
            .help(shortcut.disabled ? String(localized: "Enable Shortcut") : String(localized: "Edit Shortcut"))
            .accessibilityLabel(shortcut.disabled ? String(localized: "Enable shortcut \(shortcut.displayTrigger)") :
                String(localized: "Edit shortcut \(shortcut.displayTrigger)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .help(shortcut.label)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Group {
            if query.isEmpty {
                LazyVStack(alignment: .leading, spacing: 0, content: content)
            } else {
                VStack(alignment: .leading, spacing: 0, content: content)
            }
        }
        .background(theme.card, in: RoundedRectangle(cornerRadius: 10))
    }

    private var rowRule: some View {
        Rectangle().fill(theme.rule).frame(height: 1).padding(.horizontal, 12)
    }

    private func row(for setting: NativeSetting) -> some View {
        let value = Binding(
            get: { model.value(for: setting) },
            set: { model.setValue($0, for: setting) })
        let modified = model.isModified(setting)
        let usesVisualChoices = ["window-theme", "macos-titlebar-style"].contains(setting.id)
        return VStack(alignment: .leading, spacing: 8) {
            settingHeading(setting, value: value, modified: modified, hideControl: usesVisualChoices)
            if setting.isTheme {
                NativeThemeGallery(model: model, select: model.selectPreviewTheme, browse: { chooseTheme = true })
            } else if usesVisualChoices {
                NativeWindowPreview(model: model, setting: setting)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(minHeight: 42)
        .help(setting.id)
        .accessibilityIdentifier(setting.id)
    }

    private func settingHeading(_ setting: NativeSetting, value: Binding<String>, modified: Bool, hideControl: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(setting.title).font(.system(size: 13, weight: .medium))
                if let help = setting.help {
                    Text(help).font(.system(size: 12)).foregroundStyle(theme.secondary)
                }
                if let hint = NativeSetting.activationHint(for: setting.id) {
                    Text(hint).font(.system(size: 12)).foregroundStyle(theme.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if !hideControl || !setting.choices.contains(where: { $0.id == value.wrappedValue }) {
                control(for: setting, value: value)
                    .layoutPriority(1)
            }
            if modified {
                Button {
                    model.reset(setting)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(theme.accent)
                .help(String(localized: "Restore Default"))
                .accessibilityLabel(String(localized: "Restore Default for \(setting.title)"))
                .accessibilityIdentifier("restore-default-\(setting.id)")
            } else {
                Color.clear.frame(width: 22, height: 22).accessibilityHidden(true)
            }
        }
    }

    private func entryField<Field: View>(@ViewBuilder _ field: () -> Field) -> some View {
        field()
            .textFieldStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(theme.control, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.rule).allowsHitTesting(false))
    }

    @ViewBuilder
    private func control(for setting: NativeSetting, value: Binding<String>) -> some View {
        if setting.isTheme {
            HStack(spacing: 6) {
                entryField { TextField(setting.title, text: value, prompt: Text("Built-in Colors")) }
                Button {
                    chooseTheme = true
                } label: {
                    Image(systemName: "paintpalette")
                }
                .help(String(localized: "Browse Themes"))
                .accessibilityLabel("Browse Themes")
            }
            .frame(maxWidth: 230)
        } else if setting.isToggle, ["true", "false"].contains(value.wrappedValue) {
            Toggle(setting.title, isOn: Binding(
                get: { value.wrappedValue == "true" },
                set: { value.wrappedValue = $0 ? "true" : "false" }))
                .toggleStyle(NativeSettingsToggleStyle(appearance: theme))
                .labelsHidden()
        } else if setting.isColor || setting.id == "macos-icon-screen-color" {
            let isScreenColors = setting.id == "macos-icon-screen-color"
            HStack(spacing: 8) {
                ColorPicker(setting.title, selection: Binding(
                    get: {
                        let raw = value.wrappedValue
                        let color = isScreenColors ? raw.prefix { $0 != "," }.trimmingCharacters(in: .whitespaces) : raw
                        return NativeSettingsAppearance.color(color) ?? theme.foreground
                    },
                    set: {
                        guard let hex = NativeSettingsAppearance.hex($0) else { return }
                        if isScreenColors {
                            var colors = value.wrappedValue.components(separatedBy: ",")
                            colors[0] = hex
                            value.wrappedValue = colors.joined(separator: ",")
                        } else {
                            value.wrappedValue = hex
                        }
                    }),
                    supportsOpacity: false)
                    .labelsHidden()
                entryField {
                    TextField(setting.title, text: value, prompt: Text("Automatic")).monospaced()
                }
                .frame(width: 124)
            }
        } else if setting.isPath {
            HStack(spacing: 6) {
                settingTextField(setting, value: value)
                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = setting.isDirectory
                    panel.canChooseFiles = !setting.isDirectory
                    if let window = NSApp.keyWindow {
                        panel.beginSheetModal(for: window) { result in
                            if result == .OK, let path = panel.url?.path { value.wrappedValue = path }
                        }
                    }
                } label: {
                    Image(systemName: "folder")
                }
                .help(String(localized: "Choose Path"))
                .accessibilityLabel("Choose Path")
            }
        } else if setting.allowsCustomChoice {
            HStack(spacing: 6) {
                settingTextField(setting, value: value)
                Menu {
                    ForEach(setting.choices) { choice in
                        Button(choice.title) { value.wrappedValue = choice.id }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Choose Preset")
            }
        } else if let adjustment = setting.numericAdjustment {
            if setting.prefersSlider {
                NativeSettingsSlider(setting: setting, adjustment: adjustment, value: value, appearance: theme)
            } else {
                NativeSettingsNumber(setting: setting, adjustment: adjustment, value: value, appearance: theme)
            }
        } else if setting.id == "macos-icon",
                  let file = NativeSetting.all.first(where: { $0.id == "macos-custom-icon" }) {
            NativeAppIconPicker(setting: setting, value: value, customPath: Binding(
                get: { model.value(for: file) },
                set: { model.setValue($0, for: file) }))
                .fixedSize()
        } else if setting.choices.isEmpty {
            settingTextField(setting, value: value)
        } else {
            NativeSettingsChoiceControl(setting: setting, value: value, appearance: theme)
        }
    }

    private func settingTextField(_ setting: NativeSetting, value: Binding<String>) -> some View {
        entryField {
            TextField(setting.title, text: value, prompt: Text(
                setting.defaultValue.isEmpty ? String(localized: "Automatic") : setting.defaultValue))
                .font(.system(size: 13).monospacedDigit())
                .labelsHidden()
                .multilineTextAlignment(.trailing)
        }
        .frame(width: 145)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle").textSelection(.enabled)
            } else if model.saved && !model.hasChanges {
                Label("Configuration saved and reloaded.", systemImage: "checkmark.circle")
                    .foregroundStyle(theme.secondary)
            }

            if model.hasChanges {
                HStack {
                    Text("Unsaved Changes").foregroundStyle(theme.secondary)
                    Spacer()
                    Button("Revert Unsaved Changes", action: model.discardChanges)
                    Button("Save and Reload", action: model.save)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(model.snapshot == nil)
                }
                .controlSize(.regular)
            }
        }
        .font(.system(size: 12))
        .padding(.vertical, 12)
        .padding(.horizontal, 24)
        .background(theme.sidebar)
    }
}

private struct NativeThemePicker: View {
    let appearance: NativeSettingsAppearance
    let selected: String
    let select: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let names = search.isEmpty ? NativeSettingsPreview.themeNames : NativeSettingsPreview.themeNames.filter { $0.localizedStandardContains(search) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Browse Themes").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            TextField("Search Themes", text: $search).textFieldStyle(.roundedBorder)
            if names.isEmpty {
                Text("No themes found.").foregroundStyle(appearance.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 12)], spacing: 12) {
                        ForEach(names, id: \.self) { name in
                            NativeSettingsPreviewCard(title: name, isSelected: selected == name,
                                                       appearance: appearance, action: { select(name) }, artwork: {
                                NativeThemeSwatch(theme: NativeSettingsPreview.bundledTheme(named: name) ?? appearance)
                            })
                        }
                    }
                    .padding(2)
                }
            }
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(18)
        .frame(width: 580, height: 452)
        .foregroundStyle(appearance.foreground)
        .background(appearance.background)
    }
}
