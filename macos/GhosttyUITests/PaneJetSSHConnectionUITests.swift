import AppKit
import CoreGraphics
import XCTest

final class PaneJetSSHConnectionUITests: GhosttyCustomConfigCase {
    private struct Fixture: Decodable {
        let config: String
        let work: String
        let start: String
        let home: String
        let remoteStarts: String
        let localStarts: String
        let identity: String
        let certificate: String
        let disconnect: String
        let strictConfig: String
        let strictKnownHosts: String
        let rejectCommits: String
        let finder: String
        let localFiles: String
        let remoteFiles: String
        let delayLstat: String
        let lstatTiming: String
    }

    @MainActor
    func testConnectionCenterSplitsTabsReconnectAndFileFollowing() throws {
        let fixture = try loadFixture()
        let app = try launch(fixture, style: "native", position: "left", certificateProfile: true)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 8))
        assertVerticalTitle("This Mac:~", in: window)
        pane.typeText("cd -- " + quote(fixture.start) + "\r")
        assertVerticalTitle("This Mac:start", in: window)
        let selectedTab = window.buttons.matching(identifier: "verticalTab")
            .matching(NSPredicate(format: "selected == YES")).firstMatch
        selectedTab.doubleClick()
        let inlineTitle = window.textFields["verticalTabTitleEditor"].firstMatch
        replaceTitle(inlineTitle, with: "Manual Left")
        inlineTitle.typeKey(.return, modifierFlags: [])
        assertVerticalTitle("Manual Left", in: window)
        selectedTab.doubleClick()
        replaceTitle(inlineTitle, with: "")
        inlineTitle.typeKey(.return, modifierFlags: [])
        assertVerticalTitle("This Mac:start", in: window)
        pane.typeText("/bin/sleep 5\r")
        assertVerticalTitle("This Mac:sleep", in: window)
        assertVerticalTitle("This Mac:start", in: window)
        pane.typeText("cd -- " + quote(fixture.home) + "\r")
        assertVerticalTitle("This Mac:~", in: window)
        openConnections(window)
        let search = window.textFields["sshConnectionSearch"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        window.buttons["sshManageConnections"].firstMatch.click()
        let manager = app.windows["Connection Manager"].firstMatch
        XCTAssertTrue(manager.waitForExistence(timeout: 5))
        capture(manager, name: "ssh-manager")
        let profile = manager.descendants(matching: .any)["sshConnection-config:fixture-cert"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        let testRow = profile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        testRow.click()
        manager.buttons["Edit Connection"].firstMatch.click()
        let username = manager.textFields["sshProfileUsername"].firstMatch
        XCTAssertTrue(username.waitForExistence(timeout: 5))
        XCTAssertEqual(username.value as? String, "cert-fixture")
        let certificateField = manager.textFields["sshCertificatePath"].firstMatch
        XCTAssertTrue(certificateField.waitForExistence(timeout: 5))
        XCTAssertEqual(certificateField.value as? String, fixture.certificate)
        capture(manager, name: "ssh-credential-editor")
        manager.buttons["Cancel"].firstMatch.click()
        XCTAssertTrue(username.waitForNonExistence(timeout: 5))
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Close Window"].firstMatch.click()
        XCTAssertTrue(manager.waitForNonExistence(timeout: 5))
        openConnections(window)
        window.descendants(matching: .any)["sshConnection-config:fixture-cert"].firstMatch
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))

        assertPath(fixture.start, app: app)
        let active = app.windows.firstMatch
        XCTAssertTrue(active.staticTexts["sshActiveHost"].firstMatch.exists)
        assertVerticalTitle("Fixture Staging:start", in: active)
        let remote = active.groups["Terminal pane"].firstMatch
        remote.click()
        remote.typeText("cd -- " + quote(fixture.work) + "\r")
        assertPath(fixture.work, app: app)
        let workTitle = "Fixture Staging:" + URL(fileURLWithPath: fixture.work).lastPathComponent
        assertVerticalTitle(workTitle, in: active)
        remote.typeText(#"printf '\033]0;not-the-tab-title\007'"# + "\r")
        assertVerticalTitle(workTitle, in: active)
        remote.typeText("/bin/sleep 5\r")
        assertVerticalTitle("Fixture Staging:sleep", in: active)
        capture(active, name: "vertical-ssh-command")
        assertVerticalTitle(workTitle, in: active)
        XCTAssertTrue(active.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "remote-only.txt")).firstMatch.exists)

        // The fixture logs the actual startup cwd of each independent SSH shell.
        var remoteCount = shellStarts(fixture.remoteStarts).count
        remote.typeKey("d", modifierFlags: .command)
        assertShellStarted(fixture.remoteStarts, after: remoteCount, directory: fixture.work)
        assertPath(fixture.work, app: app)
        remoteCount = shellStarts(fixture.remoteStarts).count
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Split Down"].firstMatch.click()
        assertShellStarted(fixture.remoteStarts, after: remoteCount, directory: fixture.work)
        assertPath(fixture.work, app: app)
        app.typeText("cd -- " + quote(fixture.start) + "\r")
        assertPath(fixture.start, app: app)
        assertVerticalTitle("Fixture Staging:start", in: active)
        app.typeText("false\r")
        app.typeKey("d", modifierFlags: .control)
        // Only disposing the exited split reveals the previously focused CWD.
        assertPath(fixture.work, app: app)
        XCTAssertFalse(app.windows.firstMatch.buttons["sshReconnect"].firstMatch.exists)
        remoteCount = shellStarts(fixture.remoteStarts).count
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["New Remote Tab"].firstMatch.click()
        assertShellStarted(fixture.remoteStarts, after: remoteCount, directory: fixture.work)
        assertPath(fixture.work, app: app)
        XCTAssertTrue(app.windows.firstMatch.buttons.matching(identifier: "verticalTab").count >= 3)

        let current = app.windows.firstMatch
        openConnections(current)
        XCTAssertTrue(current.textFields["sshConnectionSearch"].firstMatch.waitForExistence(timeout: 5))
        capture(current, name: "ssh-left-popover")
        openConnections(current)
        let terminal = current.groups["Terminal pane"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        terminal.click()
        terminal.typeText(": > " + quote(fixture.disconnect) + "\r")
        let reconnect = current.buttons["sshReconnect"].firstMatch
        XCTAssertTrue(reconnect.waitForExistence(timeout: 8))
        assertVerticalTitle("Fixture Staging", in: current)
        remoteCount = shellStarts(fixture.remoteStarts).count
        reconnect.click()
        assertShellStarted(fixture.remoteStarts, after: remoteCount, directory: fixture.work)
        assertPath(fixture.work, app: app)
        assertVerticalTitle(workTitle, in: current)
        let tabs = app.windows.firstMatch.buttons.matching(identifier: "verticalTab")
        let tabsBefore = tabs.count
        XCTAssertGreaterThanOrEqual(tabsBefore, 3)
        app.windows.firstMatch.groups["Terminal pane"].firstMatch.click()
        app.typeText("exit 255\r")
        let closed = NSPredicate { _, _ in tabs.count == tabsBefore - 1 }
        expectation(for: closed, evaluatedWith: nil)
        waitForExpectations(timeout: 8)

        var localCount = shellStarts(fixture.localStarts).count
        app.typeKey("t", modifierFlags: .command)
        assertShellStarted(fixture.localStarts, after: localCount, directory: fixture.home)
        let local = app.windows.firstMatch
        XCTAssertTrue(local.staticTexts["sshActiveHost"].firstMatch.waitForNonExistence(timeout: 8))
        assertPath(fixture.home, app: app)
        let localPane = local.groups["Terminal pane"].firstMatch
        localCount = shellStarts(fixture.localStarts).count
        localPane.typeKey("d", modifierFlags: .command)
        assertShellStarted(fixture.localStarts, after: localCount, directory: fixture.home)
        localCount = shellStarts(fixture.localStarts).count
        app.typeKey("n", modifierFlags: .command)
        assertShellStarted(fixture.localStarts, after: localCount, directory: fixture.home)
    }

    @MainActor
    func testOrdinarySSHAndAuthenticationFailureInTopTabs() throws {
        let fixture = try loadFixture()
        let app = try launch(fixture, style: "tabs", position: "top")
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 8))
        XCTAssertTrue(window.wait(for: \.title, toEqual: "This Mac:~", timeout: 8))
        pane.typeText("cd -- " + quote(fixture.start) + "\r")
        XCTAssertTrue(window.wait(for: \.title, toEqual: "This Mac:start", timeout: 8))
        for title in ["Manual Top", ""] {
            app.menuBars.menuBarItems["View"].click()
            app.menuItems["Change Tab Title..."].firstMatch.click()
            replaceTitle(window.textFields["terminalTabTitleEditor"].firstMatch, with: title)
            window.buttons["OK"].firstMatch.click()
            XCTAssertTrue(window.wait(for: \.title, toEqual: title.isEmpty ? "This Mac:start" : title, timeout: 8))
        }
        pane.typeText("/bin/sleep 5\r")
        XCTAssertTrue(window.wait(for: \.title, toEqual: "This Mac:sleep", timeout: 5))
        XCTAssertTrue(window.wait(for: \.title, toEqual: "This Mac:start", timeout: 8))
        pane.typeText("cd -- " + quote(fixture.home) + "\r")
        XCTAssertTrue(window.wait(for: \.title, toEqual: "This Mac:~", timeout: 8))
        // Bypass the local shell's SSH wrapper to exercise an unintegrated remote shell.
        pane.typeText("/usr/bin/ssh -F " + quote(fixture.config) + " fixture-stage\r")
        XCTAssertTrue(window.wait(for: \.title, toEqual: "fixture-stage", timeout: 8))
        pane.typeText("exit\r")
        XCTAssertTrue(window.wait(for: \.title, toEqual: "This Mac:~", timeout: 8))
        pane.typeText("ssh -F " + quote(fixture.config) + " fixture-stage\r")
        assertPath(fixture.home, app: app)
        XCTAssertTrue(window.staticTexts["sshActiveHost"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(window.wait(for: \.title, toEqual: "fixture-stage:~", timeout: 8))
        pane.typeText("/bin/sleep 5\r")
        XCTAssertTrue(window.wait(for: \.title, toEqual: "fixture-stage:sleep", timeout: 5))
        XCTAssertTrue(window.wait(for: \.title, toEqual: "fixture-stage:~", timeout: 8))
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(window.tabs["fixture-stage:~"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(window.tabs["This Mac:~"].firstMatch.waitForExistence(timeout: 5))
        capture(window, name: "top-ssh-and-local-titles")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.wait(for: \.title, toEqual: "fixture-stage:~", timeout: 5))
        pane.typeText("exit\r")
        XCTAssertTrue(window.staticTexts["sshActiveHost"].firstMatch.waitForNonExistence(timeout: 8))
        assertPath(fixture.home, app: app)
        pane.typeText("ssh -F " + quote(fixture.config) + " fixture-stage\r")
        XCTAssertTrue(window.staticTexts["sshActiveHost"].firstMatch.waitForExistence(timeout: 8))
        pane.typeText("cd -- " + quote(fixture.work) + "\r")
        assertPath(fixture.work, app: app)
        let remoteCount = shellStarts(fixture.remoteStarts).count
        pane.typeKey("d", modifierFlags: [.command, .shift])
        assertShellStarted(fixture.remoteStarts, after: remoteCount, directory: fixture.work)
        assertPath(fixture.work, app: app)
        window.buttons["showSSHConnections"].firstMatch.click()
        let denied = window.descendants(matching: .any)["sshConnection-config:fixture-auth-failure"].firstMatch
        XCTAssertTrue(denied.waitForExistence(timeout: 5))
        denied.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
        XCTAssertTrue(app.windows.firstMatch.buttons["sshReconnect"].firstMatch.waitForExistence(timeout: 8))
        capture(app.windows.firstMatch, name: "ssh-top-tabs-auth-failure")
        var count = shellStarts(fixture.localStarts).count
        app.typeKey("t", modifierFlags: .command)
        assertShellStarted(fixture.localStarts, after: count, directory: fixture.home)
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.windows.firstMatch.buttons["sshReconnect"].firstMatch.waitForExistence(timeout: 8))
        count = shellStarts(fixture.localStarts).count
        app.typeKey("d", modifierFlags: .command)
        let unavailable = app.windows.firstMatch.sheets.firstMatch
        XCTAssertTrue(unavailable.staticTexts["Could not inherit the SSH connection"].waitForExistence(timeout: 5))
        XCTAssertEqual(shellStarts(fixture.localStarts).count, count)
        unavailable.buttons["OK"].firstMatch.click()
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Split Right Locally"].firstMatch.click()
        assertShellStarted(fixture.localStarts, after: count, directory: fixture.home)
    }

    @MainActor
    func testDerivedSessionsRejectUnknownKeyDespiteAcceptNewConfig() throws {
        let fixture = try loadFixture()
        let app = try launch(fixture, style: "tabs", position: "top")
        defer { app.terminate() }
        let knownHosts = URL(fileURLWithPath: fixture.strictKnownHosts)
        XCTAssertFalse(try Data(contentsOf: knownHosts).isEmpty)
        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 8))
        let starts = shellStarts(fixture.remoteStarts).count
        pane.typeText("ssh -F " + quote(fixture.strictConfig) + " -oStrictHostKeyChecking=yes fixture-stage\r")
        assertShellStarted(fixture.remoteStarts, after: starts, directory: fixture.home)
        assertPath(fixture.home, app: app)
        // The test runner can read the fixture files. The fixture shell owns
        // the write, as it does for simulated disconnects.
        pane.typeText(": > " + quote(fixture.strictKnownHosts) + "\r")
        let removedKey = NSPredicate { _, _ in (try? Data(contentsOf: knownHosts).isEmpty) == true }
        expectation(for: removedKey, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
        for action in ["New Remote Tab", "Split Down"] {
            app.menuBars.menuBarItems["File"].click()
            app.menuItems[action].firstMatch.click()
            let current = app.windows.firstMatch
            XCTAssertTrue(current.buttons["sshReconnect"].firstMatch.waitForExistence(timeout: 8))
            let failure = NSPredicate(format: "value CONTAINS %@", "Host key verification failed")
            XCTAssertTrue(current.textViews.matching(failure).firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(shellStarts(fixture.remoteStarts).count, starts + 1)
            XCTAssertTrue(try Data(contentsOf: knownHosts).isEmpty)
            capture(current, name: action == "New Remote Tab" ? "ssh-unknown-key-tab" : "ssh-unknown-key-split")
            if action == "New Remote Tab" { app.typeKey("w", modifierFlags: .command) }
        }
    }

    @MainActor
    private func replaceTitle(_ editor: XCUIElement, with title: String) {
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeKey("a", modifierFlags: .command)
        if title.isEmpty {
            editor.typeKey(.delete, modifierFlags: [])
        } else {
            editor.typeText(title)
        }
    }

    @MainActor
    func testChineseConnectionCenterInCustomTitlebar() throws {
        let fixture = try loadFixture()
        let app = try launch(fixture, style: "tabs", position: "left", language: "zh-Hans", lightTheme: true, width: 75)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        assertVerticalTitle("本机:~", in: window)
        openConnections(window)
        XCTAssertEqual(window.buttons["showSSHConnections"].firstMatch.label, "快速连接")
        XCTAssertTrue(window.textFields["sshConnectionSearch"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(window.buttons["sshManageConnections"].firstMatch.label, "连接管理器…")
        let profile = window.descendants(matching: .any)["sshConnection-config:fixture-stage"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        capture(window, name: "ssh-center-zh-Hans")
        let quickConnect = window.textFields["sshQuickConnect"].firstMatch
        quickConnect.click()
        quickConnect.typeText("fixture@fixture-stage")
        let count = shellStarts(fixture.remoteStarts).count
        quickConnect.typeKey(.return, modifierFlags: [])
        assertShellStarted(fixture.remoteStarts, after: count, directory: fixture.home)
        XCTAssertTrue(quickConnect.waitForNonExistence(timeout: 5))
        assertVerticalTitle("fixture-stage:~", in: window)
        capture(window, name: "vertical-zh-Hans-titles")
    }

    @MainActor
    private func assertVerticalTitle(_ title: String, in window: XCUIElement, line: UInt = #line) {
        let tab = window.buttons.matching(identifier: "verticalTab")
            .matching(NSPredicate(format: "label == %@ AND selected == YES", title)).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8), "Expected selected tab \(title), found \(window.title)", line: line)
    }

    @MainActor
    private func openConnections(_ window: XCUIElement) {
        let launcher = window.buttons["showSSHConnections"].firstMatch
        XCTAssertTrue(launcher.waitForExistence(timeout: 8))
        launcher.click()
    }

    @MainActor
    func testInteractivePasswordAlsoAuthenticatesTheFileSidebar() throws {
        let fixture = try loadFixture()
        let app = try launch(fixture, style: "native", position: "left")
        defer { app.terminate() }
        let window = app.windows.firstMatch
        openConnections(window)
        window.buttons["sshManageConnections"].firstMatch.click()
        let manager = app.windows["Connection Manager"].firstMatch
        let profile = manager.descendants(matching: .any)["sshConnection-config:fixture-password"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        profile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        manager.buttons["Edit Connection"].firstMatch.click()
        manager.descendants(matching: .any)["sshAuthenticationMethod"].firstMatch.click()
        manager.menuItems["Interactive Password"].firstMatch.click()
        manager.buttons["Save"].firstMatch.click()
        XCTAssertTrue(manager.buttons["Save"].firstMatch.waitForNonExistence(timeout: 5))
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Close Window"].firstMatch.click()
        XCTAssertTrue(manager.waitForNonExistence(timeout: 5))
        openConnections(window)
        let count = shellStarts(fixture.remoteStarts).count
        window.descendants(matching: .any)["sshConnection-config:fixture-password"].firstMatch
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
        let pane = app.windows.firstMatch.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 8))
        let prompt = NSPredicate(format: "value CONTAINS[c] %@", "password:")
        let terminal = app.windows.firstMatch.textViews.matching(prompt).firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 8))
        let localCount = shellStarts(fixture.localStarts).count
        app.typeKey("t", modifierFlags: .command)
        assertShellStarted(fixture.localStarts, after: localCount, directory: fixture.home)
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(terminal.waitForExistence(timeout: 8))
        app.typeText("synthetic-ssh-password\r")
        assertShellStarted(fixture.remoteStarts, after: count, directory: fixture.home)
        app.typeText("cd -- " + quote(fixture.work) + "\r")
        assertPath(fixture.work, app: app)
        XCTAssertFalse(app.windows.firstMatch.buttons["sshReconnect"].firstMatch.exists)
    }

    @MainActor
    func testNewFileAndDeleteConfirmationStayInFileList() throws {
        let fixture = try loadFixture()
        let app = try launch(fixture, style: "tabs", position: "top", transferFixture: true)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 8))
        let basename = "created-" + UUID().uuidString.prefix(8) + ".txt"
        for ssh in [false, true] {
            pane.click()
            if ssh {
                pane.typeText("pj-transfer-ssh\r")
                XCTAssertTrue(window.staticTexts["sshActiveHost"].firstMatch.waitForExistence(timeout: 8))
                pane.typeText(#"cd "$PJ_REMOTE_FILES""# + "\r")
            }
            let directory = ssh ? fixture.remoteFiles : fixture.localFiles
            assertPath(directory, app: app)
            let row = fileRow("conflict.bin", in: window)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).click()
            app.typeKey("n", modifierFlags: [.command, .option])
            let name = window.textFields["fileBrowserName"].firstMatch
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            name.click()
            name.typeText(basename)
            window.buttons["Save"].firstMatch.click()
            let created = fileRow(basename, in: window)
            XCTAssertTrue(created.waitForExistence(timeout: 5))
            let url = URL(fileURLWithPath: directory).appendingPathComponent(basename)
            XCTAssertEqual(try Data(contentsOf: url), Data())
            created.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).click()
            app.typeKey(.delete, modifierFlags: .command)
            let cancel = window.buttons["Cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            capture(window, name: ssh ? "remote-delete-confirmation" : "local-delete-confirmation")
            let destructiveAction = ssh ? "Delete item" : "Move to Trash"
            XCTAssertTrue(window.buttons[destructiveAction].firstMatch.exists)
            cancel.click()
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @MainActor
    func testLocalDoubleClickSavesOriginalAndPreviewKeepsListKeys() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "local-edit-fixture.txt"
        let original = root.appendingPathComponent(name)
        try Data("preview before editing".utf8).write(to: original)
        try updateConfig("""
        command = /bin/zsh
        working-directory = \(root.path)
        window-save-state = never
        confirm-close-surface = false
        """)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.LocalEdit.UITests." + UUID().uuidString)
        app.launchArguments += ["-AppleLanguages", "(en)", "-fileBrowser.defaultVisible", "YES"]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let row = fileRow(name, in: window)
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let point = row.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        point.click()
        app.typeKey(" ", modifierFlags: [])
        let preview = window.staticTexts["Read-only preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))

        point.doubleClick()
        let editor = XCUIApplication(bundleIdentifier: "com.apple.TextEdit")
        let document = editor.windows.matching(NSPredicate(format: "title IN %@", [name, "local-edit-fixture"])).firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 10))
        let text = document.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.click()
        text.typeKey("a", modifierFlags: .command)
        text.typeText("saved to original")
        text.typeKey("s", modifierFlags: .command)
        assertBytes(Data("saved to original".utf8), at: original)
        document.typeKey("w", modifierFlags: .command)
    }

    @MainActor
    func testExternalEditSendsOnlyOnRequestAndRecoversAfterRestart() throws {
        guard let path = ProcessInfo.processInfo.environment["PANEJET_SSH_EDIT_FIXTURE"] else {
            throw XCTSkip("Run with a dedicated OpenSSH loopback fixture.")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        let config = try XCTUnwrap(fixture["config"])
        let fixtureFolder = try XCTUnwrap(fixture["directory"])
        let parent = URL(fileURLWithPath: fixtureFolder).appendingPathComponent(
            String(repeating: "long-confirmation-path-", count: 8))
        let directory = parent.appendingPathComponent(String(repeating: "unbroken", count: 18))
        let privateDirectory: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false, attributes: privateDirectory)
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: privateDirectory)
        let folder = directory.path
        let home = try XCTUnwrap(fixture["localHome"])
        let name = "remote-edit.txt"
        let original = directory.appendingPathComponent(name)
        try Data("original".utf8).write(to: original)
        try updateConfig("""
        command = /bin/zsh
        shell-integration = zsh
        window-save-state = never
        confirm-close-surface = false
        """)
        let app = try ghosttyApplication(defaultsSuite: "PaneJet.RemoteEdit.UITests." + UUID().uuidString)
        let profile: [String: Any] = [
            "id": "config:fixture-edit", "isDiscovered": true, "host": "fixture-edit",
            "name": "Fixture Editor", "port": "", "username": "", "directory": folder,
            "color": 0, "favorite": true, "authentication": "system",
        ]
        let profiles = try JSONSerialization.data(withJSONObject: [profile])
        app.launchArguments += ["-AppleLanguages", "(en)", "-fileBrowser.defaultVisible", "YES", "-fileBrowser.width", "224"]
        app.launchEnvironment["CFFIXED_USER_HOME"] = home
        app.launchEnvironment["PANEJET_UI_TEST_SSH_CONFIG"] = config
        app.launchEnvironment["PANEJET_UI_TEST_SSH_PROFILES"] = try XCTUnwrap(String(bytes: profiles, encoding: .utf8))
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        openConnections(window)
        let connection = window.descendants(matching: .any)["sshConnection-config:fixture-edit"].firstMatch
        XCTAssertTrue(connection.waitForExistence(timeout: 8))
        connection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
        assertPath(folder, app: app)
        let row = fileRow(name, in: app.windows.firstMatch)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).doubleClick()

        let editor = XCUIApplication(bundleIdentifier: "com.apple.TextEdit")
        let document = editor.windows[name].firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 10))
        let text = document.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.click()
        text.typeKey("a", modifierFlags: .command)
        text.typeText("changed locally")
        text.typeKey("s", modifierFlags: .command)
        XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
        app.activate()
        let confirm = app.windows.firstMatch.buttons["fileBrowserApproveOverwrite"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
        let confirmationWindow = app.windows.firstMatch
        let host = confirmationWindow.staticTexts["fileBrowserOverwriteHost"].firstMatch
        let remotePath = confirmationWindow.staticTexts["fileBrowserOverwritePath"].firstMatch
        let identity = confirmationWindow.scrollViews["fileBrowserOverwriteIdentity"].firstMatch
        XCTAssertEqual(host.label, "fixture-edit")
        XCTAssertEqual(remotePath.label, original.path)
        XCTAssertTrue(identity.exists)
        XCTAssertGreaterThan(remotePath.frame.maxY, identity.frame.maxY)
        capture(confirmationWindow, name: "confirm-remote-overwrite-top")
        identity.scroll(byDeltaX: 0, deltaY: -350)
        let pathEndVisible = NSPredicate { _, _ in remotePath.frame.maxY <= identity.frame.maxY + 1 }
        expectation(for: pathEndVisible, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
        capture(confirmationWindow, name: "confirm-remote-overwrite-bottom")
        confirm.click()
        assertBytes(Data("changed locally".utf8), at: original)

        editor.activate()
        text.click()
        text.typeKey("a", modifierFlags: .command)
        text.typeText("unsent after restart")
        text.typeKey("s", modifierFlags: .command)
        app.activate()
        let cancel = app.windows.firstMatch.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.click()
        XCTAssertEqual(try Data(contentsOf: original), Data("changed locally".utf8))
        editor.activate()
        text.click()
        text.typeKey("a", modifierFlags: .command)
        text.typeText("edited before conflict")
        text.typeKey("s", modifierFlags: .command)
        app.activate()
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        let competingEdit = Data("changed on server".utf8)
        try competingEdit.write(to: original)
        confirm.click()
        let conflict = app.staticTexts["The original remote file changed. Your edits are still in the local copy."].firstMatch
        XCTAssertTrue(conflict.waitForExistence(timeout: 10))
        capture(app.windows.firstMatch, name: "remote-overwrite-conflict")
        XCTAssertEqual(try Data(contentsOf: original), competingEdit)
        app.terminate()
        app.launch()
        let recovered = app.windows.firstMatch.buttons["fileBrowserEditCopies"].firstMatch
        XCTAssertTrue(recovered.waitForExistence(timeout: 8))
        recovered.click()
        XCTAssertTrue(app.staticTexts["The original SSH connection ended. You can export this copy."].firstMatch
            .waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Export local copy…"].firstMatch.exists)
        XCTAssertFalse(app.buttons["fileBrowserSendRemoteCopy"].firstMatch.exists)
        XCTAssertEqual(try Data(contentsOf: original), competingEdit)
        capture(app.windows.firstMatch, name: "recovered-remote-edit")
    }

    @MainActor
    func testFinderCopiesBothWaysWithLocalAndSSHFiles() throws {
        guard ProcessInfo.processInfo.environment["PANEJET_FINDER_TESTS"] == "1" else {
            throw XCTSkip("Enable Finder tests in a dedicated graphical login.")
        }
        guard CGPreflightPostEventAccess() else {
            throw XCTSkip("The test runner lacks permission to deliver a drag across applications.")
        }
        let fixture = try loadFixture()
        let finderFolder = URL(fileURLWithPath: fixture.finder, isDirectory: true)
        let payload = Data((0..<(256 * 469)).map { UInt8(truncatingIfNeeded: $0) })
        let app = try launch(fixture, style: "tabs", position: "top", width: 86, transferFixture: true, finderLayout: true)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let pane = window.groups["Terminal pane"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 8))
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        XCTAssertTrue(NSWorkspace.shared.open(finderFolder))
        let finderWindow = finder.windows[finderFolder.lastPathComponent].firstMatch
        XCTAssertTrue(finderWindow.waitForExistence(timeout: 8))
        defer {
            let close = finderWindow.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "关闭"])).firstMatch
            if close.exists { close.click() }
        }
        finder.typeKey("2", modifierFlags: .command)
        let finderList = finderWindow.outlines.matching(NSPredicate(format: "label IN %@", ["List View", "列表视图"])).firstMatch
        XCTAssertTrue(finderList.waitForExistence(timeout: 5))
        let sidebar = window.descendants(matching: .any)["fileBrowserList"].firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        let paneDrop = sidebar.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.65))
        let listFrame = finderList.frame
        let origin = finderWindow.frame.origin
        let dropX = listFrame.minX + 20
        let dropY = listFrame.maxY - 30
        let finderDrop = finderWindow.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: dropX - origin.x, dy: dropY - origin.y))
        XCTAssertFalse(finderWindow.frame.contains(paneDrop.screenPoint), "Finder overlaps the PaneJet drop point.")
        XCTAssertFalse(window.frame.contains(finderDrop.screenPoint),
            "PaneJet \(window.frame) overlaps the Finder content at \(finderDrop.screenPoint).")

        for ssh in [false, true] {
            let directory = URL(fileURLWithPath: ssh ? fixture.remoteFiles : fixture.localFiles)
            let incoming = (ssh ? "remote" : "local") + "-in.bin"
            let outgoing = (ssh ? "remote" : "local") + "-out.bin"
            let source = directory.appendingPathComponent(outgoing)
            app.activate()
            pane.click()
            if ssh {
                pane.typeText("pj-transfer-ssh\r")
                XCTAssertTrue(window.staticTexts["sshActiveHost"].firstMatch.waitForExistence(timeout: 8))
                pane.typeText(#"cd "$PJ_REMOTE_FILES""# + "\r")
            }
            assertPath(directory.path, app: app)
            window.buttons["Refresh files"].firstMatch.click()
            let paneRow = fileRow(outgoing, in: window)
            XCTAssertTrue(paneRow.waitForExistence(timeout: 5))
            let finderRow = finderFile(incoming, in: finderWindow)
            XCTAssertTrue(finderRow.waitForExistence(timeout: 8))
            app.activate()
            try dragAcrossApps(from: paneRow.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)), to: finderDrop)
            assertBytes(payload, at: finderFolder.appendingPathComponent(outgoing))

            // Immediately drag the same row again without resetting the window.
            app.activate()
            let rowPoint = paneRow.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
            rowPoint.click() // The file list owns keyboard focus before the drop.
            let terminal = pane.textViews.firstMatch
            let terminalDrop = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            if ssh {
                let request = try JSONSerialization.data(withJSONObject: ["path": source.path, "seconds": 0.8])
                try request.write(to: URL(fileURLWithPath: fixture.delayLstat), options: .atomic)
            }
            var markerTime: TimeInterval?
            try dragAcrossApps(from: rowPoint, to: terminalDrop) { events in
                markerTime = Date().timeIntervalSince1970
                for keyDown in [true, false] {
                    let key = try XCTUnwrap(CGEvent(keyboardEventSource: events, virtualKey: 7, keyDown: keyDown))
                    key.post(tap: .cghidEventTap)
                }
            }
            let pathWithInput = outgoing + "x"
            let inserted = NSPredicate { _, _ in
                let screen = (terminal.value as? String ?? "").replacingOccurrences(of: "\n", with: "")
                return screen.components(separatedBy: outgoing).count == 2 && screen.contains(pathWithInput)
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: inserted, object: nil)], timeout: 5),
                           .completed, "The drop should insert one path and leave terminal input focused.")
            if ssh {
                let records = try String(contentsOfFile: fixture.lstatTiming, encoding: .utf8).split(separator: "\n")
                let finished = try XCTUnwrap(try records.reversed().lazy.compactMap { line -> TimeInterval? in
                    let record = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                    guard record?["event"] as? String == "finished" else { return nil }
                    return record?["time"] as? TimeInterval
                }.first)
                XCTAssertLessThan(try XCTUnwrap(markerTime), finished)
            }
            app.typeKey("u", modifierFlags: .control)

            finder.activate()
            try dragAcrossApps(from: finderRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), to: paneDrop)
            assertBytes(payload, at: directory.appendingPathComponent(incoming))
            assertBytes(payload, at: source)
            assertBytes(payload, at: finderFolder.appendingPathComponent(incoming))
            capture(finderList, name: ssh ? "finder-ssh-download" : "finder-local-copy")
            capture(window, name: ssh ? "remote-file-transfer" : "local-file-transfer")

            // An existing destination remains intact after another Finder drop.
            let conflict = finderFile("conflict.bin", in: finderWindow)
            XCTAssertTrue(conflict.waitForExistence(timeout: 5))
            finder.activate()
            try dragAcrossApps(from: conflict.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), to: paneDrop)
            let failure = window.buttons["OK"].firstMatch
            XCTAssertTrue(failure.waitForExistence(timeout: 5))
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("conflict.bin")), Data("incumbent".utf8))
            failure.click()

            if ssh {
                app.activate()
                pane.click()
                pane.typeText(#"cd "$PJ_REJECT_COMMITS""# + "\r")
                assertPath(fixture.rejectCommits, app: app)
                finder.activate()
                try dragAcrossApps(from: finderRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), to: paneDrop)
                XCTAssertTrue(failure.waitForExistence(timeout: 5))
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.rejectCommits), [])
                failure.click()
            }
        }
    }

    @MainActor
    private func fileRow(_ name: String, in window: XCUIElement) -> XCUIElement {
        window.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    @MainActor
    private func finderFile(_ name: String, in window: XCUIElement) -> XCUIElement {
        let names = [name, (name as NSString).deletingPathExtension]
        return window.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN %@ OR value IN %@", names, names)).firstMatch
    }

    /// Deliver a continuous mouse gesture to WindowServer. The ordinary
    /// element gesture targets one app's automation session.
    @MainActor
    private func dragAcrossApps(
        from source: XCUICoordinate, to target: XCUICoordinate, afterRelease: (CGEventSource) throws -> Void = { _ in }
    ) throws {
        let start = source.screenPoint
        let finish = target.screenPoint
        let events = try XCTUnwrap(CGEventSource(stateID: .hidSystemState))
        var previous = start
        func post(_ type: CGEventType, at point: CGPoint) throws {
            let event = try XCTUnwrap(CGEvent(mouseEventSource: events, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.setIntegerValueField(.mouseEventDeltaX, value: Int64((point.x - previous.x).rounded()))
            event.setIntegerValueField(.mouseEventDeltaY, value: Int64((point.y - previous.y).rounded()))
            event.post(tap: .cghidEventTap)
            previous = point
        }
        try post(.mouseMoved, at: start)
        Thread.sleep(forTimeInterval: 0.15)
        try post(.leftMouseDown, at: start)
        var released = false
        defer { if !released { try? post(.leftMouseUp, at: finish) } }
        Thread.sleep(forTimeInterval: 0.15)
        for step in 1...42 {
            let t = CGFloat(step) / 42
            try post(.leftMouseDragged, at: CGPoint(
                x: start.x + (finish.x - start.x) * t,
                y: start.y + (finish.y - start.y) * t))
            Thread.sleep(forTimeInterval: 0.02)
        }
        Thread.sleep(forTimeInterval: 0.55)
        try post(.leftMouseUp, at: finish)
        released = true
        try afterRelease(events)
    }

    private func assertBytes(_ data: Data, at url: URL, file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate { _, _ in (try? Data(contentsOf: url)) == data }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 10)
        XCTAssertEqual(result, .completed, url.lastPathComponent, file: file, line: line)
    }

    private func loadFixture() throws -> Fixture {
        guard let path = ProcessInfo.processInfo.environment["PANEJET_SSH_FIXTURE"] else {
            throw XCTSkip("A loopback SSH fixture must be running.")
        }
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    @MainActor
    private func launch(
        _ fixture: Fixture, style: String, position: String, language: String = "en",
        lightTheme: Bool = false, certificateProfile: Bool = false, width: Int = 130, transferFixture: Bool = false, finderLayout: Bool = false
    ) throws -> XCUIApplication {
        try updateConfig("""
        command = /bin/zsh
        shell-integration = zsh
        macos-titlebar-style = \(style)
        working-directory = \(transferFixture ? fixture.localFiles : fixture.home)
        window-width = \(width)
        window-height = 29
        window-save-state = never
        confirm-close-surface = false
        keybind = super+d=new_split:right
        keybind = super+shift+d=new_split:down
        """ + (lightTheme ? "\ntheme = GitHub Light Default\n" : "") +
            (finderLayout ? "\nwindow-position-x = 520\nwindow-position-y = 150\n" : ""))
        let suite = "PaneJet.SSH.UITests." + UUID().uuidString
        let app = try ghosttyApplication(defaultsSuite: suite)
        if certificateProfile {
            let profile: [String: Any] = [
                "id": "config:fixture-cert", "isDiscovered": true, "host": "fixture-cert",
                "name": "Fixture Staging", "port": "", "username": "cert-fixture",
                "group": "Validation", "directory": fixture.start, "color": 5, "favorite": true,
                "authentication": "key", "identityFile": fixture.identity, "certificateFile": fixture.certificate,
            ]
            let data = try JSONSerialization.data(withJSONObject: [profile])
            app.launchEnvironment["PANEJET_UI_TEST_SSH_PROFILES"] = try XCTUnwrap(String(bytes: data, encoding: .utf8))
        }
        app.launchArguments += [
            "-AppleLanguages", "(\(language))", "-terminal.tabBarPosition", position, "-fileBrowser.defaultVisible", "YES",
        ]
        app.launchEnvironment["CFFIXED_USER_HOME"] = fixture.home
        app.launchEnvironment["ZDOTDIR"] = fixture.home
        app.launchEnvironment["PANEJET_FIXTURE_LOCAL"] = "1"
        app.launchEnvironment["PANEJET_UI_TEST_SSH_CONFIG"] = fixture.config
        app.launch()
        return app
    }

    @MainActor
    private func assertPath(_ path: String, app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let folder = app.windows.firstMatch.buttons["fileBrowserPathButton"].firstMatch
        let expected = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let predicate = NSPredicate { value, _ in
            guard let element = value as? XCUIElement, let actual = element.value as? String,
                  actual.hasPrefix("/") else { return false }
            return URL(fileURLWithPath: actual).resolvingSymlinksInPath() == expected
        }
        let waiter = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: folder)], timeout: 10)
        XCTAssertEqual(waiter, .completed, "Expected \(path), found \(folder.value ?? "<none>")", file: file, line: line)
    }

    private func shellStarts(_ log: String) -> [String] {
        ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func assertShellStarted(
        _ log: String, after previousCount: Int, directory: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let expected = URL(fileURLWithPath: directory).resolvingSymlinksInPath()
        let predicate = NSPredicate { _, _ in
            guard let actual = self.shellStarts(log).dropFirst(previousCount).first else { return false }
            return URL(fileURLWithPath: actual).resolvingSymlinksInPath() == expected
        }
        let waiter = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 10)
        XCTAssertEqual(waiter, .completed, "Expected a shell starting in \(directory). Log: \(shellStarts(log))",
                       file: file, line: line)
    }

    private func quote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    @MainActor
    private func capture(_ window: XCUIElement, name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
