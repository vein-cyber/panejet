import Foundation
import Darwin

/// Retain the directory opened for this listing or destination. Relative
/// operations cannot be redirected by replacing a path component after validation.
final class LocalBrowserDirectory: Sendable {
    let path: String
    private let descriptor: Int32

    init(_ url: URL) throws {
        guard BrowserPath.isLocalURL(url) else { throw FileBrowserError.notRegularFile }
        path = url.resolvingSymlinksInPath().path
        descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw browserPOSIXError() }
    }

    deinit { close(descriptor) }

    func verifyPath(_ listedParent: String? = nil) throws {
        var opened = stat()
        var current = stat()
        // Listings may spell the same directory through an alias such as /var.
        // For mutations on the canonical path, reject a replaced final link.
        let flags = listedParent == nil ? AT_SYMLINK_NOFOLLOW : 0
        guard fstat(descriptor, &opened) == 0, fstatat(AT_FDCWD, listedParent ?? path, &current, flags) == 0,
              opened.st_dev == current.st_dev, opened.st_ino == current.st_ino else {
            throw FileBrowserError.changedLocation
        }
    }

    struct Identity: Hashable, Sendable {
        let device: dev_t
        let inode: ino_t
        let kind: mode_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            kind = info.st_mode & S_IFMT
        }
    }

    func identity(of name: String) throws -> Identity {
        try BrowserPath.validateName(name)
        try verifyPath()
        return try Self.identity(at: descriptor, name)
    }

    private static func identity(at directory: Int32, _ name: String) throws -> Identity {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw browserPOSIXError() }
        return Identity(info)
    }

    func openFile(_ name: String, matching expected: Identity) throws -> FileHandle {
        try BrowserPath.validateName(name)
        try verifyPath()
        let handle = try regularFile(at: descriptor, name)
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0, Identity(info) == expected else {
            try? handle.close()
            throw FileBrowserError.changedLocation
        }
        return handle
    }

    /// Move to a private directory on the same volume before checking which
    /// item was actually moved. A concurrent replacement never goes to Trash.
    func trash(
        _ name: String, matching expected: Identity,
        moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws {
        guard try identity(of: name) == expected else { throw FileBrowserError.changedLocation }
        try Task.checkCancellation()
        let staging = ".ghosttycn-trash-" + UUID().uuidString
        guard mkdirat(descriptor, staging, 0o700) == 0 else { throw browserPOSIXError() }
        defer { _ = unlinkat(descriptor, staging, AT_REMOVEDIR) }
        let stagingFD = openat(descriptor, staging, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stagingFD >= 0 else { throw browserPOSIXError() }
        defer { close(stagingFD) }
        guard renameatx_np(descriptor, name, stagingFD, name, UInt32(RENAME_EXCL)) == 0 else {
            throw browserPOSIXError()
        }
        let stagedURL = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(staging, isDirectory: true).appendingPathComponent(name)
        do {
            guard try Self.identity(at: stagingFD, name) == expected,
                  try Self.identity(at: AT_FDCWD, stagedURL.path) == expected else {
                throw FileBrowserError.changedLocation
            }
            try verifyPath()
            try Task.checkCancellation()
            try moveToTrash(stagedURL)
        } catch {
            guard renameatx_np(stagingFD, name, descriptor, name, UInt32(RENAME_EXCL)) == 0 else {
                throw FileBrowserError.trashRestoreFailed(staging + "/" + name)
            }
            throw error
        }
    }

    func makeFolder(_ name: String) throws {
        try BrowserPath.validateName(name)
        try verifyPath()
        try Task.checkCancellation()
        guard mkdirat(descriptor, name, 0o777) == 0 else { throw browserPOSIXError() }
    }

    func rename(_ name: String, to newName: String) throws {
        try BrowserPath.validateName(newName)
        try verifyPath()
        try Task.checkCancellation()
        try moveExclusively(name, to: newName)
    }

    func writeFile(_ name: String, write: (FileHandle) throws -> Void) throws {
        try BrowserPath.validateName(name)
        try verifyPath()
        try Task.checkCancellation()
        let temporary = ".ghosttycn-transfer-" + UUID().uuidString
        let fd = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw browserPOSIXError() }
        defer { _ = unlinkat(descriptor, temporary, 0) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        try write(output)
        try output.synchronize()
        try output.close()
        try verifyPath()
        try Task.checkCancellation()
        try moveExclusively(temporary, to: name)
    }

    private func moveExclusively(_ name: String, to destination: String) throws {
        guard renameatx_np(descriptor, name, descriptor, destination, UInt32(RENAME_EXCL)) == 0 else {
            throw browserPOSIXError()
        }
    }
}

/// A copy-on-write clone lets URL-based receivers read a stable file at their
/// own pace. If cloning is unavailable the browser uses a file promise.
struct LocalDragSnapshot {
    private static let prefix = "panejet-file-drag-"
    private static let lifetime: TimeInterval = 3_600
    private static let cleanExpired: Void = {
        DispatchQueue.global(qos: .utility).async {
            let root = FileManager.default.temporaryDirectory
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.creationDateKey, .isDirectoryKey], options: [.skipsHiddenFiles]
            ) else { return }
            for entry in entries {
                let name = entry.lastPathComponent
                guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                      let properties = try? entry.resourceValues(forKeys: [.creationDateKey, .isDirectoryKey]),
                      properties.isDirectory == true,
                      let created = properties.creationDate, Date().timeIntervalSince(created) > lifetime else { continue }
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }()
    private let directory: URL
    let url: URL

    init(file: FileHandle, name: String) throws {
        try BrowserPath.validateName(name)
        _ = Self.cleanExpired
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if descriptor >= 0 {
            defer { close(descriptor) }
            if fclonefileat(file.fileDescriptor, descriptor, name, UInt32(CLONE_NOOWNERCOPY)) == 0 {
                self.directory = directory
                url = directory.appendingPathComponent(name)
                return
            }
        }
        let failure = browserPOSIXError()
        try? FileManager.default.removeItem(at: directory)
        throw failure
    }

    func finish(retainForReceiver: Bool) {
        let directory = directory
        if retainForReceiver {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.lifetime) {
                try? FileManager.default.removeItem(at: directory)
            }
        } else {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

func browserPOSIXError() -> Error {
    if errno == EEXIST { return FileBrowserError.nameConflict }
    return POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}
