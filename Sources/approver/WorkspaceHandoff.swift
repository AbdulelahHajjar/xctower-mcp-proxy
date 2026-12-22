import ApplicationServices
import Core
import Foundation

/// Only a live window observed during a handoff can be closed. A fresh helper has
/// no authority over existing windows, including a reopened copy of the same project.
struct WorkspaceHandoff {
    private var owned: (pid: pid_t, birth: Int64, window: WorkspaceWindow)?

    mutating func reset() {
        owned = nil
    }

    mutating func advance(
        _ request: inout Request,
        snapshot: () throws -> WorkspaceSnapshot?,
        press: (AXUIElement) throws -> AXError
    ) throws -> WorkspaceStatus {
        guard request.finished == false else { throw XcodeLook.Error("This Xcode handoff has ended.") }
        let view = try snapshot()
        if let original = request.before, view?.pid != original.pid || view?.birth != original.birth {
            reset()
            throw XcodeLook.Error("Xcode changed during the handoff. Check its windows before retrying.")
        }
        guard let view else { return .opening }
        if let closing = request.closing {
            return try request.confirmClose(closing, in: view)
        }
        let matches = view.matching(request.path)
        guard let target = matches.first else { return .opening }
        let previous = owned?.pid == view.pid && owned?.birth == view.birth ? owned?.window : nil
        let existing = request.before?.windows.contains(target.element) == true ||
            request.before?.matching(request.path).isEmpty == false
        let unique = matches.count == 1 && target.closeButton != nil
        let claim = unique && view.complete && request.before?.complete != false &&
            (existing == false || previous == target)
        owned = claim ? (view.pid, view.birth, target) : nil
        request.finished = true
        guard let previous, previous.path != request.path else {
            return claim ? .open : .unclaimed
        }
        guard let button = previous.closeButton, unique, view.complete,
              let original = request.before, original.complete,
              original.matching(previous.path) == [previous],
              view.matching(previous.path) == [previous] else { return .keptPrevious }
        guard let fresh = try snapshot(), fresh.pid == view.pid, fresh.birth == view.birth,
              fresh.matching(request.path) == [target] else {
            reset()
            throw XcodeLook.Error("The requested workspace changed. No window was closed.")
        }
        guard fresh.complete, fresh.matching(previous.path) == [previous] else { return .keptPrevious }

        // A timeout may mean the press was delivered. The old ownership is already
        // consumed and confirming the result never issues another press.
        let result = try press(button)
        guard result == .success else {
            throw XcodeLook.Error("Cannot confirm the previous Xcode window closed (AX \(result.rawValue)). Check it before continuing.")
        }
        request.closing = (previous, target)
        request.finished = false
        return .closing
    }
}
