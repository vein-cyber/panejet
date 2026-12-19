import Foundation
import GhosttyKit

/// Untrusted directory and title hints for an already identified SSH session.
/// The report never selects a host or supplies a local filesystem path.
struct RemoteDirectoryReport: Equatable, Sendable {
    let sequence: UInt64
    let foregroundGroup: UInt64
    let path: String
    let isHome: Bool
    let commandName: String?

    init?(uri: String, sequence: UInt64, foregroundGroup: UInt64) {
        guard foregroundGroup > 0, uri.utf8.count <= 8192 else { return nil }
        let path: String
        var titleMetadata: [URLQueryItem] = []
        if uri.hasPrefix("kitty-shell-cwd://") {
            let rest = uri.dropFirst("kitty-shell-cwd://".count)
            guard let slash = rest.firstIndex(of: "/"), slash != rest.startIndex,
                  !rest[..<slash].contains("@") else { return nil }
            path = String(rest[slash...])
        } else {
            guard let url = URLComponents(string: uri), url.scheme == "file", url.host?.isEmpty == false,
                  url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
                  url.query == nil || url.host == "ghosttycn-remote.invalid",
                  let decoded = url.percentEncodedPath.removingPercentEncoding else { return nil }
            path = decoded
            titleMetadata = url.queryItems ?? []
        }
        guard path.hasPrefix("/"), path.utf8.count <= 4096,
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        self.path = path
        isHome = titleMetadata.first(where: { $0.name == "home" })?.value == "1"
        commandName = titleMetadata.first(where: { $0.name == "command" })?.value.flatMap(TerminalTabTitle.safeCommand)
        self.sequence = sequence
        self.foregroundGroup = foregroundGroup
    }
}

/// The exact hook used by automatic setup, also available for troubleshooting.
/// Never sent to an existing terminal automatically; no second Swift copy.
enum RemoteDirectoryIntegration {
    static let command = String(cString: ghostty_ssh_directory_report())
}
