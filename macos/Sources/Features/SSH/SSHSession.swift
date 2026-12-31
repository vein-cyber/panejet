import Darwin
import Foundation

/// OpenSSH owns the socket and the local launcher records its exit status.
/// /usr/bin/login on macOS can discard the real child exit status.
final class SSHLaunch: Sendable {
    let directory: String

    init?() {
        var template = Array("/tmp/panejet-ssh.XXXXXXXX".utf8CString)
        guard let path = mkdtemp(&template) else { return nil }
        directory = String(cString: path)
    }

    deinit { try? FileManager.default.removeItem(atPath: directory) }

    var socket: String { directory + "/master" }
    var exitFile: String { directory + "/exit" }
    var checkedHostFile: String { directory + "/checked-host" }

    var checkedHost: Bool { FileManager.default.fileExists(atPath: checkedHostFile) }

    var authenticated: Bool {
        guard let type = try? FileManager.default.attributesOfItem(atPath: socket)[.type] as? FileAttributeType else {
            return false
        }
        return type == .typeSocket
    }

    var exitedNormally: Bool {
        guard let status = try? String(contentsOfFile: exitFile, encoding: .utf8),
              let code = UInt8(status.trimmingCharacters(in: .newlines)) else { return false }
        // OpenSSH uses 255 for connection errors. A remote shell can return
        // the last command's nonzero status on both exit and EOF.
        return code < 255
    }
}

/// Launch state lives on the surface and is never encoded into window restoration.
struct SSHSession: Sendable {
    let connection: SSHFileConnection
    var directory: String?
    var color: TerminalTabColor = .none
    var displayName: String?
    var missingInheritedDirectory = false
    var requiresKnownHost = false
    var launch: SSHLaunch?

    static func validDirectory(_ value: String) -> Bool {
        value.hasPrefix("/") && value.utf8.count <= 4096 &&
            !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private var remoteCommand: String {
        // The transport reserves 255 for failure. Translate a remote shell
        // returning that same status before it reaches OpenSSH.
        let bootstrap = TerminalSSHDetector.automaticDirectoryCommand + "\n" + #"""
        status=$?
        if [ "$status" -eq 255 ]; then exit 254; fi
        exit "$status"
        """#
        guard let directory, Self.validDirectory(directory) else {
            let notice = missingInheritedDirectory
                ? Self.printNotice(String(localized: "PaneJet could not determine the remote directory. Starting in the login directory.")) + "\n"
                : ""
            return "sh -c " + Ghostty.Shell.quote(notice + bootstrap)
        }
        // Decode the directory into one quoted cd operand. It never becomes shell source.
        let encoded = Data(directory.utf8).base64EncodedString()
        let error = String(localized: "PaneJet could not open the requested remote directory. Starting in the login directory.")
        let prepare = """
        if path=$(printf %s "$1" | base64 -d 2>/dev/null) && [ "${path#/}" != "$path" ] && cd "$path"; then
          :
        else
          \(Self.printNotice(error))
        fi
        """
        return "sh -c " + Ghostty.Shell.quote(prepare + "\n" + bootstrap) + " panejet-cwd " + encoded
    }

    private static func printNotice(_ message: String) -> String {
        "printf '%s\\n' " + Ghostty.Shell.quote(message) + " >&2"
    }

    func arguments(launch: SSHLaunch) throws -> [String] {
        // The interactive channel is a separate mux client. Otherwise an open
        // SFTP channel can keep the master process alive after the terminal exits.
        let script = #"""
        status_file=$1
        socket=$2
        host=$3
        remote_command=$4
        checked_host=${socket%/*}/checked-host
        shift 4
        cleanup() {
            if [ -S "$socket" ]; then
                /usr/bin/ssh -F none -S "$socket" -O exit -- "$host" >/dev/null 2>&1
            fi
        }
        trap cleanup EXIT
        trap 'exit 255' HUP INT TERM
        # Only authorize editing if this master enforces known-host or
        # interactive host verification. Preserve the configured SSH policy
        # for sessions whose effective policy does not authorize editing.
        policy=$(/usr/bin/ssh -G "$@" -S "$socket" -- "$host" 2>/dev/null |
            /usr/bin/awk '$1 == "stricthostkeychecking" {print $2}')
        case "$policy" in
            yes|true) policy=yes ;;
            ask) ;;
            *) policy= ;;
        esac
        if [ -n "$policy" ]; then
            /usr/bin/ssh -o "StrictHostKeyChecking=$policy" "$@" -S "$socket" -- "$host"
        else
            /usr/bin/ssh "$@" -S "$socket" -- "$host"
        fi
        status=$?
        if [ "$status" -eq 0 ]; then
            if [ -n "$policy" ]; then : > "$checked_host"; fi
            /usr/bin/ssh -F none -t -oBatchMode=yes -oProxyCommand=/usr/bin/false -S "$socket" -- "$host" "$remote_command"
            status=$?
        fi
        printf '%s\n' "$status" > "$status_file"
        """#
        // The master handles authentication once and reaps itself if PaneJet
        // goes away without running the launcher cleanup trap.
        var transportOptions = [
            "-N", "-f", "-oRemoteCommand=none", "-oPermitLocalCommand=no", "-oClearAllForwardings=yes",
            "-oControlMaster=yes", "-oControlPersist=15", "-oServerAliveInterval=15", "-oServerAliveCountMax=2",
        ]
        if requiresKnownHost { transportOptions.append("-oStrictHostKeyChecking=yes") }
        return try ["/bin/sh", "-c", script, "panejet-ssh", launch.exitFile, launch.socket, connection.host, remoteCommand]
            + transportOptions + connection.endpointArguments()
    }

    func configuration(from base: Ghostty.SurfaceConfiguration) -> Ghostty.SurfaceConfiguration? {
        guard let launch = SSHLaunch(), let args = try? arguments(launch: launch) else { return nil }
        var session = self
        session.launch = launch
        var config = base
        config.command = args.map(Ghostty.Shell.quote).joined(separator: " ")
        config.workingDirectory = FileManager.default.homeDirectoryForCurrentUser.path
        config.initialInput = nil
        config.waitAfterCommand = true
        config.sshSession = session
        return config
    }
}

extension Ghostty.SurfaceView {
    func sshContext(group: Int?) -> TerminalSSHContext {
        if sshSession != nil, processExited { return .unsupported }
        return TerminalSSHDetector.context(foregroundGroup: group, session: sshSession)
    }

    /// An OSC report can supply a directory only after the operating system
    /// identifies the SSH process. Do not forward the OSC host or any command text.
    func inheritedSSHConfiguration(
        from base: Ghostty.SurfaceConfiguration?, connection: SSHFileConnection, group: Int?
    ) -> Ghostty.SurfaceConfiguration? {
        guard !processExited, surfaceModel?.foregroundPID == group else { return nil }
        var session = sshSession ?? SSHSession(connection: connection)
        session.requiresKnownHost = true
        if let report = surfaceModel?.remoteDirectoryReport, let group,
           UInt64(exactly: group) == report.foregroundGroup {
            session.directory = report.path
            session.missingInheritedDirectory = false
        } else {
            session.directory = nil
            session.missingInheritedDirectory = true
        }
        return session.configuration(from: base ?? .init())
    }
}
