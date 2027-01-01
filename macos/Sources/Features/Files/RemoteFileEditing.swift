import CryptoKit
import Darwin
import Foundation

enum RemoteEditError: LocalizedError {
    case unsupportedFile, connection, directory, remoteChanged, unstableCopy, capacity, unconfirmed, overwriteUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedFile: String(localized: "External editing supports Unicode text files up to 8 MiB.")
        case .overwriteUnavailable: String(localized: "This server or file does not qualify for atomic replacement. Keep the local copy or save it as a new file.")
        case .connection: String(localized: "The original PaneJet SSH connection is unavailable. Export the local copy to keep your edits.")
        case .directory: String(localized: "This server or folder cannot safely create a remote copy. Export the local copy instead.")
        case .remoteChanged: String(localized: "The original remote file changed. Your edits are still in the local copy.")
        case .unstableCopy: String(localized: "The local copy is missing, unsafe, or still being saved. Check the editor and try again.")
        case .capacity: String(localized: "The edit store is full. Export and close unused copies before starting another edit.")
        case .unconfirmed: String(localized: "The remote copy or temporary file could not be confirmed. Check the listed names in the original folder. Your local edits are still available.")
        }
    }
}

enum RemoteEditContent {
    static let limit = 8 * 1_024 * 1_024
    static func accepts(_ file: BrowserFile) -> Bool {
        file.kind == .file && file.size <= limit &&
            file.modificationTime != nil && file.ownership != nil && file.permissions != nil
    }

    static func text(_ bytes: Data) -> String? {
        let signature = Array(bytes.prefix(4))
        let encoding: String.Encoding
        let prefix: Int
        switch signature {
        case [0xff, 0xfe, 0, 0]: (encoding, prefix) = (.utf32LittleEndian, 4)
        case [0, 0, 0xfe, 0xff]: (encoding, prefix) = (.utf32BigEndian, 4)
        case _ where signature.starts(with: [0xff, 0xfe]): (encoding, prefix) = (.utf16LittleEndian, 2)
        case _ where signature.starts(with: [0xfe, 0xff]): (encoding, prefix) = (.utf16BigEndian, 2)
        case _ where signature.starts(with: [0xef, 0xbb, 0xbf]): (encoding, prefix) = (.utf8, 3)
        default: (encoding, prefix) = (.utf8, 0)
        }
        let payload = bytes.dropFirst(prefix)
        // Foundation can silently discard an incomplete trailing UTF-16 unit.
        guard let text = String(data: payload, encoding: encoding),
              text.data(using: encoding) == payload,
              text.unicodeScalars.allSatisfy({
                  $0.properties.generalCategory != .control || $0 == "\t" || $0 == "\r" || $0 == "\n"
              }) else { return nil }
        return text
    }

    static func validate(_ bytes: Data) throws {
        guard bytes.count <= limit, text(bytes) != nil else { throw RemoteEditError.unsupportedFile }
    }

    static func digest(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }
}

struct RemoteEditVersion: Codable, Equatable, Sendable {
    let size: UInt64
    let modificationTime: UInt32?
    let ownership: UInt64?
    let permissions: UInt32?
    let directoryOwnership: UInt64?
    let directoryPermissions: UInt32?
    let hasExtendedAttributes: Bool?
    let digest: Data

    init(entry: BrowserFile, directory: BrowserFile, bytes: Data) {
        size = entry.size
        modificationTime = entry.modificationTime
        ownership = entry.ownership
        permissions = entry.permissions
        directoryOwnership = directory.ownership
        directoryPermissions = directory.permissions
        hasExtendedAttributes = entry.hasExtendedAttributes ? true : nil
        digest = RemoteEditContent.digest(bytes)
    }
}

struct RemoteEditAttempt: Codable, Equatable, Sendable {
    let name: String
    let token: UUID
    let digest: Data
    var replacesOriginal: Bool? = nil

    var stagingName: String { ".panejet-edit-" + token.uuidString }
}

struct RemoteEditRecord: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let connectionID: UUID
    let surfaceID: UUID?
    let host: String
    let path: String
    let localName: String
    var version: RemoteEditVersion
    var returnedDigest: Data?
    var attempt: RemoteEditAttempt?
    var cleanupOnly = false

    var originalName: String { (path as NSString).lastPathComponent }
}

struct RemoteEditCopy: Equatable, Identifiable, Sendable {
    let record: RemoteEditRecord
    let digest: Data?
    var id: UUID { record.id }
    var dirty: Bool { digest != nil && digest != (record.returnedDigest ?? record.version.digest) }
}

/// The manifest is published atomically before opening the editor. Nothing in
/// the recovery store can authorize a connection created after this copy.
actor RemoteEditStore {
    static let shared = RemoteEditStore()
    private let location: URL?
    private var scans: [UUID: (Stamp, Data)] = [:]

    init(location: URL? = nil) { self.location = location }

    private func root() throws -> Directory {
        let url: URL
        if let location {
            url = location
        } else {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let identifier = Bundle.main.bundleIdentifier ?? "com.vein-cyber.ghostty-cn"
            url = support.appendingPathComponent(identifier + ".remote-edits", isDirectory: true)
        }
        return try Directory(root: url)
    }

    func copies() throws -> [RemoteEditCopy] {
        let root = try root()
        let names = try FileManager.default.contentsOfDirectory(atPath: root.url.path)
        return names.compactMap { name in
            guard let id = UUID(uuidString: name), let record = try? load(id, root: root) else { return nil }
            let digest: Data?
            do {
                let directory = try workDirectory(record, root: root)
                let (input, stamp) = try directory.openFile(record.localName)
                defer { try? input.close() }
                if let cached = scans[id], cached.0 == stamp {
                    digest = cached.1
                } else {
                    let bytes = try directory.read(input, stamp: stamp, named: record.localName, limit: RemoteEditContent.limit)
                    let hash = RemoteEditContent.digest(bytes)
                    scans[id] = (stamp, hash)
                    digest = hash
                }
            } catch {
                scans[id] = nil
                digest = nil
            }
            return RemoteEditCopy(record: record, digest: digest)
        }.sorted { ($0.record.host, $0.record.path, $0.id.uuidString) < ($1.record.host, $1.record.path, $1.id.uuidString) }
    }

    func existing(path: String, connectionID: UUID) throws -> RemoteEditRecord? {
        try existing(path: path, connectionID: connectionID, in: root())
    }

    private func existing(path: String, connectionID: UUID, in root: Directory) throws -> RemoteEditRecord? {
        for name in try FileManager.default.contentsOfDirectory(atPath: root.url.path) {
            guard let id = UUID(uuidString: name), let record = try? load(id, root: root),
                  record.connectionID == connectionID, record.path.utf8.elementsEqual(path.utf8) else { continue }
            return record
        }
        return nil
    }

    func create(
        host: String, path: String, connectionID: UUID, surfaceID: UUID?,
        version: RemoteEditVersion, bytes: Data
    ) throws -> RemoteEditRecord {
        let root = try root()
        if let record = try existing(path: path, connectionID: connectionID, in: root) { return record }
        let names = try FileManager.default.contentsOfDirectory(atPath: root.url.path)
        guard names.filter({ UUID(uuidString: $0) != nil }).count < 32 else { throw RemoteEditError.capacity }
        let id = UUID()
        let name = (path as NSString).lastPathComponent
        try BrowserPath.validateName(name)
        // A generic text suffix also prevents an extensionless file from
        // reaching Launch Services as a command or executable document.
        let localName = (name as NSString).pathExtension.isEmpty ? name + ".txt" : name
        try BrowserPath.validateName(localName)
        let record = RemoteEditRecord(
            id: id, connectionID: connectionID, surfaceID: surfaceID, host: host,
            path: path, localName: localName, version: version)
        let session = try root.child(id.uuidString, create: true)
        let work = try session.child("Copy", create: true)
        do {
            try work.write(localName, bytes: bytes, replace: false)
            try save(record, in: session)
        } catch {
            try? work.remove(localName)
            try? session.remove("Copy", directory: true)
            try? root.remove(id.uuidString, directory: true)
            throw error
        }
        return record
    }

    func editorURL(_ id: UUID) throws -> URL {
        let root = try root()
        let record = try load(id, root: root)
        let work = try workDirectory(record, root: root)
        let (input, stamp) = try work.openFile(record.localName)
        defer { try? input.close() }
        try RemoteEditContent.validate(work.read(input, stamp: stamp, named: record.localName, limit: RemoteEditContent.limit))
        return work.url.appendingPathComponent(record.localName)
    }

    func snapshot(_ id: UUID) async throws -> Data {
        let root = try root()
        let record = try load(id, root: root)
        let work = try workDirectory(record, root: root)
        let (first, stamp) = try work.openFile(record.localName)
        defer { try? first.close() }
        let bytes = try work.read(first, stamp: stamp, named: record.localName, limit: RemoteEditContent.limit)
        try RemoteEditContent.validate(bytes)
        try await Task.sleep(for: .milliseconds(250))
        let (second, current) = try work.openFile(record.localName)
        defer { try? second.close() }
        guard current == stamp,
              try work.read(second, stamp: stamp, named: record.localName, limit: RemoteEditContent.limit) == bytes else {
            throw RemoteEditError.unstableCopy
        }
        return bytes
    }

    func export(_ id: UUID, to url: URL) throws -> Data {
        let root = try root()
        let record = try load(id, root: root)
        let work = try workDirectory(record, root: root)
        let (input, stamp) = try work.openFile(record.localName)
        defer { try? input.close() }
        let output = try LocalBrowserDirectory(url.deletingLastPathComponent())
        var hash = SHA256()
        try output.writeFile(url.lastPathComponent) { file in
            while let data = try input.read(upToCount: 262_144), !data.isEmpty {
                try Task.checkCancellation()
                try file.write(contentsOf: data)
                hash.update(data: data)
            }
            try work.verify(input, stamp: stamp, named: record.localName)
        }
        return Data(hash.finalize())
    }

    func update(_ record: RemoteEditRecord) throws {
        let root = try root()
        try save(record, in: root.child(record.id.uuidString))
    }

    /// Only the exact version the user reviewed (or exported) can be closed.
    /// Move the copy to Trash so editor activity during closure cannot erase it.
    func close(_ id: UUID, matching digest: Data, recordedAttempt: RemoteEditAttempt?) throws {
        let root = try root()
        let record = try load(id, root: root)
        guard record.attempt == recordedAttempt else { throw RemoteEditError.unconfirmed }
        let work = try workDirectory(record, root: root)
        let (input, stamp) = try work.openFile(record.localName)
        defer { try? input.close() }
        var hash = SHA256()
        while let data = try input.read(upToCount: 262_144), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        try work.verify(input, stamp: stamp, named: record.localName)
        guard Data(hash.finalize()) == digest else { throw RemoteEditError.unstableCopy }
        _ = try FileManager.default.trashItem(at: root.url.appendingPathComponent(id.uuidString), resultingItemURL: nil)
        scans[id] = nil
    }

    private func workDirectory(_ record: RemoteEditRecord, root: Directory) throws -> Directory {
        try root.child(record.id.uuidString).child("Copy")
    }

    private func load(_ id: UUID, root: Directory) throws -> RemoteEditRecord {
        let session = try root.child(id.uuidString)
        let (input, stamp) = try session.openFile("edit.json")
        defer { try? input.close() }
        let bytes = try session.read(input, stamp: stamp, named: "edit.json", limit: 65_536)
        let record = try JSONDecoder().decode(RemoteEditRecord.self, from: bytes)
        guard record.id == id, BrowserPath.isAbsoluteNormalized(record.path) else { throw RemoteEditError.unstableCopy }
        try BrowserPath.validateName(record.localName)
        return record
    }

    private func save(_ record: RemoteEditRecord, in directory: Directory) throws {
        try directory.write("edit.json", bytes: JSONEncoder().encode(record), replace: true)
    }

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        init(_ info: stat) throws {
            // An editor's atomic save can create 0644 files. The enclosing
            // directories remain private, and we narrow the file upon reopening.
            guard info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & S_IFMT == S_IFREG,
                  info.st_mode & 0o7111 == 0 else { throw RemoteEditError.unstableCopy }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    private final class Directory {
        let url: URL
        let fd: Int32

        init(root: URL) throws {
            url = root
            let created = mkdir(root.path, 0o700) == 0
            if !created, errno != EEXIST { throw browserPOSIXError() }
            fd = try Self.open(parent: AT_FDCWD, name: root.path, created: created)
        }

        private init(url: URL, parent: Int32, name: String, create: Bool) throws {
            self.url = url
            if create, mkdirat(parent, name, 0o700) != 0 { throw browserPOSIXError() }
            fd = try Self.open(parent: parent, name: name, created: create)
        }

        deinit { Darwin.close(fd) }

        private static func open(parent: Int32, name: String, created: Bool) throws -> Int32 {
            let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw browserPOSIXError() }
            var info = stat()
            guard fstat(child, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700 else {
                Darwin.close(child)
                throw RemoteEditError.unstableCopy
            }
            do {
                try checkACL(child, created: created)
                return child
            } catch {
                Darwin.close(child)
                throw error
            }
        }

        private static func checkACL(_ descriptor: Int32, created: Bool) throws {
            if let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) {
                defer { acl_free(UnsafeMutableRawPointer(acl)) }
                // A permissive inherited ACL can grant access even at mode 0700.
                guard created, let empty = acl_init(1) else { throw RemoteEditError.unstableCopy }
                defer { acl_free(UnsafeMutableRawPointer(empty)) }
                guard acl_set_fd_np(descriptor, empty, ACL_TYPE_EXTENDED) == 0 else { throw browserPOSIXError() }
            } else if errno != ENOENT {
                throw browserPOSIXError()
            }
        }

        func child(_ name: String, create: Bool = false) throws -> Directory {
            try BrowserPath.validateName(name)
            return try Directory(url: url.appendingPathComponent(name, isDirectory: true), parent: fd, name: name, create: create)
        }

        func openFile(_ name: String) throws -> (FileHandle, Stamp) {
            try BrowserPath.validateName(name)
            let input = try regularFile(at: fd, name)
            var info = stat()
            guard fstat(input.fileDescriptor, &info) == 0 else { throw browserPOSIXError() }
            _ = try Stamp(info)
            try Self.checkACL(input.fileDescriptor, created: false)
            if info.st_mode & 0o777 != 0o600 {
                guard fchmod(input.fileDescriptor, 0o600) == 0,
                      fstat(input.fileDescriptor, &info) == 0 else { throw browserPOSIXError() }
            }
            return (input, try Stamp(info))
        }

        func read(_ input: FileHandle, stamp: Stamp, named name: String, limit: Int) throws -> Data {
            guard stamp.size <= limit else { throw RemoteEditError.unsupportedFile }
            var data = Data()
            while let chunk = try input.read(upToCount: min(65_536, limit + 1 - data.count)), !chunk.isEmpty {
                data.append(chunk)
                guard data.count <= limit else { throw RemoteEditError.unsupportedFile }
            }
            try verify(input, stamp: stamp, named: name)
            guard data.count == stamp.size else { throw RemoteEditError.unstableCopy }
            return data
        }

        func verify(_ input: FileHandle, stamp: Stamp, named name: String) throws {
            var opened = stat()
            var path = stat()
            var folder = stat()
            var folderPath = stat()
            guard fstat(input.fileDescriptor, &opened) == 0,
                  fstatat(fd, name, &path, AT_SYMLINK_NOFOLLOW) == 0,
                  fstat(fd, &folder) == 0, lstat(url.path, &folderPath) == 0,
                  folder.st_dev == folderPath.st_dev, folder.st_ino == folderPath.st_ino,
                  try Stamp(opened) == stamp, try Stamp(path) == stamp else { throw RemoteEditError.unstableCopy }
        }

        func write(_ name: String, bytes: Data, replace: Bool) throws {
            let temporary = ".edit-" + UUID().uuidString
            let file = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard file >= 0 else { throw browserPOSIXError() }
            let output = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            defer {
                try? output.close()
                try? remove(temporary)
            }
            try Self.checkACL(file, created: true)
            try output.write(contentsOf: bytes)
            try output.synchronize()
            guard renameatx_np(fd, temporary, fd, name, replace ? 0 : UInt32(RENAME_EXCL)) == 0 else {
                throw browserPOSIXError()
            }
        }

        func remove(_ name: String, directory: Bool = false) throws {
            guard unlinkat(fd, name, directory ? AT_REMOVEDIR : 0) == 0 else { throw browserPOSIXError() }
        }
    }
}
