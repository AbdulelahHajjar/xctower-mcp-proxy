import Core
import Foundation

// MARK: - WorkspaceHandoff.Request

extension WorkspaceHandoff {
    struct Request {
        let path: String
        let before: WorkspaceSnapshot?
        var closing: (previous: WorkspaceWindow, target: WorkspaceWindow)?
        var finished = false

        mutating func confirmClose(
            _ pair: (previous: WorkspaceWindow, target: WorkspaceWindow),
            in view: WorkspaceSnapshot
        ) throws -> WorkspaceStatus {
            guard view.matching(path) == [pair.target] else {
                throw XcodeLook.Error("The requested workspace changed during close. Check Xcode before continuing.")
            }
            let remaining = view.matching(pair.previous.path)
            if view.windows.contains(pair.previous.element) {
                guard remaining == [pair.previous] else {
                    throw XcodeLook.Error("Check the previous Xcode window for a dialog or a change. No further close was sent.")
                }
                return .closing
            }
            finished = true
            return remaining.isEmpty ? .open : .keptPrevious
        }
    }
}
