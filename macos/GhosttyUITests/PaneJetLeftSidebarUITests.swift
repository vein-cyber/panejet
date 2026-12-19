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
