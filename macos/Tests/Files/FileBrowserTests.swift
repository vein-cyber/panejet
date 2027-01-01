import AppKit
import Foundation
import Darwin
import Testing
@testable import Ghostty

struct FileBrowserTests {
    @MainActor @Test func automationKeepsItsSurfaceAndInputPermitAcrossPermissionWait() async {
        let surface = NSObject()
        let otherSurface = NSObject()
        var input = TerminalFileDropInput<String>()
        let otherInput = TerminalFileDropInput<String>()
        let old = TerminalAutomationTarget(surface, permit: input.externalInputPermit)
        let other = TerminalAutomationTarget(otherSurface, permit: otherInput.externalInputPermit)
        let (permission, authorization) = AsyncStream<Void>.makeStream()
        let (requestStarted, start) = AsyncStream<Void>.makeStream()
        let waiting = Task<Bool?, Never> { @MainActor in
            start.yield()
            start.finish()
            for await _ in permission {
                return old.resolve(surface, permit: input.externalInputPermit)?.allowsInput
            }
            return nil
        }
        for await _ in requestStarted { break }

        input.begin()
        let duringPause = TerminalAutomationTarget(surface, permit: input.externalInputPermit)
        #expect(old.resolve(surface, permit: input.externalInputPermit)?.allowsInput == false)
        #expect(other.resolve(otherSurface, permit: otherInput.externalInputPermit)?.allowsInput == true)
        input.fail(.sourceChanged)
        input.resume()
        authorization.yield()
        authorization.finish()
        let allowedAfterAuthorization = await waiting.value
        #expect(allowedAfterAuthorization == false)
        #expect(old.resolve(surface, permit: input.externalInputPermit)?.allowsInput == false)
        #expect(duringPause.resolve(surface, permit: input.externalInputPermit)?.allowsInput == false)
        #expect(old.resolve(otherSurface, permit: otherInput.externalInputPermit) == nil)

        let fresh = TerminalAutomationTarget(surface, permit: input.externalInputPermit)
        #expect(fresh.resolve(surface, permit: input.externalInputPermit)?.allowsInput == true)
        #expect(other.resolve(otherSurface, permit: otherInput.externalInputPermit)?.allowsInput == true)
    }

    @Test func successfulTerminalDropEmitsThePathBeforeTheQueuedKeysOnce() {
        var input = TerminalFileDropInput<String>()
        input.begin()
        let held = [input.hold("x"), input.hold("\r")]
        #expect(held == [true, true])
        let output = input.finish(path: "/original")
        #expect(output.count == 3)
        guard output.count == 3 else { return }
        guard case .path("/original") = output[0], case .input("x") = output[1], case .input("\r") = output[2] else {
            Issue.record("The verified path must be sent before the buffered keys")
            return
        }
        let duplicate = input.finish(path: "/original")
        let heldAfterSuccess = input.hold("y")
        #expect(duplicate.isEmpty)
        #expect(!heldAfterSuccess)
    }

    @Test(arguments: [
        TerminalFileDropFailure.sourceChanged, .timedOut, .tooMuchInput, .cancelled, .focusChanged,
    ])
    func failedTerminalDropBlocksReturnUntilExplicitRecovery(reason: TerminalFileDropFailure) {
        var input = TerminalFileDropInput<String>()
        input.begin()
        let held = [input.hold("x"), input.hold("\r")]
        #expect(held == [true, true])
        switch reason {
        case .sourceChanged:
            let output = input.finish(path: nil)
            #expect(output.isEmpty)
        case .timedOut, .focusChanged:
            input.fail(reason)
        case .tooMuchInput:
            let overflow = (0..<255).map { _ in input.hold("x") }
            #expect(overflow.allSatisfy { $0 })
        case .cancelled:
            let escapeHeld = input.hold("\u{1b}", escape: true)
            #expect(escapeHeld)
        }
        #expect(input.failure == reason)
        let returnHeld = input.hold("\r")
        let late = input.finish(path: "/late")
        #expect(returnHeld)
        #expect(late.isEmpty)
        // A different pane never receives the cancelled input.
        var other = TerminalFileDropInput<String>()
        let heldInOtherPane = other.hold("z")
        #expect(!heldInOtherPane)
        input.resume()
        #expect(input.failure == nil)
        let returnHeldAfterResume = input.hold("\r")
        #expect(!returnHeldAfterResume)
    }

    @Test(arguments: TerminalFileDropInput<String>.SubmitKey.allCases)
    func onlyANewPressReenablesReturnAfterRecovery(key: TerminalFileDropInput<String>.SubmitKey) {
        var input = TerminalFileDropInput<String>()
        input.begin()
        let originalPressRejected = input.rejectsRepeatedSubmit(key, isRepeat: false)
        #expect(!originalPressRejected)
        input.fail(.sourceChanged)
        let repeatDuringPauseRejected = input.rejectsRepeatedSubmit(key, isRepeat: true)
        #expect(repeatDuringPauseRejected)
        input.resume()
        let repeatAfterResumeRejected = input.rejectsRepeatedSubmit(key, isRepeat: true)
        let newPressRejected = input.rejectsRepeatedSubmit(key, isRepeat: false)
        let newRepeatRejected = input.rejectsRepeatedSubmit(key, isRepeat: true)
        #expect(repeatAfterResumeRejected)
        #expect(!newPressRejected)
        #expect(!newRepeatRejected)
    }

    @MainActor @Test func cancelledTerminalVerificationLeavesTheBrowserConnectionAvailable() async throws {
        let directory = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: directory.appendingPathComponent("source"))
        var connections = 0
        let model = FileBrowserModel { _ in
            connections += 1
            if connections == 2 {
                return SFTPClient(transport: try SFTPTransport(executable: "/bin/sleep", arguments: ["30"]))
            }
            return SFTPClient(transport: try SFTPTransport(
                executable: "/usr/libexec/sftp-server", arguments: ["-d", directory.path]))
        }
        defer { model.disconnect() }
        let surface = UUID()
        model.observeSurface(surface)
        model.observeTerminal(.ssh(SSHFileConnection(host: "fixture")), directory: nil, foregroundGroup: 1)
        try await waitForIdle(model)
        let file = try #require(model.files.first)
        let item = try #require(model.captureItem(file))
        let verification = Task { await model.terminalDropText(for: item, surfaceID: surface, foregroundGroup: 1) }
        for _ in 0..<100 where connections < 2 { try await Task.sleep(for: .milliseconds(1)) }
        #expect(connections == 2)
        verification.cancel()
        let cancelledAt = ContinuousClock.now
        #expect(await verification.value == nil)
        #expect(cancelledAt.duration(to: .now) < .seconds(2))
        model.refresh()
        try await waitForIdle(model)
        #expect(model.files.map(\.name) == ["source"])
        #expect(connections == 2)
    }

    @Test func directoryTitlesAndHomeAbbreviationsRespectPathBoundaries() {
        let home = "/Users/demo"
        let root = FileBrowserLocation(path: home + "/", homeDirectory: home)
        #expect(root.isHome)
        #expect(root.title == String(localized: "Home folder"))
        #expect(root.displayPath == "~")
        let project = FileBrowserLocation(path: home + "/Projects/ghostty-cn", homeDirectory: home)
        #expect(project.title == "ghostty-cn")
        #expect(project.displayPath == "~/Projects/ghostty-cn")
        #expect(project.expandingHome(in: "~/Projects") == home + "/Projects")
        #expect(project.expandingHome(in: "~") == home)
        #expect(project.expandingHome(in: "~other") == "~other")
        let neighbor = FileBrowserLocation(path: "/Users/demo-other", homeDirectory: home)
        #expect(neighbor.displayPath == "/Users/demo-other")
        #expect(!neighbor.isHome)
        let system = FileBrowserLocation(path: "/var/log", homeDirectory: home)
        #expect(system.title == "log")
        #expect(system.displayPath == "/var/log")
        #expect(FileBrowserLocation(path: "/", homeDirectory: home).title == String(localized: "Root folder"))
        #expect(FileBrowserLocation(path: ".", homeDirectory: nil).title == String(localized: "Files"))
        #expect(FileBrowserLocation(path: "/etc", homeDirectory: "/").displayPath == "~/etc")
    }

    @Test func onlyRegularFilesDisplayTheirSize() {
        for kind: BrowserFile.Kind in [.directory, .symbolicLink, .other] {
            #expect(BrowserFile(path: "/example", name: "example", kind: kind, size: 54).displayedSize == nil)
        }
        #expect(BrowserFile(path: "/example.txt", name: "example.txt", kind: .file, size: 89).displayedSize != nil)
    }

    @MainActor @Test func remoteHomeAndDirectoryTitleFollowTheRemoteSessionOnly() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("Projects")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let model = FileBrowserModel { _ in
            SFTPClient(transport: try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: ["-d", root.path]))
        }
        defer { model.disconnect() }
        model.observeTerminal(.ssh(SSHFileConnection(host: "fixture-host")), directory: nil)
        try await waitForIdle(model)
        #expect(model.remoteHome == model.path)
        #expect(model.location.title == String(localized: "Home folder"))
        #expect(model.location.displayPath == "~")
        model.navigate("~/Projects")
        try await waitForIdle(model)
        #expect(model.error == nil)
        #expect(model.location.title == "Projects")
        #expect(model.location.displayPath == "~/Projects")
        #expect(model.remoteHost == "fixture-host")
        model.navigate("~")
        try await waitForIdle(model)
        #expect(model.location.title == String(localized: "Home folder"))
        model.disconnect()
        #expect(model.remoteHome == nil)
        #expect(model.remoteHost == nil)
        #expect(model.location.homeDirectory == FileManager.default.homeDirectoryForCurrentUser.path)
    }

    @MainActor @Test func primaryActionEditsOriginalAndPreviewsIneligibleFiles() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("file.swift")
        let saved = Data("saved in place".utf8)
        try Data("original content".utf8).write(to: original)
        try Data("script fixture".utf8).write(to: root.appendingPathComponent("program.command"))
        let executable = root.appendingPathComponent("executable.txt")
        try Data("executable fixture".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try Data([0, 1]).write(to: root.appendingPathComponent("binary.txt"))
        try Data("hidden content".utf8).write(to: root.appendingPathComponent(".hidden"))
        var opened: [URL] = []
        let model = FileBrowserModel(openInEditor: { url, application in
            #expect(application == nil)
            opened.append(url)
            try saved.write(to: url, options: .atomic)
        })
        defer { model.disconnect() }
        model.navigate(root.path)
        try await waitForIdle(model)
        let file = try #require(model.files.first { $0.name == "file.swift" })
        let hidden = try #require(model.files.first { $0.name == ".hidden" })
        let invalidSelections: [Set<BrowserFile.ID>] = [[], ["missing"], [hidden.id], [file.id, hidden.id]]
        for ids in invalidSelections {
            model.activateFiles(ids)
            #expect(model.preview == nil)
            #expect(!model.busy)
        }

        model.activateFiles([file.id])
        try await waitForIdle(model)
        #expect(opened.map { $0.resolvingSymlinksInPath() } == [original.resolvingSymlinksInPath()])
        #expect(try Data(contentsOf: original) == saved)
        #expect(model.preview == nil)
        #expect(model.selectedFileID == file.id)
        model.refreshAfterLocalEdit()
        try await waitForIdle(model)
        model.activateFiles([file.id])
        try await waitForIdle(model)
        #expect(opened.count == 2)

        for name in ["program.command", "executable.txt"] {
            model.activateFiles([try #require(model.files.first { $0.name == name }).id])
            try await waitForIdle(model)
            #expect(model.preview == nil)
            #expect(opened.last?.lastPathComponent == name)
        }
        model.activateFiles([try #require(model.files.first { $0.name == "binary.txt" }).id])
        try await waitForIdle(model)
        #expect(model.preview?.name == "binary.txt")
        #expect(opened.count == 4)
        model.filter = "no matches"
        model.activateFiles([file.id])
        #expect(model.preview == nil)
        #expect(model.selectedFileID == nil)
    }

    @MainActor @Test func remotePrimaryActionReusesEditedCopyAcrossDirectories() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = root.appendingPathComponent("remote")
        let other = remote.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let original = remote.appendingPathComponent("file.txt")
        let source = Data("original".utf8)
        let modified = Data("still pending".utf8)
        try source.write(to: original)
        let store = RemoteEditStore(location: root.appendingPathComponent("edits"))
        let binding = UUID()
        var opened: [URL] = []
        let model = FileBrowserModel(edits: store, openInEditor: { url, _ in opened.append(url) }) { _ in
            SFTPClient(transport: try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: ["-d", remote.path]),
                       editConnectionID: binding)
        }
        defer { model.disconnect() }
        model.observeTerminal(.ssh(SSHFileConnection(host: "fixture-host")), directory: nil)
        try await waitForIdle(model)
        model.activateFiles([try #require(model.files.first { $0.name == "file.txt" }).id])
        try await waitForIdle(model)
        let copy = try #require(opened.first)
        #expect(copy.resolvingSymlinksInPath() != original.resolvingSymlinksInPath())
        try modified.write(to: copy, options: .atomic)
        model.activateFiles([try #require(model.files.first { $0.name == "other" }).id])
        try await waitForIdle(model)
        #expect(URL(fileURLWithPath: model.path).resolvingSymlinksInPath() == other.resolvingSymlinksInPath())
        model.navigate(remote.path)
        try await waitForIdle(model)
        model.activateFiles([try #require(model.files.first { $0.name == "file.txt" }).id])
        try await waitForIdle(model)
        #expect(opened == [copy, copy])
        #expect(try Data(contentsOf: copy) == modified)
        #expect(try Data(contentsOf: original) == source)
        let recovered = try await store.copies()
        #expect(recovered.count == 1 && recovered.first?.dirty == true)
    }

    @MainActor @Test func overwriteConsentTracksTheSavedBytesAndCancelIsReadOnly() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let root = home.appendingPathComponent(".panejet-consent-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = root.appendingPathComponent("remote")
        let privateDirectory: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: privateDirectory)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: false, attributes: privateDirectory)
        let original = remote.appendingPathComponent(".env.example")
        let initial = Data("first".utf8)
        try initial.write(to: original)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: original.path)
        let store = RemoteEditStore(location: root.appendingPathComponent("edits"))
        var opened: URL?
        let model = FileBrowserModel(edits: store, openInEditor: { url, _ in opened = url }) { _ in
            SFTPClient(transport: try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: ["-d", remote.path]),
                       editConnectionID: UUID())
        }
        defer { model.disconnect() }
        model.showsHidden = true
        model.observeTerminal(.ssh(SSHFileConnection(host: "fixture-host")), directory: nil)
        try await waitForIdle(model)
        model.activateFiles([try #require(model.files.first?.id)])
        try await waitForIdle(model)
        let local = try #require(opened)
        let second = Data("second".utf8)
        let third = Data("third".utf8)
        try second.write(to: local, options: .atomic)
        await model.refreshEdits()
        model.offerPendingOverwrite()
        try await waitForIdle(model)
        let cancelled = try #require(model.overwriteReview)
        model.dismissOverwrite()
        model.approveOverwrite(cancelled)
        model.offerPendingOverwrite()
        #expect(model.overwriteReview == nil && !model.busy)
        #expect(try Data(contentsOf: original) == initial)
        #expect(try FileManager.default.contentsOfDirectory(atPath: remote.path) == [original.lastPathComponent])

        model.prepareOverwrite(try #require(model.editCopies.first))
        try await waitForIdle(model)
        let stale = try #require(model.overwriteReview)
        try third.write(to: local, options: .atomic)
        model.approveOverwrite(stale)
        try await waitForIdle(model)
        #expect(model.error == RemoteEditError.unstableCopy.localizedDescription)
        #expect(try Data(contentsOf: original) == initial)
        model.error = nil
        await model.refreshEdits()
        model.offerPendingOverwrite()
        try await waitForIdle(model)
        model.approveOverwrite(try #require(model.overwriteReview))
        try await waitForIdle(model)
        #expect(try Data(contentsOf: original) == third)
        #expect(try FileManager.default.attributesOfItem(atPath: original.path)[.posixPermissions] as? Int == 0o640)
        #expect(model.editCopies.first?.dirty == false)

        let fourth = Data("fourth".utf8)
        try fourth.write(to: local)
        await model.refreshEdits()
        model.offerPendingOverwrite()
        try await waitForIdle(model)
        model.approveOverwrite(try #require(model.overwriteReview))
        try await waitForIdle(model)
        #expect(try Data(contentsOf: original) == fourth)
        #expect(try FileManager.default.contentsOfDirectory(atPath: remote.path) == [original.lastPathComponent])
    }

    @MainActor @Test func selectionSurvivesRefreshAndClearsWhenNoLongerVisible() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = root.appendingPathComponent("file.txt")
        let hidden = root.appendingPathComponent(".hidden")
        try Data("preview".utf8).write(to: file)
        try Data().write(to: hidden)
        let model = FileBrowserModel()
        defer { model.disconnect() }
        model.navigate(root.path)
        try await waitForIdle(model)
        let item = try #require(model.files.first { $0.name == "file.txt" })
        model.selectedFileID = item.id
        #expect(model.preview == nil) // selecting never opens or navigates
        model.refresh()
        try await waitForIdle(model)
        #expect(model.selectedFileID == item.id)
        model.filter = "folder"
        #expect(model.selectedFileID == nil)
        model.filter = ""
        model.showsHidden = true
        model.selectedFileID = try #require(model.files.first { $0.name == ".hidden" }).id
        model.showsHidden = false
        #expect(model.selectedFileID == nil)
        model.selectedFileID = item.id
        try FileManager.default.removeItem(at: file)
        model.refresh()
        try await waitForIdle(model)
        #expect(model.selectedFileID == nil)
        model.selectedFileID = try #require(model.files.first { $0.name == "folder" }).id
        model.navigate(folder.path)
        try await waitForIdle(model)
        #expect(model.selectedFileID == nil)
        #expect(model.path == folder.path)
    }

    @Test func fileActionTranslationsDoNotReuseTheKeyboardDeleteKey() throws {
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let chinese = try #require(Bundle(path: path))
        let actions = ["New folder": "新建文件夹", "New file": "新建文件",
                       "Upload file": "上传文件", "Download file": "下载文件",
                       "Rename": "重命名", "Delete item": "删除", "Learn why": "了解原因"]
        for (key, expected) in actions {
            let title = chinese.localizedString(forKey: key, value: nil, table: "Localizable")
            #expect(title == expected)
            #expect(!title.contains("…") && !title.contains("..."))
        }
        #expect(chinese.localizedString(forKey: "Delete", value: nil, table: "Localizable") == "删除键")
    }

    @Test func validatesNamesAndSSHArguments() throws {
        for name in ["", ".", "..", "a/b", "bad\nname", "bad\0name"] {
            #expect(throws: (any Error).self) { try BrowserPath.validateName(name) }
        }
        try BrowserPath.validateName("中文 'quotes' $file.txt")
        for host in ["-oProxyCommand=evil", "host;touch foo", "a\nb", "", "@host"] {
            #expect(throws: (any Error).self) { try SSHFileConnection(host: host).arguments() }
        }
        #expect(throws: (any Error).self) { try SSHFileConnection(host: "host", port: "0").arguments() }
        let arguments = try SSHFileConnection(host: "user@my-server", port: "2222").arguments()
        #expect(arguments.suffix(4) == ["-p", "2222", "user@my-server", "sftp"])
        #expect(arguments.contains("-oBatchMode=yes"))
        #expect(arguments.contains("-oStrictHostKeyChecking=yes"))
        #expect(arguments.contains("-oPermitLocalCommand=no"))
        #expect(arguments.contains("-oControlPath=none"))
        #expect(BrowserPath.join("/", "test") == "/test")
        #expect(BrowserPath.parent("/") == "/")
    }

    @Test func validatesPacketsAndTextPreviews() throws {
        var packet = SFTPPacket()
        packet.put64(0x1020_3040_5060_7080)
        packet.putString("你好\nfile")
        #expect(try packet.uint64() == 0x1020_3040_5060_7080)
        #expect(try packet.string() == "你好\nfile")
        #expect(throws: (any Error).self) { try packet.uint32() }
        var invalid = SFTPPacket(data: Data([0xff, 0xff, 0xff, 0xff]))
        #expect(throws: (any Error).self) { try invalid.bytes() }
        #expect(BrowserPath.preview(Data([65, 0, 66])) == nil)
        #expect(BrowserPath.preview(Data("中文".utf8).dropLast()) == "中")
        #expect(BrowserPath.preview(Data([0xff, 0xfe, 0xfd, 0xfc])) == nil)
        #expect(BrowserPath.preview(Data([0xff])) == nil)
    }

    @Test func localFilesAndSymlinks() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalFileBrowser()
        try await local.makeDirectory(root.appendingPathComponent("folder").path)
        let file = root.appendingPathComponent("中文 $ 'file.txt")
        try Data("hello 世界".utf8).write(to: file)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let listing = try await local.list(root.path)
        #expect(listing.first?.name == "folder")
        #expect(listing.first(where: { $0.name == "link" })?.kind == .symbolicLink)
        #expect(try await local.preview(file.path) == Data("hello 世界".utf8))
        #expect(try await local.preview(link.path) == Data("hello 世界".utf8))
        let renamed = root.appendingPathComponent("renamed")
        try await local.rename(file.path, to: renamed.path)
        #expect(FileManager.default.fileExists(atPath: renamed.path))
        await #expect(throws: (any Error).self) { try await local.rename(renamed.path, to: link.path) }
    }

    @MainActor @Test(arguments: [false, true])
    func createsAndCopiesOneRegularFileWithoutReplacingAnything(remote: Bool) async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = root.appendingPathComponent("files", isDirectory: true)
        let finder = root.appendingPathComponent("finder", isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: finder, withIntermediateDirectories: false)
        let payload = Data((0..<97_233).map { UInt8(truncatingIfNeeded: $0) })
        let source = finder.appendingPathComponent("中文 ' payload.bin")
        try payload.write(to: source)
        let model = FileBrowserModel { _ in
            SFTPClient(transport: try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: ["-d", files.path]))
        }
        defer { model.disconnect() }
        if remote {
            model.observeTerminal(.ssh(SSHFileConnection(host: "fixture-host")), directory: nil)
        } else {
            model.navigate(files.path)
        }
        try await waitForIdle(model)
        var target = try #require(model.captureTarget())

        model.create("empty.txt", directory: false, in: target)
        try await waitForIdle(model)
        let empty = files.appendingPathComponent("empty.txt")
        #expect(try Data(contentsOf: empty).isEmpty)
        try Data("existing".utf8).write(to: empty)
        model.refresh()
        try await waitForIdle(model)
        target = try #require(model.captureTarget())
        model.create("empty.txt", directory: false, in: target)
        try await waitForIdle(model)
        #expect(model.error == FileBrowserError.nameConflict.localizedDescription)
        #expect(try Data(contentsOf: empty) == Data("existing".utf8))
        model.create("../outside", directory: false, in: target)
        #expect(model.error == FileBrowserError.invalidName.localizedDescription)

        model.importFile(source, into: target)
        try await waitForIdle(model)
        target = try #require(model.captureTarget())
        let copied = files.appendingPathComponent(source.lastPathComponent)
        #expect(try Data(contentsOf: copied) == payload)
        let file = try #require(model.files.first { $0.name == source.lastPathComponent })
        let item = try #require(model.captureItem(file))
        let destination = finder.appendingPathComponent("published.bin")
        model.exportFile(item, to: destination)
        try await waitForIdle(model)
        #expect(try Data(contentsOf: destination) == payload)
        #expect(try Data(contentsOf: source) == payload)

        let incumbent = Data("incumbent".utf8)
        try incumbent.write(to: destination)
        model.exportFile(item, to: destination)
        try await waitForIdle(model)
        #expect(model.error == FileBrowserError.nameConflict.localizedDescription)
        #expect(try Data(contentsOf: destination) == incumbent)
        model.importFile(source, into: target)
        try await waitForIdle(model)
        #expect(model.error == FileBrowserError.nameConflict.localizedDescription)
        #expect(try Data(contentsOf: copied) == payload)

        let link = finder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        model.importFile(link, into: target)
        try await waitForIdle(model)
        #expect(model.error == FileBrowserError.transferType.localizedDescription)
        model.importFile(finder, into: target)
        try await waitForIdle(model)
        #expect(model.error != nil)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: finder.path)) ==
            [source.lastPathComponent, destination.lastPathComponent, "link"])
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: files.path)) == ["empty.txt", source.lastPathComponent])
    }

    @MainActor @Test(arguments: [false, true])
    func deferredOperationsCannotFollowADifferentFolderOrSession(remote: Bool) async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original", isDirectory: true)
        let next = root.appendingPathComponent("next", isDirectory: true)
        for directory in [original, next] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data(directory.lastPathComponent.utf8).write(to: directory.appendingPathComponent("same.txt"))
        }
        let model = FileBrowserModel { _ in
            SFTPClient(transport: try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: ["-d", original.path]))
        }
        defer { model.disconnect() }
        let context = TerminalSSHContext.ssh(SSHFileConnection(host: "fixture-host"))
        if remote { model.observeTerminal(context, directory: nil) } else { model.navigate(original.path) }
        try await waitForIdle(model)
        let listed = try #require(model.files.first)
        let item = try #require(model.captureItem(listed))
        let destination = root.appendingPathComponent("outside.txt")
        let error = FileBrowserError.changedLocation.localizedDescription

        model.navigate(next.path)
        try await waitForIdle(model)
        model.create("cannot-create.txt", directory: false, in: item.target)
        #expect(model.error == error)
        model.importFile(original.appendingPathComponent("same.txt"), into: item.target)
        #expect(model.error == error)
        model.remove(item)
        #expect(model.error == error)
        model.rename(item, name: "cannot-rename.txt")
        #expect(model.error == error)
        model.exportFile(item, to: destination)
        #expect(model.error == error)
        #expect(!FileManager.default.fileExists(atPath: destination.path))

        model.navigate(original.path)
        try await waitForIdle(model)
        let beforeSwitch = try #require(model.captureTarget())
        model.observeSurface(UUID())
        if remote { model.observeTerminal(context, directory: nil) } else { model.navigate(original.path) }
        try await waitForIdle(model)
        model.create("cannot-create.txt", directory: false, in: beforeSwitch)
        #expect(model.error == error)
        #expect(try FileManager.default.contentsOfDirectory(atPath: original.path) == ["same.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: next.path) == ["same.txt"])
    }

    @MainActor @Test(arguments: [false, true])
    func terminalDragEscapesPathsAndRequiresTheOriginalForeground(remote: Bool) async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let filename = "a ' & ^b~c.txt"
        let unsafeName = "unsafe\nreturn"
        for name in [filename, unsafeName] {
            try Data().write(to: root.appendingPathComponent(name))
        }

        let model = FileBrowserModel { _ in
            SFTPClient(transport: try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: ["-d", root.path]))
        }
        defer { model.disconnect() }

        let surface = UUID()
        let context: TerminalSSHContext = remote ? .ssh(SSHFileConnection(host: "fixture-host")) : .local
        model.observeSurface(surface)
        model.observeTerminal(context, directory: root, foregroundGroup: 101)
        try await waitForIdle(model)

        let file = try #require(model.files.first { $0.name == filename })
        let item = try #require(model.captureItem(file))
        let text = try #require(await model.terminalDropText(for: item, surfaceID: surface, foregroundGroup: 101))
        #expect(text.hasSuffix(#"/a\ \'\ \&\ \^b\~c.txt"#))
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-fc", "setopt EXTENDED_GLOB; printf '%s' " + text]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        shell.waitUntilExit()
        #expect(shell.terminationStatus == 0)
        #expect(String(decoding: result, as: UTF8.self) == file.path)
        #expect(await model.terminalDropText(for: item, surfaceID: UUID(), foregroundGroup: 101) == nil)
        #expect(await model.terminalDropText(for: item, surfaceID: surface, foregroundGroup: 102) == nil)

        let unsafe = try #require(model.files.first { $0.name == unsafeName })
        #expect(model.captureItem(unsafe) == nil)

        let source = root.appendingPathComponent(filename)
        try FileManager.default.moveItem(at: source, to: root.appendingPathComponent("moved"))
        #expect(await model.terminalDropText(for: item, surfaceID: surface, foregroundGroup: 101) == nil)
        model.observeSurface(UUID())
        #expect(await model.terminalDropText(for: item, surfaceID: surface, foregroundGroup: 101) == nil)
    }

    @MainActor @Test func localDragDoesNotExportAReplacementAndRetainsAStableFileForTheReceiver() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("original name.bin")
        let moved = root.appendingPathComponent("moved.bin")
        try Data([1, 2, 3]).write(to: source)
        let model = FileBrowserModel()
        model.navigate(root.path)
        try await waitForIdle(model)
        let file = try #require(model.files.first)
        let item = try #require(model.captureItem(file))
        let snapshot = try model.localDragSnapshot(for: item)
        defer { snapshot.finish(retainForReceiver: false) }
        try FileManager.default.moveItem(at: source, to: moved)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: moved)
        #expect(throws: FileBrowserError.self) { try model.localDragSnapshot(for: item) }
        #expect(model.captureItem(file) == nil)
        snapshot.finish(retainForReceiver: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(snapshot.url.lastPathComponent == source.lastPathComponent)
        #expect(try Data(contentsOf: snapshot.url) == Data([1, 2, 3]))
        snapshot.finish(retainForReceiver: false)
        #expect(!FileManager.default.fileExists(atPath: snapshot.url.path))
    }

    @Test func trashMovesTheSelectedItemBeforeCallingTheSystemTrashAPI() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("original")
        let trash = root.appendingPathComponent("synthetic-trash")
        try Data([1]).write(to: source)
        let directory = try LocalBrowserDirectory(root)
        let identity = try directory.identity(of: source.lastPathComponent)
        try directory.trash(source.lastPathComponent, matching: identity) { staged in
            try Data([2]).write(to: source)
            #expect(try Data(contentsOf: staged) == Data([1]))
            try FileManager.default.moveItem(at: staged, to: trash)
        }
        #expect(throws: FileBrowserError.self) {
            try directory.trash(source.lastPathComponent, matching: identity) { _ in Issue.record("Replacement reached Trash") }
        }
        #expect(try Data(contentsOf: source) == Data([2]))
        #expect(try Data(contentsOf: trash) == Data([1]))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)) == ["original", "synthetic-trash"])
    }

    @MainActor @Test func localDragOffersTheSamePathInBothFileFormats() {
        let url = URL(fileURLWithPath: "/tmp/a ' & b.txt")
        let writer = FileBrowserRowInteraction.LocalWriter(url: url)
        #expect(writer.pasteboardPropertyList(forType: .fileURL) as? String == url.absoluteString)
        #expect((writer.pasteboardPropertyList(forType: FileBrowserRowInteraction.LocalWriter.legacyFileNamesType) as? [String]) == [url.path])
        #expect(!writer.writableTypes(for: NSPasteboard.withUniqueName()).contains(.string))
    }

    @MainActor @Test func filePromiseCompletesOnTheOriginalListingOnly() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let data = Data([4, 2, 0, 9])
        try data.write(to: folder.appendingPathComponent("promise.bin"))
        let model = FileBrowserModel()
        defer { model.disconnect() }
        model.navigate(folder.path)
        try await waitForIdle(model)
        let file = try #require(model.files.first)
        let item = try #require(model.captureItem(file))
        let original = FileBrowserPromise(model: model, item: item)
        let provider = original.provider()
        #expect(original.filePromiseProvider(provider, fileNameForType: provider.fileType) == "promise.bin")
        let types = provider.writableTypes(for: NSPasteboard.withUniqueName())
        #expect(!Set(types.map(\.rawValue)).isDisjoint(with: NSFilePromiseReceiver.readableDraggedTypes))
        #expect(!types.contains(.fileURL))
        #expect(!types.contains(FileBrowserRowInteraction.LocalWriter.legacyFileNamesType))
        #expect(!types.contains(.string))

        let destination = root.appendingPathComponent("promise.bin")
        let error: Error? = await withCheckedContinuation { continuation in
            original.filePromiseProvider(provider, writePromiseTo: destination) { continuation.resume(returning: $0) }
        }
        #expect(error == nil)
        #expect(try Data(contentsOf: destination) == data)
        try await waitForIdle(model)
        let pending = FileBrowserPromise(model: model, item: item)
        let stale = pending.provider()
        let cancelledDestination = root.appendingPathComponent("stale.bin")
        model.navigate(root.path)
        try await waitForIdle(model)
        let failure: Error? = await withCheckedContinuation { continuation in
            pending.filePromiseProvider(stale, writePromiseTo: cancelledDestination) { continuation.resume(returning: $0) }
        }
        #expect(failure?.localizedDescription == FileBrowserError.changedLocation.localizedDescription)
        #expect(model.error == nil)
        #expect(!FileManager.default.fileExists(atPath: cancelledDestination.path))
    }

    @Test func localCopyDoesNotWriteThroughAReplacedDirectoryAndCleansUpFailedStaging() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original")
        let moved = root.appendingPathComponent("moved")
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
        let directory = try LocalBrowserDirectory(original)
        #expect(throws: FileBrowserError.self) {
            try directory.writeFile("copy.bin") { output in
                try output.write(contentsOf: Data([0, 7]))
                try FileManager.default.moveItem(at: original, to: moved)
                try FileManager.default.createSymbolicLink(at: original, withDestinationURL: root)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("copy.bin").path))
    }

    @Test func remoteUploadRefreshesItsOwnStagingMetadataAndPreservesAReplacementDirectory() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original")
        let moved = root.appendingPathComponent("moved")
        let source = root.appendingPathComponent("source")
        let fm = FileManager.default
        try fm.createDirectory(at: original, withIntermediateDirectories: false)
        let payload = Data(repeating: 7, count: 128_000)
        try payload.write(to: source)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: original.path)
        let client = SFTPClient(transport: try SFTPTransport(
            executable: "/usr/libexec/sftp-server", arguments: ["-d", original.path]))
        defer { client.cancel() }
        let path = try await client.start()
        let before = try await client.verifyDirectory(path)
        try await client.upload(regularFile(source.path), named: "first", to: path, expectedDirectory: before) { _ in }
        #expect(try Data(contentsOf: original.appendingPathComponent("first")) == payload)
        #expect(try await client.verifyDirectory(path).modificationTime != before.modificationTime)

        let expected = try await client.verifyDirectory(path)
        await #expect(throws: FileBrowserError.uploadCleanupFailed) {
            try await client.upload(regularFile(source.path), named: "second", to: path, expectedDirectory: expected) { count in
                guard count == 32_768 else { return }
                do {
                    let temporary = try #require(fm.contentsOfDirectory(atPath: original.path)
                        .first { $0.hasPrefix(".ghosttycn-upload-") })
                    try fm.moveItem(at: original, to: moved)
                    try fm.createDirectory(at: original, withIntermediateDirectories: false)
                    try Data([8]).write(to: original.appendingPathComponent(temporary))
                    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_001)],
                                         ofItemAtPath: original.path)
                } catch { Issue.record(error) }
            }
        }
        let replacement = try fm.contentsOfDirectory(at: original, includingPropertiesForKeys: nil)
        #expect(replacement.count == 1)
        #expect(try Data(contentsOf: #require(replacement.first)) == Data([8]))
        #expect(try fm.contentsOfDirectory(atPath: moved.path).contains { $0.hasPrefix(".ghosttycn-upload-") })
        await #expect(throws: FileBrowserError.changedLocation) {
            try await client.makeFile("rejected", in: path, expectedDirectory: expected)
        }
        #expect(!fm.fileExists(atPath: original.appendingPathComponent("rejected").path))
    }

    @MainActor @Test func interruptedUploadIsReportedAgainstItsOriginalLocationAfterSwitchingSessions() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("original")
        let moved = root.appendingPathComponent("moved")
        let source = root.appendingPathComponent("source")
        let fm = FileManager.default
        try fm.createDirectory(at: original, withIntermediateDirectories: false)
        try Data().write(to: source)
        let output = try FileHandle(forWritingTo: source)
        try output.truncate(atOffset: 256 * 1_024 * 1_024)
        try output.close()
        let model = FileBrowserModel { _ in
            SFTPClient(transport: try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: ["-d", original.path]))
        }
        defer { model.disconnect() }
        model.observeSurface(UUID())
        model.observeTerminal(.ssh(SSHFileConnection(host: "original-host")), directory: nil)
        try await waitForIdle(model)
        let originalPath = model.path
        let target = try #require(model.captureTarget())
        model.importFile(source, into: target)
        for _ in 0..<1_000 {
            if try fm.contentsOfDirectory(atPath: original.path).contains(where: { $0.hasPrefix(".ghosttycn-upload-") }) {
                break
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        _ = try #require(fm.contentsOfDirectory(atPath: original.path).first { $0.hasPrefix(".ghosttycn-upload-") })
        try fm.moveItem(at: original, to: moved)
        try fm.createDirectory(at: original, withIntermediateDirectories: false)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_002)], ofItemAtPath: original.path)
        model.observeSurface(UUID())
        model.observeTerminal(.local, directory: root)
        for _ in 0..<1_000 where model.interruptedUploads.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        let warning = try #require(model.interruptedUploads.first)
        #expect(warning.host == "original-host")
        #expect(warning.path == originalPath)
        #expect(model.terminalSSH == .local)
        #expect(model.error == nil)
        #expect(try fm.contentsOfDirectory(atPath: original.path).isEmpty)
        model.dismissInterruptedUpload(warning.id)
        #expect(model.interruptedUploads.isEmpty)
    }

    /// Exercises real v3 framing/handles, partial reads, EOF and mutations against
    /// Apple's OpenSSH SFTP server, without any network or user SSH credentials.
    @Test func sftpRoundTripAndSafeMutations() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let transport = try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: [])
        let client = SFTPClient(transport: transport)
        defer { client.cancel() }
        let home = try await client.start()
        #expect(home.hasPrefix("/"))
        let canonical = try await client.realpath(root.path)
        let folder = BrowserPath.join(canonical, "空 folder ' ; $test")
        try await client.makeDirectory(folder)
        // Include enough bytes for multiple packets, binary NULs, and non-ASCII names.
        let data = Data((0..<200_000).map { UInt8($0 % 256) })
        let source = root.appendingPathComponent("中文 '$file.bin")
        try data.write(to: source)
        try await client.upload(source, to: folder, progress: { _ in })
        let files = try await client.list(folder)
        let file = try #require(files.first)
        #expect(file.name == source.lastPathComponent)
        #expect(file.kind == .file)
        #expect(file.size == UInt64(data.count))
        #expect(try await client.preview(file.path) == data)
        let download = root.appendingPathComponent("download.bin")
        try await client.download(file.path, to: download, progress: { _ in })
        #expect(try Data(contentsOf: download) == data)
        let permissions = try FileManager.default.attributesOfItem(atPath: download.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
        // Existing destinations must never be overwritten.
        await #expect(throws: (any Error).self) {
            try await client.upload(source, to: folder, progress: { _ in })
        }
        await #expect(throws: (any Error).self) {
            try await client.download(file.path, to: download, progress: { _ in })
        }
        #expect(try Data(contentsOf: download) == data)
        #expect(try await client.list(folder).count == 1) // failed upload cleaned its staging file
        let renamedPath = BrowserPath.join(folder, "renamed\nfile.bin")
        try await client.rename(file.path, to: renamedPath)
        let renamed = try #require(try await client.list(folder).first)
        #expect(renamed.name == "renamed\nfile.bin")
        await #expect(throws: (any Error).self) {
            try await client.remove(BrowserFile(path: folder, name: "folder", kind: .directory, size: 0))
        }
        try await client.remove(renamed)
        try await client.remove(BrowserFile(path: folder, name: "folder", kind: .directory, size: 0))
        #expect(!FileManager.default.fileExists(atPath: folder))
        client.cancel()
        await #expect(throws: (any Error).self) { try await client.list(canonical) }
    }

    @Test func sftpFollowsFileLinksAndBoundsPreview() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("big.txt")
        try Data(repeating: 65, count: 300_000).write(to: file)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let transport = try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: [])
        let client = SFTPClient(transport: transport)
        defer { client.cancel() }
        _ = try await client.start()
        #expect(try await client.preview(file.path).count == 262_144)
        #expect(try await client.preview(link.path).count == 262_144)
        let destination = root.appendingPathComponent("download.txt")
        try await client.download(link.path, to: destination, progress: { _ in })
        #expect(try Data(contentsOf: destination).count == 300_000)
    }

    @MainActor @Test(arguments: [false, true])
    func primaryActionFollowsDirectoryAndFileLinks(remote: Bool) async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("linked text".utf8).write(to: folder.appendingPathComponent("file.txt"))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("folder-link").path, withDestinationPath: "folder")
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("chain").path, withDestinationPath: "folder-link")
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("file-link").path, withDestinationPath: "chain/file.txt")
        let model = FileBrowserModel { _ in
            SFTPClient(transport: try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: ["-d", root.path]))
        }
        defer { model.disconnect() }
        if remote {
            model.observeTerminal(.ssh(SSHFileConnection(host: "test-host")), directory: nil)
        } else { model.follow(root) }
        try await waitForIdle(model)
        let canonicalRoot = model.path
        let link = try #require(model.files.first { $0.name == "chain" })
        #expect(link.kind == .symbolicLink)
        model.activateFiles([link.id])
        try await waitForIdle(model)
        #expect(model.error == nil)
        #expect(URL(fileURLWithPath: model.path).resolvingSymlinksInPath() == folder.resolvingSymlinksInPath())
        #expect(model.files.map(\.name) == ["file.txt"])
        #expect(model.preview == nil)
        // The unchanged terminal report must not snap back after opening a directory link.
        if !remote { model.follow(root); #expect(!model.busy) }
        model.navigate(canonicalRoot)
        try await waitForIdle(model)
        let file = try #require(model.files.first { $0.name == "file-link" })
        model.activateFiles([file.id])
        try await waitForIdle(model)
        #expect(model.error == nil)
        #expect(model.preview?.name == "file-link")
        #expect(model.preview?.text == "linked text")
    }

    @Test(arguments: [false, true])
    func brokenCyclicAndSpecialFileLinksFailWithoutHanging(remote: Bool) async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, target) in [("broken", "missing"), ("loop-a", "loop-b"), ("loop-b", "loop-a"), ("pipe-link", "pipe")] {
            try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent(name).path, withDestinationPath: target)
        }
        #expect(mkfifo(root.appendingPathComponent("pipe").path, 0o600) == 0)
        let local = LocalFileBrowser()
        let client = SFTPClient(transport: try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: [], timeout: 2))
        defer { client.cancel() }
        _ = try await client.start()
        let start = ContinuousClock.now
        for name in ["broken", "loop-a", "pipe-link"] {
            let path = root.appendingPathComponent(name).path
            await #expect(throws: (any Error).self) {
                if remote { _ = try await client.preview(path) } else { _ = try await local.preview(path) }
            }
        }
        #expect(ContinuousClock.now - start < .seconds(3))
        let entries = try await local.list(root.path)
        #expect(entries.count == 5) // Failure must not hide or delete broken links.
    }

    @Test func sftpMutatesLinksWithoutChangingTheirTargets() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let content = folder.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: content)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let client = SFTPClient(transport: try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: []))
        defer { client.cancel() }
        _ = try await client.start()
        let renamed = root.appendingPathComponent("renamed-link")
        try await client.rename(link.path, to: renamed.path)
        let entry = try #require(try await client.list(root.path).first { $0.name == "renamed-link" })
        #expect(entry.kind == .symbolicLink)
        try await client.remove(entry)
        #expect(try Data(contentsOf: content) == Data("keep".utf8))
        #expect(!FileManager.default.fileExists(atPath: renamed.path))
    }

    @Test func stalledConnectionsCanBeCancelledAndTimeOut() async throws {
        let transport = try SFTPTransport(executable: "/bin/sleep", arguments: ["30"])
        let client = SFTPClient(transport: transport)
        let pending = Task { try await client.start() }
        try await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        client.cancel()
        await #expect(throws: (any Error).self) { try await pending.value }
        #expect(ContinuousClock.now - start < .seconds(2))
        let timedTransport = try SFTPTransport(executable: "/bin/sleep", arguments: ["30"], timeout: 0.1)
        let timedClient = SFTPClient(transport: timedTransport)
        defer { timedClient.cancel() }
        await #expect(throws: (any Error).self) { try await timedClient.start() }
    }

    @MainActor @Test func followsLocalDirectoryAndKeepsManualLocation() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let model = FileBrowserModel()
        model.follow(root, active: false)
        #expect(!model.busy)
        model.follow(root)
        try await waitForIdle(model)
        #expect(model.path == root.path)
        model.navigate(folder.path)
        try await waitForIdle(model)
        model.follow(root)
        #expect(model.path == folder.path)
        model.follow(folder)
        try await waitForIdle(model)
        model.follow(root)
        try await waitForIdle(model)
        #expect(model.path == root.path)
        // A failed follow must not repeatedly retry and leave the browser busy.
        model.follow(root.appendingPathComponent("does-not-exist"))
        try await waitForIdle(model)
        #expect(model.error != nil)
        model.follow(root.appendingPathComponent("does-not-exist"))
        #expect(!model.busy)
        model.disconnect()
        #expect(model.files.isEmpty)
        #expect(!model.busy)
    }

    @MainActor private func waitForIdle(_ model: FileBrowserModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.busy)
    }

    private func temporaryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GhosttyCN-Files-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
}
