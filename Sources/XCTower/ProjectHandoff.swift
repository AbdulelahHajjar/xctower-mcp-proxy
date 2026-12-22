import Core
import Foundation

@MainActor
struct ProjectHandoff {
    let directory: URL
    let lease: Lease
    var observe: ((String?) throws -> WorkspaceStatus)?
    var open: (URL) throws -> Process? = XcodeLauncher().openProject
    var timeout: TimeInterval = 120

    @discardableResult
    func take(_ project: URL) throws -> String {
        var isDirectory: ObjCBool = false
        guard ["xcodeproj", "xcworkspace"].contains(project.pathExtension),
              project.path.contains("\n") == false,
              FileManager.default.fileExists(atPath: project.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw Failure("Expected an existing .xcodeproj or .xcworkspace.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try lease.acquire(wait: 86_400)
        do {
            let turn = try lease.currentTurn()
            return try withFileLock(directory.appendingPathComponent("window.lock")) {
                try handoff(project, turn: turn)
            }
        } catch {
            let retained = try lease.status()?.pid == lease.pid
            let advice = retained ? "You still hold Xcode. Release with \(XCTower.command) release --pid \(lease.pid)." : "You no longer hold Xcode."
            throw Failure("\(error.localizedDescription) \(advice)")
        }
    }

    // MARK: - Private

    private func handoff(_ project: URL, turn: TimeInterval) throws -> String {
        let helper = try connect()
        defer { helper?.close() }
        let update = observe ?? helper.map { client in { try client.handoff(opening: $0) } }
        if let update {
            guard try update(project.path) == .prepared else { throw Failure("Cannot begin the Xcode handoff.") }
        }
        if let task = try lease.asOwner(since: turn, { try open(project) }) {
            let deadline = ProcessInfo.processInfo.systemUptime + 15
            while task.isRunning {
                if ProcessInfo.processInfo.systemUptime >= deadline {
                    task.terminate()
                    throw Failure("macOS did not finish the open request. Check the workspace before retrying.")
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard task.terminationStatus == 0 else { throw Failure("Could not open \(project.path).") }
        }
        try lease.asOwner(since: turn) { try XCTowerSignal.projectOpened.post(in: directory) }
        guard let update else {
            return "Xcode is yours. Requested \(project.path). Auto Approve is off, so existing windows stay open."
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let opened = "Xcode is yours, with \(project.path) open."
        repeat {
            // An update can press Close. Serialize it with release and forced transfers.
            let status = try lease.asOwner(since: turn) { try update(nil) }
            switch status {
            case .open: return opened
            case .unclaimed: return opened + " This window won’t be closed automatically."
            case .keptPrevious: return opened + " XCTower couldn’t safely close the previous window."
            case .prepared: throw Failure("Unexpected response from the Xcode helper.")
            case .opening, .closing:
                guard ProcessInfo.processInfo.systemUptime < deadline else {
                    if status == .closing {
                        throw Failure("Close unconfirmed. Check the previous window for a save or running-task prompt.")
                    }
                    throw Failure("Cannot confirm \(project.path) in Xcode. Check the window and any approval prompt.")
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
        } while true
    }

    private func connect() throws -> ApprovalConnection? {
        let home = directory.deletingLastPathComponent()
        guard let installation = try ApprovalInstallation.load(in: directory) else {
            if try InstallTransaction.inode(ApprovalInstallation.agent(in: home)) != nil {
                throw Failure(ApprovalStatus.untrusted.message)
            }
            return nil
        }
        let client = try ApprovalConnection(home: home, installation: installation)
        try client.check().requireReady(home: home)
        return client
    }
}
