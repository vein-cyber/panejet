//
//  GhosttyCommandPaletteTests.swift
//  Ghostty
//
//  Created by Lukas on 19.03.2026.
//

import XCTest

final class GhosttyCommandPaletteTests: GhosttyCustomConfigCase {
    @MainActor func testBilingualPaletteAndQuickConnectFocus() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sshConfig = root.appendingPathComponent("config")
        try Data().write(to: sshConfig)
        try updateConfig("""
        command = /usr/bin/env PS1=fixture$ HISTFILE=/dev/null /bin/bash --noprofile --norc
        shell-integration = none
        window-save-state = never
        confirm-close-surface = false
        auto-update = off
        working-directory = \(root.path)
        window-position-x = 18
        window-position-y = 42
        command-palette-entry = title:Synthetic Demo,action:text:fixture
        """)
        for language in ["en", "zh-Hans"] {
            let app = try ghosttyApplication(defaultsSuite: "PaneJet.Palette." + UUID().uuidString)
            app.launchEnvironment["HOME"] = root.path
            app.launchEnvironment["CFFIXED_USER_HOME"] = root.path
            app.launchEnvironment["ZDOTDIR"] = root.path
            app.launchEnvironment["PANEJET_UI_TEST_SSH_CONFIG"] = sshConfig.path
            app.launchArguments += ["-AppleLanguages", "(\(language))", "-ssh.connections.showButton", "NO"]
            app.launch()
            defer { app.terminate() }
            let window = app.windows.firstMatch
            XCTAssertTrue(window.waitForExistence(timeout: 8))
            XCTAssertFalse(window.buttons["showSSHConnections"].exists)
            let splitTitle = language == "en" ? "Split Right" : "向右分屏"
            let menuTitle = language == "en" ? "Command Palette" : "命令面板"
            app.menuItems[menuTitle].firstMatch.click()
            let field = window.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            let splitRow = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", splitTitle))
            for query in ["Split Right", "Synthetic Demo", "Quick Connect", "SSH"] {
                field.typeKey("a", modifierFlags: .command)
                field.typeText(query)
                XCTAssertEqual(field.value as? String, query)
                if query == "Split Right" {
                    XCTAssertTrue(splitRow.firstMatch.waitForExistence(timeout: 5))
                    XCTAssertEqual(splitRow.count, 1)
                    attach(window, name: "palette-\(language)-split")
                } else {
                    let quickConnectTitle = language == "en" ? "Quick Connect" : "快速连接"
                    let title = query == "Synthetic Demo" ? query : quickConnectTitle
                    let row = window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title))
                    XCTAssertTrue(row.firstMatch.waitForExistence(timeout: 5))
                    XCTAssertEqual(row.count, 1)
                }
            }
            field.typeKey(.return, modifierFlags: [])
            let address = window.textFields["sshQuickConnect"].firstMatch
            XCTAssertTrue(address.waitForExistence(timeout: 5))
            window.typeText("fixture.invalid")
            XCTAssertEqual(address.value as? String, "fixture.invalid")
            XCTAssertEqual(window.buttons.matching(identifier: "sshAddConnection").count, 1)
            let popover = window.popovers.firstMatch
            attach(popover.exists ? popover : window, name: "quick-connect-\(language)")
            address.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(address.waitForNonExistence(timeout: 5))
            window.typeText("echo palette-focus-restored")
            window.typeKey(.return, modifierFlags: [])
            let terminal = window.textViews.firstMatch
            let output = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value CONTAINS %@", "\npalette-focus-restored"), object: terminal)
            XCTAssertEqual(XCTWaiter.wait(for: [output], timeout: 5), .completed)
        }
    }

    private func attach(_ element: XCUIElement, name: String) {
        let screenshot = XCTAttachment(screenshot: element.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor func testDismissingCommandPalette() async throws {
        let app = try ghosttyApplication()
        app.activate()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5), "New window should appear")

        app.menuItems["Command Palette"].firstMatch.click()

        let clearScreenButton = app.buttons
            .containing(NSPredicate(format: "label CONTAINS[c] 'Clear Screen'"))
            .firstMatch

        XCTAssertTrue(clearScreenButton.waitForExistence(timeout: 5), "Command Palette should appear")

        clearScreenButton.coordinate(withNormalizedOffset: .zero)
            .withOffset(.init(dx: -30, dy: 0))
            .click()

        XCTAssertTrue(clearScreenButton.waitForNonExistence(timeout: 5), "Command Palette should disappear after clicking outside")

        app.typeKey("p", modifierFlags: [.command, .shift])

        XCTAssertTrue(clearScreenButton.waitForExistence(timeout: 5), "Command Palette should appear")

        app.typeKey(.escape, modifierFlags: [])

        XCTAssertTrue(clearScreenButton.waitForNonExistence(timeout: 5), "Command Palette should disappear after typing escape")

        app.typeKey("p", modifierFlags: [.command, .shift])

        XCTAssertTrue(clearScreenButton.waitForExistence(timeout: 5), "Command Palette should appear")

        app.typeKey(.enter, modifierFlags: [])

        XCTAssertTrue(clearScreenButton.waitForNonExistence(timeout: 5), "Command Palette should disappear after submitting query")

        app.typeKey("p", modifierFlags: [.command, .shift])

        XCTAssertTrue(clearScreenButton.waitForExistence(timeout: 5), "Command Palette should appear")

        app.typeText("Clear Screen")
        app.typeKey(.enter, modifierFlags: [])

        XCTAssertTrue(clearScreenButton.waitForNonExistence(timeout: 5), "Command Palette should disappear after selecting a command by keyboard")

        app.typeKey("p", modifierFlags: [.command, .shift])
        app.typeKey(.delete, modifierFlags: [])

        XCTAssertTrue(clearScreenButton.waitForExistence(timeout: 5), "Command Palette should appear")
        clearScreenButton.click()

        XCTAssertTrue(clearScreenButton.waitForNonExistence(timeout: 5), "Command Palette should disappear after selecting a command by mouse")
    }

    @MainActor func testSelectCommandWithMouse() async throws {
        let app = try ghosttyApplication()
        app.activate()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5), "New window should appear")

        app.menuItems["Command Palette"].firstMatch.click()

        app.buttons
            .containing(NSPredicate(format: "label CONTAINS[c] 'Close All Windows'"))
            .firstMatch.click()

        XCTAssertTrue(app.windows.firstMatch.waitForNonExistence(timeout: 2), "All windows should be closed")
    }
}

