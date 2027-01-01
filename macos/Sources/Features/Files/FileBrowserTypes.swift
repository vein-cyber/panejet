import Foundation

struct BrowserFile: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case directory, file, symbolicLink, other }
    let path: String
    let name: String
    let kind: Kind
    let size: UInt64
    let modificationTime: UInt32?
    let ownership: UInt64?
    let permissions: UInt32?
    let localIdentity: LocalBrowserDirectory.Identity?
    let hasExtendedAttributes: Bool

    init(
        path: String, name: String, kind: Kind, size: UInt64, modificationTime: UInt32? = nil,
        ownership: UInt64? = nil, permissions: UInt32? = nil, hasExtendedAttributes: Bool = false, localIdentity: LocalBrowserDirectory.Identity? = nil
    ) {
        self.path = path
        self.name = name
        self.kind = kind
        self.size = size
        self.modificationTime = modificationTime
        self.ownership = ownership
        self.permissions = permissions
        self.localIdentity = localIdentity
        self.hasExtendedAttributes = hasExtendedAttributes
    }

    var id: String { path }
    var isDirectory: Bool { kind == .directory }
    var displayedSize: String? {
        guard kind == .file else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file)
    }

    static func sorted(_ files: [Self]) -> [Self] {
        files.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

enum FileBrowserError: LocalizedError, Equatable {
    case invalidName, invalidHost, protocolError, disconnected, timeout, notRegularFile, tooManyFiles
    case changedLocation, nameConflict, singleFileRequired, transferType, transferInterrupted, uploadCleanupFailed
    case trashRestoreFailed(String)
    case disconnectedWithDiagnostics(String)
    case server(String)

    var errorDescription: String? {
        switch self {
        case .invalidName: return String(localized: "Enter a single file name without slashes or control characters.")
        case .invalidHost: return String(localized: "This terminal's SSH connection cannot be used for file browsing.")
        case .protocolError: return String(localized: "The server returned an invalid SFTP response.")
        case .disconnected: return String(localized: "The terminal file connection is closed. Use Refresh to try again.")
        case .disconnectedWithDiagnostics(let detail):
            return FileBrowserError.disconnected.localizedDescription + "\n" + detail
        case .timeout: return String(localized: "The file operation timed out. Use Refresh before trying again.")
        case .notRegularFile: return String(localized: "Only regular files can be previewed or transferred.")
        case .tooManyFiles: return String(localized: "This folder has too many entries to display safely.")
        case .changedLocation: return String(localized: "The original folder or connection changed. Start the operation again.")
        case .nameConflict: return String(localized: "An item with that name already exists.")
        case .singleFileRequired: return String(localized: "Choose or drag a single file.")
        case .transferType: return String(localized: "Only regular files can be copied. Folders, links and special files are unsupported.")
        case .transferInterrupted: return String(localized: "The file operation could not start while the file browser was busy.")
        case .uploadCleanupFailed:
            return String(localized: "Could not confirm whether the upload finished. Check the original folder for the destination file and any hidden upload temporary file.")
        case .trashRestoreFailed(let path):
            return String(localized: "The item could not be restored to its original name. Check the original folder for:") + "\n" + path
        case .server(let detail): return String(localized: "File operation failed:") + "\n" + detail
        }
    }
}

enum BrowserPath {
    static func validateName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw FileBrowserError.invalidName
        }
    }

    static func isLocalURL(_ url: URL) -> Bool {
        url.isFileURL && (url.host?.isEmpty != false || url.host == "localhost") && !url.path.contains("\0")
    }

    static func isAbsoluteNormalized(_ path: String) -> Bool {
        path == "/" || (path.hasPrefix("/") && path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") })
    }

    static func join(_ directory: String, _ name: String) -> String {
        directory == "/" ? "/" + name : directory + "/" + name
    }

    static func parent(_ path: String) -> String {
        (path as NSString).deletingLastPathComponent.isEmpty ? "/" : (path as NSString).deletingLastPathComponent
    }

    static func preview(_ data: Data) -> String? {
        guard !data.contains(0) else { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        // Only trim an incomplete trailing UTF-8 scalar, never arbitrary binary bytes.
        for count in 1...3 where count <= data.count {
            let suffix = Array(data.suffix(count))
            let lead = suffix[0]
            let length = lead >= 0xc2 && lead <= 0xdf ? 2 :
                lead >= 0xe0 && lead <= 0xef ? 3 : lead >= 0xf0 && lead <= 0xf4 ? 4 : 0
            guard length > count, suffix.dropFirst().allSatisfy({ $0 & 0xc0 == 0x80 }) else { continue }
            if let text = String(data: data.dropLast(count), encoding: .utf8) { return text }
        }
        return nil
    }
}

/// Blocking filesystem work stays off the UI executor. No terminal commands are executed.
actor LocalFileBrowser {
    /// Resolve on activation, not listing: broken links remain visible and can be renamed/removed.
    func resolve(_ path: String) throws -> BrowserFile {
        guard let resolved = realpath(path, nil) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { free(resolved) }
        let path = String(cString: resolved)
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        let kind: BrowserFile.Kind
        switch attrs[.type] as? FileAttributeType {
        case .typeDirectory: kind = .directory
        case .typeRegular: kind = .file
        default: kind = .other
        }
        return BrowserFile(path: path, name: (path as NSString).lastPathComponent, kind: kind,
                           size: (attrs[.size] as? NSNumber)?.uint64Value ?? 0)
    }

    func list(_ path: String) throws -> [BrowserFile] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil)
        guard urls.count <= 100_000 else { throw FileBrowserError.tooManyFiles }
        return BrowserFile.sorted(try urls.map { url in
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw browserPOSIXError() }
            let identity = LocalBrowserDirectory.Identity(info)
            let kind: BrowserFile.Kind
            switch identity.kind {
            case S_IFDIR: kind = .directory
            case S_IFREG: kind = .file
            case S_IFLNK: kind = .symbolicLink
            default: kind = .other
            }
            return BrowserFile(path: url.path, name: url.lastPathComponent, kind: kind,
                               size: UInt64(clamping: info.st_size), localIdentity: identity)
        })
    }

    func preview(_ path: String) throws -> Data {
        let target = try resolve(path)
        guard target.kind == .file else { throw FileBrowserError.notRegularFile }
        let handle = try regularFile(target.path)
        defer { try? handle.close() }
        return try handle.read(upToCount: 262_144) ?? Data()
    }

    func editorURL(for file: BrowserFile, in directory: LocalBrowserDirectory) throws -> URL? {
        guard file.kind == .file, let identity = file.localIdentity else { return nil }
        let url = URL(fileURLWithPath: BrowserPath.join(directory.path, file.name))
        let input = try directory.openFile(file.name, matching: identity)
        defer { try? input.close() }
        var info = stat()
        guard fstat(input.fileDescriptor, &info) == 0 else { throw browserPOSIXError() }
        guard info.st_size <= RemoteEditContent.limit,
              FileManager.default.isWritableFile(atPath: url.path) else { return nil }
        let bytes = try input.read(upToCount: RemoteEditContent.limit + 1) ?? Data()
        guard (try? RemoteEditContent.validate(bytes)) != nil else { return nil }
        guard try directory.identity(of: file.name) == identity else { throw FileBrowserError.changedLocation }
        return url
    }

    func openDirectory(_ path: String) throws -> LocalBrowserDirectory {
        try LocalBrowserDirectory(URL(fileURLWithPath: path, isDirectory: true))
    }

    func copy(
        _ input: FileHandle, to destination: LocalBrowserDirectory, name: String,
        progress: @Sendable (UInt64) -> Void
    ) throws {
        defer { try? input.close() }
        try destination.writeFile(name) { output in
            var count: UInt64 = 0
            while let data = try input.read(upToCount: 262_144), !data.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: data)
                count += UInt64(data.count)
                progress(count)
            }
        }
    }

    func makeFile(_ name: String, in directory: LocalBrowserDirectory) throws {
        try directory.writeFile(name) { _ in }
    }

    func makeDirectory(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    }

    func rename(_ path: String, to destination: String) throws {
        try FileManager.default.moveItem(atPath: path, toPath: destination)
    }

    func trash(_ name: String, in directory: LocalBrowserDirectory, identity: LocalBrowserDirectory.Identity) throws {
        try directory.trash(name, matching: identity)
    }
}

/// O_NONBLOCK prevents a replaced file (e.g. a FIFO) from hanging the browser.
func regularFile(at directory: Int32 = AT_FDCWD, _ path: String) throws -> FileHandle {
    let descriptor = openat(directory, path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else {
        if errno == ELOOP { throw FileBrowserError.transferType }
        throw browserPOSIXError()
    }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
        close(descriptor)
        throw FileBrowserError.notRegularFile
    }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
}

enum SSHAuthentication: String, CaseIterable, Codable, Sendable {
    case system, key, password

    var arguments: [String] {
        switch self {
        case .system: []
        case .key: ["-oIdentitiesOnly=yes", "-oPreferredAuthentications=publickey", "-oPubkeyAuthentication=yes"]
        case .password: [
            "-oPreferredAuthentications=keyboard-interactive,password",
            "-oKbdInteractiveAuthentication=yes", "-oPasswordAuthentication=yes", "-oBatchMode=no",
        ]
        }
    }
}

struct SSHFileConnection: Sendable, Equatable {
    let host: String
    var port: String = ""
    var configFile: String?
    var options: [String] = []
    var authentication: SSHAuthentication = .system
    var controlPath: String?
    var allowsRemoteEditing = false

    static func validCredentialPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count <= 4096 && !path.contains("${") &&
            !path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Only endpoint/authentication options can be inherited from a live SSH
    /// command. No remote command, local command, or security-policy overrides.
    static let inheritedOptions: Set<String> = [
        "hostname", "user", "port", "identityfile", "certificatefile", "identityagent", "identitiesonly",
        "proxyjump", "hostkeyalias", "userknownhostsfile", "addressfamily", "bindaddress"
    ]

    /// A managed master is already authenticated. If the mux channel cannot
    /// open, the failing proxy prevents OpenSSH from dialing a fallback host.
    func managedSFTPArguments() -> [String]? {
        guard let controlPath else { return nil }
        return ["-F", "none", "-T", "-a", "-x", "-s", "-oBatchMode=yes",
                "-oProxyCommand=/usr/bin/false", "-S", controlPath, "--", host, "sftp"]
    }

    func arguments() throws -> [String] {
        // Use a separate, noninteractive SFTP connection with strict host-key checks.
        try ["-T", "-a", "-x", "-s", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes",
             "-oConnectTimeout=15", "-oServerAliveInterval=15", "-oServerAliveCountMax=2",
             "-oClearAllForwardings=yes", "-oPermitLocalCommand=no", "-oRemoteCommand=none",
             "-oControlMaster=no", "-oControlPath=" + (controlPath ?? "none")] + endpointArguments() + [host, "sftp"]
    }

    func endpointArguments() throws -> [String] {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-@:[]%")
        let hostParts = host.split(separator: "@", omittingEmptySubsequences: false)
        let userCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard let address = hostParts.last, !address.isEmpty, !address.hasPrefix("-"),
              hostParts.count <= 2,
              hostParts.count == 1 || (!hostParts[0].isEmpty && hostParts[0].unicodeScalars.allSatisfy { userCharacters.contains($0) }),
              host.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              port.isEmpty || (UInt16(port).map { $0 > 0 } ?? false) else {
            throw FileBrowserError.invalidHost
        }
        var args = authentication.arguments
        if !port.isEmpty { args += ["-p", port] }
        if let configFile {
            guard configFile.hasPrefix("/") || configFile == "none",
                  !configFile.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw FileBrowserError.invalidHost }
            args += ["-F", configFile]
        }
        for option in options {
            guard let separator = option.firstIndex(of: "="),
                  Self.inheritedOptions.contains(option[..<separator].lowercased()),
                  !option.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw FileBrowserError.invalidHost
            }
            let key = option[..<separator].lowercased()
            let value = String(option[option.index(after: separator)...])
            switch key {
            case "identityfile", "certificatefile":
                guard Self.validCredentialPath(value) || (key == "identityfile" && (value == "none" ||
                    (value.hasPrefix("~/") && Self.validCredentialPath(String(value.dropFirst()))))) else {
                    throw FileBrowserError.invalidHost
                }
                let escaped = value.replacingOccurrences(of: "%", with: "%%")
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                args += ["-o", "\(key)=\"\(escaped)\""]
            case "proxyjump":
                // OpenSSH may expand jump arguments into an implicit shell command.
                let jumpCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-@:[],")
                guard value.split(separator: ",", omittingEmptySubsequences: false).allSatisfy({
                    !$0.isEmpty && !$0.hasPrefix("-") && $0.utf8.first != 64
                }), value.unicodeScalars.allSatisfy({ jumpCharacters.contains($0) }) else {
                    throw FileBrowserError.invalidHost
                }
                args += ["-J", value]
            case "port":
                guard UInt16(value).map({ $0 > 0 }) == true else { throw FileBrowserError.invalidHost }
                args += ["-o", option]
            case "user":
                guard !value.isEmpty, value.unicodeScalars.allSatisfy({ userCharacters.contains($0) }) else {
                    throw FileBrowserError.invalidHost
                }
                args += ["-l", value]
            case "hostname", "hostkeyalias":
                guard !value.isEmpty, !value.hasPrefix("-"),
                      value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
                    throw FileBrowserError.invalidHost
                }
                args += ["-o", option]
            default:
                guard !value.isEmpty, !value.contains("\""), !value.contains("\\"),
                      !value.contains("'") else { throw FileBrowserError.invalidHost }
                args += ["-o", "\(key)=\"\(value)\""]
            }
        }
        return args
    }
}
