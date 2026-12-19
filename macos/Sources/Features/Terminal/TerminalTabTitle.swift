import Darwin
import Foundation

enum TerminalTabTitle {
    struct ForegroundProcess: Sendable {
        let executable: String
        let directory: String?
    }

    static func local(directory: String?, command: String?, home: String) -> String {
        let prefix = String(localized: "This Mac")
        let suffix = command ?? directory.flatMap { value in
            guard value.hasPrefix("/") else { return nil }
            let url = URL(fileURLWithPath: value).standardizedFileURL
            return url.path == home ? "~" : directoryName(url.path)
        }
        return suffix.map { "\(prefix):\($0)" } ?? prefix
    }

    static func remote(name: String?, host: String, report: RemoteDirectoryReport?) -> String {
        let hostName = host.split(separator: "@").last.map(String.init) ?? host
        let prefix = clean(name) ?? clean(hostName) ?? "SSH"
        let suffix = report.flatMap { $0.commandName ?? ($0.isHome ? "~" : directoryName($0.path)) }
        return suffix.map { "\(prefix):\($0)" } ?? prefix
    }

    private static func directoryName(_ path: String) -> String? {
        clean(path.split(separator: "/").last.map(String.init)) ?? (path == "/" ? "/" : nil)
    }

    private static func clean(_ value: String?) -> String? {
        let text = value?.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) &&
                $0.properties.generalCategory != .format
        }
        .reduce(into: "") { $0.unicodeScalars.append($1) }
        .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text, !text.isEmpty else { return nil }
        return String(text.prefix(120))
    }

    static func safeCommand(_ value: String) -> String? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._+-")
        guard !value.isEmpty, value.utf8.count <= 80,
              value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return value
    }

    static func foregroundProcess(group: Int?) -> ForegroundProcess? {
        guard let group, let pid = Int32(exactly: group), pid > 0 else { return nil }
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) > 0,
              info.pbi_uid == getuid(), info.pbi_pgid == UInt32(pid) else { return nil }
        var executable = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &executable, UInt32(executable.count)) > 0 else { return nil }
        var paths = proc_vnodepathinfo()
        let directory: String?
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, Int32(MemoryLayout.size(ofValue: paths))) > 0 {
            directory = withUnsafeBytes(of: &paths.pvi_cdir.vip_path) {
                String(bytes: $0.prefix(while: { $0 != 0 }), encoding: .utf8)
            }
        } else {
            directory = nil
        }
        return ForegroundProcess(executable: (String(cString: executable) as NSString).lastPathComponent, directory: directory)
    }

    static func localCommand(executable: String?) -> String? {
        guard let executable,
              !["bash", "dash", "elvish", "fish", "ksh", "login", "nu", "sh", "tcsh", "csh", "zsh", "ssh"]
                .contains(executable) else { return nil }
        return safeCommand(executable)
    }
}
