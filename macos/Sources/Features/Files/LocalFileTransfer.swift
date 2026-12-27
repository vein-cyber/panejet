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

    struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
    }

    func identity(of name: String) throws -> Identity {
        try BrowserPath.validateName(name)
        try verifyPath()
        var info = stat()
        guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw browserPOSIXError() }
        return Identity(device: info.st_dev, inode: info.st_ino)
    }

    func openFile(_ name: String) throws -> FileHandle {
        try BrowserPath.validateName(name)
        try verifyPath()
        return try regularFile(at: descriptor, name)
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

func browserPOSIXError() -> Error {
    if errno == EEXIST { return FileBrowserError.nameConflict }
    return POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}
