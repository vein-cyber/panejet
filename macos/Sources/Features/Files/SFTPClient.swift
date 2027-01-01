import Foundation

/// Requests and transfers are serialized on this actor. A cancel ends only this
/// browser's SSH process, not the terminal or a user's shared SSH control master.
actor SFTPClient {
    nonisolated let transport: SFTPTransport
    nonisolated let editConnectionID: UUID?
    private var sequence: UInt32 = 0
    private var extensions: [String: String] = [:]

    init(connection: SSHFileConnection) throws {
        let mux = connection.managedSFTPArguments()
        transport = try SFTPTransport(arguments: mux ?? connection.arguments())
        editConnectionID = mux != nil && connection.allowsRemoteEditing ? UUID() : nil
    }

    init(transport: SFTPTransport, editConnectionID: UUID? = nil) {
        self.transport = transport
        self.editConnectionID = editConnectionID
    }

    nonisolated func cancel() { transport.cancel() }

    func start() throws -> String {
        var packet = SFTPPacket(data: Data([1]))
        packet.put(3)
        try send(packet)
        var response = try receive()
        guard response.data.first == 2 else { throw FileBrowserError.protocolError }
        response.offset = 1
        guard try response.uint32() == 3 else { throw FileBrowserError.protocolError }
        extensions.removeAll()
        while response.offset < response.data.count {
            let name = try response.string()
            let value = try response.bytes()
            if ["hardlink@openssh.com", "fsync@openssh.com", "posix-rename@openssh.com"].contains(name) {
                guard extensions[name] == nil else { throw FileBrowserError.protocolError }
                extensions[name] = String(bytes: value, encoding: .utf8) ?? ""
            }
        }
        return try realpath(".")
    }

    func realpath(_ path: String) throws -> String {
        var response = try request(16) { $0.putString(path) }
        try expect(104, response: &response)
        guard try response.uint32() == 1 else { throw FileBrowserError.protocolError }
        let path = try response.string()
        guard BrowserPath.isAbsoluteNormalized(path) else { throw FileBrowserError.protocolError }
        return path
    }

    @discardableResult
    func verifyDirectory(_ path: String, expected: BrowserFile? = nil) throws -> BrowserFile {
        guard BrowserPath.isAbsoluteNormalized(path), try realpath(path).utf8.elementsEqual(path.utf8),
              let current = try attributes(path), current.kind == .directory,
              expected == nil || expected == current else {
            throw FileBrowserError.changedLocation
        }
        return current
    }

    func listing(_ path: String) throws -> (directory: BrowserFile, entries: [BrowserFile]) {
        let directory = try verifyDirectory(path)
        let entries = try list(path)
        try verifyDirectory(path, expected: directory)
        return (directory, entries)
    }

    func verifyEntry(_ entry: BrowserFile) throws {
        guard let actual = try attributes(entry.path), sameEntry(entry, actual) else {
            throw FileBrowserError.changedLocation
        }
    }

    func verifyTerminalSource(_ entry: BrowserFile, directory: BrowserFile?) throws {
        try verifyDirectory(BrowserPath.parent(entry.path), expected: directory)
        try verifyEntry(entry)
    }

    private func sameEntry(_ expected: BrowserFile, _ actual: BrowserFile) -> Bool {
        expected.kind == actual.kind && (actual.kind != .file || expected.size == actual.size) &&
            (expected.modificationTime == nil || expected.modificationTime == actual.modificationTime)
    }

    private func attributes(_ path: String) throws -> BrowserFile? {
        var response = try request(7) { $0.putString(path) }
        if response.data.first == 101 {
            var code = response
            if try code.uint32() == 2 { return nil } // SSH_FX_NO_SUCH_FILE
        }
        try expect(105, response: &response)
        return try response.attributes(path: path, name: (path as NSString).lastPathComponent)
    }

    /// REALPATH follows relative/absolute link chains on the server, never on the local Mac.
    func resolve(_ path: String) throws -> BrowserFile {
        let canonical = try realpath(path)
        guard canonical.hasPrefix("/") else { throw FileBrowserError.protocolError }
        var response = try request(7) { $0.putString(canonical) } // LSTAT the resolved target
        try expect(105, response: &response)
        return try response.attributes(path: canonical, name: (canonical as NSString).lastPathComponent)
    }

    func list(_ path: String) throws -> [BrowserFile] {
        let directory = try handle(11) { $0.putString(path) }
        defer { try? close(directory) }
        var entries: [BrowserFile] = []
        while true {
            var response = try request(12) { $0.putBytes(directory) }
            if try isEOF(&response) { break }
            try expect(104, response: &response)
            let count = try response.uint32()
            guard count <= 100_000, entries.count + Int(count) <= 100_000 else {
                throw FileBrowserError.tooManyFiles
            }
            for _ in 0..<count {
                let name = try response.string()
                _ = try response.string() // longname is display-only and deliberately ignored
                let entry = try response.attributes(path: BrowserPath.join(path, name), name: name)
                if name == "." || name == ".." { continue }
                // The server must not supply paths outside the requested directory.
                guard !name.isEmpty, !name.contains("/"), !name.contains("\0") else { throw FileBrowserError.protocolError }
                entries.append(entry)
            }
            guard count > 0 else { throw FileBrowserError.protocolError }
        }
        return BrowserFile.sorted(entries)
    }

    func preview(_ path: String) throws -> Data {
        let file = try openRegular(path)
        defer { try? close(file) }
        var result = Data()
        while result.count < 262_144 {
            guard let data = try read(file, offset: UInt64(result.count), count: 32_768) else { break }
            result.append(data)
        }
        return result
    }

    func makeDirectory(_ path: String) throws {
        try status(request(14) { $0.putString(path); $0.put(0) })
    }

    func rename(_ path: String, to destination: String) throws {
        try status(request(18) { $0.putString(path); $0.putString(destination) })
    }

    /// Directories must be empty. Never recursively delete or follow symlinks.
    func remove(_ file: BrowserFile) throws {
        try status(request(file.isDirectory ? 15 : 13) { $0.putString(file.path) })
    }

    func download(
        _ path: String, to destination: URL, followsLinks: Bool = true, progress: @Sendable (UInt64) -> Void
    ) throws {
        let directory = try LocalBrowserDirectory(destination.deletingLastPathComponent())
        try download(path, to: directory, named: destination.lastPathComponent, followsLinks: followsLinks, progress: progress)
    }

    func download(
        _ path: String, to directory: LocalBrowserDirectory, named name: String,
        followsLinks: Bool, progress: @Sendable (UInt64) -> Void
    ) throws {
        try Task.checkCancellation()
        let file = try openRegular(path, followsLinks: followsLinks)
        defer { try? close(file) }
        try directory.writeFile(name) { output in
            var offset: UInt64 = 0
            while let data = try read(file, offset: offset, count: 32_768) {
                try Task.checkCancellation()
                try output.write(contentsOf: data)
                offset += UInt64(data.count)
                progress(offset)
            }
        }
    }

    func upload(_ source: URL, to directory: String, progress: @Sendable (UInt64) -> Void) throws {
        guard BrowserPath.isLocalURL(source) else { throw FileBrowserError.transferType }
        let input = try regularFile(source.path)
        try upload(input, named: source.lastPathComponent, to: directory, progress: progress)
    }

    func upload(
        _ input: FileHandle, named name: String, to directory: String, expectedDirectory: BrowserFile? = nil,
        progress: @Sendable (UInt64) -> Void
    ) throws {
        defer { try? input.close() }
        try createFile(name, in: directory, expectedDirectory: expectedDirectory) { file in
            var offset: UInt64 = 0
            while let data = try input.read(upToCount: 32_768), !data.isEmpty {
                try Task.checkCancellation()
                try status(request(6) { $0.putBytes(file); $0.put64(offset); $0.putBytes(data) })
                offset += UInt64(data.count)
                progress(offset)
            }
        }
    }

    func makeFile(_ name: String, in directory: String, expectedDirectory: BrowserFile? = nil) throws {
        try createFile(name, in: directory, expectedDirectory: expectedDirectory) { _ in }
    }

    private func createFile(
        _ name: String, in directory: String, expectedDirectory: BrowserFile?, write: (Data) throws -> Void
    ) throws {
        try BrowserPath.validateName(name)
        let beforeOpen = try verifyDirectory(directory, expected: expectedDirectory)
        guard beforeOpen.modificationTime != nil else { throw FileBrowserError.changedLocation }
        try Task.checkCancellation()
        let temporary = BrowserPath.join(directory, ".ghosttycn-upload-" + UUID().uuidString)
        let destination = BrowserPath.join(directory, name)
        guard try attributes(destination) == nil else { throw FileBrowserError.nameConflict }
        try verifyDirectory(directory, expected: beforeOpen)
        let file: Data
        do {
            file = try handle(3) {
                $0.putString(temporary)
                $0.put(2 | 8 | 32) // WRITE | CREAT | EXCL
                $0.put(4) // permissions
                $0.put(0o600)
            }
        } catch FileBrowserError.server(let message) {
            throw FileBrowserError.server(message)
        } catch {
            throw FileBrowserError.uploadCleanupFailed // OPEN may have reached the server.
        }

        var stagingDirectory: BrowserFile?
        var closedAttributes: BrowserFile?
        do {
            // Creating the exclusive file changes directory metadata. Bind the
            // new state while we can still compare the path to the open handle.
            let afterOpen = try verifyDirectory(directory)
            guard beforeOpen.ownership == afterOpen.ownership, beforeOpen.permissions == afterOpen.permissions else {
                throw FileBrowserError.changedLocation
            }
            try verifyStaging(temporary, expected: handleAttributes(file, at: temporary))
            stagingDirectory = afterOpen
            try write(file)
            let written = try handleAttributes(file, at: temporary)
            try verifyStaging(temporary, expected: written)
            try close(file)
            closedAttributes = written
            try verifyDirectory(directory, expected: afterOpen)
            try verifyStaging(temporary, expected: written)
            try Task.checkCancellation()
            // v3 has no directory identity or relative directory-handle rename.
            // These checks reject observable changes. RENAME remains exclusive.
            do { try rename(temporary, to: destination) } catch FileBrowserError.server(let message) {
                if try attributes(destination) != nil { throw FileBrowserError.nameConflict }
                throw FileBrowserError.server(message)
            }
        } catch {
            defer { if closedAttributes == nil { try? close(file) } }
            do {
                guard let stagingDirectory else { throw FileBrowserError.changedLocation }
                let expected = try closedAttributes ?? handleAttributes(file, at: temporary)
                try verifyDirectory(directory, expected: stagingDirectory)
                try verifyStaging(temporary, expected: expected)
                try status(request(13) { $0.putString(temporary) })
            } catch {
                throw FileBrowserError.uploadCleanupFailed
            }
            throw error
        }
    }

    func editSource(_ path: String) throws -> (version: RemoteEditVersion, bytes: Data) {
        let parent = BrowserPath.parent(path)
        let directory = try verifyDirectory(parent)
        guard try realpath(path).utf8.elementsEqual(path.utf8),
              let entry = try attributes(path), RemoteEditContent.accepts(entry) else {
            throw RemoteEditError.unsupportedFile
        }
        let bytes = try readEditFile(entry)
        try verifyDirectory(parent, expected: directory)
        try RemoteEditContent.validate(bytes)
        return (RemoteEditVersion(entry: entry, directory: directory, bytes: bytes), bytes)
    }

    func checkOverwrite(_ edit: RemoteEditRecord) throws {
        guard edit.connectionID == editConnectionID, editConnectionID != nil else { throw RemoteEditError.connection }
        guard !edit.path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              extensions["posix-rename@openssh.com"] == "1", extensions["fsync@openssh.com"] == "1",
              let mode = edit.version.permissions, mode & 0o7022 == 0, mode & 0o600 == 0o600,
              edit.version.ownership == edit.version.directoryOwnership,
              edit.version.hasExtendedAttributes != true else {
            throw RemoteEditError.overwriteUnavailable
        }
        try verifyEditDirectory(BrowserPath.parent(edit.path), version: edit.version)
        try verifyEditSource(edit)
    }

    /// Save-as keeps the original exclusive hard-link publication. Overwrite
    /// requires an explicitly confirmed attempt and a separate checked path.
    func publishEdit(_ edit: RemoteEditRecord, bytes: Data, attempt: RemoteEditAttempt) throws -> Bool {
        guard attempt.replacesOriginal != true else { throw RemoteEditError.overwriteUnavailable }
        return try sendEdit(edit, bytes: bytes, attempt: attempt).cleaned
    }

    func overwriteEdit(_ edit: RemoteEditRecord, bytes: Data, attempt: RemoteEditAttempt) throws -> RemoteEditVersion {
        guard attempt.replacesOriginal == true, edit.attempt == attempt else {
            throw RemoteEditError.overwriteUnavailable
        }
        return try sendEdit(edit, bytes: bytes, attempt: attempt).version
    }

    private func sendEdit(
        _ edit: RemoteEditRecord, bytes: Data, attempt: RemoteEditAttempt
    ) throws -> (cleaned: Bool, version: RemoteEditVersion) {
        guard edit.connectionID == editConnectionID, editConnectionID != nil else {
            throw RemoteEditError.connection
        }
        let overwrite = attempt.replacesOriginal == true
        if overwrite {
            try checkOverwrite(edit)
        } else if extensions["hardlink@openssh.com"] != "1" {
            throw RemoteEditError.directory
        }
        let expectedMode = overwrite ? edit.version.permissions ?? 0 : 0o100600
        let parent = BrowserPath.parent(edit.path)
        let directory = try verifyEditDirectory(parent, version: edit.version)
        if !overwrite { try verifyEditSource(edit) }
        try BrowserPath.validateName(attempt.name)
        try RemoteEditContent.validate(bytes)
        guard (overwrite ? attempt.name.utf8.elementsEqual(edit.originalName.utf8) : attempt.name != edit.originalName),
              attempt.digest == RemoteEditContent.digest(bytes) else {
            throw RemoteEditError.unstableCopy
        }
        let destination = overwrite ? edit.path : BrowserPath.join(parent, attempt.name)
        let staging = BrowserPath.join(parent, attempt.stagingName)
        if !overwrite, try attributes(destination) != nil { throw FileBrowserError.nameConflict }
        try verifyDirectory(parent, expected: directory)
        try Task.checkCancellation()

        let file: Data
        do {
            file = try handle(3) {
                $0.putString(staging)
                $0.put(1 | 2 | 8 | 32) // READ | WRITE | CREAT | EXCL
                $0.put(4)
                $0.put(0o600)
            }
        } catch FileBrowserError.server(let message) {
            // Only an SFTP status response establishes that staging OPEN was refused.
            throw FileBrowserError.server(message)
        } catch {
            throw RemoteEditError.unconfirmed
        }

        var closed = false
        var stagingDirectory: BrowserFile?
        var committableStage: BrowserFile?
        var commitSent = false
        defer { if !closed { try? close(file) } }
        do {
            let created = try verifyEditDirectory(parent, version: edit.version)
            let initial = try handleAttributes(file, at: staging)
            try verifyStaging(staging, expected: initial)
            guard initial.permissions == 0o100600, initial.ownership == created.ownership, initial.size == 0 else {
                throw RemoteEditError.unconfirmed
            }
            stagingDirectory = created
            for offset in stride(from: 0, to: bytes.count, by: 32_768) {
                try Task.checkCancellation()
                let chunk = bytes.subdata(in: offset..<min(offset + 32_768, bytes.count))
                try status(request(6) { $0.putBytes(file); $0.put64(UInt64(offset)); $0.putBytes(chunk) })
            }
            if expectedMode != 0o100600 {
                try status(request(10) {
                    $0.putBytes(file)
                    $0.put(4) // SSH_FILEXFER_ATTR_PERMISSIONS
                    $0.put(expectedMode & 0o777)
                })
            }
            let staged = try handleAttributes(file, at: staging)
            guard staged.permissions == expectedMode, staged.ownership == created.ownership,
                  !staged.hasExtendedAttributes, staged.size == bytes.count, try readEditBytes(file) == bytes else {
                throw RemoteEditError.directory
            }
            if extensions["fsync@openssh.com"] == "1" {
                try status(request(200) { $0.putString("fsync@openssh.com"); $0.putBytes(file) })
            }
            committableStage = staged
            try close(file)
            closed = true
            try verifyDirectory(parent, expected: created)
            try verifyStaging(staging, expected: staged)
            if !overwrite, try attributes(destination) != nil { throw FileBrowserError.nameConflict }
            try verifyEditSource(edit)
            try Task.checkCancellation()
            commitSent = true
            do {
                // POSIX rename is atomic at the directory-entry level. It
                // still has no compare-and-swap against the version above.
                try status(request(200) {
                    $0.putString(overwrite ? "posix-rename@openssh.com" : "hardlink@openssh.com")
                    $0.putString(staging)
                    $0.putString(destination)
                })
            } catch FileBrowserError.server(let message) {
                // A status response establishes that publication failed.
                commitSent = false
                if !overwrite, try attributes(destination) != nil { throw FileBrowserError.nameConflict }
                throw FileBrowserError.server(message)
            }
            let after = try verifyEditDirectory(parent, version: edit.version)
            guard let saved = try attributes(destination), saved.kind == .file,
                  saved.ownership == staged.ownership, saved.permissions == staged.permissions,
                  try readEditFile(saved) == bytes else { throw RemoteEditError.unconfirmed }
            let version = RemoteEditVersion(entry: saved, directory: after, bytes: bytes)
            if overwrite { return (true, version) }
            // A confirmed destination remains valid if removing its staging link fails.
            do {
                try verifyDirectory(parent, expected: after)
                try verifyStaging(staging, expected: staged)
                try status(request(13) { $0.putString(staging) })
                return (true, version)
            } catch { return (false, version) }
        } catch {
            if commitSent { throw RemoteEditError.unconfirmed }
            do {
                guard let stagingDirectory else { throw RemoteEditError.unconfirmed }
                try verifyDirectory(parent, expected: stagingDirectory)
                if !closed {
                    try verifyStaging(staging, expected: handleAttributes(file, at: staging))
                } else {
                    guard let staged = committableStage,
                          try attributes(staging) == staged,
                          try readEditFile(staged) == bytes else { throw RemoteEditError.unconfirmed }
                }
                try status(request(13) { $0.putString(staging) })
            } catch { throw RemoteEditError.unconfirmed }
            throw error
        }
    }

    func confirmOverwrite(_ edit: RemoteEditRecord, attempt: RemoteEditAttempt) throws -> RemoteEditVersion? {
        guard attempt.replacesOriginal == true, edit.connectionID == editConnectionID, editConnectionID != nil,
              attempt.name.utf8.elementsEqual(edit.originalName.utf8) else { throw RemoteEditError.connection }
        try verifyEditDirectory(BrowserPath.parent(edit.path), version: edit.version)
        let result = try editSource(edit.path)
        let version = result.version
        guard version.digest == attempt.digest, version.ownership == edit.version.ownership,
              version.permissions == edit.version.permissions,
              version.directoryOwnership == edit.version.directoryOwnership,
              version.directoryPermissions == edit.version.directoryPermissions,
              try attributes(BrowserPath.join(BrowserPath.parent(edit.path), attempt.stagingName)) == nil else { return nil }
        return version
    }

    func confirmEditResult(_ edit: RemoteEditRecord, attempt: RemoteEditAttempt) throws -> Bool {
        guard edit.connectionID == editConnectionID, editConnectionID != nil else {
            throw RemoteEditError.connection
        }
        try BrowserPath.validateName(attempt.name)
        let parent = BrowserPath.parent(edit.path)
        let directory = try verifyEditDirectory(parent, version: edit.version)
        let path = BrowserPath.join(parent, attempt.name)
        guard let file = try attributes(path), file.kind == .file, file.ownership == directory.ownership,
              file.permissions == 0o100600, file.modificationTime != nil else { return false }
        let bytes = try readEditFile(file)
        try verifyDirectory(parent, expected: directory)
        return RemoteEditContent.digest(bytes) == attempt.digest
    }

    private func verifyEditDirectory(_ path: String, version: RemoteEditVersion) throws -> BrowserFile {
        let directory = try verifyDirectory(path)
        guard let owner = directory.ownership, owner == version.directoryOwnership,
              directory.permissions == version.directoryPermissions, directory.permissions == 0o040700,
              directory.modificationTime != nil else {
            throw RemoteEditError.directory
        }
        var ancestor = path
        while true {
            guard let info = try attributes(ancestor), info.kind == .directory,
                  let mode = info.permissions, mode & 0o7022 == 0, let identity = info.ownership,
                  identity >> 32 == 0 || identity >> 32 == owner >> 32 else {
                throw RemoteEditError.directory
            }
            if ancestor == "/" { return directory }
            ancestor = BrowserPath.parent(ancestor)
        }
    }

    private func verifyEditSource(_ edit: RemoteEditRecord) throws {
        do {
            let current = try editSource(edit.path)
            guard current.version == edit.version else { throw RemoteEditError.remoteChanged }
        } catch RemoteEditError.unsupportedFile {
            throw RemoteEditError.remoteChanged
        }
    }

    private func readEditFile(_ entry: BrowserFile) throws -> Data {
        let file = try openRegular(entry.path, followsLinks: false)
        defer { try? close(file) }
        guard try handleAttributes(file, at: entry.path) == entry else { throw RemoteEditError.remoteChanged }
        let bytes = try readEditBytes(file)
        guard bytes.count == entry.size, try handleAttributes(file, at: entry.path) == entry,
              try attributes(entry.path) == entry, try realpath(entry.path).utf8.elementsEqual(entry.path.utf8) else {
            throw RemoteEditError.remoteChanged
        }
        return bytes
    }

    private func readEditBytes(_ file: Data) throws -> Data {
        var bytes = Data()
        while let chunk = try read(file, offset: UInt64(bytes.count), count: 32_768) {
            try Task.checkCancellation()
            guard bytes.count + chunk.count <= RemoteEditContent.limit else { throw RemoteEditError.unsupportedFile }
            bytes.append(chunk)
        }
        return bytes
    }

    private func handleAttributes(_ file: Data, at path: String) throws -> BrowserFile {
        var response = try request(8) { $0.putBytes(file) }
        try expect(105, response: &response)
        return try response.attributes(path: path, name: (path as NSString).lastPathComponent)
    }

    private func verifyStaging(_ path: String, expected: BrowserFile) throws {
        guard expected.kind == .file, try attributes(path) == expected else {
            throw FileBrowserError.changedLocation
        }
    }

    private func openRegular(_ path: String, followsLinks: Bool = true) throws -> Data {
        let target: BrowserFile
        if followsLinks {
            target = try resolve(path)
        } else {
            try verifyDirectory(BrowserPath.parent(path))
            guard try realpath(path) == path, let entry = try attributes(path) else {
                throw FileBrowserError.transferType
            }
            target = entry
        }
        guard target.kind == .file else { throw FileBrowserError.notRegularFile }
        let file = try handle(3) { $0.putString(target.path); $0.put(1); $0.put(0) }
        do {
            var attributes = try request(8) { $0.putBytes(file) }
            try expect(105, response: &attributes)
            let opened = try attributes.attributes(path: path, name: "")
            guard opened.kind == .file else { throw FileBrowserError.notRegularFile }
            if !followsLinks {
                guard sameEntry(target, opened), try realpath(path) == path else {
                    throw FileBrowserError.changedLocation
                }
            }
            return file
        } catch {
            try? close(file)
            throw error
        }
    }

    private func read(_ handle: Data, offset: UInt64, count: UInt32) throws -> Data? {
        var response = try request(5) { $0.putBytes(handle); $0.put64(offset); $0.put(count) }
        if try isEOF(&response) { return nil }
        try expect(103, response: &response)
        let data = try response.bytes()
        guard !data.isEmpty, data.count <= count else { throw FileBrowserError.protocolError }
        return data
    }

    private func close(_ handle: Data) throws { try status(request(4) { $0.putBytes(handle) }) }

    private func handle(_ type: UInt8, payload: (inout SFTPPacket) -> Void) throws -> Data {
        var response = try request(type, payload: payload)
        try expect(102, response: &response)
        return try response.bytes()
    }

    private func request(_ type: UInt8, payload: (inout SFTPPacket) -> Void) throws -> SFTPPacket {
        sequence &+= 1
        var packet = SFTPPacket(data: Data([type]))
        packet.put(sequence)
        payload(&packet)
        try send(packet)
        var response = try receive()
        response.offset = 1
        guard try response.uint32() == sequence else { throw FileBrowserError.protocolError }
        return response
    }

    private func send(_ packet: SFTPPacket) throws {
        var frame = SFTPPacket()
        frame.putBytes(packet.data)
        try transport.write(frame.data)
    }

    private func receive() throws -> SFTPPacket {
        var length = SFTPPacket(data: try transport.read(4))
        let size = Int(try length.uint32())
        guard size > 0, size <= 1_048_576 else {
            cancel()
            throw FileBrowserError.protocolError
        }
        return SFTPPacket(data: try transport.read(size))
    }

    private func status(_ response: SFTPPacket) throws {
        var response = response
        guard response.data.first == 101 else { throw FileBrowserError.protocolError }
        let code = try response.uint32()
        let message = try response.string()
        if code != 0 { throw FileBrowserError.server(message) }
    }

    private func expect(_ type: UInt8, response: inout SFTPPacket) throws {
        if response.data.first == 101 { try status(response) }
        guard response.data.first == type else { throw FileBrowserError.protocolError }
    }

    private func isEOF(_ response: inout SFTPPacket) throws -> Bool {
        guard response.data.first == 101 else { return false }
        var copy = response
        return try copy.uint32() == 1
    }
}
