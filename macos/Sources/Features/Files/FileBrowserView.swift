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
        .onChange(of: showsHidden) { model.showsHidden = $0 }
        .onChange(of: model.isEditingPath) { pathFocused = $0 }
        .onChange(of: pathFocused) { if !$0, model.isEditingPath { model.cancelEditingPath() } }
        .sheet(isPresented: Binding(
            get: { nameAction != nil }, set: { if !$0 { nameAction = nil } })
        ) { if let nameAction { nameForm(nameAction) } }
        .sheet(isPresented: $showsRemoteIntegration) { remoteIntegrationForm }
        .sheet(item: $model.preview) { preview in previewSheet(preview) }
        .alert("File operation failed", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } })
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
        .listStyle(.plain).scrollContentBackground(.hidden).disabled(model.busy)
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
        Button(LocalizedStringKey(file.isDirectory ? "Open folder" : file.kind == .symbolicLink ? "Open linked item" : "Preview file")) {
            model.showPreview(file)
        }
        Button("Copy path") { copyPath(file) }
        if model.remoteHost == nil {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) }
        } else if file.kind == .file || file.kind == .symbolicLink {
            Button("Download file") { download(file) }
        }
        Divider()
        Button("Rename") { startRenaming(file) }
        Button(LocalizedStringKey(model.remoteHost == nil ? "Move to Trash" : "Delete item")) {
            removing = model.captureItem(file)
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

    private func previewSheet(_ preview: FileBrowserModel.Preview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: preview.name).font(.headline).lineLimit(1)
                Spacer()
                Button("Close") { model.preview = nil }.keyboardShortcut(.cancelAction)
            }
            if let text = preview.text {
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: text).font(.system(.body, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                if preview.truncated { Text("Preview limited to the first 256 KiB.").foregroundStyle(.secondary) }
            } else { Text("This file is not UTF-8 text and cannot be previewed.") }
            Text("Read-only preview").font(.caption).foregroundStyle(.secondary)
        }.padding(16).frame(minWidth: 500, idealWidth: 700, minHeight: 320, idealHeight: 500)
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
