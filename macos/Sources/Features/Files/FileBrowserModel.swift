import AppKit
import SwiftUI

@MainActor
final class FileBrowserModel: ObservableObject {
    struct Preview: Identifiable {
        let id = UUID()
        let name: String
        var text: String? = nil
        var truncated = false
        var isDirectory = false
        var loading = false
    }

    struct OverwriteReview: Identifiable {
        let id = UUID()
        let copy: RemoteEditCopy
        let digest: Data
    }

    struct Target: Sendable {
        fileprivate let scope: UUID
        fileprivate let path: String
        fileprivate let surfaceID: UUID?
        fileprivate let foregroundGroup: Int?
        fileprivate let local: LocalBrowserDirectory?
        fileprivate let remote: SFTPClient?
        fileprivate let remoteDirectory: BrowserFile?
        var isRemote: Bool { remote != nil }
    }

    struct Item: Sendable {
        let target: Target
        let file: BrowserFile
        fileprivate let identity: LocalBrowserDirectory.Identity?
    }

    @Published private(set) var files: [BrowserFile] = [] {
        didSet { reconcileSelection() }
    }
    @Published private(set) var path = FileManager.default.homeDirectoryForCurrentUser.path {
        didSet { if path != oldValue { scope = UUID(); selectedFileID = nil; cancelEditingPath() } }
    }
    @Published private(set) var isEditingPath = false
    @Published var pathDraft = ""
    @Published var selectedFileID: BrowserFile.ID? {
        didSet { if selectedFileID != oldValue { preview = nil } }
    }
    @Published private(set) var remoteHost: String? {
        didSet { if remoteHost != oldValue { cancelEditingPath() } }
    }
    @Published private(set) var remoteHome: String?
    @Published private(set) var busy = false
    @Published private(set) var transferred: UInt64?
    @Published var error: String?
    struct InterruptedUpload: Identifiable {
        let id = UUID()
        let host: String
        let path: String
    }
    @Published private(set) var interruptedUploads: [InterruptedUpload] = []
    @Published var preview: Preview?
    @Published private(set) var editCopies: [RemoteEditCopy] = []
    @Published private(set) var overwriteReview: OverwriteReview?
    private var offeredVersions: [UUID: Data] = [:]
    private let edits: RemoteEditStore
    private let openInEditor: (URL, URL?) async throws -> Void
    private var exportedEdits: [UUID: Data] = [:]
    @Published var showsHidden = false {
        didSet { reconcileSelection() }
    }
    @Published var filter = "" {
        didSet { reconcileSelection() }
    }
    @Published private(set) var terminalSSH: TerminalSSHContext = .local
    private let local = LocalFileBrowser()
    private let makeConnection: (SSHFileConnection) throws -> SFTPClient
    private var remote: SFTPClient?
    private var localDirectory: LocalBrowserDirectory?
    private var editedLocalListing: UUID?
    private var listedRemoteDirectory: BrowserFile?
    private var scope = UUID()
    private var surfaceID: UUID?
    private var transferringRemote: SFTPClient?
    private var terminalDirectory: String?
    private var lastAttemptedLocalDirectory: String?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var automaticConnection = false
    private var connectionFailed = false
    private var appliedContext: TerminalSSHContext?
    private var remoteDirectory: RemoteDirectoryReport?
    private var lastAttemptedRemoteDirectory: String?
    private var lastRemoteForegroundGroup: Int?
    @Published private(set) var hasRemoteDirectoryReport = false

    var canFollowRemoteDirectory: Bool { automaticConnection && remote != nil }

    var location: FileBrowserLocation {
        FileBrowserLocation(path: path, homeDirectory: remoteHost == nil ? FileManager.default.homeDirectoryForCurrentUser.path : remoteHome)
    }

    enum RemoteFolderStatus: Equatable {
        case unavailable, awaitingReport, following
    }

    var remoteFolderStatus: RemoteFolderStatus {
        guard canFollowRemoteDirectory else { return .unavailable }
        return hasRemoteDirectoryReport ? .following : .awaitingReport
    }

    init(
        edits: RemoteEditStore = .shared,
        openInEditor: ((URL, URL?) async throws -> Void)? = nil,
        makeConnection: @escaping (SSHFileConnection) throws -> SFTPClient = { try SFTPClient(connection: $0) }
    ) {
        self.edits = edits
        self.openInEditor = openInEditor ?? Self.openWithWorkspace
        self.makeConnection = makeConnection
    }

    var hasUnsupportedSSHConnection: Bool {
        terminalSSH == .unsupported
    }

    private var blocksLocalFiles: Bool {
        terminalSSH != .local && remote == nil
    }

    var canBrowse: Bool { !blocksLocalFiles && (remoteHost == nil || remote != nil) }
    var canRefresh: Bool { !busy && terminalSSH != .unsupported }

    func beginEditingPath() {
        guard !busy, canBrowse else { return }
        pathDraft = path
        isEditingPath = true
    }

    func cancelEditingPath() {
        isEditingPath = false
        pathDraft = path
    }

    func submitPath() {
        guard isEditingPath, !busy, canBrowse else { return }
        let destination = pathDraft
        cancelEditingPath()
        navigate(destination)
    }

    func observeSurface(_ id: UUID?) {
        guard id != surfaceID else { return }
        surfaceID = id
        terminalDirectory = nil
        disconnect()
    }

    func observeTerminal(
        _ context: TerminalSSHContext, directory: URL?,
        remoteDirectory report: RemoteDirectoryReport? = nil, foregroundGroup: Int? = nil
    ) {
        // Publishing an unchanged context every poll rebuilds open native menus.
        if terminalSSH != context {
            scope = UUID()
            terminalSSH = context
        }
        if foregroundGroup != lastRemoteForegroundGroup {
            if lastRemoteForegroundGroup != nil, case .ssh = context, appliedContext == context {
                disconnect() // A new foreground SSH process can reuse the same arguments.
            }
            lastAttemptedRemoteDirectory = nil
            lastRemoteForegroundGroup = foregroundGroup
        }
        if case .ssh = context, let report, let foregroundGroup,
           UInt64(exactly: foregroundGroup) == report.foregroundGroup {
            remoteDirectory = report
        } else { remoteDirectory = nil }
        let available = remoteDirectory != nil
        if hasRemoteDirectoryReport != available { hasRemoteDirectoryReport = available }
        if context == .local, let directory { terminalDirectory = directory.path }
        synchronizeConnection()
        if context == .local { follow(directory) }
        followRemoteDirectory()
    }

    private func followRemoteDirectory() {
        guard canFollowRemoteDirectory, !busy, let remoteDirectory,
              lastAttemptedRemoteDirectory != remoteDirectory.path else { return }
        lastAttemptedRemoteDirectory = remoteDirectory.path
        if path != remoteDirectory.path { navigate(remoteDirectory.path, manual: false) }
    }

    private func synchronizeConnection() {
        guard appliedContext != terminalSSH else { return }
        let previous = appliedContext
        if busy, previous != nil || terminalSSH != .local { cancelOperation() }
        appliedContext = terminalSSH
        switch terminalSSH {
        case .ssh(let connection): connect(connection)
        case .local:
            if automaticConnection || previous == .unsupported {
                disconnect()
                appliedContext = .local
                refresh()
            }
        case .unsupported:
            if automaticConnection { disconnect() }
            appliedContext = .unsupported
            files = []
        }
    }

    var visibleFiles: [BrowserFile] {
        files.filter { (showsHidden || !$0.name.hasPrefix(".")) &&
            (filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)) }
    }

    private func reconcileSelection() {
        if let selectedFileID, !visibleFiles.contains(where: { $0.id == selectedFileID }) {
            self.selectedFileID = nil
        }
    }

    deinit { remote?.cancel(); task?.cancel() }

    func follow(_ directory: URL?, active: Bool = true) {
        if let directory { terminalDirectory = directory.path }
        guard active, terminalSSH == .local, remote == nil, !busy, let terminalDirectory,
              lastAttemptedLocalDirectory != terminalDirectory else { return }
        lastAttemptedLocalDirectory = terminalDirectory
        if terminalDirectory != path || localDirectory == nil { navigate(terminalDirectory, manual: false) }
    }

    func refresh() {
        guard canRefresh else { return }
        if connectionFailed, case .ssh = terminalSSH {
            appliedContext = nil
            synchronizeConnection()
        } else { navigate(path, manual: false) }
    }

    func navigate(_ destination: String, manual: Bool = true) {
        guard !busy, canBrowse else { return }
        if manual { consumeDirectoryReport() }
        let remote = remote
        execute { try await self.loadDirectory(destination, remote: remote) }
    }

    private func consumeDirectoryReport() {
        // Manual browsing stays put until the terminal actually changes directory.
        lastAttemptedLocalDirectory = terminalDirectory
        lastAttemptedRemoteDirectory = remoteDirectory?.path
    }

    private func loadDirectory(_ destination: String, remote: SFTPClient?) async throws {
        let resolved: String
        let entries: [BrowserFile]
        let directory: LocalBrowserDirectory?
        let remoteDirectory: BrowserFile?
        if let remote {
            resolved = try await remote.realpath(location.expandingHome(in: destination))
            (remoteDirectory, entries) = try await remote.listing(resolved)
            directory = nil
        } else {
            resolved = (destination as NSString).expandingTildeInPath
            guard resolved.hasPrefix("/") else { throw FileBrowserError.invalidName }
            directory = try await local.openDirectory(resolved)
            entries = try await local.list(resolved)
            try directory?.verifyPath()
            remoteDirectory = nil
        }
        try Task.checkCancellation()
        localDirectory = directory
        listedRemoteDirectory = remoteDirectory
        path = resolved
        files = entries
        filter = ""
    }

    /// Remote browsing is only derived from the focused terminal's SSH context.
    private func connect(_ connection: SSHFileConnection) {
        do {
            _ = try connection.arguments()
            scope = UUID()
            localDirectory = nil
            remote?.cancel()
            remote = nil
            automaticConnection = true
            connectionFailed = false
            remoteHost = connection.host
            remoteHome = nil
            lastAttemptedRemoteDirectory = nil
            files = []
            path = "."
            let client = try makeConnection(connection)
            remote = client
            execute {
                do {
                    let directory = try await client.start()
                    let listing = try await client.listing(directory)
                    try Task.checkCancellation()
                    self.remoteHome = directory
                    self.path = directory
                    self.listedRemoteDirectory = listing.directory
                    self.files = listing.entries
                } catch {
                    client.cancel()
                    if self.remote === client { self.connectionFailed = true }
                    throw error
                }
            }
        } catch { connectionFailed = true; self.error = error.localizedDescription }
    }

    func disconnect() {
        stopPendingOperation()
        localDirectory = nil
        remoteHost = nil
        remoteHome = nil
        automaticConnection = false
        connectionFailed = false
        appliedContext = nil
        lastAttemptedLocalDirectory = nil
        lastAttemptedRemoteDirectory = nil
        busy = false
        transferred = nil
        files = []
        preview = nil
        path = terminalDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    /// Stop only the pending file operation, never switch to local files while
    /// the terminal is still remote. Refresh can retry this terminal connection.
    func cancelOperation() {
        stopPendingOperation()
        connectionFailed = true
        busy = false
        transferred = nil
        files = []
        preview = nil
    }

    /// Shared primary action for Return, double-click and accessibility.
    /// Only the current visible item can be activated, never a stale path.
    func activateFiles(_ ids: Set<BrowserFile.ID>) {
        guard !busy, canBrowse, ids.count == 1,
              let file = visibleFiles.first(where: { ids.contains($0.id) }) else { return }
        selectedFileID = file.id
        preview = nil
        switch file.kind {
        case .directory:
            navigate(file.path)
        case .symbolicLink:
            showPreview(file, navigateLinkedFolder: true)
        case .file where remote?.editConnectionID != nil:
            startEdit(file)
        case .file where remote == nil:
            openLocalFile(file)
        default:
            showPreview(file)
        }
    }

    func togglePreview() {
        if preview != nil { preview = nil; return }
        guard let file = visibleFiles.first(where: { $0.id == selectedFileID }) else { return }
        showPreview(file)
    }

    func showPreview(_ file: BrowserFile, navigateLinkedFolder: Bool = false) {
        guard !busy, canBrowse, visibleFiles.contains(file) else { return }
        if file.isDirectory {
            preview = Preview(name: file.name, isDirectory: true)
            return
        }
        let placeholder = Preview(name: file.name, loading: true)
        preview = placeholder
        let remote = remote
        if file.kind == .symbolicLink && navigateLinkedFolder { consumeDirectoryReport() }
        execute {
            do {
                let target: BrowserFile
                if file.kind == .symbolicLink {
                    if let remote { target = try await remote.resolve(file.path) } else { target = try await self.local.resolve(file.path) }
                } else { target = file }
                try Task.checkCancellation()
                guard self.preview?.id == placeholder.id else { return }
                if target.isDirectory && navigateLinkedFolder {
                    self.preview = nil
                    try await self.loadDirectory(target.path, remote: remote)
                    return
                }
                let content = try await self.readPreview(target, name: file.name, remote: remote)
                if self.preview?.id == placeholder.id { self.preview = content }
            } catch {
                if self.preview?.id == placeholder.id { self.preview = nil }
                throw error
            }
        }
    }

    private func readPreview(_ target: BrowserFile, name: String, remote: SFTPClient?) async throws -> Preview {
        guard target.kind == .file else { return Preview(name: name, isDirectory: target.isDirectory) }
        let data: Data
        if let remote { data = try await remote.preview(target.path) } else { data = try await local.preview(target.path) }
        try Task.checkCancellation()
        return Preview(name: name, text: RemoteEditContent.text(data) ?? BrowserPath.preview(data), truncated: target.size > UInt64(data.count))
    }

    private func openLocalFile(_ file: BrowserFile) {
        guard let item = captureItem(file), let directory = item.target.local else { return }
        execute {
            if let url = try await self.local.editorURL(for: item.file, in: directory) {
                try self.verifyLocalEntry(item, in: directory)
                self.editedLocalListing = item.target.scope
                try await self.openInEditor(url, nil)
            } else {
                self.preview = try await self.readPreview(file, name: file.name, remote: nil)
            }
        }
    }

    func refreshAfterLocalEdit() {
        guard editedLocalListing == scope, let target = captureTarget(), target.local != nil else { return }
        editedLocalListing = nil
        execute { try await self.reload(target) }
    }

    func refreshEdits() async {
        if let copies = try? await edits.copies(), copies != editCopies { editCopies = copies }
    }

    func editCopy(for file: BrowserFile) -> RemoteEditCopy? {
        editCopies.first {
            $0.record.connectionID == remote?.editConnectionID && $0.record.path.utf8.elementsEqual(file.path.utf8)
        }
    }

    func startEdit(_ file: BrowserFile) {
        guard let item = captureItem(file), let client = item.target.remote,
              let connectionID = client.editConnectionID else { showPreview(file); return }
        let host = remoteHost ?? ""
        execute(transfer: client) {
            if let record = try await self.edits.existing(path: file.path, connectionID: connectionID) {
                try await self.launchEditor(record.id, application: nil)
                return
            }
            guard RemoteEditContent.accepts(file) else {
                self.preview = try await self.readPreview(file, name: file.name, remote: client)
                return
            }
            try await client.verifyDirectory(item.target.path, expected: item.target.remoteDirectory)
            try await client.verifyEntry(item.file)
            let source: (version: RemoteEditVersion, bytes: Data)
            do {
                source = try await client.editSource(file.path)
            } catch RemoteEditError.unsupportedFile {
                self.preview = try await self.readPreview(file, name: file.name, remote: client)
                return
            }
            // SFTP timestamps have only second resolution. Compare complete reads.
            guard try await client.editSource(file.path).version == source.version else { throw RemoteEditError.remoteChanged }
            try Task.checkCancellation()
            let record = try await self.edits.create(
                host: host, path: file.path, connectionID: connectionID,
                surfaceID: item.target.surfaceID, version: source.version, bytes: source.bytes)
            await self.refreshEdits()
            try Task.checkCancellation()
            try await self.launchEditor(record.id, application: nil)
        }
    }

    private func launchEditor(_ id: UUID, application: URL?) async throws {
        let url = try await edits.editorURL(id)
        try Task.checkCancellation()
        try await openInEditor(url, application)
    }

    private static func openWithWorkspace(_ url: URL, application: URL?) async throws {
        let workspace = NSWorkspace.shared
        guard let editor = application ?? workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
            throw RemoteEditError.unsupportedFile
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        if application == nil {
            // TextEdit otherwise interprets HTML and RTF rather than editing the
            // source. Pass settings to the new process, not the user's defaults.
            configuration.createsNewApplicationInstance = true
            configuration.arguments = [
                "-IgnoreHTML", "YES", "-IgnoreRichText", "YES", "-RichText", "NO",
                "-SmartQuotes", "NO", "-SmartDashes", "NO",
            ]
        }
        _ = try await workspace.open([url], withApplicationAt: editor, configuration: configuration)
    }

    func openEdit(_ id: UUID, application: URL? = nil) {
        execute { try await self.launchEditor(id, application: application) }
    }

    func editConnectionIsCurrent(_ copy: RemoteEditCopy) -> Bool {
        !connectionFailed && remote?.editConnectionID == copy.record.connectionID && surfaceID == copy.record.surfaceID
    }

    func offerPendingOverwrite() {
        guard !busy, overwriteReview == nil, error == nil,
              let copy = editCopies.first(where: {
                  $0.dirty && $0.record.attempt == nil && editConnectionIsCurrent($0) && offeredVersions[$0.id] != $0.digest
              }) else { return }
        prepareOverwrite(copy, automatic: true)
    }

    func prepareOverwrite(_ copy: RemoteEditCopy, automatic: Bool = false) {
        guard !busy, overwriteReview == nil, copy.dirty, copy.record.attempt == nil,
              editConnectionIsCurrent(copy), let client = remote else { return }
        execute(transfer: client) {
            let bytes: Data
            if automatic {
                guard let stable = try? await self.edits.snapshot(copy.id) else { return }
                bytes = stable
            } else {
                bytes = try await self.edits.snapshot(copy.id)
            }
            let digest = RemoteEditContent.digest(bytes)
            guard copy.digest == digest else { return }
            self.offeredVersions[copy.id] = digest
            try await client.checkOverwrite(copy.record)
            try Task.checkCancellation()
            self.overwriteReview = OverwriteReview(copy: copy, digest: digest)
        }
    }

    func dismissOverwrite() { overwriteReview = nil }

    func approveOverwrite(_ review: OverwriteReview) {
        guard !busy, overwriteReview?.id == review.id else { return }
        overwriteReview = nil
        let copy = review.copy
        guard editConnectionIsCurrent(copy), let client = remote else {
            error = RemoteEditError.connection.localizedDescription
            return
        }
        let target = captureTarget()
        execute(transfer: client) {
            let bytes = try await self.edits.snapshot(copy.id)
            guard RemoteEditContent.digest(bytes) == review.digest else { throw RemoteEditError.unstableCopy }
            var record = copy.record
            let attempt = RemoteEditAttempt(
                name: record.originalName, token: UUID(), digest: review.digest, replacesOriginal: true)
            record.attempt = attempt
            try Task.checkCancellation()
            try await self.edits.update(record)
            do {
                record.version = try await client.overwriteEdit(record, bytes: bytes, attempt: attempt)
            } catch {
                if case RemoteEditError.unconfirmed = error {
                    // Keep the write intent for read-only reconciliation.
                } else {
                    record.attempt = nil
                    try await self.edits.update(record)
                }
                await self.refreshEdits()
                throw error
            }
            record.attempt = nil
            record.returnedDigest = record.version.digest
            try await self.edits.update(record)
            await self.refreshEdits()
            if let target, target.path == BrowserPath.parent(record.path) { try await self.reload(target) }
        }
    }

    func suggestedEditName(_ copy: RemoteEditCopy) -> String {
        let name = copy.record.localName as NSString
        return name.deletingPathExtension + "-edited." + name.pathExtension
    }

    func publishEdit(_ copy: RemoteEditCopy, name: String) {
        do {
            try BrowserPath.validateName(name)
            guard name != copy.record.originalName else {
                throw RemoteEditError.unsupportedFile
            }
            guard editConnectionIsCurrent(copy), let client = remote else { throw RemoteEditError.connection }
            guard copy.record.attempt == nil else { throw RemoteEditError.unconfirmed }
            let target = captureTarget()
            execute(transfer: client) {
                let bytes = try await self.edits.snapshot(copy.id)
                let digest = RemoteEditContent.digest(bytes)
                guard digest != (copy.record.returnedDigest ?? copy.record.version.digest) else { return }
                let attempt = RemoteEditAttempt(name: name, token: UUID(), digest: digest)
                var record = copy.record
                record.attempt = attempt
                try Task.checkCancellation()
                try await self.edits.update(record)
                let cleaned: Bool
                do {
                    cleaned = try await client.publishEdit(record, bytes: bytes, attempt: attempt)
                } catch {
                    if case RemoteEditError.unconfirmed = error {
                        // Keep the intent. Neither a restart nor a new connection may retry it.
                    } else {
                        record.attempt = nil
                        try await self.edits.update(record)
                    }
                    await self.refreshEdits()
                    throw error
                }
                record.returnedDigest = digest
                record.attempt = cleaned ? nil : attempt
                record.cleanupOnly = !cleaned
                try await self.edits.update(record)
                await self.refreshEdits()
                if let target, target.path == BrowserPath.parent(record.path) { try await self.reload(target) }
            }
        } catch { self.error = error.localizedDescription }
    }

    func confirmEditResult(_ copy: RemoteEditCopy) {
        guard editConnectionIsCurrent(copy), let client = remote, let attempt = copy.record.attempt else { return }
        execute(transfer: client) {
            var record = copy.record
            if attempt.replacesOriginal == true {
                guard let version = try await client.confirmOverwrite(record, attempt: attempt) else {
                    throw RemoteEditError.unconfirmed
                }
                record.version = version
                record.attempt = nil
            } else {
                guard try await client.confirmEditResult(record, attempt: attempt) else { throw RemoteEditError.unconfirmed }
                // Keep the recorded names so the user can inspect any residual.
                record.cleanupOnly = true
            }
            record.returnedDigest = attempt.digest
            try await self.edits.update(record)
            await self.refreshEdits()
        }
    }

    func exportEdit(_ id: UUID, to url: URL) {
        execute {
            self.exportedEdits[id] = try await self.edits.export(id, to: url)
            await self.refreshEdits()
        }
    }

    func canCloseEdit(_ copy: RemoteEditCopy) -> Bool {
        guard let digest = copy.digest else { return exportedEdits[copy.id] != nil }
        return !copy.dirty || exportedEdits[copy.id] == digest
    }

    func closeEdit(_ copy: RemoteEditCopy) {
        guard canCloseEdit(copy), let digest = copy.digest ?? exportedEdits[copy.id] else { return }
        execute {
            try await self.edits.close(copy.id, matching: digest, recordedAttempt: copy.record.attempt)
            self.exportedEdits[copy.id] = nil
            await self.refreshEdits()
        }
    }

    private func stopPendingOperation() {
        overwriteReview = nil
        scope = UUID()
        generation = UUID()
        task?.cancel()
        task = nil
        // Let an in-flight transfer clean up its exclusive staging file on
        // this channel. The cancelled task shuts down the channel on exit.
        if transferringRemote == nil { remote?.cancel() }
        transferringRemote = nil
        remote = nil
        listedRemoteDirectory = nil
    }

    func captureTarget() -> Target? {
        guard canBrowse, !busy, !connectionFailed, localDirectory != nil || remote != nil else { return nil }
        return Target(
            scope: scope, path: path, surfaceID: surfaceID, foregroundGroup: lastRemoteForegroundGroup,
            local: localDirectory, remote: remote, remoteDirectory: listedRemoteDirectory)
    }

    func captureItem(_ file: BrowserFile) -> Item? {
        guard let target = captureTarget(), visibleFiles.contains(file) else { return nil }
        do {
            try BrowserPath.validateName(file.name)
            if let local = target.local {
                let listedURL = URL(fileURLWithPath: file.path)
                guard listedURL.lastPathComponent == file.name else { throw FileBrowserError.changedLocation }
                try local.verifyPath(listedURL.deletingLastPathComponent().path)
            } else if BrowserPath.join(target.path, file.name) != file.path {
                throw FileBrowserError.changedLocation
            }
            guard try target.local?.identity(of: file.name) == file.localIdentity else {
                throw FileBrowserError.changedLocation
            }
            return Item(target: target, file: file, identity: file.localIdentity)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func canDropInTerminal(_ item: Item, surfaceID: UUID, foregroundGroup: Int?) -> Bool {
        guard let foregroundGroup else { return false }
        return item.target.surfaceID == surfaceID && self.surfaceID == surfaceID &&
            item.target.foregroundGroup == foregroundGroup && lastRemoteForegroundGroup == foregroundGroup &&
            item.target.scope == scope && !busy && item.file.kind == .file
    }

    func terminalDropText(for item: Item, surfaceID: UUID, foregroundGroup: Int?) async -> String? {
        guard canDropInTerminal(item, surfaceID: surfaceID, foregroundGroup: foregroundGroup),
              !Ghostty.Shell.containsControlCharacters(item.file.path), (try? validate(item)) != nil else { return nil }
        if item.target.remote != nil {
            guard case .ssh(let connection) = terminalSSH else { return nil }
            do {
                try Task.checkCancellation()
                // Verification may outlive the active drop. Keep it off the
                // browser's serialized connection and tear down only this channel.
                let verifier = try makeConnection(connection)
                defer { verifier.cancel() }
                try await withTaskCancellationHandler {
                    _ = try await verifier.start()
                    try await verifier.verifyTerminalSource(item.file, directory: item.target.remoteDirectory)
                } onCancel: { verifier.cancel() }
                try Task.checkCancellation()
            } catch { return nil }
            guard canDropInTerminal(item, surfaceID: surfaceID, foregroundGroup: foregroundGroup),
                  (try? validate(item)) != nil else { return nil }
        }
        return Ghostty.Shell.escape(item.file.path)
    }

    func localDragSnapshot(for item: Item) throws -> LocalDragSnapshot {
        try validate(item)
        guard let directory = item.target.local, let identity = item.identity else {
            throw FileBrowserError.changedLocation
        }
        let handle = try directory.openFile(item.file.name, matching: identity)
        defer { try? handle.close() }
        return try LocalDragSnapshot(file: handle, name: item.file.name)
    }

    private func validate(_ target: Target) throws {
        guard target.scope == scope, target.path == path, target.remote === remote, canBrowse, !connectionFailed else {
            throw FileBrowserError.changedLocation
        }
        guard !busy else { throw FileBrowserError.transferInterrupted }
        try target.local?.verifyPath()
    }

    private func validate(_ item: Item) throws {
        try validate(item.target)
        guard files.contains(item.file),
              try item.target.local?.identity(of: item.file.name) == item.identity else {
            throw FileBrowserError.changedLocation
        }
    }

    func makeDirectory(_ name: String) {
        guard let target = captureTarget() else { return }
        create(name, directory: true, in: target)
    }

    func create(_ name: String, directory: Bool, in target: Target) {
        do {
            try validate(target)
            try BrowserPath.validateName(name)
            execute(transfer: directory ? nil : target.remote) {
                if let remote = target.remote {
                    if directory {
                        try await remote.verifyDirectory(target.path, expected: target.remoteDirectory)
                        try Task.checkCancellation()
                        try await remote.makeDirectory(BrowserPath.join(target.path, name))
                    } else {
                        try await remote.makeFile(name, in: target.path, expectedDirectory: target.remoteDirectory)
                    }
                } else if let local = target.local {
                    if directory { try local.makeFolder(name) } else { try await self.local.makeFile(name, in: local) }
                }
                try await self.reload(target)
            }
        } catch { self.error = error.localizedDescription }
    }

    func rename(_ item: Item, name: String) {
        do {
            try validate(item)
            try BrowserPath.validateName(name)
            let target = item.target
            execute {
                if let remote = target.remote {
                    try await remote.verifyDirectory(target.path, expected: target.remoteDirectory)
                    try await remote.verifyEntry(item.file)
                    try Task.checkCancellation()
                    try await remote.rename(item.file.path, to: BrowserPath.join(target.path, name))
                } else if let local = target.local {
                    try self.verifyLocalEntry(item, in: local)
                    try local.rename(item.file.name, to: name)
                }
                try await self.reload(target)
            }
        } catch { self.error = error.localizedDescription }
    }

    func remove(_ item: Item) {
        do {
            try validate(item)
            let target = item.target
            execute {
                if let remote = target.remote {
                    try await remote.verifyDirectory(target.path, expected: target.remoteDirectory)
                    try await remote.verifyEntry(item.file)
                    try Task.checkCancellation()
                    try await remote.remove(item.file)
                } else if let local = target.local, let identity = item.identity {
                    try await self.local.trash(item.file.name, in: local, identity: identity)
                }
                try await self.reload(target)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func verifyLocalEntry(_ item: Item, in directory: LocalBrowserDirectory) throws {
        guard try directory.identity(of: item.file.name) == item.identity else {
            throw FileBrowserError.changedLocation
        }
        try Task.checkCancellation()
    }

    /// Used by the drop destination and by the remote upload panel. Both
    /// capture the original listing before reading a provider or opening a panel.
    func importFile(_ source: URL, into target: Target) {
        do {
            try validate(target)
            guard BrowserPath.isLocalURL(source) else { throw FileBrowserError.transferType }
            let name = source.lastPathComponent
            try BrowserPath.validateName(name)
            let input = try regularFile(source.path)
            execute(transfer: target.remote) {
                self.transferred = 0
                if let remote = target.remote {
                    try await remote.upload(input, named: name, to: target.path, expectedDirectory: target.remoteDirectory,
                                            progress: self.progressReporter())
                } else if let directory = target.local {
                    try await self.local.copy(input, to: directory, name: name, progress: self.progressReporter())
                }
                try await self.reload(target)
            }
        } catch { self.error = error.localizedDescription }
    }

    func exportFile(
        _ item: Item, to destination: URL, followsLinks: Bool = false,
        completion: (@MainActor @Sendable (Error?) -> Void)? = nil
    ) {
        do {
            try validate(item)
            let regular = item.file.kind == .file || (followsLinks && item.file.kind == .symbolicLink)
            guard BrowserPath.isLocalURL(destination), regular else { throw FileBrowserError.transferType }
            let name = destination.lastPathComponent
            try BrowserPath.validateName(name)
            let output = try LocalBrowserDirectory(destination.deletingLastPathComponent())
            let target = item.target
            execute(transfer: target.remote, completion: completion) {
                self.transferred = 0
                if let remote = target.remote {
                    try await remote.verifyDirectory(target.path, expected: target.remoteDirectory)
                    try await remote.verifyEntry(item.file)
                    try await remote.download(
                        item.file.path, to: output, named: name, followsLinks: followsLinks, progress: self.progressReporter())
                } else if let directory = target.local, let identity = item.identity {
                    let input = try directory.openFile(item.file.name, matching: identity)
                    try await self.local.copy(input, to: output, name: name, progress: self.progressReporter())
                }
            }
        } catch {
            if let completion { completion(error) } else { self.error = error.localizedDescription }
        }
    }

    private func progressReporter() -> @Sendable (UInt64) -> Void {
        let id = generation
        return { [weak self] count in
            // One UI update per 256 KiB, independent of network packet size.
            guard count % 262_144 < 32_768 else { return }
            Task { @MainActor [weak self] in
                guard let self, generation == id, busy else { return }
                transferred = count
            }
        }
    }

    private func reload(_ target: Target) async throws {
        try Task.checkCancellation()
        let entries: [BrowserFile]
        if let remote = target.remote {
            let listing = try await remote.listing(target.path)
            try Task.checkCancellation()
            listedRemoteDirectory = listing.directory
            entries = listing.entries
        } else {
            entries = try await local.list(target.path)
        }
        try Task.checkCancellation()
        files = entries
    }

    func dismissInterruptedUpload(_ id: UUID) { interruptedUploads.removeAll { $0.id == id } }

    private func execute(
        transfer: SFTPClient? = nil, completion: (@MainActor @Sendable (Error?) -> Void)? = nil,
        _ operation: @escaping @MainActor () async throws -> Void
    ) {
        guard !busy else { return }
        busy = true
        transferringRemote = transfer
        let uploadOrigin = remoteHost.map { InterruptedUpload(host: $0, path: path) }
        error = nil
        let id = UUID()
        generation = id
        task = Task { [weak self] in
            guard let self else {
                completion?(FileBrowserError.changedLocation)
                return
            }
            defer {
                if generation != id { transfer?.cancel() }
                if generation == id {
                    transferringRemote = nil
                    busy = false
                    transferred = nil
                    task = nil
                    synchronizeConnection()
                    if error == nil, terminalSSH == .local { follow(nil) }
                    if error == nil { followRemoteDirectory() }
                }
            }
            do {
                try Task.checkCancellation()
                try await operation()
                completion?(nil)
            } catch {
                completion?(error)
                let cleanupFailed: Bool
                if case FileBrowserError.uploadCleanupFailed = error {
                    cleanupFailed = true
                    if let uploadOrigin { interruptedUploads.append(uploadOrigin) }
                } else {
                    cleanupFailed = false
                }
                if generation == id, !(error is CancellationError) {
                    // A promised export reports errors to its receiving app. A source
                    // alert could take focus from the pane the user is now using.
                    if completion == nil && !cleanupFailed { self.error = error.localizedDescription }
                    if automaticConnection, let failure = error as? FileBrowserError {
                        switch failure {
                        case .disconnected, .disconnectedWithDiagnostics, .timeout, .protocolError, .uploadCleanupFailed:
                            connectionFailed = true
                        default: break
                        }
                    }
                }
            }
        }
    }
}
