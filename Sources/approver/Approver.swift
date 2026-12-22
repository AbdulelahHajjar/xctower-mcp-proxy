@preconcurrency import ApplicationServices
import Core
import Foundation
import Synchronization

@MainActor
package final class Approver {
    package static let revision = ApprovalInstallation.revision
    nonisolated private static let logFile = Mutex<FileHandle?>(nil)
    private var peer: ApprovalPeer?
    private var owner: ApprovalOwner?
    private var waiting: ((ApprovalStatus) -> Void)?
    static let debug = ProcessInfo.processInfo.environment["XCTOWER_DEBUG"] != nil
    private var observer: WindowObserver?
    private var requesterExit: DispatchSourceProcess?
    private var pendingRetry: Task<Void, Never>?
    private var session = ApprovalSession()
    var workspaces = WorkspaceHandoff()
    private var target: pid_t?
    private var lastAccess: Bool?
    private var lastBlocked: String?

    isolated deinit {
        requesterExit?.cancel()
        pendingRetry?.cancel()
    }

    package static func run(dumpWindows: Bool) throws {
        if dumpWindows {
            try setTimeout()
            try dump()
            return
        }
        try logFile.withLock { output in
            output = try PrivateLog.approver.open(in: URL(fileURLWithPath: XcodeMCP.stateDir))
        }
        log("xctower-approver starting")
        let approver = Approver()
        if approver.enrolled && approver.checkAccess() == false {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        let delegate = ApprovalListener(approver: approver)
        let listener = NSXPCListener(machServiceName: ApprovalInstallation.label)
        listener.delegate = delegate
        listener.resume()
        let lifecycle = XcodeLifecycle { event in approver.receive(event) }
        lifecycle.start()
        withExtendedLifetime((lifecycle, listener, delegate)) { CFRunLoopRun() }
        throw XcodeLook.Error("Approval event processing stopped.")
    }

    func disconnect(_ sender: ApprovalPeer) {
        guard sender === peer else { return }
        waiting?(.unavailable)
        waiting = nil
        peer = nil
        owner = nil
    }

    func prepare(
        _ sender: ApprovalPeer,
        xcode: pid_t,
        attempt: Int64,
        reply: @escaping (ApprovalStatus) -> Void
    ) {
        guard sender.isConnected else { return reply(.unavailable) }
        guard checkAccess() else { return reply(.access) }
        if xcode == 0 && attempt == 0 { return reply(.ready) }
        let request = ApprovalOwner(xcode: xcode, requester: sender.pid, attempt: attempt)
        let directory = URL(fileURLWithPath: XcodeMCP.stateDir)
        guard request.isActive(in: directory),
              let install = try? ApprovalInstallation.load(in: directory),
              install.clientRule(pid: sender.pid) != nil,
              XcodeMCP.loadTrustedPaths().contains(where: install.matchesEntry) else { return reply(.untrusted) }
        guard XcodeMCP.runningXcodePIDs() == [xcode], XcodeMCP.isXcode(xcode) else {
            return reply(.observing)
        }
        if peer === sender, owner == request, target == xcode, observer != nil {
            refresh("pending connection")
            return reply(.ready)
        }
        waiting?(.unavailable)
        peer = sender
        owner = request
        waiting = reply
        // The CLI may receive the launch notification first. Its bounded XPC
        // request stays pending until this process observes the same launch.
        guard target == xcode else { return }
        refresh("connection")
        respondIfReady()
    }
}

// MARK: - Private

private extension Approver {
    static func setTimeout() throws {
        let result = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 2)
        guard result == .success else {
            throw XcodeLook.Error("Cannot set Accessibility timeout (AX \(result.rawValue)).")
        }
    }

    var enrolled: Bool {
        let directory = URL(fileURLWithPath: XcodeMCP.stateDir)
        guard let install = try? ApprovalInstallation.load(in: directory) else { return false }
        return install.target() != nil
    }

    func respondIfReady() {
        guard pendingRetry == nil, let waiting else { return }
        self.waiting = nil
        guard lastAccess == true else { return waiting(.access) }
        waiting(observer != nil && target == owner?.xcode ? .ready : .observing)
    }

    func receive(_ event: XcodeLifecycle.Event) {
        switch event {
        case .changed(let state):
            detach()
            workspaces.reset()
            session.observe(state)
            target = nil
            lastBlocked = nil
            switch state {
            case .ready(let pid, _):
                target = pid
                attach()
                respondIfReady()
            case .ambiguous(let pids):
                respondIfReady()
                blocked("Multiple Xcode instances \(pids). Cannot select an approval target.")
            case .closed:
                respondIfReady()
            case .launching:
                break
            }
        case .activated, .woke:
            refresh("activation or wake")
        }
    }

    func refresh(_ event: String) {
        if observer == nil {
            attach()
        } else {
            inspect(event)
        }
    }

    func checkAccess() -> Bool {
        let access = AXIsProcessTrusted()
        if lastAccess != access {
            lastAccess = access
            if access {
                Self.log("Accessibility granted")
            } else {
                Self.log(
                    "Accessibility NOT granted. Enable xctower-approver in System Settings → Privacy & Security → Accessibility. " +
                    "If it is already enabled after a signing change, remove the old entry and add the installed helper again."
                )
            }
        }
        if access == false {
            workspaces.reset()
            detach()
        }
        return access
    }

    func detach() {
        requesterExit?.cancel()
        requesterExit = nil
        pendingRetry?.cancel()
        pendingRetry = nil
        observer = nil
    }

    func attach(_ registration: WindowRegistration = WindowRegistration()) {
        guard enrolled, checkAccess(), observer == nil, pendingRetry == nil, let pid = target else { return }
        guard XcodeMCP.runningXcodePIDs() == [pid], XcodeMCP.isXcode(pid) else {
            blocked("Cannot verify Xcode pid \(pid).")
            return
        }
        do {
            if registration.isRetry { Self.log("Retrying observer registration for Xcode pid \(pid).") }
            try Self.setTimeout()
            observer = try ScanWatchdog.monitor(
                onStall: { Self.log("Accessibility registration stalled for Xcode pid \(pid).") }
            ) {
                try WindowObserver(pid: pid, registration: registration) { [weak self] event in self?.inspect(event) }
            }
            lastBlocked = nil
            Self.log("Observing Xcode pid \(pid)")
            inspect("initial snapshot")
        } catch {
            if let failure = error as? WindowObserver.Error,
               let retry = registration.retry(after: failure.status), checkAccess() {
                Self.log("\(failure.localizedDescription) Scheduling one retry for Xcode pid \(pid).")
                scheduleRetry(retry)
                return
            }
            blocked(error.localizedDescription)
            _ = checkAccess()
        }
    }

    func scheduleRetry(_ registration: WindowRegistration) {
        pendingRetry = Task { [weak self] in
            do {
                try await Task.sleep(for: WindowRegistration.retryDelay)
            } catch is CancellationError {
                return
            } catch {
                self?.pendingRetry = nil
                self?.blocked("Cannot schedule the observer retry.")
                return
            }
            guard let self, Task.isCancelled == false else { return }
            pendingRetry = nil
            defer { respondIfReady() }
            attach(registration)
        }
    }

    /// A requester can exit without Xcode changing focus or creating another window.
    func watchExit(of pid: pid_t?) {
        if requesterExit?.handle == pid.map(UInt.init) { return }
        requesterExit?.cancel()
        requesterExit = nil
        guard let pid else { return }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setRegistrationHandler { [weak self] in
            // Exit can race registration. Recheck after the kernel installs the source.
            DispatchQueue.main.async {
                do {
                    if try ApprovalOwner.birth(pid) == nil { self?.inspect("requester exited during registration") }
                } catch {
                    self?.blocked("Cannot check the Xcode requester’s process.")
                }
            }
        }
        source.setEventHandler { [weak self] in
            DispatchQueue.main.async { self?.inspect("requester exited") }
        }
        requesterExit = source
        source.activate()
    }

    func inspect(_ event: String) {
        guard enrolled else {
            detach()
            return
        }
        guard let pid = target, observer != nil, checkAccess() else { return }
        do {
            let result = try ScanWatchdog.monitor(
                onStall: { Self.log("Accessibility inspection stalled for Xcode pid \(pid). Check the trust dialog.") }
            ) {
                let (look, dialogs) = try XcodeLook.snapshot {
                    let look = try XcodeLook(pid: pid)
                    guard look.blind == false else {
                        throw XcodeLook.Error("Accessibility listed no Xcode windows but \(look.onScreen.count) are visible.")
                    }
                    return (look, try look.windows.compactMap(ApprovalDialog.read))
                }
                if Self.debug {
                    Self.log("\(event) windows=\(look.windows.count) dialogs=\(dialogs.count)")
                    for dialog in dialogs {
                        let pid = dialog.requestPID
                        let paths = dialog.texts.flatMap { $0.split(whereSeparator: \.isNewline) }
                            .filter { $0.hasPrefix(XcodeMCP.pathLinePrefix) }.count
                        Self.log("Candidate pid=\(pid ?? 0) paths=\(paths) buttons=\(dialog.buttons.count)")
                    }
                }
                guard dialogs.isEmpty == false else {
                    watchExit(of: nil)
                    return ScanResult.noDialog
                }
                guard checkAccess(), XcodeMCP.runningXcodePIDs() == [pid], XcodeMCP.isXcode(pid) else {
                    return .blocked("Cannot confirm Xcode identity and access before approval.")
                }
                let directory = URL(fileURLWithPath: XcodeMCP.stateDir)
                guard let install = try ApprovalInstallation.load(in: directory),
                      let targetPath = install.target() else {
                    return .blocked("Cannot verify the enrolled installation.")
                }
                let paths = XcodeMCP.loadTrustedPaths()
                let trusted = paths.map { install.matchesEntry($0) ? targetPath : $0 }
                if waiting != nil, let owner {
                    session.excludeExistingRequests(dialogs, from: owner.requester)
                }
                if dialogs.count == 1, let dialog = dialogs.first, paths.contains(where: install.matchesEntry) {
                    if let result = try session.declineIfExpired(
                        dialog,
                        install: install,
                        exited: { [weak self] requester in
                            let exited = try ApprovalOwner.birth(requester) == nil
                            self?.watchExit(of: exited ? nil : requester)
                            return exited
                        },
                        reread: {
                            let current = try XcodeLook(pid: pid).windows.compactMap(ApprovalDialog.read)
                            guard current.count == 1, AXIsProcessTrusted(),
                                  XcodeMCP.runningXcodePIDs() == [pid], XcodeMCP.isXcode(pid),
                                  try ApprovalInstallation.load(in: directory) == install,
                                  install.target()?.utf8.elementsEqual(targetPath.utf8) == true,
                                  XcodeMCP.loadTrustedPaths().contains(where: install.matchesEntry) else { return nil }
                            return current.first
                        },
                        press: { AXUIElementPerformAction($0, kAXPressAction as CFString) }
                    ) {
                        return result
                    }
                } else {
                    watchExit(of: nil)
                }
                let owner = self.owner
                let peer = self.peer
                return session.decide(
                    dialogs,
                    trusted: trusted,
                    executable: XcodeMCP.executablePath,
                    press: { button in
                        guard let original = dialogs.first, let requester = original.requestPID else {
                            throw XcodeLook.Error("No requester for Xcode approval.")
                        }
                        guard let fresh = try ApprovalDialog.read(original.window),
                              fresh.buttons == [button], fresh.requestPID == requester,
                              let client = XcodeMCP.executablePath(requester),
                              let displayed = XcodeMCP.approvedPath(in: fresh.texts, trusted: trusted),
                              displayed.utf8.elementsEqual(client.utf8),
                              try ApprovalInstallation.load(in: directory) == install,
                              paths.elementsEqual(XcodeMCP.loadTrustedPaths(), by: { $0.utf8.elementsEqual($1.utf8) }),
                              install.target()?.utf8.elementsEqual(targetPath.utf8) == true,
                              AXIsProcessTrusted(), XcodeMCP.runningXcodePIDs() == [pid], XcodeMCP.isXcode(pid) else {
                            throw XcodeLook.Error("The approval target changed.")
                        }
                        let attempt = try fresh.verifiedAttempt(
                            original: original,
                            managed: install.isManaged(client, pid: requester)
                        ) {
                            guard let owner, let peer, peer.isConnected,
                                  peer.pid == requester, owner.xcode == pid, owner.requester == requester,
                                  paths.contains(where: install.matchesEntry), install.clientRule(pid: requester) != nil,
                                  owner.isActive(in: directory) else { return nil }
                            return owner.attempt
                        }
                        let record = directory.appendingPathComponent("pending-press.json")
                        return try ApprovalRecord(xcode: pid, requester: requester, attempt: attempt).perform(at: record) {
                            AXUIElementPerformAction(button, kAXPressAction as CFString)
                        }
                    }
                )
            }
            switch result {
            case .declined(let request):
                Self.log("\(event): Don’t Allow press accepted for expired XCTower pid \(request).")
                lastBlocked = nil
            case .pressed(let request):
                Self.log("\(event): Allow press accepted for pid \(request). Connection unconfirmed.")
                lastBlocked = nil
            case .uncertain(let request):
                Self.log("\(event): Allow outcome unknown for pid \(request). Check Xcode before acting.")
            case .blocked(let reason):
                blocked(reason)
            case .noDialog:
                lastBlocked = nil
            case .alreadyAttempted:
                break
            }
        } catch is POSIXError {
            blocked("Cannot verify process or approval state. Leaving the Xcode dialog untouched.")
        } catch {
            blocked((error as? XcodeLook.Error)?.errorDescription ?? "Cannot inspect the approval settings.")
            _ = checkAccess()
        }
    }

    func blocked(_ reason: String) {
        if reason != lastBlocked { Self.log("Blocked: \(reason)") }
        lastBlocked = reason
    }
}

// MARK: - Logging

extension Approver {
    nonisolated static func log(_ message: String) {
        let uptime = ProcessInfo.processInfo.systemUptime
        let line = "[\(Date().ISO8601Format())] [\(uptime)] \(message)\n"
        logFile.withLock { output in
            try? output?.write(contentsOf: Data(line.utf8))
        }
    }

    /// The diagnostic never traverses editor content or requests titles and values.
    private static func dump() throws {
        guard AXIsProcessTrusted() else { throw XcodeLook.Error("Accessibility NOT granted to xctower-approver.") }
        let pids = XcodeMCP.runningXcodePIDs()
        guard pids.isEmpty == false else { throw XcodeLook.Error("Xcode not running.") }
        for pid in pids {
            guard XcodeMCP.isXcode(pid) else { throw XcodeLook.Error("Cannot verify Xcode.") }
            let look = try XcodeLook(pid: pid)
            print(XcodeLook.summary(accessible: look.windows.count, visible: look.onScreen.count))
        }
    }
}
