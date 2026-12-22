import Foundation

// MARK: - Review

extension SetupState {
    func review(_ edits: [ClientConnection], approval: Bool?, lease: Bool?) throws -> [String] {
        var lines: [String] = []
        for row in edits {
            lines.append("\(row.title) · \(row.action.rawValue) in user settings")
            if let previous = row.previous { lines.append("  From  " + previous) }
            lines += ["  To    \(location.entry) serve", ""]
        }
        if let approval {
            if approval {
                try trust.validate()
                lines.append("🪄 XCTower Auto Approve · Enable for this account")
                lines += trust.review
                lines += ["The helper is signed locally.",
                          "macOS may ask for Keychain and Accessibility access."]
            } else {
                lines += ["Turn off Auto Approve and remove the helper.",
                          "Revoke Accessibility separately in System Settings."]
            }
            lines.append("")
        }
        if let lease {
            lines += lease
                ? ["🚦 XCTower Serialize · Take turns using Xcode",
                   "Auto Approve can close the previous agent’s window.",
                   "Without it, existing windows stay open."]
                : ["Turn off Serialize and let sessions work in parallel."]
            lines.append("Reconnect existing sessions after this change.")
        }
        return lines
    }
}
