import AppKit
import ApplicationServices
import Core
import Foundation

struct WorkspaceSnapshot {
    let pid: pid_t
    let birth: Int64
    let windows: Set<AXUIElement>
    let projects: [WorkspaceWindow]

    var complete = true

    static func projectPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), path.utf8.contains(0) == false,
              let url = ApprovalInstallation.canonical(path),
              ["xcodeproj", "xcworkspace"].contains(url.pathExtension),
              url.hasDirectoryPath else { return nil }
        return url.path
    }

    func matching(_ path: String) -> [WorkspaceWindow] {
        projects.filter { $0.path == path }
    }

    static func current() throws -> Self? {
        let pids = XcodeMCP.runningXcodePIDs()
        guard let pid = pids.first else { return nil }
        guard pids.count == 1, XcodeMCP.isXcode(pid), let birth = try ApprovalOwner.birth(pid) else {
            throw XcodeLook.Error("Cannot verify a single running Xcode.")
        }
        guard NSRunningApplication(processIdentifier: pid)?.isFinishedLaunching == true else {
            return Self(pid: pid, birth: birth, windows: [], projects: [], complete: false)
        }
        return try XcodeLook.snapshot {
            let view = try XcodeLook(pid: pid)
            guard view.blind == false else {
                throw XcodeLook.Error("Accessibility cannot see Xcode’s visible windows.")
            }
            let workspaces = try view.windows.filter {
                try XcodeLook.read($0, kAXIdentifierAttribute, optional: true) as? String == "Xcode.WorkspaceWindow"
            }
            let projects = try workspaces.compactMap(WorkspaceWindow.inspect)
            return Self(
                pid: pid,
                birth: birth,
                windows: Set(view.windows),
                projects: projects,
                complete: projects.count == workspaces.count
            )
        }
    }
}
