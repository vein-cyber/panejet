import AppKit
import XCTest

final class PaneJetLeftSidebarUITests: GhosttyCustomConfigCase {
    @MainActor
    func testNativeTitlebarSharesOneSidebarToggle() throws {
        try checkSidebar(style: "native")
    }

    @MainActor
    func testCustomTitlebarSharesOneSidebarToggle() throws {
        try checkSidebar(style: "tabs")
    }

    @MainActor
    func testNarrowCustomTitlebarKeepsConnectionButton() throws {
        try checkSidebar(style: "tabs", narrow: true)
    }

    @MainActor
    func testHiddenConnectionButtonHasMenuEntry() throws {
        try checkSidebar(style: "native", hidden: true)
    }

    @MainActor
    func testSplitColumnsAndSidebarRestoration() throws {
        let app = try launchPolishFixture().app
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        let tabs = window.buttons["verticalTabsToggle"].firstMatch
        let files = window.buttons["fileBrowserToggle"].firstMatch
        let tabDivider = window.descendants(matching: .any)["verticalTabsWidth"].firstMatch
        let fileDivider = window.descendants(matching: .any)["fileBrowserWidth"].firstMatch
        tabs.click()
        files.click()
        XCTAssertTrue(tabDivider.waitForExistence(timeout: 5))
        XCTAssertTrue(fileDivider.waitForExistence(timeout: 5))

        XCTAssertEqual(window.frame.width, 800, accuracy: 1)
        window.textViews.firstMatch.click()
        app.typeKey("d", modifierFlags: .command)
        let left = window.textViews.element(boundBy: 0)
        let right = window.textViews.element(boundBy: 1)
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        let initialTabs = try XCTUnwrap(tabDivider.value as? String)
        let initialFiles = try XCTUnwrap(fileDivider.value as? String)
        let medium = try [columns(app, in: left), columns(app, in: right)]
        XCTAssertTrue(medium.allSatisfy { $0 >= 20 }, "800 pt: \(medium)")
        screenshot(window, name: "split-800pt-\(medium.map(String.init).joined(separator: "-"))-cols")

        resize(window, to: 512)
        XCTAssertTrue(tabDivider.waitForNonExistence(timeout: 5))
        XCTAssertTrue(fileDivider.exists)
        let narrow = try [columns(app, in: left), columns(app, in: right)]
        XCTAssertTrue(narrow.allSatisfy { $0 >= 20 }, "512 pt: \(narrow)")
        screenshot(window, name: "split-512pt-\(narrow.map(String.init).joined(separator: "-"))-cols")

        restorePolishWindow(app, window: window)
        XCTAssertTrue(tabDivider.waitForExistence(timeout: 5))
        XCTAssertEqual(tabDivider.value as? String, initialTabs)
        XCTAssertEqual(fileDivider.value as? String, initialFiles)
        XCTAssertEqual(try [columns(app, in: left), columns(app, in: right)], medium)
        screenshot(window, name: "split-800pt-restored")

        right.click()
        app.typeKey("j", modifierFlags: [.control, .shift])
        resize(window, to: 512)
        let uneven = try [columns(app, in: left), columns(app, in: right)]
        XCTAssertTrue(uneven.allSatisfy { $0 >= 20 }, "512 pt with uneven split: \(uneven)")
        XCTAssertNotEqual(uneven[0], uneven[1])
        screenshot(window, name: "split-512pt-uneven-\(uneven.map(String.init).joined(separator: "-"))-cols")
        restorePolishWindow(app, window: window)
        XCTAssertTrue(tabDivider.waitForExistence(timeout: 5))
        XCTAssertTrue(fileDivider.exists)
        XCTAssertEqual(tabDivider.value as? String, initialTabs)
        XCTAssertEqual(fileDivider.value as? String, initialFiles)
        let restored = try [columns(app, in: left), columns(app, in: right)]
        XCTAssertTrue(restored.allSatisfy { $0 >= 20 }, "Restored 800 pt with uneven split: \(restored)")
        XCTAssertNotEqual(restored[0], restored[1])
        screenshot(window, name: "split-800pt-uneven-restored-\(restored.map(String.init).joined(separator: "-"))-cols")
    }

    @MainActor
    func testPaletteFocusReturnsToOriginalPaneAndJumpsAcrossTabs() throws {
        let app = try launchPolishFixture().app
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        let left = window.textViews.firstMatch
        left.click()
        app.typeKey("d", modifierFlags: .command)
        let right = window.textViews.element(boundBy: 1)
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        right.click()
        let quickSearch = openPolishPalette(window)
        quickSearch.typeText("SSH")
        app.typeKey(.return, modifierFlags: [])
        let address = window.textFields["sshQuickConnect"].firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        window.typeText("fixture.invalid")
        XCTAssertEqual(address.value as? String, "fixture.invalid")
        address.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(address.waitForNonExistence(timeout: 5))
        assertTerminalReceives("returned-to-right", app: app, pane: right)

        let sameTab = openPolishPalette(window)
        sameTab.typeText("Focus: Shared Fixture")
        let jumps = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Focus: Shared Fixture"))
        XCTAssertTrue(jumps.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(jumps.count, 1)
        app.typeKey(.return, modifierFlags: [])
        assertTerminalReceives("same-tab-jump-to-left", app: app, pane: left)

        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(right.waitForNonExistence(timeout: 5))
        let command = openPolishPalette(window)
        command.typeText("Focus: Shared Fixture")
        XCTAssertTrue(jumps.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(jumps.count, 2)
        let first = jumps.matching(NSPredicate(format: "label CONTAINS %@", "(Pane 1)")).firstMatch
        let second = jumps.matching(NSPredicate(format: "label CONTAINS %@", "(Pane 2)")).firstMatch
        XCTAssertTrue(first.exists)
        XCTAssertTrue(second.exists)
        screenshot(window, name: "cross-tab-same-title-pane-targets")
        first.click()
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        assertTerminalReceives("jumped-to-left", app: app, pane: left)
    }

    @MainActor
    func testConnectionEmptyStatesPortSearchAndEditor() throws {
        let app = try launchPolishFixture().app
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        window.buttons["showSSHConnections"].firstMatch.click()
        let add = window.buttons["sshAddConnection"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertEqual(window.buttons.matching(identifier: "sshAddConnection").count, 1)
        XCTAssertFalse(window.buttons["Reload SSH Config"].exists)
        let popover = window.popovers.firstMatch
        screenshot(popover.exists ? popover : window, name: "quick-connect-empty")
        add.click()

        let manager = app.windows["Connection Manager"].firstMatch
        XCTAssertTrue(manager.waitForExistence(timeout: 5))
        let host = manager.textFields["sshProfileHost"].firstMatch
        let title = manager.staticTexts["sshProfileEditorTitle"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.click()
        host.typeText("fixture.invalid")
        host.typeKey(.tab, modifierFlags: [])
        let port = manager.textFields["sshProfilePort"].firstMatch
        manager.typeText("22222")
        XCTAssertEqual(port.value as? String, "22222")
        XCTAssertTrue(title.label == "Add Connection" || title.value as? String == "Add Connection")
        screenshot(manager, name: "manager-new-title-after-host")
        manager.buttons["Save"].firstMatch.click()
        XCTAssertTrue(host.waitForNonExistence(timeout: 5))

        let search = manager.textFields["sshConnectionSearch"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(manager.buttons.matching(identifier: "sshAddConnection").count, 1)
        search.click()
        search.typeText("22222")
        let row = manager.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "sshConnection-")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        screenshot(manager, name: "manager-port-match")
        row.click()
        let edit = manager.buttons["Edit Connection"].firstMatch
        if !edit.exists { manager.typeKey(.downArrow, modifierFlags: []) }
        edit.click()
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label == "Edit Connection" || title.value as? String == "Edit Connection")
        manager.buttons["Cancel"].firstMatch.click()

        search.click()
        search.typeKey("a", modifierFlags: .command)
        search.typeText("missing")
        XCTAssertTrue(connectionMessage("No Matching Connections", in: manager).waitForExistence(timeout: 5))
        search.typeKey("a", modifierFlags: .command)
        search.typeKey(.delete, modifierFlags: [])
        let filter = manager.popUpButtons["sshConnectionFilter"].firstMatch
        for (name, empty) in [("Favorites", "No Favorite Connections"), ("Recent Connections", "No Recent Connections")] {
            filter.click()
            app.menuItems[name].firstMatch.click()
            XCTAssertTrue(connectionMessage(empty, in: manager).waitForExistence(timeout: 5))
            XCTAssertEqual(manager.buttons.matching(identifier: "sshAddConnection").count, 1)
        }
    }

    @MainActor
    func testSSHConfigAliasReload() throws {
        let (app, config) = try launchPolishFixture(aliases: "Host fixture-old\n")
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        window.buttons["showSSHConnections"].firstMatch.click()
        let quickReload = window.buttons["Reload SSH Config"].firstMatch
        let old = window.descendants(matching: .any)["sshConnection-config:fixture-old"].firstMatch
        let new = window.descendants(matching: .any)["sshConnection-config:fixture-new"].firstMatch
        XCTAssertTrue(old.waitForExistence(timeout: 5))
        XCTAssertTrue(quickReload.exists)

        try "Host fixture-old fixture-new\n".write(to: config, atomically: true, encoding: .utf8)
        quickReload.click()
        XCTAssertTrue(new.waitForExistence(timeout: 5))
        XCTAssertTrue(old.exists)
        let popover = window.popovers.firstMatch
        screenshot(popover.exists ? popover : window, name: "quick-connect-reload-added-alias")

        try "".write(to: config, atomically: true, encoding: .utf8)
        quickReload.click()
        XCTAssertTrue(new.waitForNonExistence(timeout: 5))
        XCTAssertTrue(old.waitForNonExistence(timeout: 5))
        XCTAssertFalse(quickReload.exists)
        XCTAssertTrue(window.buttons["sshAddConnection"].firstMatch.exists)
        window.buttons["sshManageConnections"].firstMatch.click()
        let manager = app.windows["Connection Manager"].firstMatch
        XCTAssertTrue(manager.waitForExistence(timeout: 5))
        XCTAssertTrue(manager.buttons["Reload SSH Config"].firstMatch.exists)
        screenshot(manager, name: "manager-reload-without-aliases")
    }

    @MainActor
    private func openPolishPalette(_ window: XCUIElement) -> XCUIElement {
        window.typeKey("g", modifierFlags: [.control, .shift])
        let search = window.textFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        return search
    }

    @MainActor
    private func assertTerminalReceives(_ marker: String, app: XCUIApplication, pane: XCUIElement) {
        app.typeText("echo \(marker)")
        app.typeKey(.return, modifierFlags: [])
        let output = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "\n\(marker)"), object: pane)
        XCTAssertEqual(XCTWaiter.wait(for: [output], timeout: 5), .completed)
    }

    private func connectionMessage(_ message: String, in manager: XCUIElement) -> XCUIElement {
        manager.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", message, message)).firstMatch
    }

    @MainActor
    private func launchPolishFixture(aliases: String = "") throws -> (app: XCUIApplication, sshConfig: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("config")
        try aliases.write(to: config, atomically: true, encoding: .utf8)
        try updateConfig("""
        command = /usr/bin/env PS1=fixture$ HISTFILE=/dev/null /bin/bash --noprofile --norc
        shell-integration = none
        macos-titlebar-style = native
        window-save-state = never
        confirm-close-surface = false
        working-directory = \(root.path)
        keybind = ctrl+shift+g=toggle_command_palette
        keybind = ctrl+shift+j=resize_split:left,24
        keybind = ctrl+shift+k=reset_window_size
        window-width = 99
        window-height = 28
        window-position-x = 90
        window-position-y = 60
        auto-update = off
        title = Shared Fixture
        """)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.Polish." + UUID().uuidString)
        app.launchEnvironment["HOME"] = root.path
        app.launchEnvironment["CFFIXED_USER_HOME"] = root.path
        app.launchEnvironment["ZDOTDIR"] = root.path
        app.launchEnvironment["PANEJET_UI_TEST_SSH_CONFIG"] = config.path
        app.launchArguments += [
            "-AppleLanguages", "(en)", "-terminal.tabBarPosition", "top", "-fileBrowser.defaultVisible", "NO"
        ]
        app.launch()
        return (app, config)
    }

    @MainActor
    private func restorePolishWindow(_ app: XCUIApplication, window: XCUIElement) {
        app.typeKey("k", modifierFlags: [.control, .shift])
        XCTAssertEqual(window.frame.width, 800, accuracy: 1)
    }

    @MainActor
    private func resize(_ window: XCUIElement, to width: CGFloat) {
        for _ in 0..<5 {
            let difference = width - window.frame.width
            if abs(difference) <= 1 { break }
            let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: 2, dy: 0))
            // Include the mouse movement consumed by AppKit's window resize gesture.
            let distance = difference + (difference < 0 ? -4 : 4)
            edge.click(forDuration: 0.2, thenDragTo: edge.withOffset(CGVector(dx: distance, dy: 0)))
        }
        XCTAssertEqual(window.frame.width, width, accuracy: 1)
    }

    @MainActor
    private func columns(_ app: XCUIApplication, in pane: XCUIElement) throws -> Int {
        let marker = "PANE-\(UUID().uuidString.prefix(6))"
        pane.click()
        app.typeText("clear; set -- $(stty size); echo \(marker)-$2")
        app.typeKey(.return, modifierFlags: [])
        let pattern = "\(marker)-([0-9]+)"
        let appeared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value MATCHES %@", "(?s).*\(pattern).*"), object: pane)
        XCTAssertEqual(XCTWaiter.wait(for: [appeared], timeout: 5), .completed)
        let output = try XCTUnwrap(pane.value as? String)
        let regex = try NSRegularExpression(pattern: pattern)
        let match = try XCTUnwrap(regex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)))
        let range = try XCTUnwrap(Range(match.range(at: 1), in: output))
        return try XCTUnwrap(Int(output[range]))
    }

    @MainActor
    private func checkSidebar(style: String, narrow: Bool = false, hidden: Bool = false) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try updateConfig("""
        command = /usr/bin/env PS1=fixture$ /bin/sh
        shell-integration = none
        macos-titlebar-style = \(style)
        window-save-state = never
        confirm-close-surface = false
        window-width = \(narrow ? 70 : 124)
        window-height = \(narrow ? 15 : 30)
        window-position-x = 240
        window-position-y = 130
        working-directory = \(root.path)
        """)
        let config = root.appendingPathComponent("config")
        try "Host fixture-sandbox fixture-staging\n".write(to: config, atomically: true, encoding: .utf8)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.LeftSidebar." + UUID().uuidString)
        app.launchEnvironment["PANEJET_UI_TEST_SSH_CONFIG"] = config.path
        app.launchEnvironment["CFFIXED_USER_HOME"] = root.path
        app.launchEnvironment["PANEJET_UI_TEST_SSH_PROFILES"] = #"""
        [{"id":"config:fixture-staging","isDiscovered":true,"host":"fixture-staging",
          "name":"","port":"","group":"","directory":"","color":0,"favorite":true}]
        """#
        app.launchArguments += [
            "-AppleLanguages", "(en)", "-terminal.tabBarPosition", "left", "-fileBrowser.defaultVisible", "YES"
        ]
        app.launchArguments += ["-ssh.connections.automaticFavorites", "YES"]
        if hidden { app.launchArguments += ["-ssh.connections.showButton", "NO"] }
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let toggle = window.buttons["verticalTabsToggle"].firstMatch
        let search = window.textFields["sshConnectionSearch"].firstMatch
        let files = window.buttons["fileBrowserPathButton"].firstMatch
        let tabs = window.buttons.matching(identifier: "verticalTab")
        let launcher = window.buttons["showSSHConnections"].firstMatch
        let favorite = window.buttons["sshFavorite-config:fixture-staging"].firstMatch
        XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        if narrow {
            XCTAssertFalse(favorite.exists)
        } else {
            XCTAssertTrue(favorite.waitForExistence(timeout: 5))
        }

        if hidden {
            XCTAssertFalse(launcher.exists)
            let fileMenu = app.menuBars.menuBarItems["File"]
            fileMenu.click()
            let quickConnect = app.menuItems["Quick Connect…"].firstMatch
            let managerCommand = app.menuItems["Connection Manager…"].firstMatch
            XCTAssertTrue(quickConnect.exists)
            XCTAssertTrue(managerCommand.exists)
            let menu = fileMenu.menus.firstMatch
            if menu.exists { screenshot(menu, name: "connection-file-menu") }
            quickConnect.click()
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            XCTAssertTrue(tabs.firstMatch.exists)
            app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(search.waitForNonExistence(timeout: 5))
            fileMenu.click()
            managerCommand.click()
            let manager = app.windows["Connection Manager"].firstMatch
            XCTAssertTrue(manager.waitForExistence(timeout: 5))
            XCTAssertTrue(manager.descendants(matching: .any)["sshConnection-config:fixture-staging"].firstMatch.waitForExistence(timeout: 5))
            screenshot(manager, name: "connection-manager")
            app.menuBars.menuBarItems["File"].click()
            app.menuItems["Close Window"].firstMatch.click()
            XCTAssertTrue(manager.waitForNonExistence(timeout: 5))
            app.typeKey(",", modifierFlags: .command)
            let settings = app.windows["PaneJet Settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            let settingSearch = settings.textFields["settings.search"]
            settingSearch.click()
            settingSearch.typeText("Connection Management")
            XCTAssertEqual(settingSearch.value as? String, "Connection Management")
            screenshot(settings, name: "connection-settings-search")
            let heading = settings.descendants(matching: .any)["settings.connectionManagement"].firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 5), settings.debugDescription)
            XCTAssertTrue(settings.descendants(matching: .any)["settings.connections.showButton"].firstMatch.exists)
            return
        }

        XCTAssertTrue(launcher.waitForExistence(timeout: 5))
        XCTAssertEqual(launcher.label, "Quick Connect")
        XCTAssertEqual(String(describing: launcher.value ?? ""), "0")
        XCTAssertLessThanOrEqual(toggle.frame.maxX, launcher.frame.minX + 1)
        screenshot(window, name: "\(style)-\(narrow ? "narrow-" : "")left-tabs")
        launcher.click()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(String(describing: launcher.value ?? ""), "1")
        XCTAssertTrue(window.textFields["sshQuickConnect"].firstMatch.exists)
        search.click()
        search.typeText("staging")
        let entry = window.descendants(matching: .any)["sshConnection-config:fixture-staging"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertTrue(tabs.firstMatch.exists)
        let popover = window.popovers.firstMatch
        screenshot(popover.exists ? popover : window, name: "\(style)-\(narrow ? "narrow-" : "")popover")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertEqual(String(describing: launcher.value ?? ""), "0")

        for _ in 0..<(narrow ? 5 : 1) { app.typeKey("t", modifierFlags: .command) }
        XCTAssertTrue(tabs.element(boundBy: 1).waitForExistence(timeout: 5))
        toggle.click()
        XCTAssertTrue(window.tabs.element(boundBy: 1).waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.label, "Show Left Sidebar")
        XCTAssertTrue(files.exists)
        XCTAssertFalse(favorite.exists)
        screenshot(window, name: "\(style)-\(narrow ? "narrow-" : "")top-tabs")
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Quick Connect…"].firstMatch.click()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(String(describing: launcher.value ?? ""), "1")
        screenshot(window, name: "\(style)-\(narrow ? "narrow-" : "")connection-button-active")
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.6)).click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertEqual(String(describing: launcher.value ?? ""), "0")
        app.typeKey("b", modifierFlags: [.command, .option])
        XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 5))
        app.menuBars.menuBarItems["View"].firstMatch.click()
        app.menuItems["Left Sidebar"].firstMatch.click()
        XCTAssertTrue(window.tabs.element(boundBy: 1).waitForExistence(timeout: 5))

        let previousWindowCount = app.windows.count
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: previousWindowCount + 1, timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.buttons["showSSHConnections"].firstMatch.exists)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: previousWindowCount, timeout: 5))
        XCTAssertTrue(window.tabs.element(boundBy: 1).exists)
    }

    @MainActor
    private func screenshot(_ window: XCUIElement, name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
