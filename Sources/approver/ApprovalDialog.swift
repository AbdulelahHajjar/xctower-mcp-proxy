import ApplicationServices
import Core
import Foundation

struct ApprovalDialog {
    let window: AXUIElement
    let texts: [String]
    let buttons: [AXUIElement]
    var declineButtons: [AXUIElement] = []

    static func read(_ window: AXUIElement) throws -> Self? {
        if let title = try XcodeLook.title(window), title.isEmpty == false { return nil }
        guard try XcodeLook.isDialog(window) else { return nil }
        let elements = try XcodeLook.elements(in: window, limit: 600)
        var texts = [String]()
        var buttons = [AXUIElement]()
        var declineButtons = [AXUIElement]()
        for element in elements {
            switch try XcodeLook.role(element) {
            case kAXStaticTextRole:
                if let value = try XcodeLook.value(element) { texts.append(value) }
            case kAXButtonRole:
                switch try XcodeLook.title(element) {
                case "Allow": buttons.append(element)
                case "Don’t Allow": declineButtons.append(element)
                default: break
                }
            default:
                break
            }
        }
        return Self(window: window, texts: texts, buttons: buttons, declineButtons: declineButtons)
    }

    var requestPID: pid_t? {
        var found: pid_t?
        for text in texts {
            let lines = text.split(whereSeparator: \.isNewline)
            for line in lines where line.hasPrefix("PID:") {
                let digits = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
                guard lines.contains(where: { $0.hasPrefix(XcodeMCP.pathLinePrefix) }),
                      let pid = pid_t(digits), pid > 0, String(pid) == digits,
                      found == nil || found == pid else { return nil }
                found = pid
            }
        }
        return found
    }

    func managedRequest(for install: ApprovalInstallation) -> pid_t? {
        guard buttons.count == 1, declineButtons.count == 1, buttons != declineButtons,
              texts.contains("Allow “xctower” to access Xcode?"),
              let pid = requestPID, pid > 1,
              let path = XcodeMCP.displayedPath(in: texts) else { return nil }
        let lines = texts.flatMap { $0.split(whereSeparator: \.isNewline) }
        guard lines.filter({ $0.hasPrefix("PID:") }).count == 1,
              lines.filter({ $0.hasPrefix("Path:") }).count == 1,
              lines.filter({ $0.hasPrefix("Signed by:") }) == ["Signed by: \(ApprovalInstallation.identifier)"]
        else { return nil }

        // Homebrew can replace the opt link and remove the original keg while
        // Xcode still displays its path. Old kegs are eligible only for denial.
        if install.matchesEntry(path) { return pid }
        guard let rack = install.cellar else { return nil }
        let keg = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
        guard keg.lastPathComponent != ".", keg.lastPathComponent != "..",
              keg.deletingLastPathComponent().path.utf8.elementsEqual(rack.utf8),
              keg.appendingPathComponent("bin/xctower").path.utf8.elementsEqual(path.utf8) else { return nil }
        return pid
    }

    /// Custom executables have no startup handshake. They still need the access question on both reads.
    func verifiedAttempt(original: Self, managed: Bool, activeAttempt: () -> Int64?) throws -> Int64? {
        if managed {
            guard let attempt = activeAttempt() else {
                throw XcodeLook.Error("No matching active XCTower startup. Check for a stale prompt.")
            }
            return attempt
        }
        guard original.hasAccessQuestion, hasAccessQuestion else {
            throw XcodeLook.Error("Cannot verify the Xcode access question for a custom executable.")
        }
        return nil
    }
}

// MARK: - Private

private extension ApprovalDialog {
    var hasAccessQuestion: Bool { texts.contains { $0.contains("to access Xcode?") } }
}
