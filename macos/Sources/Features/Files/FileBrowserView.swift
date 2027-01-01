import UniformTypeIdentifiers
import SwiftUI

/// A native, opt-in companion to the terminal. Navigating here never sends shell input.
struct FileBrowserView: View {
    @Environment(\.terminalSidebarAppearance) private var appearance
    @ObservedObject var model: FileBrowserModel
    private var closeWithoutTitlebar: (() -> Void)?
    @FocusState private var pathFocused: Bool
    private enum NameAction {
        case create(FileBrowserModel.Target, directory: Bool)
        case rename(FileBrowserModel.Item)

        var title: LocalizedStringKey {
            switch self {
            case .create(_, let directory): directory ? "New folder" : "New file"
            case .rename: "Rename"
            }
        }
    }

    @State private var nameAction: NameAction?
    @State private var name = ""
    @State private var removing: FileBrowserModel.Item?
    @State private var showsRemoteIntegration = false
    @State private var showsManualFallback = false
    @State private var showsEdits = false
    @State private var selectedEdit: UUID?
    @State private var remoteCopyName = ""
    @AppStorage(FileBrowserPreferences.showsHiddenKey) private var showsHidden = false

    init(
        model: FileBrowserModel, closeWithoutTitlebar: (() -> Void)? = nil, preferences: UserDefaults = FileBrowserPreferences.defaults
    ) {
        self.model = model
        self.closeWithoutTitlebar = closeWithoutTitlebar
        _showsHidden = AppStorage(wrappedValue: false, FileBrowserPreferences.showsHiddenKey, store: preferences)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            locationBar
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter files", text: $model.filter).textFieldStyle(.plain)
            }
            .font(.system(size: 12, weight: .regular))
            .padding(.horizontal, 7).frame(height: 24)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 5))
            .padding(.horizontal, 10).padding(.bottom, 6)
            FileBrowserDropArea(model: model) { fileList }
                .overlay {
                    if let preview = model.preview { quickPreview(preview).padding(6) }
                }
            if let review = model.overwriteReview {
                Divider()
                overwriteConfirmation(review)
            } else if let copy = selectedPendingEdit {
                Divider()
                HStack {
                    Text("Edits ready to send").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Review overwrite") { model.prepareOverwrite(copy) }
                        .disabled(model.busy)
                        .accessibilityIdentifier("fileBrowserSendSelectedEdit")
                }.padding(8)
            }
            if let upload = model.interruptedUploads.first {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: upload.host + ":" + upload.path).fontWeight(.semibold)
                        .textSelection(.enabled)
                    Text(verbatim: FileBrowserError.uploadCleanupFailed.localizedDescription)
                    Button("OK") { model.dismissInterruptedUpload(upload.id) }
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            if model.busy || model.remoteFolderStatus == .awaitingReport || model.hasUnsupportedSSHConnection {
                Divider()
                footer
            }
        }
        .onAppear { model.showsHidden = showsHidden; model.refresh() }
        .task {
            while !Task.isCancelled {
                await model.refreshEdits()
                if NSApp.isActive, !showsEdits, nameAction == nil, removing == nil, !showsRemoteIntegration,
                   !model.isEditingPath, model.preview == nil {
                    model.offerPendingOverwrite()
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAfterLocalEdit()
        }
        .onChange(of: showsHidden) { model.showsHidden = $0 }
        .onChange(of: model.isEditingPath) { pathFocused = $0 }
        .onChange(of: pathFocused) { if !$0, model.isEditingPath { model.cancelEditingPath() } }
        .sheet(isPresented: Binding(
            get: { nameAction != nil }, set: { if !$0 { nameAction = nil } })
        ) { if let nameAction { nameForm(nameAction) } }
        .sheet(isPresented: $showsRemoteIntegration) { remoteIntegrationForm }
        .sheet(isPresented: $showsEdits) { editCopiesSheet }
        .onDisappear { model.preview = nil; model.dismissOverwrite() }
        .alert("File operation failed", isPresented: Binding(
            get: { !showsEdits && model.error != nil }, set: { if !$0, !showsEdits { model.error = nil } })
        ) {
            Button("OK") { model.error = nil }
        } message: { Text(verbatim: model.error ?? "") }
        .alert("Remove this item?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button("Cancel", role: .cancel) { removing = nil }
            Button(LocalizedStringKey(removing?.target.isRemote == true ? "Delete item" : "Move to Trash"), role: .destructive) {
                if let removing { model.remove(removing) }
                removing = nil
            }
        } message: {
            let detail = removing?.target.isRemote == true ?
                String(localized: "Remote deletion is permanent. Folders must be empty.") :
                String(localized: "The item will be moved to the Trash.")
            Text(verbatim: (removing?.file.name ?? "") + "\n\n" + detail)
        }
    }

    private var fileList: some View {
        List(model.visibleFiles, selection: $model.selectedFileID) { file in
            HStack(spacing: 6) {
                Image(systemName: icon(file)).symbolRenderingMode(.monochrome)
                    .font(.system(size: 13, weight: .regular)).frame(width: 16)
                    .foregroundStyle(appearance?.secondaryText ?? Color(nsColor: .secondaryLabelColor))
                Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(appearance?.text ?? Color(nsColor: .labelColor))
                Spacer(minLength: 0)
                if let copy = model.editCopy(for: file), copy.dirty {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundStyle(.secondary).help("Edits ready to send")
                        .accessibilityLabel("Edits ready to send")
                }
                if let size = file.displayedSize {
                    Text(verbatim: size)
                        .font(.system(size: 11, weight: .regular)).foregroundStyle(appearance?.secondaryText ?? Color(nsColor: .secondaryLabelColor))
                }
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
            .overlay {
                FileBrowserRowInteraction(click: { count in
                    model.selectedFileID = file.id
                    if count == 2 { model.activateFiles([file.id]) }
                }, beginDrag: { beginDrag(file) })
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAction { model.activateFiles([file.id]) }
            .listRowBackground(
                RoundedRectangle(cornerRadius: 5)
                    .fill(model.selectedFileID == file.id ? appearance?.selection ?? Color.primary.opacity(0.12) : .clear))
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .tag(file.id)
        }
        .contextMenu(forSelectionType: BrowserFile.ID.self) { ids in
            if ids.isEmpty {
                Button("New file") { startCreating(directory: false) }.disabled(model.busy || !model.canBrowse)
                Button("New folder") { startCreating(directory: true) }.disabled(model.busy || !model.canBrowse)
                if model.remoteHost != nil {
                    Button("Upload file") { upload() }.disabled(model.busy || !model.canBrowse)
                }
            } else if ids.count == 1, let file = model.visibleFiles.first(where: { ids.contains($0.id) }) {
                contextMenu(file)
            }
        } primaryAction: { model.activateFiles($0) }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 24)
        .overlay {
            if model.visibleFiles.isEmpty && !model.busy {
                Text("No files to display").foregroundStyle(.secondary).padding(8).allowsHitTesting(false)
            }
        }
        .background(FileBrowserListKeys(action: handleListKey))
        .accessibilityIdentifier("fileBrowserList")
    }

    private var locationBar: some View {
        HStack(spacing: 6) {
            if model.isEditingPath {
                TextField("Folder path", text: $model.pathDraft)
                    .accessibilityIdentifier("fileBrowserPathEditor")
                    .textFieldStyle(.plain).focused($pathFocused)
                    .onSubmit { model.submitPath() }
                    .onExitCommand { model.cancelEditingPath() }
                    .padding(.horizontal, 5)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityLabel("Folder path")
            } else {
                Button { model.beginEditingPath() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: model.location.isHome ? "house" : "folder")
                        Text(verbatim: model.location.displayPath).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help(model.path)
                .accessibilityLabel("Folder path").accessibilityValue(model.path)
                .accessibilityIdentifier("fileBrowserPathButton")
                .accessibilityHint("Click to edit the folder path")
            }
            Button { model.navigate(BrowserPath.parent(model.path)) } label: {
                Image(systemName: "arrow.up").frame(width: 20, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help("Parent folder").accessibilityLabel("Parent folder").disabled(model.path == "/")
        }
        .font(.system(size: 12, weight: .regular)).frame(height: 24)
        .disabled(model.busy || !model.canBrowse)
        .padding(.horizontal, 10).padding(.vertical, 4)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(verbatim: model.location.title).font(.system(size: 13, weight: .medium))
                .lineLimit(1).truncationMode(.middle).help(model.path).layoutPriority(1)
            if let host = model.remoteHost {
                Label { Text(verbatim: host) } icon: { Image(systemName: "network") }
                    .font(.system(size: 11, weight: .regular)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(host)
                    .frame(minWidth: 40, maxWidth: 88, alignment: .leading).layoutPriority(2)
            }
            Spacer(minLength: 0)
            Button { model.refresh() } label: {
                Image(systemName: "arrow.clockwise").frame(width: 20, height: 24).contentShape(Rectangle())
            }
                .help("Refresh files").accessibilityLabel("Refresh files").disabled(!model.canRefresh)
            let hiddenFilesAction = showsHidden ? String(localized: "Hide hidden files") : String(localized: "Show hidden files")
            Button { showsHidden.toggle() } label: {
                Image(systemName: showsHidden ? "eye" : "eye.slash")
                    .frame(width: 20, height: 24).contentShape(Rectangle())
            }
            .help(hiddenFilesAction)
            .accessibilityLabel(hiddenFilesAction)
            .accessibilityAddTraits(showsHidden ? .isSelected : [])
            .accessibilityIdentifier("fileBrowserHiddenFiles")
            if !model.editCopies.isEmpty {
                Button {
                    selectEdit(model.editCopies.first)
                    showsEdits = true
                } label: { Image(systemName: "pencil.and.list.clipboard") }
                    .help("Edit copies").accessibilityLabel("Edit copies")
                    .accessibilityIdentifier("fileBrowserEditCopies")
            }
            // Hidden-titlebar and quick terminals have no window action to close the pane.
            if let closeWithoutTitlebar {
                Button(action: closeWithoutTitlebar) { Image(systemName: "sidebar.right") }
                    .help("Hide file browser")
            }
        }.buttonStyle(.plain).font(.system(size: 13, weight: .regular))
            .frame(height: 30).padding(.horizontal, 10)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 5) {
            if model.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    if let transferred = model.transferred {
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(clamping: transferred), countStyle: .file))
                    } else { Text("Loading files…") }
                    Spacer()
                    if model.remoteHost != nil {
                        Button("Cancel") { model.cancelOperation() }
                    }
                }
            }
            if model.remoteHost != nil {
                if model.remoteFolderStatus == .awaitingReport {
                    HStack {
                        Text("Remote folder not reported yet").foregroundStyle(.secondary)
                        Button("Learn why") { showsRemoteIntegration = true }.buttonStyle(.link)
                    }.font(.caption)
                }
            } else if model.hasUnsupportedSSHConnection {
                Text("The file browser cannot follow this terminal's SSH connection. It will resume when the terminal connection changes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(8)
    }

    @ViewBuilder private func contextMenu(_ file: BrowserFile) -> some View {
        if file.kind == .file || file.kind == .symbolicLink || file.isDirectory {
            Button(LocalizedStringKey(file.isDirectory ? "Open folder" : "Open file")) {
                model.activateFiles([file.id])
            }
        }
        if !file.isDirectory {
            Button("Preview file") {
                model.selectedFileID = file.id
                model.showPreview(file)
            }
        }
        Button("Copy path") { copyPath(file) }
        if model.remoteHost == nil {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) }
        } else if file.kind == .file || file.kind == .symbolicLink {
            Button("Download file") { download(file) }
        }
        if let copy = model.editCopy(for: file) {
            Button("Manage edit copy") { selectEdit(copy); showsEdits = true }
        }
        Divider()
        Button("Rename") { startRenaming(file) }
        Button(LocalizedStringKey(model.remoteHost == nil ? "Move to Trash" : "Delete item")) {
            removing = model.captureItem(file)
        }
    }

    private func selectEdit(_ copy: RemoteEditCopy?) {
        selectedEdit = copy?.id
        remoteCopyName = copy.map(model.suggestedEditName) ?? ""
    }

    private var editCopiesSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit copies").font(.headline)
            List(selection: $selectedEdit) {
                ForEach(model.editCopies) { copy in
                    VStack(alignment: .leading) {
                        Text(verbatim: copy.record.originalName)
                        Text(verbatim: copy.record.host + ":" + copy.record.path)
                            .font(.caption).foregroundStyle(.secondary).truncationMode(.middle).lineLimit(1)
                    }.tag(copy.id)
                }
            }.frame(minHeight: 120)
            .onChange(of: selectedEdit) { id in
                remoteCopyName = model.editCopies.first { $0.id == id }.map(model.suggestedEditName) ?? ""
            }
            if let copy = model.editCopies.first(where: { $0.id == selectedEdit }) {
                editCopyActions(copy)
            }
            HStack {
                if model.busy {
                    ProgressView().controlSize(.small)
                    Button("Cancel operation") { model.cancelOperation() }
                }
                Spacer()
                Button("Close") { showsEdits = false }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 560, height: 375)
        .alert("File operation failed", isPresented: Binding(
            get: { showsEdits && model.error != nil }, set: { if !$0 { model.error = nil } })
        ) {
            Button("OK") { model.error = nil }
        } message: { Text(verbatim: model.error ?? "") }
    }

    private func editCopyActions(_ copy: RemoteEditCopy) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let attempt = copy.record.attempt {
                Text(copy.record.cleanupOnly ? "Remote copy verified. Check for the temporary file." : "Remote result unconfirmed. Check these names in the original folder.")
                Text(verbatim: attempt.name + "\n" + attempt.stagingName)
                    .font(.caption.monospaced()).textSelection(.enabled)
                if !copy.record.cleanupOnly && model.editConnectionIsCurrent(copy) {
                    Button("Check remote result") { model.confirmEditResult(copy) }
                }
            } else if !model.editConnectionIsCurrent(copy) {
                Text("The original SSH connection ended. You can export this copy.")
            } else if copy.digest == nil {
                Text("Check that the editor has saved a readable local copy.")
            } else if copy.dirty {
                Text("Send your edits as a new file in the original remote folder.")
                HStack {
                    TextField("New remote name", text: $remoteCopyName)
                    Button("Send remote copy") { model.publishEdit(copy, name: remoteCopyName) }
                        .disabled(remoteCopyName.isEmpty)
                        .accessibilityIdentifier("fileBrowserSendRemoteCopy")
                }
            } else {
                Text(copy.record.returnedDigest == nil ? "Save changes in your editor to prepare them for sending." : "Your saved edits were sent.")
            }
            HStack {
                Button("Open in TextEdit") { model.openEdit(copy.id) }
                Button("Choose editor…") { chooseEditor(copy) }
                Button("Export local copy…") { exportEdit(copy) }
                Spacer()
                Button("Move copy to Trash") { model.closeEdit(copy) }.disabled(!model.canCloseEdit(copy))
            }
        }
        .disabled(model.busy)
    }

    private func chooseEditor(_ copy: RemoteEditCopy) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.begin { result in
            if result == .OK, let url = panel.url { model.openEdit(copy.id, application: url) }
        }
    }

    private func exportEdit(_ copy: RemoteEditCopy) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = copy.record.localName
        panel.canCreateDirectories = true
        panel.begin { result in
            if result == .OK, let url = panel.url { model.exportEdit(copy.id, to: url) }
        }
    }

    private var remoteIntegrationForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Remote folder troubleshooting").font(.headline)
            Text("Folder following waits for the remote shell to report its current folder. File browsing and transfers remain available without these reports.")
                .fixedSize(horizontal: false, vertical: true)
            Text("After updating, open a new PaneJet terminal and reconnect with ssh. Automatic setup supports Bash 4+ and Zsh; custom SSH commands, disabled shell integration, other shells and nested connections may need manual browsing.")
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Manual fallback for an existing session", isExpanded: $showsManualFallback) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Only for Bash or Zsh: review and run this command in the intended remote shell. It enables reports for this session without changing startup files. PaneJet never types it into an existing session.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    ScrollView([.horizontal, .vertical]) {
                        Text(verbatim: RemoteDirectoryIntegration.command)
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }.frame(height: 180)
                    Button("Copy command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(RemoteDirectoryIntegration.command, forType: .string)
                    }
                }.padding(.top, 8)
            }
            HStack {
                Spacer()
                Button("Close") { showsRemoteIntegration = false }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 560)
            .onDisappear { showsManualFallback = false }
    }

    private func startCreating(directory: Bool) {
        guard let target = model.captureTarget() else { return }
        name = ""
        nameAction = .create(target, directory: directory)
    }

    private func startRenaming(_ file: BrowserFile) {
        guard let item = model.captureItem(file) else { return }
        name = file.name
        nameAction = .rename(item)
    }

    private func nameForm(_ action: NameAction) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(action.title).font(.headline)
            TextField("Name", text: $name).accessibilityIdentifier("fileBrowserName")
            HStack {
                Spacer()
                Button("Cancel") { nameAction = nil }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    nameAction = nil
                    switch action {
                    case .create(let target, let directory): model.create(name, directory: directory, in: target)
                    case .rename(let item): model.rename(item, name: name)
                    }
                }.keyboardShortcut(.defaultAction).disabled(name.isEmpty)
            }
        }.padding(20).frame(width: 340)
    }

    private func overwriteConfirmation(_ review: FileBrowserModel.OverwriteReview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Replace remote file?").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: review.copy.record.host)
                        .accessibilityIdentifier("fileBrowserOverwriteHost")
                    Text(verbatim: review.copy.record.path)
                        .accessibilityIdentifier("fileBrowserOverwritePath")
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(.trailing, 12)
            }
            .frame(height: 96)
            .accessibilityIdentifier("fileBrowserOverwriteIdentity")
            .id(review.id)
            Text("Replace this file with the saved edit? Use this only for a private file you control. SFTP cannot exclude a concurrent writer or preserve hard links, ACLs, and extended attributes.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { model.dismissOverwrite() }
                Button("Replace remote file") { model.approveOverwrite(review) }
                    .disabled(model.busy)
                    .accessibilityIdentifier("fileBrowserApproveOverwrite")
            }
        }
        .font(.caption)
        .padding(8)
    }

    private var selectedPendingEdit: RemoteEditCopy? {
        guard let file = model.visibleFiles.first(where: { $0.id == model.selectedFileID }),
              let copy = model.editCopy(for: file), copy.dirty, copy.record.attempt == nil,
              model.editConnectionIsCurrent(copy) else { return nil }
        return copy
    }

    private func quickPreview(_ preview: FileBrowserModel.Preview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: preview.name).font(.headline).lineLimit(1)
                Spacer()
                Button { model.preview = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).focusable(false).accessibilityLabel("Close")
            }
            if preview.loading {
                ProgressView().controlSize(.small)
                Spacer()
            } else if preview.isDirectory {
                Label("Folder", systemImage: "folder")
                Spacer()
            } else if let text = preview.text {
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: text).font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if preview.truncated { Text("Preview limited to the first 256 KiB.").foregroundStyle(.secondary) }
            } else {
                Text("No supported text preview is available.")
                Spacer()
            }
            Text("Read-only preview").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .accessibilityIdentifier("fileBrowserQuickPreview")
    }

    private func icon(_ file: BrowserFile) -> String {
        switch file.kind {
        case .directory: return "folder"
        case .symbolicLink: return "link"
        case .file: return "doc"
        case .other: return "questionmark.square"
        }
    }

    private func upload() {
        guard let target = model.captureTarget() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { result in
            if result == .OK, let url = panel.url { model.importFile(url, into: target) }
        }
    }

    private func download(_ file: BrowserFile) {
        guard let item = model.captureItem(file) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name
        panel.canCreateDirectories = true
        panel.begin { result in
            if result == .OK, let url = panel.url { model.exportFile(item, to: url, followsLinks: true) }
        }
    }
    private func beginDrag(_ file: BrowserFile) -> FileBrowserRowInteraction.FileBrowserDrag? {
        guard !model.busy, model.canBrowse else { return nil }
        guard file.kind == .file else {
            model.error = FileBrowserError.transferType.localizedDescription
            return nil
        }
        guard let item = model.captureItem(file) else { return nil }
        let writer: any NSPasteboardWriting
        let snapshot = item.target.isRemote ? nil : try? model.localDragSnapshot(for: item)
        if let snapshot { writer = FileBrowserRowInteraction.LocalWriter(url: snapshot.url) } else {
            writer = FileBrowserPromise(model: model, item: item).provider()
        }
        let ext = (file.name as NSString).pathExtension
        let icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext, conformingTo: .data) ?? .data)
        return .init(writer: writer, icon: icon, snapshot: snapshot, canDropInTerminal: { [weak model] surface in
            !surface.processExited && model?.canDropInTerminal(
                item, surfaceID: surface.id, foregroundGroup: surface.surfaceModel?.foregroundPID) == true
        }, terminalText: { [weak model] surface in
            let group = surface.surfaceModel?.foregroundPID
            guard let model, !surface.processExited,
                  let text = await model.terminalDropText(for: item, surfaceID: surface.id, foregroundGroup: group),
                  !surface.processExited, surface.surfaceModel?.foregroundPID == group,
                  TerminalSSHDetector.context(foregroundGroup: group, session: surface.sshSession) == model.terminalSSH else {
                return nil
            }
            return text
        })
    }

    private func copyPath(_ file: BrowserFile) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(file.path, forType: .string)
    }

    private func handleListKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags.isEmpty, event.keyCode == 49 {
            guard model.preview != nil || model.selectedFileID != nil else { return false }
            if !event.isARepeat { model.togglePreview() }
            return true
        }
        if flags.isEmpty, event.keyCode == 53, model.preview != nil {
            model.preview = nil
            return true
        }
        if flags == .command, key == "r", model.canRefresh { model.refresh(); return true }
        guard !model.busy, model.canBrowse else { return false }
        if key == "n" {
            if flags == [.command, .option] { startCreating(directory: false); return true }
            if flags == [.command, .shift] { startCreating(directory: true); return true }
        }
        guard let file = model.visibleFiles.first(where: { $0.id == model.selectedFileID }) else { return false }
        if flags == [.command, .shift], key == "c" { copyPath(file); return true }
        if flags == .command, event.keyCode == 51 { removing = model.captureItem(file); return true }
        if flags.isEmpty, event.keyCode == 120 { startRenaming(file); return true } // F2
        return false
    }

}
