import ApplicationServices
import Core
import Foundation

/// Attempted windows belong to one Xcode lifetime. A temporarily incomplete AX window
/// list does not prove that an old dialog was destroyed.
struct ApprovalSession {
    private var attempted = Set<AXUIElement>()
    private var declined = Set<AXUIElement>()
    private var generation: UInt64?

    mutating func observe(_ state: XcodeLifecycle.State) {
        switch state {
        case .ready(_, let current):
            if generation != current {
                attempted.removeAll()
                declined.removeAll()
            }
            generation = current
        case .closed:
            self = ApprovalSession()
        case .ambiguous, .launching:
            break
        }
    }

    /// These dialogs predate the new bridge. Reusing a PID cannot turn them
    /// into requests from the new handshake.
    mutating func excludeExistingRequests(_ dialogs: [ApprovalDialog], from requester: pid_t) {
        for dialog in dialogs where dialog.requestPID == requester {
            attempted.insert(dialog.window)
        }
    }

    /// A dead requester cannot complete a handshake. Declining releases the dialog
    /// without granting access whose scope or lifetime Xcode may change.
    mutating func declineIfExpired(
        _ dialog: ApprovalDialog,
        install: ApprovalInstallation,
        exited: (pid_t) throws -> Bool,
        reread: () throws -> ApprovalDialog?,
        press: (AXUIElement) -> AXError
    ) throws -> ScanResult? {
        guard let pid = dialog.managedRequest(for: install), try exited(pid) else { return nil }
        guard declined.contains(dialog.window) == false else { return .alreadyAttempted }
        attempted.insert(dialog.window)
        guard let fresh = try reread(), fresh.window == dialog.window,
              fresh.managedRequest(for: install) == pid,
              fresh.texts.elementsEqual(dialog.texts, by: { $0.utf8.elementsEqual($1.utf8) }),
              fresh.buttons == dialog.buttons, fresh.declineButtons == dialog.declineButtons,
              let button = fresh.declineButtons.first, try exited(pid) else {
            return .blocked("The expired Xcode access request changed.")
        }
        declined.insert(dialog.window)
        let result = press(button)
        guard result == .success else {
            return .blocked("Could not confirm Don’t Allow for pid \(pid) (AX \(result.rawValue)).")
        }
        return .declined(pid)
    }

    mutating func decide(
        _ dialogs: [ApprovalDialog],
        trusted: [String],
        executable: (pid_t) -> String?,
        press: (AXUIElement) throws -> AXError
    ) -> ScanResult {
        guard let dialog = dialogs.first else { return .noDialog }
        guard dialogs.count == 1 else { return .blocked("Multiple Xcode approval dialogs.") }
        guard attempted.contains(dialog.window) == false else { return .alreadyAttempted }
        guard let path = XcodeMCP.approvedPath(in: dialog.texts, trusted: trusted) else {
            return .blocked("No unique trusted path in the Xcode approval dialog.")
        }
        guard dialog.buttons.count == 1, let button = dialog.buttons.first else {
            return .blocked("No unique Allow button in the Xcode approval dialog.")
        }
        guard let pid = dialog.requestPID, let binary = executable(pid),
              binary.utf8.elementsEqual(path.utf8) else {
            return .blocked("Cannot match the displayed PID to the live trusted executable.")
        }

        // A messaging timeout can occur after Xcode has already handled the press.
        attempted.insert(dialog.window)
        let result: AXError
        do {
            result = try press(button)
        } catch let error as XcodeLook.Error {
            return .blocked(error.localizedDescription)
        } catch {
            return .blocked("Cannot verify approval state. Inspect the Xcode prompt.")
        }
        switch result {
        case .success: return .pressed(pid)
        case .cannotComplete: return .uncertain(pid)
        default: return .blocked("Allow failed for pid \(pid) (AX \(result.rawValue)).")
        }
    }
}
