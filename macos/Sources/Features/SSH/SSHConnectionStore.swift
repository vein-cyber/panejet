import Darwin
import Foundation
import Combine

struct SSHConnectionProfile: Codable, Identifiable {
    private(set) var id: String
    var isDiscovered: Bool
    var name = ""
    var host: String
    var port = ""
    var group = ""
    var directory = ""
    var color: TerminalTabColor = .none
    var favorite = false
    var lastOpened: Date?
    // Optional fields keep previously persisted profiles decodable.
    var username: String?
    var authentication: SSHAuthentication?
    var identityFile: String?
    var certificateFile: String?

    var label: String { name.isEmpty ? host : name }

    var destination: String {
        guard let username, !username.isEmpty else { return host }
        return username + "@" + (host.split(separator: "@").last.map(String.init) ?? host)
    }

    func matchesSearch(_ query: String) -> Bool {
        query.isEmpty || [label, host, destination, group, port].contains {
            $0.localizedCaseInsensitiveContains(query)
        }
    }

    func connection(configFile: String?) -> SSHFileConnection {
        let mode = authentication ?? .system
        var options: [String] = []
        if mode == .key {
            if let identityFile { options.append("IdentityFile=" + identityFile) }
            if let certificateFile { options.append("CertificateFile=" + certificateFile) }
        }
        // -l/ -o User preserves the host alias for OpenSSH config matching.
        if let username, !username.isEmpty { options.append("User=" + username) }
        return SSHFileConnection(host: host, port: port, configFile: configFile, options: options, authentication: mode)
    }

    func copied() -> Self {
        var copy = self
        copy.id = UUID().uuidString
        copy.isDiscovered = false
        copy.lastOpened = nil
        return copy
    }
}

@MainActor
final class SSHConnectionStore: ObservableObject {
    static let shared: SSHConnectionStore = {
        #if DEBUG
        if let testConfig = ProcessInfo.processInfo.environment["PANEJET_UI_TEST_SSH_CONFIG"],
           testConfig.hasPrefix("/") {
            let testProfiles = ProcessInfo.processInfo.environment["PANEJET_UI_TEST_SSH_PROFILES"].flatMap {
                try? JSONDecoder().decode([SSHConnectionProfile].self, from: Data($0.utf8))
            }
            return SSHConnectionStore(root: URL(fileURLWithPath: testConfig), initialProfiles: testProfiles ?? [])
        }
        #endif
        return SSHConnectionStore()
    }()

    @Published private(set) var profiles: [SSHConnectionProfile] = []
    private let defaults: UserDefaults
    private let root: URL
    private var saved: [SSHConnectionProfile]
    private var aliases: [String] = []
    private var discovery: Task<Void, Never>?
    private static let storageKey = "sshConnectionProfiles"

    init(defaults: UserDefaults = .ghostty, root: URL? = nil, initialProfiles: [SSHConnectionProfile] = []) {
        self.defaults = defaults
        self.root = root ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        saved = defaults.data(forKey: Self.storageKey).flatMap {
            try? JSONDecoder().decode([SSHConnectionProfile].self, from: $0)
        } ?? initialProfiles
        rebuild()
    }

    var configFile: String? {
        let standard = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        return root == standard ? nil : root.path
    }

    func refresh() {
        guard discovery == nil else { return }
        discovery = Task { [root] in
            aliases = await Task.detached(priority: .utility) { SSHConfigAliases.read(root) }.value
            rebuild()
            discovery = nil
        }
    }

    func save(_ profile: SSHConnectionProfile) {
        if let index = saved.firstIndex(where: { $0.id == profile.id }) {
            saved[index] = profile
        } else {
            saved.append(profile)
        }
        persist()
    }

    func remove(_ profile: SSHConnectionProfile) {
        guard !profile.isDiscovered else { return }
        saved.removeAll { $0.id == profile.id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.storageKey) }
        rebuild()
    }

    private func rebuild() {
        let byID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        profiles = saved.filter { !$0.isDiscovered } + aliases.map { alias in
            let id = "config:" + alias.lowercased()
            return byID[id] ?? SSHConnectionProfile(id: id, isDiscovered: true, host: alias)
        }
    }
}

/// Discover literal Host selectors only. OpenSSH still interprets its config
/// when the user connects. Discovery never runs ssh or evaluates Match exec.
enum SSHConfigAliases {
    static func read(_ root: URL) -> [String] {
        var visited: Set<URL> = []
        var aliases: Set<String> = []
        var result: [String] = []
        let base = root.deletingLastPathComponent()
        var inMatch = false

        func visit(_ url: URL, depth: Int) {
            guard depth <= 16, visited.count < 256 else { return }
            let key = url.resolvingSymlinksInPath().standardizedFileURL
            guard visited.insert(key).inserted,
                  let properties = try? key.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  properties.isRegularFile == true, let size = properties.fileSize, size <= 1_048_576,
                  let data = try? Data(contentsOf: key), data.count <= 1_048_576,
                  let source = String(data: data, encoding: .utf8) else { return }
            for line in source.split(whereSeparator: \.isNewline) {
                let starting = line.drop(while: \.isWhitespace)
                let keyword = starting.prefix { !$0.isWhitespace && $0 != "=" }
                var rest = starting.dropFirst(keyword.count).drop(while: \.isWhitespace)
                if rest.first == "=" { rest = rest.dropFirst() }
                switch keyword.lowercased() {
                case "match":
                    inMatch = words(rest).map { $0.lowercased() } != ["all"]
                case "host":
                    inMatch = false
                    for alias in words(rest) {
                        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-:%")
                        guard !alias.hasPrefix("-"), alias.unicodeScalars.allSatisfy({ allowed.contains($0) }),
                              aliases.insert(alias.lowercased()).inserted else { continue }
                        result.append(alias)
                    }
                case "include" where !inMatch:
                    for pattern in words(rest) {
                        let expanded = (pattern as NSString).expandingTildeInPath
                        let path = expanded.hasPrefix("/") ? expanded : base.path + "/" + expanded
                        var matches = glob_t()
                        defer { globfree(&matches) }
                        if Darwin.glob(path, GLOB_ERR, nil, &matches) == 0, let paths = matches.gl_pathv {
                            for index in 0..<min(matches.gl_pathc, 256) {
                                guard let path = paths[Int(index)] else { continue }
                                visit(URL(fileURLWithPath: String(cString: path)), depth: depth + 1)
                            }
                        }
                    }
                default:
                    continue
                }
            }
        }

        visit(root, depth: 0)
        return result.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func words(_ input: Substring) -> [String] {
        var result: [String] = []
        var word = ""
        var quote: Character?
        var escaped = false
        for character in input {
            if escaped {
                word.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if let activeQuote = quote {
                if character == activeQuote { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "#" && word.isEmpty {
                break
            } else if character.isWhitespace {
                if !word.isEmpty { result.append(word); word = "" }
            } else {
                word.append(character)
            }
        }
        guard quote == nil, !escaped else { return [] }
        if !word.isEmpty { result.append(word) }
        return result
    }
}
