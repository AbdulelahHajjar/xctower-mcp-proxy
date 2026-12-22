import Core
import Foundation

@main
struct XCTower {
    static var home: URL {
        let directory = FileManager.default.homeDirectoryForCurrentUser
        return ApprovalInstallation.canonical(directory.path) ?? directory
    }

    static var command: String {
        let home = Self.home
        let directory = home.appendingPathComponent(".xctower")
        if let install = try? ApprovalInstallation.load(in: directory),
           install.target() == XcodeMCP.executablePath(getpid()) {
            return "'" + install.entry.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        return "xctower"
    }

    static let windowGuidance = """
    Call XcodeListWindows before the first project tool, including XcodeLS or XcodeGlob. Wait for the result, \
    match workspacePath to the full project or workspace path, then pass that row’s tabIdentifier. \
    If still opening, wait and list again for up to two minutes. Without an exact match, stop project work. List again after reconnecting or switching windows.
    """

    static let usage = """
    Usage: xctower <command>

    Get started
      setup                      Configure agents, Auto Approve and Serialize
      doctor                     Check XCTower, Xcode, agent settings and startup state
      -h, --help, help           Show this help

    🪄 XCTower Auto Approve
      attach-approver            Enable or repair automatic approval
      detach-approver            Return to manual approval
      approver-status            Check the running helper and Accessibility

    🚦 XCTower Serialize
      setup --lease | --no-lease Take turns or allow parallel sessions
      take <project> --pid N     Wait for Xcode and open a project or workspace
      status                     Show the current lease holder
      hold --pid N [--force]     Reserve Xcode without opening a project
      release [--pid N] [--force]
    Use the server PID from this connection’s MCP instructions.

    MCP server
      serve                      Start the Xcode MCP server on stdio

    Run xctower setup to begin. Reconnect clients after a change.
    """

    @MainActor
    static func main() {
        do {
            try run(Array(CommandLine.arguments.dropFirst()))
        } catch {
            diagnostic(error.localizedDescription)
            exit(1)
        }
    }

    @MainActor
    static func run(_ arguments: [String]) throws {
        let home = Self.home
        let directory = home.appendingPathComponent(".xctower")
        let leases = home.appendingPathComponent(".local/state/agent-lease")
        guard let command = arguments.first else { throw Failure(usage) }
        var args = Array(arguments.dropFirst())
        switch command {
        case "--help", "-h", "help":
            guard args.isEmpty else { throw Failure(usage) }
            print(usage)
        case "install":
            if try Installer(home: home).install(args) {
                // Only the installed, enrolled binary can authenticate to the helper.
                let path = home.appendingPathComponent("bin/xctower").path
                fflush(nil)
                try path.withCString { executable in
                    try "approver-status".withCString { status in
                        let argv = [UnsafeMutablePointer(mutating: executable), UnsafeMutablePointer(mutating: status), nil]
                        _ = execv(executable, argv)
                        throw Failure("Installed the helper. Run ~/bin/xctower approver-status to verify it.")
                    }
                }
            }
        case "doctor":
            guard args.isEmpty else { throw Failure(usage) }
            if Doctor(installer: Installer(home: home)).run() == false { exit(1) }
        case "attach-approver", "detach-approver", "approver-status":
            guard args.isEmpty else { throw Failure(usage) }
            let installer = Installer(home: home)
            if command != "approver-status" {
                try installer.configure(approval: command == "attach-approver")
                if command == "detach-approver" { return }
            }
            guard try installer.inspectApproval() != nil else {
                throw Failure("Automatic approval is detached. Run xctower attach-approver.")
            }
            let status = try ApprovalConnection.probe(home: home)
            try status.requireReady(home: home)
            let message = status.guidance(home: home)
            let color = isatty(STDOUT_FILENO) == 1 && getenv("NO_COLOR") == nil
            print(color ? "\u{1b}[32m\(message)\u{1b}[0m" : message)
        case "setup":
            if args.isEmpty { return try Wizard(home: home).run() }
            guard args == ["--lease"] || args == ["--no-lease"] else { throw Failure(usage) }
            let enabled = args == ["--lease"]
            try SetupState.setLease(enabled, home: home)
            print("XCTower Serialize is \(enabled ? "on" : "off"). Reconnect clients to apply this setting.")
        case "serve":
            guard args.isEmpty else { throw Failure(usage) }
            try Shim(home: home).run()
        case "status":
            guard args.isEmpty else { throw Failure(usage) }
            let holder = try Lease(directory: leases, pid: getpid()).status()
            print(holder.map { "Xcode is held by \($0.description)." } ?? "Xcode is free.")
        case "take", "hold", "release":
            var owner: String?
            if let index = args.firstIndex(of: "--pid") {
                guard index + 1 < args.count else { throw Failure(usage) }
                owner = args[index + 1]
                args.removeSubrange(index...index + 1)
            }
            let force = args == ["--force"] && command != "take"
            guard command == "take" ? args.count == 1 && args[0].hasPrefix("-") == false : args.isEmpty || force else {
                throw Failure(usage)
            }
            let pid = pid_t(owner ?? "") ?? 0
            guard pid > 0 || (force && command == "release") else {
                throw Failure("Supply --pid with the server PID in the MCP instructions.")
            }
            let lease = Lease(directory: leases, pid: pid)
            switch command {
            case "release":
                try lease.release(force: force)
                print("Released the Xcode lease.")
            case "hold":
                try lease.acquire(wait: 0, force: force)
                print("Xcode is held by pid \(pid).")
            default:
                let project = URL(fileURLWithPath: args[0]).standardizedFileURL.resolvingSymlinksInPath()
                print(try ProjectHandoff(directory: directory, lease: lease).take(project))
                print(Self.windowGuidance)
                print("Release with \(Self.command) release --pid \(pid)")
            }
        default:
            throw Failure(usage)
        }
    }
}
