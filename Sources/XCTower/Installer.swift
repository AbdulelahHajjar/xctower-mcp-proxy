import Core
import Foundation

struct Installer {
    let home: URL
    var source = (ApprovalInstallation.canonical(Bundle.main.executableURL!.path) ?? Bundle.main.executableURL!)
        .deletingLastPathComponent()
    var service: ([String]) throws -> [String]? = launchctl
    var verify: (URL, String) throws -> Void = verifyBinary
    var trustedHelper: (URL, String) -> Bool = {
        ApprovalInstallation.requirement(path: $0.path, rule: $1) != nil
    }
    var revision: (URL) throws -> Int = helperRevision
    var signHelper: (URL, URL, String) throws -> Void = { file, installed, selection in
        try Signing.sign(file, selection: selection, identifier: ApprovalInstallation.label, installed: installed)
    }
    var report: (String) -> Void = { print($0) }
    var confirmTrust: (ApprovalTrust) throws -> Void = { try $0.confirm() }
    private let files = FileManager.default
    private var state: URL { home.appendingPathComponent(".xctower") }
    private var local: URL { home.appendingPathComponent("bin/xctower") }
    private var payload: URL { state.appendingPathComponent("libexec/xctower-approver") }
    var marker: URL { state.appendingPathComponent("lease-required") }
    private var config: URL { state.appendingPathComponent("config.json") }

    @discardableResult
    func install(_ args: [String]) throws -> Bool {
        var attached = false
        var lease: Bool?
        var approve: Bool?
        var building = false
        var selfSign = false
        for arg in args {
            switch arg {
            case "--source" where building == false: building = true
            case "--self-sign" where selfSign == false: selfSign = true
            case "--lease", "--no-lease":
                guard lease == nil else { throw Failure(XCTower.usage) }
                lease = arg == "--lease"
            case "--auto-approve", "--no-auto-approve":
                guard approve == nil else { throw Failure(XCTower.usage) }
                approve = arg == "--auto-approve"
            default:
                throw Failure(XCTower.usage)
            }
        }
        guard building || selfSign == false else { throw Failure(XCTower.usage) }
        let input = source.appendingPathComponent("xctower")
        let companion = source.appendingPathComponent("xctower-approver")
        try verify(input, ApprovalInstallation.identifier)
        try verify(companion, ApprovalInstallation.label)
        _ = try InstallTransaction.inode(local.deletingLastPathComponent(), directory: true)
        if try InstallTransaction.inode(local) != nil { try verify(local, ApprovalInstallation.identifier) }
        try locked {
            let files = InstallTransaction()
            defer { files.clean() }
            let present = try InstallTransaction.inode(ApprovalInstallation.agent(in: home)) != nil
            let enrollment = try ApprovalInstallation.load(in: state)
            if enrollment != nil && present == false && approve == nil {
                throw Failure("Incomplete approval change. Run xctower attach-approver or xctower detach-approver.")
            }
            let enabled = approve ?? present
            attached = enabled
            try stageLease(lease, in: files)
            if enabled, let enrollment, enrollment.matchesEntry(local.path) == false {
                throw Failure("A different installation is enrolled. Detach its helper before switching to source.")
            }
            let reviewed = enabled ? try reviewTrust(for: local.path) : nil
            let selection = building ? try Signing.signingSelection(home: home, selfSign: selfSign) : nil
            try files.copy(input, to: local) { staged in
                if let selection {
                    try Signing.sign(
                        staged,
                        selection: selection,
                        identifier: ApprovalInstallation.identifier,
                        installed: local
                    )
                }
                try verify(staged, ApprovalInstallation.identifier)
            }
            if try InstallTransaction.inode(payload) != nil { try verify(payload, ApprovalInstallation.label) }
            try files.copy(companion, to: payload) { try verify($0, ApprovalInstallation.label) }
            if enabled || present || approve == false {
                try applyApproval(
                    enabled,
                    entry: local,
                    cellar: nil,
                    companion: companion,
                    changes: files,
                    reviewed: reviewed,
                    explicit: approve == true
                )
            } else {
                try commit(files)
            }
            print("MCP command: \(local.path) serve")
            print("Run \(local.path) doctor to check local settings.")
        }
        return attached
    }

    func configure(approval: Bool? = nil, lease: Bool? = nil) throws {
        try locked(approvalFiles: approval != nil) {
            let changes = InstallTransaction()
            defer { changes.clean() }
            changes.report = report
            guard let approval else {
                try stageLease(lease, in: changes)
                return try commit(changes)
            }
            if approval == false || source.appendingPathComponent("xctower").path == local.path {
                try applyApproval(approval, entry: local, cellar: nil, companion: payload, changes: changes)
            } else {
                let install = try location()
                try applyApproval(
                    approval,
                    entry: URL(fileURLWithPath: install.entry),
                    cellar: install.cellar,
                    companion: companion(for: install),
                    changes: changes
                )
            }
        }
    }
}

// MARK: - Private

private extension Installer {
    func locked(approvalFiles: Bool = true, _ operation: () throws -> Void) throws {
        let folders = [
            state.appendingPathComponent("libexec"),
            home.appendingPathComponent("Library"),
            home.appendingPathComponent("Library/LaunchAgents"), home.appendingPathComponent("Library/Application Support"),
            ApprovalInstallation.helper(in: home).deletingLastPathComponent()
        ]
        for dir in [state] + (approvalFiles ? folders : []) {
            _ = try InstallTransaction.inode(dir, directory: true)
        }
        try files.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(state.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("Cannot open XCTower settings.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw Failure("Finish the other XCTower installation first.") }
            throw Failure("Cannot lock XCTower settings: \(String(cString: strerror(errno)))")
        }
        // A concurrent fork can retain the open file description until exec.
        defer { flock(fd, LOCK_UN) }
        try operation()
    }

    func stageLease(_ enabled: Bool?, in changes: InstallTransaction) throws {
        let present = try InstallTransaction.inode(marker) != nil
        if present, try Data(contentsOf: marker).isEmpty == false { throw Failure("Invalid lease marker.") }
        if let enabled, enabled != present {
            try changes.write(enabled ? Data() : nil, to: marker)
        }
    }

    func commit(_ changes: InstallTransaction) throws {
        do { try changes.apply() }
        catch {
            try changes.rollback()
            throw error
        }
    }

    func reviewTrust(for entry: String) throws -> UserFile {
        let snapshot = try UserFile(config)
        let paths: [String]
        if let data = snapshot.bytes {
            guard let settings = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let saved = settings["trustedPaths"] as? [String] else {
                throw Failure("Invalid trustedPaths in ~/.xctower/config.json.")
            }
            paths = saved
        } else {
            paths = [entry]
        }
        let trust = ApprovalTrust(entry: entry, paths: paths)
        try trust.validate()
        try confirmTrust(trust)
        try snapshot.revalidate()
        return snapshot
    }

    func applyApproval(
        _ enabled: Bool,
        entry: URL,
        cellar: String?,
        companion: URL,
        changes: InstallTransaction,
        reviewed: UserFile? = nil,
        explicit: Bool = true
    ) throws {
        let approvalReview = try reviewed ?? (enabled ? reviewTrust(for: entry.path) : nil)
        let job = try ApprovalJob(home: home, service: service)
        if enabled == false && job.loaded {
            try job.unload(using: service, expected: job.legacy ? [local.path, "approve"] : job.arguments)
        }
        if enabled == false && job.registered {
            try removeRegularFile(job.agent)
        }
        let helper = ApprovalInstallation.helper(in: home)
        let exists = try InstallTransaction.inode(helper) != nil
        let snapshot = try approvalReview ?? UserFile(config)
        if job.registered && snapshot.bytes == nil && enabled { throw Failure("Restore the missing trust settings first.") }
        var settings: [String: Any] = ["trustedPaths": [entry.path]]
        if let data = snapshot.bytes {
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["trustedPaths"] is [String] else { throw Failure("Invalid trustedPaths in \(config.path).") }
            settings = json
        }
        let previous = try ApprovalInstallation.load(in: state)
        if exists {
            guard let rule = previous?.helperRule,
                  trustedHelper(helper, rule) else {
                throw Failure("Cannot verify the existing helper. Left \(helper.path) unchanged.")
            }
        }
        var replace = false
        if enabled {
            guard previous == nil || (previous?.matchesEntry(entry.path) == true && previous?.cellar == cellar) else {
                throw Failure("This installation is not enrolled. Check trustedPaths and detach the previous installation first.")
            }
            try PrivateLog.approver.open(in: state).close()
            try verify(companion, ApprovalInstallation.label)
            guard try revision(companion) == ApprovalInstallation.revision else {
                throw Failure("The helper payload and CLI do not match. Reinstall XCTower.")
            }
            let current = exists ? try revision(helper) : 0
            guard current <= ApprovalInstallation.revision else { throw Failure(ApprovalStatus.newer.message) }
            replace = current != ApprovalInstallation.revision
            if replace {
                guard explicit || job.legacy else {
                    throw Failure("Review the new approval helper and run swift setup.swift --auto-approve.")
                }
                report("Trust \(entry.path), including future updates and all clients using it.")
                report("Sign the approval helper locally and register it for this user.")
                fflush(nil)
                let saved = try Signing.signingSelection(home: home, selfSign: false)
                if previous != nil && saved == nil { throw Failure("Restore the saved signing identity before updating.") }
                guard let signer = try saved ?? Signing.signingSelection(home: home, selfSign: true) else {
                    throw Failure("Cannot select a signing key.")
                }
                let install = ApprovalInstallation(entry: entry.path, cellar: cellar, signer: signer)
                guard previous == nil || previous == install, install.helperRule != nil else {
                    throw Failure("The selected signing identity differs from the registered helper.")
                }
                if previous != install {
                    settings["approval"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(install))
                    try changes.write(try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]), to: config)
                }
                try changes.copy(companion, to: helper) { staged in
                    try signHelper(staged, helper, signer)
                    try verify(staged, ApprovalInstallation.label)
                    guard let rule = install.helperRule, trustedHelper(staged, rule) else {
                        throw Failure("Cannot verify the signed approval helper.")
                    }
                }
            }
            if job.registered == false || job.redirectsLog { try changes.write(job.plist, to: job.agent) }
        } else {
            if exists { try changes.write(nil, to: helper) }
            if settings.removeValue(forKey: "approval") != nil {
                try changes.write(try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]), to: config)
            }
        }
        let unload = enabled && job.loaded && (replace || job.redirectsLog)
        let load = enabled && (job.loaded == false || unload)
        if changes.isEmpty == false || unload || load {
            if enabled {
                try switchService(job, unload: unload, load: load, changes: changes, snapshot: snapshot)
            } else {
                try commit(changes)
            }
        }
        if enabled {
            guard try service(["print", job.job]) == job.arguments else { throw Failure("Helper registration changed.") }
        } else {
            report("Automatic approval is off. Revoke Accessibility separately in System Settings.")
        }
    }

    func switchService(
        _ job: ApprovalJob,
        unload: Bool,
        load: Bool,
        changes: InstallTransaction,
        snapshot: UserFile
    ) throws {
        let fd = open(
            state.appendingPathComponent("trust.lock").path,
            O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK,
            0o600
        )
        guard fd >= 0 else { throw Failure("Cannot inspect the trust lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw Failure("Another connection is starting. Wait for it before updating the helper.")
        }
        defer { flock(fd, LOCK_UN) }
        try StartupRecord.validate(fd)
        try StartupRecord.requireResolvedPress(state)
        try snapshot.revalidate()
        if unload {
            try job.unload(using: service, expected: job.legacy ? [local.path, "approve"] : job.arguments)
        }
        do {
            if unload { try snapshot.revalidate() }
            try changes.apply()
            if load { try job.load(using: service, expected: job.arguments) }
        } catch {
            do {
                if load { try job.unload(using: service, expected: job.arguments) }
                try changes.rollback()
                if unload {
                    try job.load(using: service, expected: job.legacy ? [local.path, "approve"] : job.arguments)
                }
            } catch {
                throw Failure("Recovery incomplete. Run xctower attach-approver. \(error.localizedDescription)")
            }
            throw error
        }
    }

    static func helperRevision(_ file: URL) throws -> Int {
        let value = try Signing.run(file.path, ["revision"], capture: true)
        guard let number = Int(value), number > 0 else { throw Failure("Invalid approval helper revision.") }
        return number
    }

    static func verifyBinary(_ path: URL, identifier: String) throws {
        guard FileManager.default.isExecutableFile(atPath: path.path) else {
            throw Failure("Missing executable at \(path.path).")
        }
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        check.arguments = ["--verify", "--strict", "-R=identifier \"\(identifier)\"", path.path]
        try check.run()
        check.waitUntilExit()
        guard check.terminationStatus == 0 else { throw Failure("Cannot verify \(path.path) as \(identifier).") }
    }

    static func launchctl(_ arguments: [String]) throws -> [String]? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        let output = Pipe()
        if arguments.first == "print" {
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
        }
        let finished = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in finished.signal() }
        try task.run()
        let inspection = arguments.first == "print" ? output.fileHandleForReading.readDataToEndOfFile() : Data()
        if finished.wait(timeout: .now() + 10) == .timedOut {
            if task.isRunning { task.terminate() }
            throw Failure("launchctl did not confirm completion. Check the service and retry.")
        }
        if task.terminationStatus == 0 {
            guard arguments.first == "print" else { return nil }
            return try registeredCommand(String(decoding: inspection, as: UTF8.self))
        }
        if arguments.first == "print", task.terminationStatus == 113 { return nil }
        throw Failure("launchctl \(arguments.joined(separator: " ")) failed (\(task.terminationStatus)).")
    }

}

// MARK: - Service inspection

extension Installer {
    static func registeredCommand(_ inspection: String) throws -> [String] {
        let fields = inspection.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let start = fields.firstIndex(of: "arguments = {"),
              let end = fields[start...].firstIndex(of: "}"), end > start + 1,
              fields.contains("program = " + fields[start + 1]) else {
            throw Failure("Cannot verify the registered approval command.")
        }
        return Array(fields[(start + 1)..<end])
    }
}
