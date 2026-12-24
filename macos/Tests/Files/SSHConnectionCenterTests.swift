import Foundation
import Testing
@testable import Ghostty

struct SSHConnectionCenterTests {
    @Test func searchMatchesPortAndExistingConnectionFields() {
        let profile = SSHConnectionProfile(
            id: "test", isDiscovered: false, name: "Build Server", host: "builder.invalid",
            port: "22222", group: "Staging", username: "operator")
        for query in ["", "build server", "BUILDER.invalid", "operator", "staging", "22222", "2222"] {
            #expect(profile.matchesSearch(query))
        }
        #expect(!profile.matchesSearch("33333"))
    }

    @MainActor @Test func failedRemotePreparationDoesNotReturnTheLocalSplitConfiguration() throws {
        let local = Ghostty.SurfaceConfiguration()
        let connection = SSHFileConnection(host: "fixture")
        #expect(throws: TerminalSSHContext.InheritanceUnavailable.self) {
            try TerminalSSHContext.ssh(connection).splitConfiguration(local: local) { _ in nil }
        }
        #expect(throws: TerminalSSHContext.InheritanceUnavailable.self) {
            try TerminalSSHContext.unsupported.splitConfiguration(local: local) { _ in nil }
        }
        let config = try TerminalSSHContext.local.splitConfiguration(local: local) { _ in nil }
        #expect(config != nil)
    }

    @Test func derivedMasterOverridesPermissiveHostKeyConfiguration() throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try "Host fixture\n  StrictHostKeyChecking accept-new\n".write(to: config, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: config) }
        let connection = try #require(TerminalSSHDetector.connection(arguments: [
            "/usr/bin/ssh", "-F", config.path, "-oStrictHostKeyChecking=yes", "fixture",
        ]))
        let launch = try #require(SSHLaunch())
        let session = SSHSession(connection: connection, requiresKnownHost: true)
        let transport = try session.arguments(launch: launch).dropFirst(8)
        let ssh = Process()
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.arguments = ["-G"] + transport.filter { $0 != "-N" && $0 != "-f" } + ["--", connection.host]
        let output = Pipe()
        ssh.standardOutput = output
        try ssh.run()
        let settings = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ssh.waitUntilExit()
        #expect(ssh.terminationStatus == 0)
        #expect(settings.split(separator: "\n").contains("stricthostkeychecking true") ||
                settings.split(separator: "\n").contains("stricthostkeychecking yes"))
        #expect(TerminalSSHDetector.connection(arguments: ["ssh", "-oLocalCommand=anything", "fixture"]) == nil)
    }

    @Test func tabTitlesUseOnlyShortDirectoryAndCommand() throws {
        let local = String(localized: "This Mac")
        #expect(TerminalTabTitle.local(directory: "/Users/example/", command: nil, home: "/Users/example") == "\(local):~")
        #expect(TerminalTabTitle.local(directory: "/Users/example/projects", command: nil, home: "/Users/example") == "\(local):projects")
        #expect(TerminalTabTitle.local(directory: "/Users/example", command: "vim", home: "/Users/example") == "\(local):vim")
        #expect(TerminalTabTitle.localCommand(executable: "zsh") == nil)
        #expect(TerminalTabTitle.safeCommand("vim secret.txt") == nil)
        let prompt = try #require(RemoteDirectoryReport(
            uri: "file://ghosttycn-remote.invalid/home/example?home=1", sequence: 1, foregroundGroup: 2))
        let running = try #require(RemoteDirectoryReport(
            uri: "file://ghosttycn-remote.invalid/home/example?home=1&command=vim", sequence: 2, foregroundGroup: 2))
        #expect(running.path == prompt.path)
        #expect(TerminalTabTitle.remote(name: "Staging", host: "user@alias", report: prompt) == "Staging:~")
        #expect(TerminalTabTitle.remote(name: nil, host: "user@alias", report: running) == "alias:vim")
        #expect(TerminalTabTitle.remote(name: "", host: "user@alias", report: nil) == "alias")
        #expect(RemoteDirectoryReport(uri: "file://untrusted/path?command=vim", sequence: 1, foregroundGroup: 2) == nil)
    }

    @Test func discoversLiteralAliasesWithoutEvaluatingMatch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("conf.d"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("config")
        try """
        Include conf.d/*.conf
        HOST = app APP !excluded *.internal staging # end
        Match exec "touch unexpected"
          Include private
        Host edge
        """.write(to: config, atomically: true, encoding: .utf8)
        try """
        Include config
        Host "jump" app
        """.write(to: root.appendingPathComponent("conf.d/10-jump.conf"), atomically: true, encoding: .utf8)
        try "Host hidden".write(to: root.appendingPathComponent("private"), atomically: true, encoding: .utf8)
        #expect(SSHConfigAliases.read(config) == ["app", "edge", "jump", "staging"])
    }

    @MainActor @Test func persistsOnlyProfileMetadata() throws {
        let suite = "PaneJet.SSH.Tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URL(fileURLWithPath: "/unused-config")
        let store = SSHConnectionStore(defaults: defaults, root: config)
        let profile = SSHConnectionProfile(
            id: "test", isDiscovered: false, name: "Build", host: "fixture", port: "2222",
            group: "CI", directory: "/work tree", color: .purple, favorite: true, lastOpened: .now)
        store.save(profile)
        let reopened = SSHConnectionStore(defaults: defaults, root: config)
        let saved = try #require(reopened.profiles.first)
        #expect(saved.label == "Build")
        #expect(saved.host == "fixture")
        #expect(saved.port == "2222")
        #expect(saved.group == "CI")
        #expect(saved.directory == "/work tree")
        #expect(saved.color == .purple)
        #expect(saved.favorite)
        #expect(saved.lastOpened == profile.lastOpened)
        reopened.remove(saved)
        #expect(SSHConnectionStore(defaults: defaults, root: config).profiles.isEmpty)
    }

    @Test func oldRecordsDecodeAndAliasOverridesReachBothTransports() throws {
        let old = #"""
        {"id":"config:fixture","isDiscovered":true,"name":"","host":"fixture","port":"",
        "group":"","directory":"","color":0,"favorite":false}
        """#
        var profile = try JSONDecoder().decode(SSHConnectionProfile.self, from: Data(old.utf8))
        #expect(profile.connection(configFile: nil).authentication == .system)
        profile.port = "2200"
        profile.username = "test-user"
        profile.authentication = .key
        profile.identityFile = "/tmp/a key 'with' % sign"
        profile.certificateFile = "/tmp/a certificate.pub"
        var connection = profile.connection(configFile: "/tmp/test-config")
        connection.controlPath = "/tmp/test-master"
        let launch = try #require(SSHLaunch())
        let terminal = try SSHSession(connection: connection, directory: nil).arguments(launch: launch)
        let files = try connection.arguments()
        for arguments in [terminal, files] {
            #expect(arguments.contains("-oPreferredAuthentications=publickey"))
            #expect(arguments.contains("identityfile=\"/tmp/a key 'with' %% sign\""))
            #expect(arguments.contains("certificatefile=\"/tmp/a certificate.pub\""))
            #expect(arguments.contains("test-user"))
            #expect(arguments.contains("2200"))
            #expect(arguments.contains("fixture"))
        }
        #expect(files.contains("-oControlPath=/tmp/test-master"))
        #expect(profile.copied().id != profile.id)
        #expect(!profile.copied().isDiscovered)
        profile.identityFile = "/tmp/${UNVERIFIED}"
        #expect(throws: FileBrowserError.self) { try profile.connection(configFile: nil).endpointArguments() }
    }

    @Test func distinguishesRemoteShellExitFromAnOpenSSHFailure() throws {
        let launch = try #require(SSHLaunch())
        #expect(!launch.exitedNormally)
        for status in [0, 1, 127, 254] {
            try "\(status)\n".write(toFile: launch.exitFile, atomically: true, encoding: .utf8)
            #expect(launch.exitedNormally)
        }
        try "255\n".write(toFile: launch.exitFile, atomically: true, encoding: .utf8)
        #expect(!launch.exitedNormally)
    }

    @Test func assemblesOneRemoteCommandWithEncodedDirectory() throws {
        let path = "/work space/quotes '\" ; $(touch unexpected) \\ &"
        let session = SSHSession(connection: SSHFileConnection(host: "fixture", port: "2222"), directory: path)
        let launch = try #require(SSHLaunch())
        let args = try session.arguments(launch: launch)
        #expect(Array(args.suffix(2)) == ["-p", "2222"])
        #expect(args[6] == "fixture")
        let remote = args[7]
        #expect(!remote.contains(path))
        #expect(remote.hasSuffix(Data(path.utf8).base64EncodedString()))
        #expect(TerminalSSHDetector.connection(arguments: ["ssh", "fixture", remote]) == nil)
        let invalid = SSHSession(connection: session.connection, directory: "relative; echo unexpected")
        let fallback = try invalid.arguments(launch: launch)[7]
        #expect(fallback.contains("exit 254"))
        #expect(!fallback.contains("relative; echo unexpected"))
        #expect(TerminalSSHDetector.connection(arguments: ["ssh", "-J", "a,\";touch", "fixture"]) == nil)
    }
}
