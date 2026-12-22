import ApplicationServices
import Core
import Foundation
import Synchronization

final class ApprovalPeer: NSObject, ApprovalService, Sendable {
    let approver: Approver
    let pid: pid_t
    @MainActor private var request: WorkspaceHandoff.Request?
    private let connected = Atomic(true)

    init(approver: Approver, pid: pid_t) {
        self.approver = approver
        self.pid = pid
    }

    var isConnected: Bool { connected.load(ordering: .acquiring) }

    func disconnect() {
        connected.store(false, ordering: .releasing)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            approver.disconnect(self)
        }
    }

    func prepare(
        _ revision: Int,
        xcode: Int32,
        attempt: Int64,
        reply: @escaping @Sendable (String) -> Void
    ) {
        guard revision == ApprovalInstallation.revision else {
            let status: ApprovalStatus = revision > ApprovalInstallation.revision ? .outdated : .newer
            reply(status.rawValue)
            return
        }
        DispatchQueue.main.async { [self] in
            approver.prepare(self, xcode: xcode, attempt: attempt) { reply($0.rawValue) }
        }
    }

    func handoff(
        _ revision: Int,
        opening: String?,
        deadline: TimeInterval,
        reply: @escaping @Sendable (String?, String?) -> Void
    ) {
        DispatchQueue.main.async { [self] in
            do {
                guard revision == ApprovalInstallation.revision else {
                    throw XcodeLook.Error(ApprovalStatus.outdated.message)
                }
                try authorize(deadline: deadline)
                if let opening {
                    guard request == nil, let path = WorkspaceSnapshot.projectPath(opening) else {
                        throw XcodeLook.Error("Invalid workspace request.")
                    }
                    request = try WorkspaceHandoff.Request(path: path, before: WorkspaceSnapshot.current())
                    return reply(WorkspaceStatus.prepared.rawValue, nil)
                }
                guard var current = request else { throw XcodeLook.Error("No pending workspace request.") }
                request = nil
                let status = try approver.workspaces.advance(
                    &current,
                    snapshot: WorkspaceSnapshot.current,
                    press: { button in
                        try self.authorize(deadline: deadline)
                        return AXUIElementPerformAction(button, kAXPressAction as CFString)
                    }
                )
                if current.finished == false { request = current }
                reply(status.rawValue, nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }
}

// MARK: - Private

private extension ApprovalPeer {
    @MainActor
    func authorize(deadline: TimeInterval) throws {
        guard AXIsProcessTrusted() else { throw XcodeLook.Error(ApprovalStatus.access.message) }
        let directory = URL(fileURLWithPath: XcodeMCP.stateDir)
        guard let install = try ApprovalInstallation.load(in: directory),
              install.clientRule(pid: pid) != nil,
              XcodeMCP.loadTrustedPaths().contains(where: install.matchesEntry),
              isConnected, ProcessInfo.processInfo.systemUptime < deadline else {
            throw XcodeLook.Error("The authorized XCTower handoff expired.")
        }
    }
}
