import AppKit
import XCTest

final class PaneJetVerticalTabsUITests: GhosttyCustomConfigCase {
    override static var defaultTestSuite: XCTestSuite {
        XCTestSuite(forTestCaseClass: Self.self)
    }

    @MainActor
    func testSystemTitlebarSidebarButtons() throws {
        try checkRoundTrip(titlebarStyle: "native")
    }

    @MainActor
    func testCustomTitlebarSidebarButtons() throws {
        try checkRoundTrip(titlebarStyle: "tabs")
    }

    @MainActor
    func testUndoCloseTabRestoresOrderInBothLayouts() throws {
        try updateConfig("""
        command = /bin/sh
        shell-integration = none
        macos-titlebar-style = native
        window-width = 110
        window-save-state = never
        confirm-close-surface = false
        """)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.UndoCloseTab." + UUID().uuidString)
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        let titles = ["Alpha", "Beta", "Gamma"]
        for (index, title) in titles.enumerated() {
            if index > 0 {
                pane.typeKey("t", modifierFlags: .command)
                XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: index + 1, timeout: 5))
            }
            renameFocusedTab(title, app: app, window: window)
            XCTAssertTrue(window.wait(for: \.title, toEqual: title, timeout: 5))
        }

        pane.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Beta", timeout: 5))
        pane.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        pane.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 3, timeout: 5))
        XCTAssertEqual(window.tabs.allElementsBoundByIndex.map(\.title), titles)

        toggleVerticalTabs(app)
        let tabs = window.buttons.matching(identifier: "verticalTab")
        XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(tabs.allElementsBoundByIndex.map(\.label), titles)
        pane.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Beta", timeout: 5))
    }

    @MainActor
    func testTranslucentSidebarsMeetTerminalAtBothDividers() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try updateConfig("""
        command = /bin/sh
        shell-integration = none
        macos-titlebar-style = transparent
        background = #313840
        background-opacity = 0.70
        background-blur = false
        window-width = 110
        window-height = 25
        window-save-state = never
        working-directory = \(home.path)
        """)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.TranslucentSidebars." + UUID().uuidString)
        app.launchArguments += [
            "-AppleLanguages", "(en)", "-terminal.tabBarPosition", "left", "-fileBrowser.defaultVisible", "YES",
        ]
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        checkFileOnRight(window.buttons["fileBrowserPathButton"].firstMatch, terminal: pane)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: window.screenshot().pngRepresentation))
        let scale = CGFloat(bitmap.pixelsWide) / window.frame.width
        let y = Int((pane.frame.maxY - window.frame.minY - 30) * scale)
        for edge in [pane.frame.minX, pane.frame.maxX] {
            let x = (edge - window.frame.minX) * scale
            let left = try XCTUnwrap(bitmap.colorAt(x: Int(x - 6 * scale), y: y)?.usingColorSpace(.sRGB))
            let right = try XCTUnwrap(bitmap.colorAt(x: Int(x + 6 * scale), y: y)?.usingColorSpace(.sRGB))
            XCTAssertEqual(left.redComponent, right.redComponent, accuracy: 0.12)
            XCTAssertEqual(left.greenComponent, right.greenComponent, accuracy: 0.12)
            XCTAssertEqual(left.blueComponent, right.blueComponent, accuracy: 0.12)
        }
        attachScreenshot(window, name: "translucent-sidebar-dividers")
    }

    @MainActor
    func testSidebarWidthsOpenResizeAndRestore() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        func configure(width: Int) throws {
            try updateConfig("""
            command = /bin/sh
            shell-integration = none
            macos-titlebar-style = native
            window-width = \(width)
            window-height = 25
            window-position-x = 100
            window-position-y = 130
            window-save-state = never
            working-directory = \(home.path)
            """)
        }
        try configure(width: 140)
        let suite = "PaneJet.SidebarWidths." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = try ghosttyApplication(defaultsSuite: suite)
        app.launchArguments += [
            "-AppleLanguages", "(en)", "-terminal.tabBarPosition", "left", "-fileBrowser.defaultVisible", "YES",
        ]
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        XCTAssertTrue(window.buttons["fileBrowserPathButton"].firstMatch.waitForExistence(timeout: 5))

        func check(tabs: CGFloat, files: CGFloat) {
            XCTAssertEqual(pane.frame.minX - window.frame.minX, tabs + 1, accuracy: 2)
            XCTAssertEqual(window.frame.maxX - pane.frame.maxX, files + 1, accuracy: 2)
        }

        func divider(_ left: Bool) -> XCUICoordinate {
            let frame = pane.frame
            return coordinate(in: window, x: left ? frame.minX - 0.5 : frame.maxX + 0.5, y: frame.midY)
        }

        func drag(_ left: Bool, by distance: CGFloat) {
            let handle = divider(left)
            handle.click(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: distance, dy: 0)))
        }

        check(tabs: 192, files: 280)
        attachScreenshot(window, name: "sidebar-default-widths")
        drag(true, by: -100)
        drag(false, by: 100)
        check(tabs: 144, files: 224)
        drag(true, by: 250)
        drag(false, by: -300)
        check(tabs: 280, files: 480)
        app.terminate()
        try configure(width: 65)
        app.launch()
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        XCTAssertLessThan(pane.frame.minX - window.frame.minX, 145)
        XCTAssertLessThan(window.frame.maxX - pane.frame.maxX, 225)
        XCTAssertGreaterThanOrEqual(pane.frame.width, 238)
        attachScreenshot(window, name: "sidebar-narrow-window")
        app.terminate()
        try configure(width: 140)
        app.launch()
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        check(tabs: 280, files: 480)
        divider(true).doubleClick()
        divider(false).doubleClick()
        check(tabs: 192, files: 280)
    }

    @MainActor
    func testConstrainedSidebarDragKeepsBothDividersInPlaceOnRelease() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        func configure(width: Int) throws {
            try updateConfig("""
            command = /bin/sh
            shell-integration = none
            macos-titlebar-style = native
            window-width = \(width)
            window-height = 25
            window-position-x = 100
            window-position-y = 130
            window-save-state = never
            working-directory = \(home.path)
            """)
        }
        try configure(width: 140)
        let suite = "PaneJet.ConstrainedSidebarWidths." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = try ghosttyApplication(defaultsSuite: suite)
        app.launchArguments += [
            "-AppleLanguages", "(en)", "-terminal.tabBarPosition", "left", "-fileBrowser.defaultVisible", "YES",
        ]
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        let wide = pane.frame
        let tabsHandle = coordinate(in: window, x: wide.minX - 0.5, y: wide.midY)
        tabsHandle.click(forDuration: 0.1, thenDragTo: tabsHandle.withOffset(CGVector(dx: 100, dy: 0)))
        let filesHandle = coordinate(in: window, x: wide.maxX + 0.5, y: wide.midY)
        filesHandle.click(forDuration: 0.1, thenDragTo: filesHandle.withOffset(CGVector(dx: -250, dy: 0)))

        app.terminate()
        try configure(width: 99)
        app.launch()
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        XCTAssertEqual(window.frame.width, 800, accuracy: 5)
        XCTAssertEqual(pane.frame.minX - window.frame.minX, 183, accuracy: 3)
        XCTAssertEqual(window.frame.maxX - pane.frame.maxX, 297, accuracy: 3)

        func dragAndCheck(left: Bool, by distance: CGFloat) throws {
            let before = pane.frame
            let handle = coordinate(in: window, x: left ? before.minX - 0.5 : before.maxX + 0.5, y: before.midY)
            var heldFrame: CGRect?
            // XCTest runs the main run loop while the synthesized mouse button is held.
            let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard heldFrame == nil, NSEvent.pressedMouseButtons & 1 != 0 else { return }
                    let frame = pane.frame
                    let activeChange = left ? frame.minX - before.minX : frame.maxX - before.maxX
                    guard NSEvent.pressedMouseButtons & 1 != 0, abs(activeChange - distance) <= 2 else { return }
                    heldFrame = frame
                }
            }
            defer { timer.invalidate() }
            handle.click(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: distance, dy: 0)),
                         withVelocity: .default, thenHoldForDuration: 3)
            let held = try XCTUnwrap(heldFrame, "Expected a terminal frame while the mouse button was still down")
            let after = pane.frame
            let frames = XCTAttachment(string: "Before \(before)\nHeld \(held)\nReleased \(after)")
            frames.name = left ? "left-divider-drag-frames" : "right-divider-drag-frames"
            frames.lifetime = .keepAlways
            add(frames)
            XCTAssertEqual(after.minX, held.minX, accuracy: 2)
            XCTAssertEqual(after.maxX, held.maxX, accuracy: 2)
            XCTAssertEqual(held.minX - before.minX, distance, accuracy: 2)
            XCTAssertEqual(held.maxX - before.maxX, distance, accuracy: 2)
        }

        try dragAndCheck(left: true, by: -17)
        try dragAndCheck(left: false, by: 20)
        attachScreenshot(window, name: "sidebar-constrained-drag-after-release")
    }

    @MainActor
    func testDoubleClickRenamesVerticalTabInline() throws {
        try updateConfig("""
        macos-titlebar-style = native
        window-width = 110
        window-height = 25
        window-save-state = never
        title = Original Title
        """)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.TabRename." + UUID().uuidString)
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        window.buttons["verticalTabsToggle"].firstMatch.click()
        let rows = window.buttons.matching(identifier: "verticalTab")
        let first = rows.firstMatch
        let editor = window.textFields["verticalTabTitleEditor"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(first.isSelected)

        first.doubleClick()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("New Title")
        editor.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        XCTAssertTrue(window.wait(for: \.title, toEqual: "New Title", timeout: 5))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.label), ["New Title", "Original Title"])

        first.doubleClick()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("Discarded")
        editor.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        XCTAssertEqual(first.label, "New Title")

        first.doubleClick()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeKey("a", modifierFlags: .command)
        editor.typeKey(.delete, modifierFlags: [])
        editor.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Original Title", timeout: 5))
    }

    @MainActor
    func testVerticalTabContextMenuTargetsTheClickedTab() throws {
        try updateConfig("""
        macos-titlebar-style = native
        window-width = 110
        window-height = 25
        window-save-state = never
        confirm-close-surface = false
        title = Context Test
        """)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.TabContext." + UUID().uuidString)
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        window.buttons["verticalTabsToggle"].firstMatch.click()
        let rows = window.buttons.matching(identifier: "verticalTab")
        let first = rows.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(rows.element(boundBy: 1).isSelected)
        first.rightClick()

        let close = app.menuItems["Close Tab"].firstMatch
        let closeOther = app.menuItems["Close Other Tabs"].firstMatch
        let closeRight = app.menuItems["verticalTabMenu.closeTabsOnTheRight:"].firstMatch
        let detach = app.menuItems["verticalTabMenu.moveTabToNewWindow:"].firstMatch
        let overview = app.menuItems["verticalTabMenu.toggleTabOverview:"].firstMatch
        let rename = app.menuItems["Rename Tab…"].firstMatch
        XCTAssertTrue(close.exists && closeOther.exists && closeRight.isEnabled)
        XCTAssertTrue(detach.isEnabled && overview.isEnabled && rename.isEnabled)
        let blue = app.buttons["Blue"].firstMatch
        XCTAssertTrue(blue.exists)
        blue.click()
        if !blue.exists { first.rightClick() }
        XCTAssertTrue(blue.isSelected)
        rename.click()

        let field = app.sheets.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Renamed tab")
        app.sheets.buttons["OK"].firstMatch.click()
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Renamed tab", timeout: 5))
        first.rightClick()
        overview.click()
        XCTAssertTrue(app.buttons["verticalTab"].firstMatch.waitForNonExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["verticalTab"].firstMatch.waitForExistence(timeout: 5))

        let other = app.buttons.matching(identifier: "verticalTab")
            .matching(NSPredicate(format: "label == %@", "Context Test")).firstMatch
        XCTAssertTrue(other.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.label), ["Renamed tab", "Context Test"])
        other.rightClick()
        XCTAssertTrue(closeRight.exists)
        attachScreenshot(window, name: "vertical-tab-context-menu")
        XCTAssertFalse(closeRight.isEnabled)
        detach.click()
        XCTAssertTrue(app.wait(for: \.windows.count, toEqual: 2, timeout: 5))
    }

    @MainActor
    func testVerticalTabsInNativeFullscreen() throws {
        try updateConfig("""
        macos-titlebar-style = tabs
        window-width = 100
        window-height = 25
        window-save-state = never
        keybind = ctrl+alt+shift+9=toggle_fullscreen
        """)
        let suite = "PaneJet.VerticalTabs.UITests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = try ghosttyApplication(defaultsSuite: suite)
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        toggleVerticalTabs(app)
        let addTab = window.buttons["verticalTabAdd"].firstMatch
        XCTAssertTrue(addTab.waitForExistence(timeout: 5))
        let normalWidth = window.frame.width

        pane.typeKey("9", modifierFlags: [.control, .option, .shift])
        let expanded = NSPredicate { _, _ in window.frame.width > normalWidth + 50 }
        expectation(for: expanded, evaluatedWith: window)
        waitForExpectations(timeout: 8)
        addTab.click()
        XCTAssertTrue(window.wait(for: \.buttons.matchingVerticalTabsCount, toEqual: 3, timeout: 5))
        XCTAssertFalse(window.tabs.firstMatch.isHittable)
        attachScreenshot(window, name: "vertical-tabs-native-fullscreen")

        pane.typeKey("9", modifierFlags: [.control, .option, .shift])
        XCTAssertTrue(window.wait(for: \.frame.width, toEqual: normalWidth, timeout: 8))
        XCTAssertEqual(window.buttons.matchingVerticalTabsCount, 3)
        XCTAssertFalse(window.tabs.firstMatch.isHittable)
    }

    @MainActor
    func testLongTabTitlesInBothPositions() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let short = home.appendingPathComponent("Short")
        let long = home.appendingPathComponent("START99-an-exceptionally-long-project-directory-FINISH99")
        try FileManager.default.createDirectory(at: short, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: long, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try updateConfig("""
        command = /bin/sh
        shell-integration = none
        working-directory = \(short.path)
        tab-inherit-working-directory = false
        macos-titlebar-style = native
        window-width = 75
        window-height = 25
        window-position-x = 244
        window-position-y = 130
        window-save-state = never
        """)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.TabTitles." + UUID().uuidString)
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        let longTitle = "This Mac:" + long.lastPathComponent
        let shortTitle = "This Mac:Short"
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.typeText("cd -- '\(long.path)'\r")
        XCTAssertTrue(window.wait(for: \.title, toEqual: longTitle, timeout: 5))
        pane.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        XCTAssertTrue(window.wait(for: \.title, toEqual: shortTitle, timeout: 5))
        XCTAssertEqual(window.tabs.allElementsBoundByIndex.map(\.title), [longTitle, shortTitle])

        window.tabs.firstMatch.hover()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        try attachTabTitleScreenshot(window, name: "top-long-tab-title")
        window.tabs.element(boundBy: 1).hover()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        try attachTabTitleScreenshot(window, name: "top-short-tab-title")

        window.buttons["verticalTabsToggle"].firstMatch.click()
        let rows = window.buttons.matching(identifier: "verticalTab")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.label), [longTitle, shortTitle])
        rows.firstMatch.hover()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        try attachTabTitleScreenshot(window, name: "vertical-long-tab-title")
        rows.element(boundBy: 1).hover()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        try attachTabTitleScreenshot(window, name: "vertical-short-tab-title")
    }

    @MainActor
    private func attachTabTitleScreenshot(_ window: XCUIElement, name: String) throws {
        // Window screenshots omit the system's separate tooltip window.
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let screenshot = XCUIScreen.main.screenshot()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: screenshot.pngRepresentation)?.cgImage)
        let scale = CGFloat(bitmap.width) / screen.frame.width
        let frame = window.frame
        let titleArea = CGRect(x: frame.minX * scale, y: frame.minY * scale,
                               width: frame.width * scale, height: min(frame.height, 190) * scale)
        let image = try XCTUnwrap(bitmap.cropping(to: titleArea.integral))
        let attachment = XCTAttachment(image: NSImage(cgImage: image, size: titleArea.size))
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testTopTabsStayCompactAndExposeOverflow() throws {
        try updateConfig("""
        macos-titlebar-style = native
        window-width = 120
        window-height = 25
        window-position-x = 244
        window-position-y = 130
        window-save-state = never
        title = Workspace
        confirm-close-surface = false
        """)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.CompactTabs.UITests." + UUID().uuidString)
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        let strip = window.descendants(matching: .tabGroup).firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        let fewWidth = strip.frame.width
        XCTAssertLessThan(fewWidth, 380)
        XCTAssertGreaterThan(fewWidth, 150)
        assertStripInTitlebar(window, strip: strip)
        pane.hover()
        attachScreenshot(window, name: "top-tabs-few")

        let tab = window.tabs.firstMatch
        tab.hover()
        let close = tab.buttons["_closeButton"].firstMatch
        XCTAssertTrue(close.isHittable)
        attachScreenshot(window, name: "top-tabs-hover")
        close.click()
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 0, timeout: 5))

        for _ in 0..<11 { pane.typeKey("t", modifierFlags: .command) }
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 12, timeout: 5))
        let manyWidth = strip.frame.width
        XCTAssertGreaterThan(manyWidth, fewWidth + 150)
        XCTAssertLessThanOrEqual(manyWidth, 681)
        assertStripInTitlebar(window, strip: strip)
        attachScreenshot(window, name: "top-tabs-crowded")

        app.terminate()
        try updateConfig("""
        macos-titlebar-style = native
        window-width = 70
        window-height = 25
        window-position-x = 244
        window-position-y = 130
        window-save-state = never
        title = Workspace
        """)
        app.launch()
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        for _ in 0..<11 { pane.typeKey("t", modifierFlags: .command) }
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 12, timeout: 5))
        let narrowWidth = strip.frame.width
        XCTAssertLessThan(narrowWidth, manyWidth - 100)
        assertStripInTitlebar(window, strip: strip)
        attachScreenshot(window, name: "top-tabs-narrow")
        let measurements = XCTAttachment(string:
            "Top strip widths in points: two tabs \(fewWidth), twelve tabs \(manyWidth), narrow window \(narrowWidth)")
        measurements.name = "top-strip-widths"
        measurements.lifetime = .keepAlways
        add(measurements)

        app.menuBars.menuBarItems["View"].firstMatch.click()
        let showAll = app.menuItems["toggleTabOverview:"].firstMatch
        XCTAssertTrue(showAll.isEnabled)
        showAll.click()
        attachScreenshot(window, name: "top-tabs-overview")
        app.typeKey(.escape, modifierFlags: [])
    }

    @MainActor
    func testBothSidebarsRefreshWhenThemeChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("notes.txt"))
        let fixture = """
        working-directory = \(root.path)
        command = /bin/sh
        shell-integration = none
        window-width = 120
        window-height = 25
        window-position-x = 244
        window-position-y = 130
        window-save-state = never
        title = Theme Preview
        macos-titlebar-style = transparent
        """
        try updateConfig(fixture + "\ntheme = GitHub Dark Default\n")
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.SidebarTheme.UITests." + UUID().uuidString)
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launchEnvironment["CFFIXED_USER_HOME"] = root.path
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        assertStripInTitlebar(window, strip: window.descendants(matching: .tabGroup).firstMatch)

        let fileButton = window.buttons["fileBrowserToggle"].firstMatch
        let path = window.buttons["fileBrowserPathButton"].firstMatch
        fileButton.click()
        checkFileOnRight(path, terminal: pane)
        fileButton.click()
        XCTAssertTrue(path.waitForNonExistence(timeout: 5))

        toggleVerticalTabs(app)
        fileButton.click()
        checkFileOnRight(path, terminal: pane)
        let dark = try sidebarBrightness(window)
        XCTAssertLessThan(dark, 0.30)
        attachScreenshot(window, name: "sidebars-dark-theme")

        try updateConfig(fixture + "\ntheme = GitHub Light Default\n")
        app.menuBars.menuBarItems["PaneJet"].firstMatch.click()
        app.menuItems["Reload Configuration"].firstMatch.click()
        // The file pane is still open in the same window after a theme reload.
        checkFileOnRight(path, terminal: pane)
        let light = try sidebarBrightness(window)
        XCTAssertGreaterThan(light, 0.80)
        XCTAssertGreaterThan(light - dark, 0.5)
        attachScreenshot(window, name: "sidebars-light-theme")
    }

    @MainActor
    func testQuickTabShortcutsInBothModes() throws {
        try updateConfig("""
        command = /bin/sh
        shell-integration = none
        macos-titlebar-style = native
        window-width = 110
        window-height = 25
        window-position-x = 244
        window-position-y = 130
        window-save-state = never
        keybind = super+2=unbind
        keybind = super+7=goto_tab:2
        """)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.CommandHold." + UUID().uuidString)
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        renameFocusedTab("Alpha", app: app, window: window)
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Alpha", timeout: 5))
        pane.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        let secondTitle = window.title
        XCTAssertNotEqual(secondTitle, "Alpha")

        for vertical in [false, true] {
            if vertical { window.buttons["verticalTabsToggle"].firstMatch.click() }
            let hints = window.staticTexts.matching(identifier: vertical ? "verticalTabShortcutHint" : "topTabShortcutHint")
            let hint = hints.firstMatch
            XCTAssertFalse(hint.exists)
            pane.typeKey("1", modifierFlags: .command)
            XCTAssertTrue(window.wait(for: \.title, toEqual: "Alpha", timeout: 3))
            XCTAssertFalse(hint.exists)
            pane.typeKey("7", modifierFlags: .command)
            XCTAssertTrue(window.wait(for: \.title, toEqual: secondTitle, timeout: 3))
            XCTAssertFalse(hint.exists)

            pane.typeKey("7", modifierFlags: [.command, .shift])
            XCTAssertFalse(hint.waitForExistence(timeout: 0.65))
            pane.typeKey(.tab, modifierFlags: .command)
            XCTAssertFalse(hint.waitForExistence(timeout: 0.65))
            app.activate()
        }
    }

    @MainActor
    private func renameFocusedTab(_ title: String, app: XCUIApplication, window: XCUIElement) {
        let hasTabs = window.tabs.count > 1
        let toggle = window.buttons["verticalTabsToggle"].firstMatch
        let editor: XCUIElement
        if hasTabs {
            toggle.click()
            let selected = window.buttons.matching(identifier: "verticalTab")
                .matching(NSPredicate(format: "selected == YES")).firstMatch
            XCTAssertTrue(selected.waitForExistence(timeout: 5))
            selected.doubleClick()
            editor = window.textFields["verticalTabTitleEditor"].firstMatch
        } else {
            app.menuBars.menuBarItems["View"].click()
            app.menuItems["Change Tab Title..."].firstMatch.click()
            editor = window.textFields["terminalTabTitleEditor"].firstMatch
        }
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText(title)
        if hasTabs {
            editor.typeKey(.return, modifierFlags: [])
        } else {
            window.buttons["OK"].firstMatch.click()
        }
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        if hasTabs { toggle.click() }
    }

    @MainActor
    private func assertStripInTitlebar(
        _ window: XCUIElement, strip: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
        let fileButton = window.buttons["fileBrowserToggle"].firstMatch
        XCTAssertEqual(fileButton.frame.midY, strip.frame.midY, accuracy: 6, file: file, line: line)
        XCTAssertGreaterThanOrEqual(fileButton.frame.minX - strip.frame.maxX, 60, file: file, line: line)
        XCTAssertLessThanOrEqual(window.buttons["verticalTabsToggle"].frame.maxX, strip.frame.minX, file: file, line: line)
    }

    @MainActor
    private func sidebarBrightness(_ window: XCUIElement) throws -> CGFloat {
        let image = try XCTUnwrap(NSBitmapImageRep(data: window.screenshot().pngRepresentation))
        let y = image.pixelsHigh * 2 / 3
        let left = try XCTUnwrap(image.colorAt(x: image.pixelsWide / 20, y: y)?.usingColorSpace(.sRGB))
        let right = try XCTUnwrap(image.colorAt(x: image.pixelsWide * 19 / 20, y: y)?.usingColorSpace(.sRGB))
        XCTAssertEqual(left.redComponent, right.redComponent, accuracy: 0.04)
        XCTAssertEqual(left.greenComponent, right.greenComponent, accuracy: 0.04)
        XCTAssertEqual(left.blueComponent, right.blueComponent, accuracy: 0.04)
        return (left.redComponent + left.greenComponent + left.blueComponent) / 3
    }

    @MainActor
    private func checkRoundTrip(titlebarStyle: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workingDirectory = root.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: workingDirectory.appendingPathComponent("notes.txt"))
        try Data().write(to: workingDirectory.appendingPathComponent(".hidden-note"))

        try updateConfig("""
        working-directory = \(workingDirectory.path)
        command = /bin/sh
        shell-integration = none
        macos-titlebar-style = \(titlebarStyle)
        window-width = \(titlebarStyle == "tabs" ? 110 : 120)
        window-height = 25
        window-position-x = 244
        window-position-y = 130
        window-save-state = never
        confirm-close-surface = false
        """)
        let suite = "PaneJet.VerticalTabs.UITests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let app = try ghosttyApplication(defaultsSuite: suite)
        app.launchArguments += ["-AppleLanguages", "(en)", "-fileBrowser.position", "left", "-fileBrowser.width", "348"]
        // The file browser initially scans the home folder before it follows the shell.
        app.launchEnvironment["CFFIXED_USER_HOME"] = workingDirectory.path
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        renameFocusedTab("Alpha", app: app, window: window)
        XCTAssertTrue(window.wait(for: \.title, toEqual: "Alpha", timeout: 5))
        pane.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        let secondTitle = window.title
        XCTAssertNotEqual(secondTitle, "Alpha")
        let topOrder = window.tabs.allElementsBoundByIndex.map(\.title)
        XCTAssertEqual(topOrder, ["Alpha", secondTitle])

        let path = window.buttons["fileBrowserPathButton"].firstMatch
        let fileButton = window.buttons["fileBrowserToggle"].firstMatch
        let tabsButton = window.buttons["verticalTabsToggle"].firstMatch
        XCTAssertEqual(fileButton.label, "File Browser")
        XCTAssertEqual(tabsButton.label, "Show Left Sidebar")
        XCTAssertLessThan(window.buttons["_XCUI:FullScreenWindow"].frame.maxX, tabsButton.frame.minX)
        XCTAssertLessThan(tabsButton.frame.maxX, window.tabs.firstMatch.frame.minX)
        XCTAssertFalse(path.exists)

        fileButton.click()
        checkFileOnRight(path, terminal: pane)
        XCTAssertEqual(tabsButton.label, "Show Left Sidebar")
        XCTAssertEqual(window.frame.maxX - pane.frame.maxX, 349, accuracy: 3)
        let savedRightEdge = pane.frame.maxX

        let verticalTabs = window.buttons.matching(identifier: "verticalTab")
        tabsButton.click()
        XCTAssertTrue(verticalTabs.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(tabsButton.label, "Hide Left Sidebar")
        XCTAssertEqual(verticalTabs.allElementsBoundByIndex.map(\.label), topOrder)
        XCTAssertTrue(verticalTabs.element(boundBy: 1).isSelected)
        XCTAssertFalse(window.tabs.firstMatch.isHittable)
        checkFileOnRight(path, terminal: pane)
        XCTAssertEqual(pane.frame.maxX, savedRightEdge, accuracy: 2)
        attachScreenshot(window, name: "\(titlebarStyle)-independent-sidebar-buttons")

        let hiddenToggle = window.buttons["fileBrowserHiddenFiles"].firstMatch
        let hiddenFile = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", ".hidden-note,")).firstMatch
        XCTAssertFalse(hiddenFile.exists)
        hiddenToggle.click()
        XCTAssertTrue(hiddenFile.waitForExistence(timeout: 5))
        hiddenToggle.click()
        XCTAssertTrue(hiddenFile.waitForNonExistence(timeout: 5))

        tabsButton.click()
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        XCTAssertEqual(window.title, secondTitle)
        XCTAssertEqual(window.tabs.allElementsBoundByIndex.map(\.title), topOrder)
        checkFileOnRight(path, terminal: pane)
        XCTAssertEqual(pane.frame.maxX, savedRightEdge, accuracy: 2)

        fileButton.click()
        XCTAssertTrue(path.waitForNonExistence(timeout: 5))
        toggleVerticalTabs(app)
        XCTAssertTrue(verticalTabs.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(tabsButton.label, "Hide Left Sidebar")
        XCTAssertFalse(path.exists)
        fileButton.click()
        checkFileOnRight(path, terminal: pane)
        XCTAssertEqual(pane.frame.maxX, savedRightEdge, accuracy: 2)
        fileButton.click()
        XCTAssertTrue(path.waitForNonExistence(timeout: 5))
        tabsButton.click()
        XCTAssertTrue(window.wait(for: \.tabs.count, toEqual: 2, timeout: 5))
        XCTAssertFalse(path.exists)

        tabsButton.click()
        fileButton.click()
        checkFileOnRight(path, terminal: pane)
        window.buttons["verticalTabAdd"].firstMatch.click()
        XCTAssertTrue(window.wait(for: \.buttons.matchingVerticalTabsCount, toEqual: 3, timeout: 5))
        checkFileOnRight(path, terminal: pane)
        fileButton.click()
        XCTAssertTrue(path.waitForNonExistence(timeout: 5))
        XCTAssertFalse(window.tabs.firstMatch.isHittable)
        pane.hover()
        let close = window.buttons["verticalTabClose"].firstMatch
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        let first = verticalTabs.firstMatch
        first.click()
        XCTAssertTrue(first.isSelected)
        XCTAssertEqual(verticalTabs.count, 3)
        first.hover()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        pane.hover()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        first.hover()
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        let closePoint = close.frame
        let windowFrame = window.frame
        window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
            dx: closePoint.midX - windowFrame.minX, dy: closePoint.midY - windowFrame.minY)).click()
        XCTAssertTrue(window.wait(for: \.buttons.matchingVerticalTabsCount, toEqual: 2, timeout: 5))
    }

    @MainActor
    private func coordinate(in window: XCUIElement, x: CGFloat, y: CGFloat) -> XCUICoordinate {
        let frame = window.frame
        return window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x - frame.minX, dy: y - frame.minY))
    }

    @MainActor
    private func toggleVerticalTabs(_ app: XCUIApplication) {
        app.menuBars.menuBarItems["View"].firstMatch.click()
        app.menuItems["Left Sidebar"].firstMatch.click()
    }

    @MainActor
    private func checkFileOnRight(_ path: XCUIElement, terminal: XCUIElement) {
        XCTAssertTrue(path.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(path.frame.midX, terminal.frame.midX)
    }

    @MainActor
    private func attachScreenshot(_ window: XCUIElement, name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private extension XCUIElementQuery {
    var matchingVerticalTabsCount: Int { matching(identifier: "verticalTab").count }
}
