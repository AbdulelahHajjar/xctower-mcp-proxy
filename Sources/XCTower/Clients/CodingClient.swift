import Core
import Foundation

enum CodingClient: String, CaseIterable, Sendable {
    case claude, codex

    var title: String { self == .claude ? "Claude Code" : "Codex" }

    func settings(home: URL, environment: [String: String]) throws -> URL {
        let custom = environment[self == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME"]
        if let custom, custom.hasPrefix("/") == false {
            throw Failure("Use an absolute configuration directory for \(title).")
        }
        let base = custom.map { URL(fileURLWithPath: $0) } ?? home
        if self == .claude { return base.appendingPathComponent(".claude.json") }
        return base.appendingPathComponent(custom == nil ? ".codex/config.toml" : "config.toml")
    }

    /// Limit automatic invocation to standard installation roots on PATH.
    /// Never execute a project-supplied tool to discover user preferences.
    func executable(home: URL, environment: [String: String]) -> URL? {
        let node = home.path + "/.nvm/versions/node"
        let roots = [
            "/opt/homebrew", "/usr/local", "/opt/local", home.path + "/.local",
            home.path + "/.npm-global", home.path + "/.volta", node
        ]
        for directory in (environment["PATH"] ?? "").split(separator: ":").map(String.init) {
            guard directory.hasPrefix("/"), directory.hasSuffix("/bin"),
                  roots.contains(where: { directory == $0 + "/bin" }) ||
                  directory == home.path + "/bin" ||
                  (directory.hasPrefix(node + "/v") && directory.dropFirst(node.count).wholeMatch(of: /\/v[0-9.]+\/bin/) != nil)
            else { continue }
            let candidate = directory + "/" + rawValue
            guard let target = ApprovalInstallation.canonical(candidate),
                  roots.contains(where: { target.path.hasPrefix($0 + "/") }) || target.path == home.path + "/bin/" + rawValue,
                  FileManager.default.isExecutableFile(atPath: target.path) else { continue }
            var info = stat()
            guard stat(target.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == getuid() || info.st_uid == 0, info.st_mode & 0o022 == 0 else { continue }
            return target
        }
        return nil
    }

    func inspect(
        home: URL,
        entry: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> ClientConnection? {
        let tool = executable(home: home, environment: environment)
        let readServers: (Data) throws -> [String: Any]
        switch self {
        case .claude:
            readServers = ClaudeSettings.servers
        case .codex:
            guard let tool else { return nil }
            readServers = { try ClientTool(tool, client: self).codex($0).0 }
        }
        let file = try UserFile(settings(home: home, environment: environment))
        return try ClientConnection(
            client: self,
            file: file,
            executable: tool,
            entry: entry,
            servers: file.bytes.map(readServers) ?? [:]
        )
    }
}
