import AppKit
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

struct NativeSettingsConfigTests {
    @Test func titleBarSettingsKeepAppearanceChoicesAndReadLegacyTabs() throws {
        let setting = try #require(NativeSetting.all.first { $0.id == "macos-titlebar-style" })
        #expect(setting.choices.map(\.id) == ["native", "transparent", "hidden"])
        #expect(setting.normalized("tabs") == "transparent")
    }

    @MainActor @Test func changingIconStylePreservesInactiveCustomization() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = "macos-icon = custom-style\nmacos-custom-icon = /tmp/custom.icns\n" +
                "macos-icon-frame = chrome\nmacos-icon-ghost-color = #ff2f60\nmacos-icon-screen-color = #153779\n"
            try original.write(to: url, atomically: true, encoding: .utf8)
            let ghostty = Ghostty.App(configPath: url.path)
            let model = NativeSettingsModel()
            model.open(for: ghostty)
            let style = try #require(NativeSetting.all.first { $0.id == "macos-icon" })
            model.setValue("official", for: style)
            model.save()
            #expect(model.saved)
            let saved = try String(contentsOf: url, encoding: .utf8)
            #expect(saved.components(separatedBy: "\n") == Array(original.components(separatedBy: "\n").dropFirst()))
            let screen = try #require(NativeSetting.all.first { $0.id == "macos-icon-screen-color" })
            model.setValue("#8d57a3", for: screen)
            model.save()
            #expect(model.saved)
            #expect(model.value(for: style) == "official")
            #expect(model.localValue("macos-custom-icon") == "/tmp/custom.icns")
            #expect(model.localValue(screen.id) == "#8d57a3")
        }
    }

    @MainActor @Test func appIconMenuUsesSmallImagesAndPreservesConfigValues() throws {
        let style = try #require(NativeSetting.all.first { $0.id == "macos-icon" })
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        NativeAppIconPicker.populate(button, with: style.choices)
        let items = button.itemArray.filter { !$0.isSeparatorItem }
        #expect(items.compactMap { $0.representedObject as? String } == style.choices.map(\.id))
        #expect(items.allSatisfy { $0.image?.size == NSSize(width: 16, height: 16) })
        #expect(items.allSatisfy { $0.image?.isValid == true })
        var selected = "official"
        var path = "/tmp/previous.icns"
        let coordinator = NativeAppIconPicker.Coordinator(
            value: Binding(get: { selected }, set: { selected = $0 }),
            customPath: Binding(get: { path }, set: { path = $0 }))
        button.target = coordinator
        button.action = #selector(NativeAppIconPicker.Coordinator.selectItem(_:))
        button.selectItem(withTitle: items[1].title)
        #expect(button.sendAction(button.action, to: button.target))
        #expect(selected == "blueprint")
        button.select(button.itemArray.first { $0.representedObject as? String == "custom" })
        #expect(button.sendAction(button.action, to: button.target))
        coordinator.finishCustomSelection(nil)
        #expect(button.selectedItem?.representedObject as? String == "blueprint")
        #expect(selected == "blueprint")
        #expect(path == "/tmp/previous.icns")
        coordinator.finishCustomSelection(URL(fileURLWithPath: "/tmp/new-icon.png"))
        #expect(selected == "custom")
        #expect(path == "/tmp/new-icon.png")
    }

    @MainActor @Test func windowThumbnailChromeFollowsDraftSettings() throws {
        let settings = Dictionary(uniqueKeysWithValues: NativeSetting.all.map { ($0.id, $0) })
        let model = NativeSettingsModel()
        let initial = NativeWindowPreviewChrome(model: model, style: "native")
        #expect(initial.showsButtons && initial.showsProxyIcon && initial.showsShadow)
        #expect(!NativeWindowPreviewChrome(model: model, style: "transparent").showsProxyIcon)
        #expect(!NativeWindowPreviewChrome(model: model, style: "hidden").hasTitlebar)

        model.setValue("hidden", for: try #require(settings["macos-window-buttons"]))
        #expect(!NativeWindowPreviewChrome(model: model, style: "native").showsButtons)
        model.setValue("hidden", for: try #require(settings["macos-titlebar-proxy-icon"]))
        model.setValue("false", for: try #require(settings["macos-window-shadow"]))
        let edited = NativeWindowPreviewChrome(model: model, style: "native")
        #expect(edited.hasTitlebar)
        #expect(!edited.showsProxyIcon && !edited.showsShadow)
        model.setValue("none", for: try #require(settings["window-decoration"]))
        #expect(!NativeWindowPreviewChrome(model: model, style: "native").hasTitlebar)
    }

    @MainActor @Test func appIconRendersWithOneScreenColor() {
        let icon = ColorizedGhosttyIcon(screenColors: [.blue], ghostColor: .white, frame: .chrome)
        let image = icon.makeImage(in: .main)
        #expect(image?.isValid == true)
    }

    @MainActor @Test func themeCardsStageOnlyTheDisplayedAppearance() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = "theme = dark:Catppuccin Mocha,light:Catppuccin Latte\n"
            try original.write(to: url, atomically: true, encoding: .utf8)
            let ghostty = Ghostty.App(configPath: url.path)
            let model = NativeSettingsModel()
            model.open(for: ghostty)
            model.showThemePreview(for: .light)
            #expect(model.themePreview?.scheme == .light)
            #expect(!model.hasChanges)

            model.selectPreviewTheme("TokyoNight Day")
            #expect(model.localValue("theme") == "light:TokyoNight Day,dark:Catppuccin Mocha")
            let stagedLight = try #require(model.themePreview)
            let day = try #require(NativeSettingsPreview.bundledTheme(named: "TokyoNight Day"))
            #expect(NativeSettingsAppearance.hex(stagedLight.terminalBackground) == NativeSettingsAppearance.hex(day.terminalBackground))
            model.showThemePreview(for: .dark)
            #expect(model.themePreview?.scheme == .dark)
            #expect(model.hasChanges)
            #expect(try String(contentsOf: url, encoding: .utf8) == original)

            model.discardChanges()
            #expect(model.localValue("theme") == "dark:Catppuccin Mocha,light:Catppuccin Latte")
            #expect(!model.hasChanges)
        }
    }

    @MainActor @Test func numericControlsAdjustByOneStepForAllFourArrowKeys() throws {
        let font = try #require(NativeSetting.all.first { $0.id == "font-size" })
        let opacity = try #require(NativeSetting.all.first { $0.id == "background-opacity" })
        let fontAdjustment = try #require(font.numericAdjustment)
        let opacityAdjustment = try #require(opacity.numericAdjustment)
        let appearance = try #require(NativeSettingsPreview.bundledTheme(named: "Catppuccin Mocha"))
        var size = "13"
        var alpha = "0.5"
        let view = VStack {
            NativeSettingsNumber(setting: font, adjustment: fontAdjustment,
                                 value: Binding(get: { size }, set: { size = $0 }), appearance: appearance)
            NativeSettingsSlider(setting: opacity, adjustment: opacityAdjustment,
                                 value: Binding(get: { alpha }, set: { alpha = $0 }), appearance: appearance)
        }
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()

        let fields = descendants(of: host).compactMap { $0 as? NSTextField }
        let fontField = try #require(fields.first { $0.isEditable && $0.stringValue == "13" })
        let opacityField = try #require(fields.first { $0.isEditable && $0.stringValue == "0.5" })
        let stepper = try #require(descendants(of: host).compactMap { $0 as? NSStepper }.first)
        let slider = try #require(descendants(of: host).compactMap { $0 as? NSSlider }.first)
        #expect(slider.numberOfTickMarks == 0)

        for (control, read, expected) in [
            (fontField as NSControl, { size }, ["13.5", "14", "13.5", "13"]),
            (stepper, { size }, ["13.5", "14", "13.5", "13"]),
            (opacityField, { alpha }, ["0.51", "0.52", "0.51", "0.5"]),
            (slider, { alpha }, ["0.51", "0.52", "0.51", "0.5"]),
        ] {
            #expect(window.makeFirstResponder(control))
            for (arrow, value) in zip([(NSUpArrowFunctionKey, 126), (NSRightArrowFunctionKey, 124),
                                       (NSDownArrowFunctionKey, 125), (NSLeftArrowFunctionKey, 123)], expected) {
                let key = String(UnicodeScalar(arrow.0)!)
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                    isARepeat: false, keyCode: UInt16(arrow.1)))
                window.sendEvent(event)
                #expect(read() == value)
            }
        }
    }

    @Test func shortcutActionLabelsTranslateParametersAndPreserveCustomText() throws {
        let url = try #require(Bundle.main.url(forResource: "zh-Hans", withExtension: "lproj"))
        let chinese = try #require(Bundle(url: url))
        #expect(NativeShortcutAction.title(for: "goto_split:right", bundle: chinese) == "聚焦分屏 · 右侧")
        #expect(NativeShortcutAction.title(for: "close_tab:other", bundle: chinese) == "关闭其他标签页")
        #expect(NativeShortcutAction.title(for: "write_screen_file:copy,plain", bundle: chinese) == "导出屏幕内容 · 复制 · 纯文本")
        #expect(NativeShortcutAction.title(for: "text:Keep_My_Case", bundle: chinese) == "发送文本 · Keep_My_Case")
    }

    @MainActor @Test func settingsEntryOpensNativeWindowWithoutWritingConfig() throws {
        #expect(Bundle.main.url(forResource: "ghostty-config", withExtension: nil) == nil)
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = Data("theme = Catppuccin Mocha\n".utf8)
            try original.write(to: url)
            let ghostty = Ghostty.App(configPath: url.path)
            ghostty.openConfig()
            let window = try #require(SettingsController.shared.window)
            defer { window.orderOut(nil) }
            let content = try #require(window.contentView)
            #expect(window.isVisible)
            content.layoutSubtreeIfNeeded()
            #expect(hasEditableField(in: content, value: "Catppuccin Mocha"))
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["PANEJET_CONFIG_TEST_ROOT"] != nil))
    func savesToPaneJetWhenTheOldXDGDirectoryIsReadOnly() throws {
        let rootPath = try #require(ProcessInfo.processInfo.environment["PANEJET_CONFIG_TEST_ROOT"])
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        let legacy = root.appendingPathComponent("xdg/ghostty/config.ghostty")
        let paneJet = root.appendingPathComponent("home/Library/Application Support/com.vein-cyber.panejet/config.panejet")
        let original = try Data(contentsOf: legacy)
        let ghostty = Ghostty.App()
        let selected = try #require(ghostty.configFileURL)
        try #require(selected.resolvingSymlinksInPath() == paneJet.resolvingSymlinksInPath())

        let model = NativeSettingsModel()
        model.open(for: ghostty)
        let fontSize = try #require(NativeSetting.all.first { $0.id == "font-size" })
        #expect(model.value(for: fontSize) == "39")
        model.setValue("41", for: fontSize)
        model.save()

        #expect(model.saved)
        #expect(try String(contentsOf: paneJet, encoding: .utf8) == "font-size = 41\n")
        #expect(try Data(contentsOf: legacy) == original)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("xdg/panejet").path))
    }

    @MainActor @Test func restoreDefaultOnlyChangesTheSelectedSettingOnSave() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = "font-size = 17\nfont-size = 19\nwindow-padding-x = 2, 2\ngtk-single-instance = false\n"
            try Data(original.utf8).write(to: url)
            let ghostty = Ghostty.App(configPath: url.path)
            let model = NativeSettingsModel()
            model.open(for: ghostty)
            let fontSize = try #require(NativeSetting.all.first { $0.id == "font-size" })
            let padding = try #require(NativeSetting.all.first { $0.id == "window-padding-x" })
            #expect(model.value(for: fontSize) == "19")
            #expect(model.isModified(fontSize))
            #expect(!model.isModified(padding))
            #expect(!model.hasChanges)

            model.reset(fontSize)
            #expect(model.value(for: fontSize) == "13")
            #expect(!model.isModified(fontSize))
            #expect(model.hasChanges)
            #expect(try String(contentsOf: url, encoding: .utf8) == original)
            model.save()
            #expect(model.saved)
            #expect(!model.hasChanges)
            #expect(try String(contentsOf: url, encoding: .utf8) == "window-padding-x = 2, 2\ngtk-single-instance = false\n")

            let config = Ghostty.Config(at: url.path)
            let pointer = try #require(config.config)
            var size: Float = 0
            #expect(ghostty_config_get(pointer, &size, fontSize.id, UInt(fontSize.id.utf8.count)))
            #expect(size == 13)
        }
    }

    @Test func scalarResetRemovesAliasesAndSkipsMissingAssignments() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let missing = try NativeSettingsConfig(url: url)
            _ = try missing.save(changes: ["window-colorspace": ""])
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #expect(try missing.backups.versions().isEmpty)

            let original = "\u{feff}# Limits\r\nscrollback-limit = 200\r\nscrollback-limit-bytes = \r\n" +
                "cursor-style = bar\r\nwindow-theme = \r\n"
            try Data(original.utf8).write(to: url)
            let snapshot = try NativeSettingsConfig(url: url)
            let reset = try snapshot.save(changes: ["scrollback-limit-bytes": "", "window-colorspace": ""])
            let expected = "\u{feff}# Limits\r\ncursor-style = bar\r\nwindow-theme = \r\n"
            #expect(try Data(contentsOf: url) == Data(expected.utf8))
            let unchanged = try reset.save(changes: ["window-colorspace": ""])
            #expect(try unchanged.backups.versions().count == 1)
            #expect(try Data(contentsOf: url) == Data(expected.utf8))

            try Data("# keep\r\nfont-size = 14".utf8).write(to: url)
            let noTrailingNewline = try NativeSettingsConfig(url: url)
            _ = try noTrailingNewline.save(changes: ["font-size": ""])
            #expect(try Data(contentsOf: url) == Data("# keep\r\n".utf8))
        }
    }

    @Test func nativeCategoriesCoverMacOSConfiguration() throws {
        let defaults = Dictionary(uniqueKeysWithValues: NativeSetting.all.map { ($0.id, $0.defaultValue) })
        #expect(defaults["background-opacity"] == "1")
        #expect(defaults["clipboard-read"] == "ask")
        #expect(defaults["copy-on-select"] == "primary")
        #expect(defaults["font-style"] == "default")
        #expect(defaults["macos-titlebar-style"] == "transparent")
        #expect(defaults["window-close-tab-focus"] == "right")
        #expect(defaults["scrollback-limit-bytes"] == "50000000")
        #expect(defaults["scrollback-limit-lines"] == "unlimited")
        #expect(defaults["selection-word-chars"]?.hasPrefix(" \t") == true)
        #expect(defaults["bell-audio-path"] == "")
        #expect(defaults["bell-audio-volume"] == "0.5")
        let grouped = NativeSettingsSection.all.flatMap(\.settings).map(\.id)
        #expect(grouped.sorted() == defaults.keys.sorted())
        #expect(Set(NativeSettingsSection.all.flatMap(\.repeated).map(\.id)) == NativeSettingsConfig.repeatedKeys.subtracting(["keybind"]))

        let platformOnly: Set<String> = [
            "app-notifications", "async-backend", "class", "freetype-load-flags", "language",
            "quick-terminal-keyboard-interactivity", "quit-after-last-window-closed-delay", "window-show-tab-bar",
            "window-subtitle", "window-titlebar-background", "window-titlebar-foreground", "x11-instance-name",
        ]
        let coreKeys = Set(NativeSetting.defaults.keys).union(["quick-terminal-size"])
        let expected = coreKeys.filter { !$0.hasPrefix("gtk-") && !$0.hasPrefix("linux-") && !platformOnly.contains($0) }
        #expect(Set(grouped).union(NativeSettingsConfig.repeatedKeys) == expected)
    }

    @Test func closeTabFocusSearchFindsTheLocalizedSetting() throws {
        let key = "window-close-tab-focus"
        let setting = try #require(NativeSetting.all.first { $0.id == key })
        #expect(setting.choices.map(\.id) == ["left", "right"])
        for query in [key, setting.title] {
            let results = NativeSettingsSection.results(for: .window, query: query, showsAdvanced: true)
            #expect(results.visible.flatMap { $0.rows.ids } == [key])
        }

        let url = try #require(Bundle.main.url(forResource: "zh-Hans", withExtension: "lproj"))
        let chinese = try #require(Bundle(url: url))
        #expect(String(localized: "Left Tab", bundle: chinese) == "左侧标签页")
        #expect(String(localized: "Right Tab", bundle: chinese) == "右侧标签页")
        #expect(String(localized: "Left", bundle: chinese) == "左键")
        #expect(String(localized: "Right", bundle: chinese) == "右键")
    }

    @Test func settingsVisibilityFiltersWithinCategoriesAndSearch() {
        typealias Category = NativeSettingsSection.Category
        let expectedCommon: [Category: Set<String>] = [
            .appearance: ["theme", "font-family", "font-size", "background-opacity"],
            .window: ["window-new-tab-position", "window-save-state", "macos-titlebar-style"],
            .terminal: ["command", "scrollback-limit-lines", "copy-on-select", "clipboard-paste-protection"],
            .application: ["auto-update"],
        ]
        for (category, keys) in expectedCommon {
            let visible = NativeSettingsSection.results(for: category, query: "", showsAdvanced: false)
            #expect(keys.isSubset(of: Set(visible.visible.flatMap { $0.rows.ids })))
            #expect(visible.hidden.isEmpty)
        }

        let allIDs = Category.allCases.flatMap { category in
            NativeSettingsSection.results(for: category, query: "", showsAdvanced: true).visible.flatMap { $0.rows.ids }
        }
        #expect(allIDs.count == Set(allIDs).count)
        #expect(Set(allIDs) == Set(NativeSetting.all.map(\.id)).union(NativeSettingsConfig.repeatedKeys.subtracting(["keybind"])))

        let mixed = NativeSettingsSection.results(for: .terminal, query: "font-family", showsAdvanced: false)
        #expect(mixed.visible.flatMap { $0.rows.ids } == ["font-family"])
        #expect(Set(mixed.hidden) == ["font-family-bold", "font-family-italic", "font-family-bold-italic", "window-title-font-family"])

        let hidden = NativeSettingsSection.results(for: .appearance, query: "window-position-x", showsAdvanced: false)
        #expect(hidden.visible.isEmpty)
        #expect(hidden.hidden == ["window-position-x"])
        let revealed = NativeSettingsSection.results(for: .appearance, query: "window-position-x", showsAdvanced: true)
        #expect(revealed.visible.first?.section.category == .window)
        #expect(revealed.visible.flatMap { $0.rows.ids } == hidden.hidden)
        #expect(revealed.hidden.isEmpty)

        let empty = NativeSettingsSection.results(for: .appearance, query: "no-such-setting", showsAdvanced: true)
        #expect(empty.visible.isEmpty)
        #expect(empty.hidden.isEmpty)
    }

    @Test func commonShortcutClassificationUsesTheActionAndIncludesDisabledBindings() {
        typealias Shortcut = NativeSettingsModel.ActiveShortcut
        #expect(Shortcut(entries: ["super+d=new_split:right"]).isCommon)
        #expect(Shortcut(entries: ["super+c=copy_to_clipboard"], disabled: true).isCommon)
        #expect(!Shortcut(entries: ["super+shift+j=write_scrollback_file:copy"]).isCommon)
        #expect(!Shortcut(entries: ["super+k>super+t=new_tab"]).isCommon)
        #expect(!Shortcut(entries: ["super+t=new_tab", "chain=toggle_fullscreen"]).isCommon)
    }

    @MainActor @Test func savingFromCommonSettingsKeepsHiddenValuesAndDrafts() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = "# keep the spacing\n window-position-x  = 35\nwindow-vsync = false\nfont-feature = -liga\n"
            try Data(original.utf8).write(to: url)
            let app = Ghostty.App(configPath: url.path)
            let model = NativeSettingsModel()
            model.open(for: app)

            let byID = Dictionary(uniqueKeysWithValues: NativeSetting.all.map { ($0.id, $0) })
            let position = try #require(byID["window-position-x"])
            let size = try #require(byID["font-size"])
            let common = NativeSettingsSection.results(for: .appearance, query: "", showsAdvanced: false)
            #expect(!common.visible.flatMap { $0.rows.ids }.contains(position.id))
            #expect(!common.visible.flatMap { $0.rows.ids }.contains("font-feature"))

            model.setValue("60", for: position)
            let feature = try #require(model.entries(for: "font-feature").first)
            model.setEntries([.init(originalIndex: feature.originalIndex, value: "+liga")], for: "font-feature")
            model.setValue("17", for: size)
            model.reload()
            #expect(model.hasChanges)
            #expect(model.value(for: position) == "60")
            #expect(model.entries(for: "font-feature").map(\.value) == ["+liga"])
            #expect(try String(contentsOf: url, encoding: .utf8) == original)

            model.save()
            #expect(model.saved)
            let expected = original.replacingOccurrences(of: "= 35", with: "= 60").replacingOccurrences(of: "-liga", with: "+liga")
            #expect(try String(contentsOf: url, encoding: .utf8) == expected + "font-size = 17\n")
            model.reload()
            #expect(!model.hasChanges)
            #expect(model.value(for: position) == "60")
            #expect(model.entries(for: "font-feature").map(\.value) == ["+liga"])
            #expect(model.localValue("window-vsync") == "false")

            model.setValue("80", for: position)
            let external = expected + "font-size = 20\n"
            try Data(external.utf8).write(to: url)
            model.reload()
            #expect(model.error != nil)
            #expect(model.value(for: position) == "80")
            model.save()
            #expect(try String(contentsOf: url, encoding: .utf8) == external)
        }
    }

    @Test func customBellSettingsReachTheMacOSConfiguration() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let sound = directory.appendingPathComponent("bell.wav")
            try Data().write(to: sound)
            let original = "app-notifications = no-clipboard-copy\n"
            try original.write(to: url, atomically: true, encoding: .utf8)
            let settings = try NativeSettingsConfig(url: url)
            _ = try settings.save(changes: [
                "bell-features": "audio", "bell-audio-path": sound.path, "bell-audio-volume": "0.25",
            ])
            let config = Ghostty.Config(at: url.path)
            #expect(config.bellFeatures.contains(.audio))
            #expect(config.bellAudioPath?.path == sound.path)
            #expect(config.bellAudioVolume == 0.25)
            #expect(try String(contentsOf: url, encoding: .utf8).hasPrefix(original))
        }
    }

    @Test func newlyAddedPresetValuesParseInGhostty() throws {
        let settings = NativeSettingsCatalog.groups.flatMap(\.settings)
        let optionCount = settings.map(\.choices.count).max() ?? 0
        for index in 0..<optionCount {
            let lines = settings.compactMap { setting -> String? in
                guard setting.choices.indices.contains(index) else { return nil }
                return "\(setting.id) = \(setting.choices[index].id)"
            }
            try NativeSettingsConfig.validateWithGhostty(lines.joined(separator: "\n"))
        }
    }

    @Test func editingNewSettingsPreservesAliasesAndUnrelatedConfig() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = """
                # Keep these lines
                scrollback-limit = 100
                scrollback-limit-bytes = 200
                scrollback-limit = 300
                background-blur-radius = 12
                env = TEST_ENV=old
                config-file = ?existing.ghostty
                gtk-titlebar = true

                """
            try original.write(to: url, atomically: true, encoding: .utf8)
            let snapshot = try NativeSettingsConfig(url: url)
            #expect(snapshot.values["scrollback-limit-bytes"] == "300")
            #expect(snapshot.values["background-blur"] == "12")
            let next = try snapshot.save(
                changes: ["scrollback-limit-bytes": "500", "background-blur": "20", "selection-word-chars": " ; "],
                repeated: [
                    "env": [.init(originalIndex: 0, value: "TEST_ENV=new")],
                    "config-file": [.init(originalIndex: 0, value: "?existing.ghostty"), .init(originalIndex: nil, value: "?extra.ghostty")],
                    "font-codepoint-map": [.init(originalIndex: nil, value: "U+E000=Symbols Nerd Font Mono")],
                ])
            let updated = try String(contentsOf: url, encoding: .utf8)
            #expect(updated.contains("scrollback-limit = 100\nscrollback-limit-bytes = 200\nscrollback-limit = 500"))
            #expect(updated.contains("background-blur-radius = 20"))
            #expect(updated.contains("selection-word-chars = \" ; \""))
            #expect(updated.contains("# Keep these lines"))
            #expect(updated.contains("gtk-titlebar = true"))
            #expect(next.values["scrollback-limit-bytes"] == "500")
            #expect(next.values["selection-word-chars"] == " ; ")
            #expect(next.repeatedValues["env"] == ["TEST_ENV=new"])
            #expect(next.repeatedValues["config-file"] == ["?existing.ghostty", "?extra.ghostty"])
            #expect(next.repeatedValues["font-codepoint-map"] == ["U+E000=Symbols Nerd Font Mono"])
            try NativeSettingsConfig.validateWithGhostty(updated)
        }
    }

    @MainActor @Test func bundledSettingsArtworkAndPreviewThemeColorsAreAvailable() throws {
        for category in NativeSettingsSection.Category.allCases where category != .files {
            let artwork = try #require(NSImage(named: category.artwork))
            #expect(!artwork.isTemplate)
        }
        #expect(NSImage(systemSymbolName: NativeSettingsSection.Category.files.artwork, accessibilityDescription: nil) != nil)
        for control in ["back", "forward", "more", "search", "clear"] {
            let artwork = try #require(NSImage(named: "settings-\(control)"))
            #expect(artwork.isTemplate)
        }
        let light = try #require(NativeSettingsPreview.bundledTheme(named: "Catppuccin Latte"))
        let dark = try #require(NativeSettingsPreview.bundledTheme(named: "Catppuccin Mocha"))
        #expect(light.scheme == .light)
        #expect(dark.scheme == .dark)
        #expect(light.paletteColors.count == 16)
        #expect(dark.paletteColors.count == 16)
    }

    @MainActor @Test func settingsChromeKeepsTextReadableWithLightAndDarkThemes() throws {
        for name in ["Catppuccin Latte", "Catppuccin Mocha", "Dracula"] {
            let appearance = try #require(NativeSettingsPreview.bundledTheme(named: name))
            for surface in [appearance.background, appearance.sidebar, appearance.card, appearance.control, appearance.selection] {
                #expect(NativeSettingsAppearance.contrast(NSColor(appearance.foreground), NSColor(surface)) >= 7)
                #expect(NativeSettingsAppearance.contrast(NSColor(appearance.secondary), NSColor(surface)) >= 4.5)
            }
            for surface in [appearance.background, appearance.card, appearance.control] {
                #expect(NativeSettingsAppearance.contrast(NSColor(appearance.accent), NSColor(surface)) >= 4.5)
            }
            #expect(NativeSettingsAppearance.hex(appearance.background) != NativeSettingsAppearance.hex(appearance.terminalBackground))
        }
    }

    @MainActor @Test func lengthyOptionsFallBackToTheBoundedMenu() {
        #expect(NativeSettingsChoiceControl.segmentedWidth(for: ["主显示器", "鼠标所在的显示器", "带菜单栏的显示器"]) == nil)
        #expect(NativeSettingsChoiceControl.segmentedWidth(for: ["系统", "透明", "在标题栏显示标签页", "隐藏"]) == nil)
        let width = NativeSettingsChoiceControl.segmentedWidth(for: ["关闭", "开启", "从不", "始终"])
        #expect((width ?? .infinity) <= NativeSettingsChoiceControl.maximumWidth)
    }

    @Test func preciseNumberAdjustmentsKeepFractionsAndHonorBounds() throws {
        let size = try #require(NativeSetting.all.first { $0.id == "font-size" }?.numericAdjustment)
        #expect(size.adjusted("13.25", fallback: "13", increasing: true) == "13.75")
        #expect(size.adjusted("13.25", fallback: "13", increasing: false) == "12.75")
        #expect(size.adjusted("0.25", fallback: "13", increasing: false) == "0.25")
        #expect(size.adjusted("", fallback: "13", increasing: true) == "13.5")
        let weight = try #require(NativeSetting.all.first { $0.id == "font-thicken-strength" }?.numericAdjustment)
        #expect(weight.adjusted("255", fallback: "255", increasing: true) == "255")
        #expect(weight.adjusted("0", fallback: "255", increasing: false) == "0")
    }

    @Test func shortcutDisplayHandlesShortcutGroupsAndLiteralEquals() {
        let zoom = NativeSettingsModel.ActiveShortcut(entries: ["super+==increase_font_size:1"])
        #expect(zoom.trigger == "super+=")
        #expect(zoom.displayTrigger == "⌘=")
        #expect(zoom.matches("cmd+="))
        #expect(zoom.group == .terminal)
        let toggle = NativeSettingsModel.ActiveShortcut(entries: ["global:super+shift+f12=toggle_quick_terminal"])
        #expect(toggle.group == .global)
        #expect(toggle.displayTrigger == "⇧⌘F12")
    }

    @MainActor @Test func unifiedShortcutEditingUsesGhosttyAliasesAndPreservesFileEntries() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = "# split bindings\nkeybind = shift+super+left=new_split:left\n" +
                "keybind = shift+super+left=new_split:left\nfont-size = 17\n"
            try Data(original.utf8).write(to: url)
            let ghostty = Ghostty.App(configPath: url.path)
            let model = NativeSettingsModel()
            model.open(for: ghostty)

            let matches = model.activeShortcuts.filter { $0.displayTrigger == "⇧⌘←" && $0.actions == ["new_split:left"] }
            #expect(matches.count == 1)
            let split = try #require(matches.first)
            try model.changeShortcut(split, trigger: "shift+super+f12", actions: split.actions)
            #expect(model.activeShortcuts.filter { $0.label == "super+shift+f12=new_split:left" }.count == 1)
            #expect(!model.activeShortcuts.contains { $0.label == split.label })
            #expect(try String(contentsOf: url, encoding: .utf8) == original)

            let window = try #require(model.activeShortcuts.first { $0.label == "super+n=new_window" })
            #expect(throws: NativeSettingsModel.ShortcutError.conflict) {
                try model.changeShortcut(window, trigger: "super+shift+f12", actions: window.actions)
            }
            #expect(throws: NativeSettingsConfig.EditError.self) {
                try model.changeShortcut(nil, trigger: "super+shift+f11", actions: ["unknown_ghostty_action"])
            }
            #expect(model.activeShortcuts.contains { $0.label == window.label })
            try model.disableShortcut(window)
            #expect(!model.activeShortcuts.contains { $0.label == window.label })

            model.save()
            #expect(model.saved)
            #expect(model.error == nil)
            let saved = try String(contentsOf: url, encoding: .utf8)
            #expect(saved.hasPrefix(original))
            #expect(saved.contains("keybind = \(split.trigger)=unbind"))
            #expect(saved.contains("keybind = shift+super+f12=new_split:left"))
            #expect(saved.contains("keybind = super+n=unbind"))
        }
    }

    @MainActor @Test func recorderProducesGhosttyArrowKeySyntax() throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: 0, context: nil, characters: "\u{f702}", charactersIgnoringModifiers: "\u{f702}",
            isARepeat: false, keyCode: 123))
        #expect(NativeShortcutEditor.recordedKeys(event) == "shift+super+arrow_left")
    }

    @MainActor @Test func disabledShortcutStaysVisibleAndCanBeEnabledBeforeAndAfterSaving() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = "# retained\nkeybind = super+shift+f12=new_tab\nkeybind = chain=toggle_fullscreen\n"
            try original.write(to: url, atomically: true, encoding: .utf8)
            let ghostty = Ghostty.App(configPath: url.path)
            let model = NativeSettingsModel()
            model.open(for: ghostty)
            let shortcut = try #require(model.activeShortcuts.first { $0.trigger == "super+shift+f12" })
            try model.disableShortcut(shortcut)
            let disabled = try #require(model.displayedShortcuts.first { $0.trigger == shortcut.trigger })
            #expect(disabled.disabled)
            #expect(disabled.group == shortcut.group)
            #expect(disabled.entries == shortcut.entries)
            #expect(!model.activeShortcuts.contains { $0.trigger == shortcut.trigger })
            try model.changeShortcut(disabled, trigger: disabled.trigger, actions: disabled.actions)
            #expect(!model.hasChanges)
            #expect(try String(contentsOf: url, encoding: .utf8) == original)

            try model.disableShortcut(shortcut)
            model.save()
            #expect(model.saved)
            let reopened = NativeSettingsModel()
            reopened.open(for: ghostty)
            let persisted = try #require(reopened.displayedShortcuts.first { $0.trigger == shortcut.trigger })
            #expect(persisted.disabled)
            #expect(persisted.entries == shortcut.entries)
            try reopened.changeShortcut(persisted, trigger: persisted.trigger, actions: persisted.actions)
            reopened.save()
            #expect(reopened.activeShortcuts.contains { $0.entries == shortcut.entries })
            #expect(reopened.displayedShortcuts.filter { $0.trigger == shortcut.trigger }.count == 1)
            #expect(try String(contentsOf: url, encoding: .utf8).hasPrefix(original))
        }
    }

    @MainActor @Test func discardRestoresSavedValuesAndLegacyDisabledShortcut() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = "font-size = 17\nkeybind = cmd+n=unbind\n"
            try original.write(to: url, atomically: true, encoding: .utf8)
            let ghostty = Ghostty.App(configPath: url.path)
            let model = NativeSettingsModel()
            model.open(for: ghostty)
            let fontSize = try #require(NativeSetting.all.first { $0.id == "font-size" })
            let legacy = try #require(model.displayedShortcuts.first { $0.trigger == "super+n" })
            #expect(legacy.disabled)
            #expect(legacy.actions == ["new_window"])
            try model.changeShortcut(legacy, trigger: legacy.trigger, actions: legacy.actions)
            model.setValue("21", for: fontSize)
            #expect(model.hasChanges)
            model.discardChanges()
            #expect(model.value(for: fontSize) == "17")
            #expect(model.displayedShortcuts.first { $0.trigger == "super+n" }?.disabled == true)
            #expect(!model.hasChanges)
            #expect(try String(contentsOf: url, encoding: .utf8) == original)
        }
    }

    @Test func editsToRepeatedFontAndPaletteOptionsPreserveOtherEntries() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = "# Font fallback order\nfont-family = Menlo\nfont-family = Monaco\n" +
                "keybind = super+shift+f12=new_tab\npalette = 4=#112233\n"
            try Data(original.utf8).write(to: url)
            let config = try NativeSettingsConfig(url: url)
            let updated = try config.save(changes: [:], repeated: [
                "font-family": [.init(originalIndex: 0, value: "SF Mono"), .init(originalIndex: 1, value: "Monaco")],
                "palette": [.init(originalIndex: 0, value: "4=#445566"), .init(originalIndex: nil, value: "6=#abcdef")],
            ])
            #expect(updated.repeatedValues["font-family"] == ["SF Mono", "Monaco"])
            #expect(updated.repeatedValues["palette"] == ["4=#445566", "6=#abcdef"])
            let expected = original.replacingOccurrences(of: "Menlo", with: "SF Mono")
                .replacingOccurrences(of: "#112233", with: "#445566") + "palette = 6=#abcdef\n"
            #expect(try String(contentsOf: url, encoding: .utf8) == expected)
        }
    }

    @MainActor @Test func activeShortcutsAndColorsFollowConfigReload() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = "background = #101010\nforeground = #eeeeee\n"
            try Data(original.utf8).write(to: url)
            let ghostty = Ghostty.App(configPath: url.path)
            let model = NativeSettingsModel()
            model.open(for: ghostty)
            #expect(model.appearance.scheme == .dark)
            #expect(model.activeShortcuts.contains { $0.label.contains("=new_tab") })
            #expect(model.shortcuts.isEmpty)

            let edited = "background = #eeeeee\nforeground = #101010\n" +
                "keybind = all:super+shift+f12=new_tab\nkeybind = chain=toggle_fullscreen\n"
            try Data(edited.utf8).write(to: url)
            ghostty.reloadConfig()
            #expect(model.appearance.scheme == .light)
            #expect(model.activeShortcuts.contains {
                $0.entries == ["all:super+shift+f12=new_tab", "chain=toggle_fullscreen"]
            })
            #expect(try String(contentsOf: url, encoding: .utf8) == edited)
        }
    }

    @MainActor @Test func shortcutEditsKeepUnchangedRowsAndComments() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = "# pane keys\n keybind\t=  super+shift+f12=new_tab  \n" +
                "font-size = 17\n# keep\nkeybind = super+shift+f11=toggle_fullscreen\n"
            try Data(original.utf8).write(to: url)
            let ghostty = Ghostty.App(configPath: url.path)
            let model = NativeSettingsModel()
            model.open(for: ghostty)
            #expect(model.shortcuts.count == 2)
            model.shortcuts[0].value = ""
            model.save()
            #expect(model.error != nil)
            #expect(try String(contentsOf: url, encoding: .utf8) == original)
            model.shortcuts[0].value = "super+shift+f12=toggle_fullscreen"
            model.shortcuts.append(.init(originalIndex: nil, value: "super+shift+f10=new_window"))
            model.save()
            #expect(model.saved)
            let expected = original.replacingOccurrences(of: "f12=new_tab", with: "f12=toggle_fullscreen") +
                "keybind = super+shift+f10=new_window\n"
            #expect(try String(contentsOf: url, encoding: .utf8) == expected)
            #expect(model.activeShortcuts.contains { $0.label == "super+shift+f10=new_window" })
        }
    }

    @Test func savePreservesUneditedBytesAndBacksUpOriginal() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = [
                "\u{feff}# 配置", "font-size = 12", "config-file = ?local.ghostty",
                "# --- GhosttyCN visual settings ---",
                "  font-size\t= \"14\"  ", "theme = Dracula",
                "keybind = cmd+t=new_tab", "keybind = cmd+w=close_surface",
                "unknown-setting = keep", "# --- End GhosttyCN visual settings ---",
            ].joined(separator: "\r\n")
            try Data(original.utf8).write(to: url)

            let snapshot = try NativeSettingsConfig(url: url)
            #expect(snapshot.values["font-size"] == "14")
            let saved = try snapshot.save(changes: ["font-size": "17.5", "cursor-style": "bar"])
            let expected = original.replacingOccurrences(of: "\"14\"", with: "17.5") + "\r\ncursor-style = bar\r\n"
            #expect(try Data(contentsOf: url) == Data(expected.utf8))
            #expect(saved.values["font-size"] == "17.5")
            #expect(saved.values["cursor-style"] == "bar")

            let next = try saved.save(changes: ["font-size": "18"])
            let versions = try next.backups.versions()
            #expect(versions.count == 2)
            #expect(try versions.map { try next.backups.contents(of: $0) } == [Data(expected.utf8), Data(original.utf8)])
        }
    }

    @Test func retainsSevenBackupsAndRestoresWithoutLosingTheCurrentConfiguration() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let legacy = url.appendingPathExtension("before-ghostty-cn-native")
            let original = Data("# original\nfont-size = 10\n".utf8)
            try original.write(to: url)
            try original.write(to: legacy)
            var snapshot = try NativeSettingsConfig(url: url)
            for size in 11...19 {
                snapshot = try snapshot.save(changes: ["font-size": String(size)])
            }
            let versions = try snapshot.backups.versions()
            let recent = versions.filter { $0.id != .legacy }
            let expected = (12...18).reversed().map { Data("# original\nfont-size = \($0)\n".utf8) }
            #expect(try recent.map { try snapshot.backups.contents(of: $0) } == expected)
            let oldest = try #require(recent.last)
            let recovered = try snapshot.restore(oldest)
            #expect(recovered.values["font-size"] == "12")
            let previous = try #require(recovered.backups.versions().first)
            #expect(try recovered.backups.contents(of: previous) == Data("# original\nfont-size = 19\n".utf8))
            #expect(throws: NativeSettingsConfig.EditError.self) { try snapshot.restore(oldest) }

            let first = try #require(versions.first { $0.id == .legacy })
            let restored = try recovered.restore(first)
            #expect(try Data(contentsOf: url) == original)
            #expect(try Data(contentsOf: legacy) == original)
            #expect(try restored.backups.versions().filter { $0.id != .legacy }.count == 7)
            #expect(throws: NativeSettingsConfig.EditError.self) { try snapshot.restore(first) }
        }
    }

    @Test func rejectedWriteKeepsExistingBackupHistory() throws {
        try withTemporaryDirectory { directory in
            let target = directory.appendingPathComponent("config.ghostty")
            let backups = NativeSettingsBackups(for: target)
            for size in 10...16 {
                try backups.record(Data("font-size = \(size)\n".utf8)) {}
            }
            let original = try backups.versions()
            #expect(throws: NativeSettingsConfig.EditError.self) {
                try backups.record(Data("font-size = 17\n".utf8)) {
                    throw NativeSettingsConfig.EditError.changedOnDisk
                }
            }
            #expect(try backups.versions() == original)
        }
    }

    @MainActor @Test func restoringFromSettingsReloadsTheBackupAndClearsTheDraft() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            try Data("font-size = 14\n".utf8).write(to: url)
            let app = Ghostty.App(configPath: url.path)
            let model = NativeSettingsModel()
            model.open(for: app)
            let size = try #require(NativeSetting.all.first { $0.id == "font-size" })
            model.setValue("16", for: size)
            model.save()
            let snapshot = try #require(model.snapshot)
            let backup = try #require(snapshot.backups.versions().first)
            model.setValue("20", for: size)
            try model.restore(backup)
            #expect(!model.hasChanges)
            #expect(model.value(for: size) == "14")
            let config = try #require(app.config.config)
            var fontSize: Float = 0
            #expect(ghostty_config_get(config, &fontSize, size.id, UInt(size.id.utf8.count)))
            #expect(fontSize == 14)
        }
    }

    @Test func invalidValuesAndExternalEditsLeaveTheFileAlone() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let original = Data("font-size = 14\n".utf8)
            try original.write(to: url)
            let snapshot = try NativeSettingsConfig(url: url)

            #expect(throws: NativeSettingsConfig.EditError.self) {
                try snapshot.save(changes: ["font-size": "big"])
            }
            #expect(throws: NativeSettingsConfig.EditError.self) {
                try snapshot.save(changes: ["cursor-style": "round"])
            }
            #expect(throws: NativeSettingsConfig.EditError.self) {
                try snapshot.save(changes: ["font-size": "16\ncursor-style = bar", "cursor-style": "block"])
            }
            #expect(throws: NativeSettingsConfig.EditError.self) {
                try snapshot.save(changes: ["font-size = 16\ncursor-style": "bar"])
            }
            #expect(try Data(contentsOf: url) == original)
            #expect(try snapshot.backups.versions().isEmpty)

            let external = Data("font-size = 14\n# Other editor\n".utf8)
            try external.write(to: url)
            #expect(throws: NativeSettingsConfig.EditError.self) {
                try snapshot.save(changes: ["font-size": "16"])
            }
            #expect(try Data(contentsOf: url) == external)
            #expect(try snapshot.backups.versions().isEmpty)
        }
    }

    @Test func writesThroughSymbolicLinkAndPreservesPermissions() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.ghostty")
            let target = directory.appendingPathComponent("shared.ghostty")
            let manager = FileManager.default
            try Data("cursor-style = bar\n".utf8).write(to: target)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            try manager.createSymbolicLink(atPath: url.path, withDestinationPath: "shared.ghostty")

            let snapshot = try NativeSettingsConfig(url: url)
            let saved = try snapshot.save(changes: ["cursor-style": ""])

            #expect(saved.values["cursor-style"] == nil)
            #expect(try manager.destinationOfSymbolicLink(atPath: url.path) == "shared.ghostty")
            #expect(try manager.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o600)
            #expect(try Data(contentsOf: target).isEmpty)
        }
    }

    private func withTemporaryDirectory(_ run: (URL) throws -> Void) throws {
        let manager = FileManager.default
        let url = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: url) }
        try run(url)
    }

    private func hasEditableField(in view: NSView, value: String) -> Bool {
        if let field = view as? NSTextField, field.isEditable, field.stringValue == value { return true }
        return view.subviews.contains { hasEditableField(in: $0, value: value) }
    }

    @MainActor private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }
}
