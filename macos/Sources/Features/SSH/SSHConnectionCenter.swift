import SwiftUI
import UniformTypeIdentifiers

enum SSHConnectionPreferences {
    static let buttonKey = "ssh.connections.showButton"
    static let favoritesKey = "ssh.connections.automaticFavorites"
}

struct SSHFavoriteTiles: View {
    @ObservedObject var store: SSHConnectionStore
    var connect: (SSHSession) -> Bool
    @State private var connectionFailed = false

    private var favorites: [SSHConnectionProfile] {
        Array(store.profiles.filter(\.favorite).sorted {
            let lhs = $0.lastOpened ?? .distantPast
            let rhs = $1.lastOpened ?? .distantPast
            if lhs != rhs { return lhs > rhs }
            return $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }.prefix(4))
    }

    var body: some View {
        if !favorites.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Divider()
                Text("Favorites").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 4)], spacing: 4) {
                    ForEach(favorites) { profile in
                        Button {
                            connectionFailed = !store.open(profile, using: connect)
                        } label: {
                            Label(profile.label, systemImage: "star.fill")
                                .font(.caption).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(5)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .help(profile.destination)
                        .accessibilityIdentifier("sshFavorite-" + profile.id)
                    }
                }
            }
            .padding([.horizontal, .bottom], 8)
            .alert("Could Not Open SSH Connection", isPresented: $connectionFailed) {
                Button("OK", role: .cancel) {}
            }
        }
        Color.clear.frame(height: 0).accessibilityHidden(true).onAppear { store.refresh() }
    }
}

@MainActor
final class SSHConnectionListState: ObservableObject {
    var initialFilter: Filter = .all
    @Published var editing: SSHConnectionProfile?

    func add() {
        editing = SSHConnectionProfile(id: UUID().uuidString, isDiscovered: false, host: "")
    }

    enum Filter: String, CaseIterable, Identifiable {
        case all, favorites, recent
        var id: Self { self }
        var title: LocalizedStringKey {
            switch self {
            case .all: "All Connections"
            case .favorites: "Favorites"
            case .recent: "Recent Connections"
            }
        }
    }
}

struct SSHConnectionCenter: View {
    @ObservedObject var store: SSHConnectionStore
    var connect: (SSHSession) -> Bool
    var manage: ((Bool) -> Void)?
    var cancelQuickConnect: (() -> Void)?
    @FocusState private var destinationFocused: Bool

    @ObservedObject var listState: SSHConnectionListState
    @State private var search = ""
    @State private var filter: SSHConnectionListState.Filter = .all
    @State private var selection: String?
    @State private var deleting: SSHConnectionProfile?
    @State private var destination = ""
    @State private var connectionFailed = false

    private var quickConnection: SSHFileConnection? {
        let value = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = value.split(separator: "@", omittingEmptySubsequences: false)
        guard components.count <= 2, let host = components.last else { return nil }
        let options = components.count == 2 ? ["User=" + components[0]] : []
        let connection = SSHFileConnection(host: String(host), configFile: store.configFile, options: options)
        return (try? connection.endpointArguments()) == nil ? nil : connection
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visible: [SSHConnectionProfile] {
        let matched = store.profiles.filter { profile in
            (filter != .favorites || profile.favorite) &&
                (filter != .recent || profile.lastOpened != nil) &&
                profile.matchesSearch(query)
        }
        if filter == .recent {
            return matched.sorted { ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) }
        }
        return matched.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    private var emptyMessage: LocalizedStringKey {
        if !query.isEmpty { return "No Matching Connections" }
        switch store.profiles.isEmpty ? .all : filter {
        case .all: return "No Connections"
        case .favorites: return "No Favorite Connections"
        case .recent: return "No Recent Connections"
        }
    }

    var body: some View {
        VStack(spacing: 7) {
            if manage != nil {
                Text("Quick Connect").font(.headline).accessibilityAddTraits(.isHeader)
                HStack {
                    TextField("Quick Connect", text: $destination, prompt: Text(verbatim: "user@host"))
                        .accessibilityIdentifier("sshQuickConnect")
                        .focused($destinationFocused)
                        .onSubmit(openQuickConnection)
                        .onExitCommand { cancelQuickConnect?() }
                        .onAppear { DispatchQueue.main.async { destinationFocused = true } }
                    Button("Connect", action: openQuickConnection).disabled(quickConnection == nil)
                }
                .padding(.horizontal, 8)
            }
            if !store.profiles.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search Connections", text: $search).textFieldStyle(.plain)
                        .accessibilityIdentifier("sshConnectionSearch")
                }
                .padding(6)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 8)
            }

            if manage == nil || !store.profiles.isEmpty {
                HStack {
                    if !store.profiles.isEmpty {
                        Picker("Connection Filter", selection: $filter) {
                            ForEach(SSHConnectionListState.Filter.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().controlSize(.small)
                        .accessibilityIdentifier("sshConnectionFilter")
                    }
                    Spacer(minLength: 0)
                    if manage == nil || store.profiles.contains(where: \.isDiscovered) {
                        Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .help("Reload SSH Config").accessibilityLabel("Reload SSH Config")
                    }
                    if !store.profiles.isEmpty {
                        Button(action: add) { Image(systemName: "plus") }
                            .buttonStyle(.borderless)
                            .help("Add Connection").accessibilityLabel("Add Connection")
                            .accessibilityIdentifier("sshAddConnection")
                    }
                }
                .padding(.horizontal, 8)
            }

            List(selection: $selection) {
                if filter == .recent {
                    ForEach(visible, content: row)
                } else {
                    let groups = Dictionary(grouping: visible, by: \.group)
                    ForEach(groups.keys.sorted(), id: \.self) { group in
                        if group.isEmpty {
                            ForEach(groups[group] ?? [], content: row)
                        } else {
                            Section { ForEach(groups[group] ?? [], content: row) } header: {
                                Text(verbatim: group)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self) { ids in
                if let profile = visible.first(where: { ids.contains($0.id) }) {
                    Button("Open in New Tab") { open(profile) }
                    Button(LocalizedStringKey(profile.favorite ? "Remove from Favorites" : "Add to Favorites")) {
                        toggleFavorite(profile)
                    }
                    if manage == nil {
                        Button("Edit Connection") { listState.editing = profile }
                        if profile.isDiscovered {
                            Button("Edit as New Connection") { listState.editing = profile.copied() }
                        } else {
                            Button("Delete Connection", role: .destructive) { deleting = profile }
                        }
                    }
                }
            } primaryAction: { ids in
                if let profile = visible.first(where: { ids.contains($0.id) }) { open(profile) }
            }
            .accessibilityIdentifier("sshConnectionList")
            .overlay {
                if visible.isEmpty {
                    VStack(spacing: 7) {
                        Image(systemName: query.isEmpty ? "link" : "magnifyingglass")
                            .font(.title3).accessibilityHidden(true)
                        Text(emptyMessage)
                            .font(.caption.weight(.medium))
                        if store.profiles.isEmpty {
                            Button("Add Connection", action: add)
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("sshAddConnection")
                        }
                    }
                    .foregroundStyle(.secondary).padding(8)
                }
            }

            if let selected = visible.first(where: { $0.id == selection }) {
                HStack(spacing: 12) {
                    Button { toggleFavorite(selected) } label: {
                        Image(systemName: selected.favorite ? "star.fill" : "star")
                    }
                    .accessibilityLabel(selected.favorite ? Text("Remove from Favorites") : Text("Add to Favorites"))
                    if manage == nil {
                        Button { listState.editing = selected } label: { Image(systemName: "pencil") }
                            .help("Edit Connection").accessibilityLabel("Edit Connection")
                    }
                    Spacer(minLength: 0)
                    Button { open(selected) } label: { Image(systemName: "arrow.up.right.square") }
                        .help("Open in New Tab").accessibilityLabel("Open in New Tab")
                }
                .buttonStyle(.borderless).padding(.horizontal, 11).padding(.bottom, 8)
            }
            if let manage {
                Divider()
                Button("Connection Manager…") { manage(false) }
                    .accessibilityIdentifier("sshManageConnections")
                    .padding(.bottom, 8)
            }
        }
        .padding(.top, 10)
        .onAppear {
            filter = listState.initialFilter
            store.refresh()
        }
        .onChange(of: store.profiles.isEmpty) { isEmpty in
            if isEmpty {
                search = ""
                filter = .all
            }
        }
        .sheet(item: $listState.editing) { profile in
            SSHConnectionEditor(
                profile: profile, isNew: !store.profiles.contains { $0.id == profile.id },
                configFile: store.configFile, save: store.save)
        }
        .alert("Delete Connection?", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { profile in
            Button("Delete", role: .destructive) { store.remove(profile) }
            Button("Cancel", role: .cancel) {}
        } message: { profile in
            Text(verbatim: profile.label)
        }
        .alert("Could Not Open SSH Connection", isPresented: $connectionFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func add() {
        if let manage { manage(true) } else { listState.add() }
    }

    private func openQuickConnection() {
        guard let quickConnection else { return }
        connectionFailed = !connect(SSHSession(connection: quickConnection))
    }

    private func row(_ profile: SSHConnectionProfile) -> some View {
        HStack(spacing: 6) {
            Circle().fill(profile.color.tint).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: profile.label).lineLimit(1)
                if profile.label != profile.destination || !profile.port.isEmpty {
                    Text(verbatim: profile.destination + (profile.port.isEmpty ? "" : ":" + profile.port))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if profile.favorite {
                Image(systemName: "star.fill").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 29)
        .contentShape(Rectangle())
        .tag(profile.id)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sshConnection-" + profile.id)
        .accessibilityAction { open(profile) }
    }

    private func toggleFavorite(_ profile: SSHConnectionProfile) {
        var updated = profile
        updated.favorite.toggle()
        store.save(updated)
    }

    private func open(_ profile: SSHConnectionProfile) {
        if !store.open(profile, using: connect) { connectionFailed = true }
    }
}

extension SSHConnectionStore {
    func open(_ profile: SSHConnectionProfile, using connect: (SSHSession) -> Bool) -> Bool {
        let session = SSHSession(
            connection: profile.connection(configFile: configFile),
            directory: profile.directory.isEmpty ? nil : profile.directory,
            color: profile.color,
            displayName: profile.name)
        guard connect(session) else { return false }
        var updated = profile
        updated.lastOpened = .now
        save(updated)
        return true
    }
}

@MainActor
final class SSHConnectionManager: NSWindowController {
    static let shared = SSHConnectionManager()
    private weak var terminal: TerminalController?
    private let listState = SSHConnectionListState()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = String(localized: "Connection Manager")
        window.identifier = NSUserInterfaceItemIdentifier("sshConnectionManager")
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 540, height: 300)
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("PaneJetSSHConnectionManager")
        window.contentView = NSHostingView(rootView: SSHConnectionCenter(
            store: .shared, connect: { [weak self] session in
                let selected = self?.terminal?.window?.tabGroup?.selectedWindow?.windowController as? TerminalController
                if let terminal = selected ?? self?.terminal ?? TerminalController.preferredParent {
                    return terminal.openSSHSession(session)
                }
                guard let app = NSApp.delegate as? AppDelegate,
                      let config = session.configuration(from: .init()) else { return false }
                _ = TerminalController.newWindow(app.ghostty, withBaseConfig: config)
                return true
            }, listState: listState))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(from terminal: TerminalController?, add: Bool = false) {
        self.terminal = terminal
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if add { listState.add() }
    }

    @objc func close(_ sender: Any?) { window?.performClose(sender) }

    @objc func closeWindow(_ sender: Any?) { close(sender) }
}

private struct SSHConnectionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var profile: SSHConnectionProfile
    let isNew: Bool
    @State private var choosingFile = false
    @State private var choosingCertificate = false
    var configFile: String?
    var save: (SSHConnectionProfile) -> Void

    private var authentication: Binding<SSHAuthentication> {
        Binding(get: { profile.authentication ?? .system }, set: { profile.authentication = $0 })
    }

    private func optional(_ field: WritableKeyPath<SSHConnectionProfile, String?>) -> Binding<String> {
        Binding(get: { profile[keyPath: field] ?? "" }, set: { profile[keyPath: field] = $0.isEmpty ? nil : $0 })
    }

    private var valid: Bool {
        (try? profile.connection(configFile: configFile).endpointArguments()) != nil &&
            (profile.directory.isEmpty || SSHSession.validDirectory(profile.directory)) &&
            (authentication.wrappedValue != .key || profile.identityFile != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            (isNew ? Text("Add Connection") : Text("Edit Connection"))
                .accessibilityIdentifier("sshProfileEditorTitle")
                .font(.headline).padding(16)
            Form {
                Section("SSH Endpoint") {
                    TextField("Display Name", text: $profile.name)
                    TextField("Host or SSH Alias", text: $profile.host)
                        .disabled(profile.isDiscovered)
                        .accessibilityIdentifier("sshProfileHost")
                    TextField("Port (Optional)", text: $profile.port)
                        .accessibilityIdentifier("sshProfilePort")
                    TextField("Username (Optional)", text: optional(\.username))
                        .accessibilityIdentifier("sshProfileUsername")
                    if profile.isDiscovered {
                        Text("Overrides apply only in PaneJet.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Authentication") {
                    Picker("Authentication Method", selection: authentication) {
                        ForEach(SSHAuthentication.allCases, id: \.self) { method in
                            switch method {
                            case .system: Text("System Config / Agent").tag(method)
                            case .key: Text("Private Key").tag(method)
                            case .password: Text("Interactive Password").tag(method)
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("sshAuthenticationMethod")
                    if authentication.wrappedValue == .key {
                        credentialField("Private Key File", path: optional(\.identityFile), certificate: false)
                        credentialField("User Certificate (Optional)", path: optional(\.certificateFile), certificate: true)
                    }
                    if authentication.wrappedValue == .password {
                        Text("OpenSSH prompts for the password in the terminal.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Organization") {
                    TextField("Group", text: $profile.group)
                    TextField("Default Remote Directory", text: $profile.directory, prompt: Text("/path"))
                        .accessibilityIdentifier("sshProfileDirectory")
                    Picker("Environment Color", selection: $profile.color) {
                        ForEach(TerminalTabColor.allCases, id: \.self) { color in
                            Label(color.localizedName, systemImage: "circle.fill").foregroundStyle(color.tint).tag(color)
                        }
                    }
                    Toggle("Favorite", isOn: $profile.favorite)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if profile.isDiscovered {
                    Button("Save as New") { save(profile.copied()); dismiss() }.disabled(!valid)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(profile); dismiss() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
            .padding(16)
        }
        .frame(width: 520, height: 445)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            if choosingCertificate { profile.certificateFile = url.path } else { profile.identityFile = url.path }
        }
    }

    private func credentialField(_ title: LocalizedStringKey, path: Binding<String>, certificate: Bool) -> some View {
        LabeledContent {
            HStack(spacing: 6) {
                TextField(title, text: path).labelsHidden()
                    .accessibilityIdentifier(certificate ? "sshCertificatePath" : "sshIdentityPath")
                Button("Choose…") { choosingCertificate = certificate; choosingFile = true }
                if !path.wrappedValue.isEmpty {
                    Button { path.wrappedValue = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).accessibilityLabel("Clear File Path")
                }
            }
        } label: {
            Text(title)
        }
    }
}

extension TerminalTabColor {
    var tint: Color { displayColor.map(Color.init(nsColor:)) ?? .secondary }
}
