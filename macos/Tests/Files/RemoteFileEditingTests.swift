import Darwin
import Foundation
import Testing
@testable import Ghostty

struct RemoteFileEditingTests {
    private struct Fixture {
        let directory: URL
        let remote: URL
        let work: URL
        let client: SFTPClient
        let store: RemoteEditStore
        let source: URL

        init(deny: String? = nil) throws {
            let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
            directory = home.appendingPathComponent(".panejet-edit-test-" + UUID().uuidString)
            remote = directory.appendingPathComponent("remote")
            work = directory.appendingPathComponent("store")
            source = remote.appendingPathComponent("计划 ' 01.txt")
            let mode: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true, attributes: mode)
            try FileManager.default.setAttributes(mode, ofItemAtPath: directory.path)
            try Data("first".utf8).write(to: source)
            var arguments = ["-d", remote.path]
            if let deny { arguments += ["-P", deny] }
            let transport = try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: arguments)
            client = SFTPClient(transport: transport, editConnectionID: UUID())
            store = RemoteEditStore(location: work)
        }

        func stop() {
            client.cancel()
            try? FileManager.default.removeItem(at: directory)
        }

        func open() async throws -> RemoteEditRecord {
            _ = try await client.start()
            let baseline = try await client.editSource(source.path)
            let connection = try #require(client.editConnectionID)
            return try await store.create(host: "loopback", path: source.path, connectionID: connection,
                                          surfaceID: UUID(), version: baseline.version, bytes: baseline.bytes)
        }

        func attempt(_ name: String, _ bytes: Data) -> RemoteEditAttempt {
            RemoteEditAttempt(name: name, token: UUID(), digest: RemoteEditContent.digest(bytes))
        }

        func noRemoteTemporaryFile() throws -> Bool {
            try FileManager.default.contentsOfDirectory(atPath: remote.path).allSatisfy { !$0.hasPrefix(".panejet-edit-") }
        }
    }

    @Test func stableCopySurvivesRestartAndOnlyFrozenBytesAreSent() async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        var edit = try await fixture.open()
        let url = try await fixture.store.editorURL(edit.id)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
        #expect(try await fixture.store.copies().first?.dirty == false)

        let first = Data("written in place".utf8)
        try first.write(to: url)
        let snapshot = try await fixture.store.snapshot(edit.id)
        #expect(snapshot == first)
        let second = Data("原子保存".utf8)
        try second.write(to: url, options: .atomic)
        let pending = fixture.attempt("新副本 ' 02.txt", snapshot)
        edit.attempt = pending
        try await fixture.store.update(edit)
        #expect(try await fixture.client.publishEdit(edit, bytes: snapshot, attempt: pending))
        #expect(try await fixture.client.confirmEditResult(edit, attempt: pending))
        let reopened = RemoteEditStore(location: fixture.work)
        #expect(try await reopened.copies().first?.record.attempt == pending)
        edit.attempt = nil
        edit.returnedDigest = pending.digest
        try await fixture.store.update(edit)
        #expect(try await reopened.copies().first?.dirty == true)
        #expect(try await reopened.snapshot(edit.id) == second)
        #expect(try Data(contentsOf: fixture.source) == Data("first".utf8))
        #expect(try Data(contentsOf: fixture.remote.appendingPathComponent(pending.name)) == first)
        #expect(try fixture.noRemoteTemporaryFile())

        let output = fixture.directory.appendingPathComponent("saved locally.txt")
        #expect(try await reopened.export(edit.id, to: output) == RemoteEditContent.digest(second))
        #expect(try Data(contentsOf: output) == second)
        await #expect(throws: FileBrowserError.nameConflict) { try await reopened.export(edit.id, to: output) }
    }

    enum Mutation: CaseIterable { case sameStamp, link, permissions, parentPermissions, destination }

    @Test(arguments: Mutation.allCases)
    func refusesChangedSourceOrDestination(_ mutation: Mutation) async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let edit = try await fixture.open()
        let bytes = Data("edited".utf8)
        let attempt = fixture.attempt("new file.txt", bytes)
        let destination = fixture.remote.appendingPathComponent(attempt.name)
        switch mutation {
        case .sameStamp:
            let previous = try #require(FileManager.default.attributesOfItem(atPath: fixture.source.path)[.modificationDate] as? Date)
            try Data("other".utf8).write(to: fixture.source)
            try FileManager.default.setAttributes([.modificationDate: previous], ofItemAtPath: fixture.source.path)
        case .link:
            try FileManager.default.moveItem(at: fixture.source, to: fixture.remote.appendingPathComponent("other.txt"))
            try FileManager.default.createSymbolicLink(atPath: fixture.source.path, withDestinationPath: "other.txt")
        case .permissions:
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: fixture.source.path)
        case .parentPermissions:
            try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: fixture.remote.path)
        case .destination:
            try Data("incumbent".utf8).write(to: destination)
        }
        await #expect(throws: (any Error).self) {
            try await fixture.client.publishEdit(edit, bytes: bytes, attempt: attempt)
        }
        if mutation == .destination {
            #expect(try Data(contentsOf: destination) == Data("incumbent".utf8))
        } else {
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
        #expect(try fixture.noRemoteTemporaryFile())
    }

    @Test func deniedPublishCleansStagingAndNewChannelCannotReturn() async throws {
        let fixture = try Fixture(deny: "hardlink")
        defer { fixture.stop() }
        let edit = try await fixture.open()
        let bytes = Data("edited".utf8)
        let attempt = fixture.attempt("new.txt", bytes)
        await #expect(throws: (any Error).self) {
            try await fixture.client.publishEdit(edit, bytes: bytes, attempt: attempt)
        }
        #expect(try fixture.noRemoteTemporaryFile())
        #expect(!FileManager.default.fileExists(atPath: fixture.remote.appendingPathComponent(attempt.name).path))

        let transport = try SFTPTransport(executable: "/usr/libexec/sftp-server", arguments: ["-d", fixture.remote.path])
        let next = SFTPClient(transport: transport, editConnectionID: UUID())
        defer { next.cancel() }
        _ = try await next.start()
        await #expect(throws: RemoteEditError.connection) {
            try await next.publishEdit(edit, bytes: bytes, attempt: attempt)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PANEJET_SSH_EDIT_FIXTURE"] != nil))
    func authenticatedOpenSSHChannelDoesNotRedialOrOverwrite() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["PANEJET_SSH_EDIT_FIXTURE"])
        let json = try Data(contentsOf: URL(fileURLWithPath: path))
        let fixture = try #require(JSONSerialization.jsonObject(with: json) as? [String: String])
        let config = try #require(fixture["config"])
        let directory = try #require(fixture["directory"])
        let source = BrowserPath.join(directory, "remote-edit.txt")
        var connection = SSHFileConnection(host: "fixture-edit", configFile: config)
        let launch = try #require(SSHLaunch())
        let session = SSHSession(connection: connection, directory: directory)
        let command = try session.arguments(launch: launch)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        let deadline = ContinuousClock.now + .seconds(8)
        while !launch.checkedHost, process.isRunning, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(launch.authenticated)
        #expect(launch.checkedHost)
        connection.controlPath = launch.socket
        connection.allowsRemoteEditing = launch.checkedHost

        let client = try SFTPClient(connection: connection)
        defer { client.cancel() }
        _ = try await client.start()
        let id = try #require(client.editConnectionID)
        let baseline = try await client.editSource(source)
        let edit = RemoteEditRecord(
            id: UUID(), connectionID: id, surfaceID: nil, host: connection.host, path: source,
            localName: "remote-edit.txt", version: baseline.version)
        let bytes = Data("sent over verified loopback".utf8)
        let attempt = RemoteEditAttempt(name: "test-" + UUID().uuidString + ".txt",
                                        token: UUID(), digest: RemoteEditContent.digest(bytes))
        let destination = URL(fileURLWithPath: directory).appendingPathComponent(attempt.name)
        defer { try? FileManager.default.removeItem(at: destination) }
        #expect(try await client.publishEdit(edit, bytes: bytes, attempt: attempt))
        #expect(try Data(contentsOf: destination) == bytes)
        #expect(try Data(contentsOf: URL(fileURLWithPath: source)) == baseline.bytes)
        await #expect(throws: FileBrowserError.nameConflict) {
            try await client.publishEdit(edit, bytes: bytes, attempt: attempt)
        }

        let stop = Process()
        stop.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        stop.arguments = ["-F", "none", "-S", launch.socket, "-O", "exit", "--", connection.host]
        stop.standardError = FileHandle.nullDevice
        try stop.run()
        stop.waitUntilExit()
        #expect(stop.terminationStatus == 0)
        let after = try SFTPClient(connection: connection)
        defer { after.cancel() }
        await #expect(throws: (any Error).self) { try await after.start() }
        #expect(try Data(contentsOf: destination) == bytes)
    }

    enum InterruptedAt: String, CaseIterable { case write, close, publish }

    @Test(arguments: InterruptedAt.allCases)
    func disconnectionRetainsJournalAndNeverTruncatesSource(_ step: InterruptedAt) async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        var edit = try await fixture.open()
        let bytes = Data("only the explicitly sent bytes".utf8)
        let url = try await fixture.store.editorURL(edit.id)
        try bytes.write(to: url, options: .atomic)
        let attempt = fixture.attempt("copy.txt", bytes)
        edit.attempt = attempt
        try await fixture.store.update(edit)

        // Forward packets to the system SFTP server, then lose precisely one
        // response after the server has already carried out the request.
        let proxy = fixture.directory.appendingPathComponent("protocol-fault.py")
        try #"""
        import struct
        import subprocess
        import sys

        server = subprocess.Popen(["/usr/libexec/sftp-server"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        staged = False

        def frame(stream):
            length = stream.read(4)
            if len(length) != 4:
                return b"", b""
            return length, stream.read(struct.unpack(">I", length)[0])

        try:
            while True:
                length, packet = frame(sys.stdin.buffer)
                if not length or not packet:
                    break
                server.stdin.write(length + packet)
                server.stdin.flush()
                reply_length, reply = frame(server.stdout)
                if packet[0] == 3:
                    end = 9 + struct.unpack(">I", packet[5:9])[0]
                    leaf = packet[9:end].rsplit(b"/", 1)[-1]
                    staged = staged or leaf.startswith(b".panejet-edit-")
                selected = {"write": 6, "close": 4, "publish": 200}[sys.argv[1]]
                if staged and packet[0] == selected and (selected != 200 or b"hardlink@openssh.com" in packet):
                    break
                sys.stdout.buffer.write(reply_length + reply)
                sys.stdout.buffer.flush()
        finally:
            server.terminate()
            server.wait()
        """#.write(to: proxy, atomically: true, encoding: .utf8)
        let client = SFTPClient(
            transport: try SFTPTransport(executable: "/usr/bin/python3", arguments: [proxy.path, step.rawValue]),
            editConnectionID: edit.connectionID)
        defer { client.cancel() }
        _ = try await client.start()
        await #expect(throws: RemoteEditError.unconfirmed) {
            try await client.publishEdit(edit, bytes: bytes, attempt: attempt)
        }

        let reopened = RemoteEditStore(location: fixture.work)
        #expect(try await reopened.copies().first?.record.attempt == attempt)
        #expect(try await reopened.snapshot(edit.id) == bytes)
        #expect(try Data(contentsOf: fixture.source) == Data("first".utf8))
        #expect(try Data(contentsOf: fixture.remote.appendingPathComponent(attempt.stagingName)) == bytes)
        let destination = fixture.remote.appendingPathComponent(attempt.name)
        if step == .publish {
            #expect(try Data(contentsOf: destination) == bytes)
        } else {
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    @Test func refusesUnsafeRemoteAndLocalFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let edit = try await fixture.open()
        try Data([0]).write(to: fixture.source)
        await #expect(throws: RemoteEditError.unsupportedFile) { try await fixture.client.editSource(fixture.source.path) }
        try Data().write(to: fixture.source)
        #expect(try await fixture.client.editSource(fixture.source.path).bytes.isEmpty)

        let url = try await fixture.store.editorURL(edit.id)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: fixture.source)
        await #expect(throws: (any Error).self) { try await fixture.store.snapshot(edit.id) }
        #expect(try await fixture.store.copies().first?.digest == nil)
        #expect(try Data(contentsOf: fixture.source).isEmpty)
    }
}
