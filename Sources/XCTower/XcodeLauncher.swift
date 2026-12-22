import AppKit
import Core
import Foundation

struct XcodeLauncher {
    /// macOS open passes its environment to a newly launched app. The CLI's
    /// settings can be isolated without redirecting Xcode's preferences and caches.
    static func launchEnvironment(from environment: [String: String]) throws -> [String: String] {
        guard let account = getpwuid(getuid()), let directory = account.pointee.pw_dir,
              let home = String(validatingCString: directory), home.hasPrefix("/") else {
            throw Failure("Cannot determine the account home for launching Xcode.")
        }
        var result = environment
        result.removeValue(forKey: "CFFIXED_USER_HOME")
        result["HOME"] = home
        return result
    }

    func openProject(_ project: URL) throws -> Process {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.environment = try Self.launchEnvironment(from: ProcessInfo.processInfo.environment)
        if let pid = try instance() {
            guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL else {
                throw Failure("Cannot locate the running Xcode application.")
            }
            task.arguments = ["-F", "-a", bundle.path, project.path]
        } else {
            task.arguments = ["-F", "-b", XcodeMCP.xcodeIdentifier, project.path]
        }
        try task.run()
        return task
    }

    // MARK: - Private

    private func instance() throws -> pid_t? {
        let pids = XcodeMCP.runningXcodePIDs()
        guard pids.count <= 1 else { throw Failure("Multiple Xcode instances are open. Choose one before taking a turn.") }
        guard let pid = pids.first else { return nil }
        guard XcodeMCP.isXcode(pid) else { throw Failure("Cannot verify the running Xcode signature.") }
        return pid
    }
}
