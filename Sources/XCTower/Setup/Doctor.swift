import Core
import Foundation

@MainActor
struct Doctor {
    let installer: Installer
    var locate: (Installer) throws -> ApprovalInstallation = { try $0.location() }
    var xcode = XcodePrerequisite()

    func run() -> Bool {
        let home = installer.home
        let location: ApprovalInstallation
        do {
            location = try locate(installer)
            try installer.validatePayload(location)
            success("Installation", location.cellar == nil ? "Source verified" : "Homebrew verified")
        } catch {
            return stop("Installation", error)
        }
        do {
            success("Xcode", try xcode.inspect())
        } catch {
            return stop("Xcode", error)
        }
        installer.report("· Check manually in Xcode → Settings → Intelligence → Model Context Protocol")
        installer.report("  Allow External Agents to Use Xcode Tools → While Xcode is Open")
        installer.report("")

        var healthy = true
        func check(_ name: String, read: () throws -> String?) {
            do {
                if let value = try read() { success(name, value) }
            } catch {
                healthy = false
                installer.report("! \(name) · \(error.localizedDescription)")
            }
        }
        for client in CodingClient.allCases {
            check(client.title) {
                guard let row = try client.inspect(home: home, entry: location.entry) else { return nil }
                guard row.executable != nil else { throw Failure("User entry found. Check the CLI on PATH.") }
                switch row.action {
                case .add: return "Not configured · Run xctower setup"
                case .migrate: return "\(row.key) · Apple bridge bypasses XCTower · Run xctower setup"
                case .configured: return "\(row.key) · XCTower in user settings"
                case .repair: throw Failure("Run xctower setup to repair the XCTower path.")
                }
            }
        }
        check("🪄 XCTower Auto Approve") {
            guard try installer.inspectApproval() != nil else { return "Off · approve in Xcode" }
            return "Helper registered · Check Accessibility with xctower approver-status"
        }
        check("🚦 XCTower Serialize") {
            let enabled = try installer.leaseEnabled()
            let current = try SetupState.lease(home: home).inspect()
            let ownership = current.map { "held by pid \($0.pid)" } ?? "free"
            return (enabled ? "Enabled" : "Off · parallel sessions") + " · Xcode is \(ownership)"
        }
        check("Startup") {
            try StartupRecord.inspect(home.appendingPathComponent(".xctower"))
            return "No active startup, handoff or unconfirmed Allow click"
        }
        installer.report("Local checks only. Xcode connectivity and Accessibility were not tested.")
        return healthy
    }
}

// MARK: - Private

private extension Doctor {
    func stop(_ name: String, _ error: Error) -> Bool {
        installer.report("! \(name) · \(error.localizedDescription)")
        installer.report("  Settings skipped. Run xctower doctor again.")
        return false
    }

    func success(_ name: String, _ value: String) {
        let neutral = value.hasPrefix("Not configured") || value.contains("bypasses")
        let color = isatty(STDOUT_FILENO) == 1 && getenv("NO_COLOR") == nil
        let mark = neutral ? "·" : color ? "\u{1b}[32m✓\u{1b}[0m" : "✓"
        installer.report("\(mark) \(name) · \(value)")
    }
}
