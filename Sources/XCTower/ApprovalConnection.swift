import Core
import Foundation

/// Pin the helper for the duration of one bridge startup or project handoff.
@MainActor
final class ApprovalConnection {
    private let connection: NSXPCConnection
    private let path: String
    private var pending: ((ApprovalStatus) -> Void)?
    private var workspaceReply: ((Result<WorkspaceStatus, Failure>) -> Void)?
    private var timeout: DispatchSourceTimer?
    var interrupted: (() -> Void)?

    convenience init(home: URL, installation: ApprovalInstallation) throws {
        let path = ApprovalInstallation.helper(in: home).path
        guard let rule = installation.helperRule,
              let requirement = ApprovalInstallation.requirement(path: path, rule: rule) else {
            throw Failure(ApprovalStatus.unavailable.message)
        }
        self.init(
            connection: NSXPCConnection(machServiceName: ApprovalInstallation.label),
            path: path,
            requirement: requirement
        )
    }

    init(connection: NSXPCConnection, path: String, requirement: String) {
        self.connection = connection
        self.path = path
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: ApprovalService.self)
        connection.invalidationHandler = { @Sendable [weak self] in
            DispatchQueue.main.async { self?.disconnected() }
        }
        connection.interruptionHandler = { @Sendable [weak self] in
            DispatchQueue.main.async { self?.disconnected() }
        }
        connection.resume()
    }

    func prepare(_ owner: ApprovalOwner?, reply: @escaping (ApprovalStatus) -> Void) {
        guard pending == nil else { return reply(.unavailable) }
        pending = reply
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 15)
        timer.setEventHandler { [weak self] in self?.respond(.unavailable) }
        timeout = timer
        timer.activate()
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable [weak self] _ in
            DispatchQueue.main.async { self?.respond(.unavailable) }
        }
        guard let service = proxy as? ApprovalService else { return respond(.unavailable) }
        service.prepare(
            ApprovalInstallation.revision,
            xcode: owner?.xcode ?? 0,
            attempt: owner?.attempt ?? 0
        ) { [weak self] raw in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard verified else {
                    return respond(.unavailable)
                }
                respond(ApprovalStatus(rawValue: raw) ?? .unavailable)
            }
        }
    }

    static func probe(home: URL, tick: () throws -> Void = {}) throws -> ApprovalStatus {
        let directory = home.appendingPathComponent(".xctower")
        guard let install = try ApprovalInstallation.load(in: directory) else {
            throw Failure("Automatic approval is detached.")
        }
        let client = try ApprovalConnection(home: home, installation: install)
        defer { client.close() }
        return try client.check(tick: tick)
    }

    func check(tick: () throws -> Void = {}) rethrows -> ApprovalStatus {
        var status: ApprovalStatus?
        prepare(nil) { status = $0 }
        let deadline = Date(timeIntervalSinceNow: 16)
        while status == nil && Date() < deadline {
            try tick()
            _ = RunLoop.main.run(mode: .default, before: min(deadline, Date(timeIntervalSinceNow: 0.08)))
        }
        return status ?? .unavailable
    }

    /// Use only after a successful revision and peer check on this same connection.
    func handoff(opening: String?) throws -> WorkspaceStatus {
        guard verified, workspaceReply == nil else { throw Failure(ApprovalStatus.unavailable.message) }
        var response: Result<WorkspaceStatus, Failure>?
        workspaceReply = { response = $0 }
        defer { workspaceReply = nil }
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable [weak self] _ in
            DispatchQueue.main.async { self?.failHandoff() }
        }
        guard let service = proxy as? ApprovalService else { throw Failure(ApprovalStatus.unavailable.message) }
        service.handoff(ApprovalInstallation.revision, opening: opening, deadline: deadline) { [weak self] value, problem in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard verified, let value, let status = WorkspaceStatus(rawValue: value), problem == nil else {
                    workspaceReply?(.failure(Failure(problem ?? ApprovalStatus.unavailable.message)))
                    return
                }
                workspaceReply?(.success(status))
            }
        }
        while response == nil && ProcessInfo.processInfo.systemUptime < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        guard let response else { throw Failure("The helper timed out. Check the Xcode windows before retrying.") }
        return try response.get()
    }

    func close() {
        workspaceReply = nil
        pending = nil
        interrupted = nil
        timeout?.cancel()
        timeout = nil
        connection.invalidate()
    }

    isolated deinit { close() }
}

// MARK: - Private

private extension ApprovalConnection {
    var verified: Bool {
        connection.effectiveUserIdentifier == getuid() &&
            XcodeMCP.executablePath(connection.processIdentifier) == path
    }

    func failHandoff() {
        workspaceReply?(.failure(Failure("Lost contact with the helper. Check Xcode before retrying.")))
    }

    func disconnected() {
        failHandoff()
        if pending != nil { respond(.unavailable) }
        else { interrupted?() }
    }

    func respond(_ status: ApprovalStatus) {
        timeout?.cancel()
        timeout = nil
        let reply = pending
        pending = nil
        reply?(status)
    }
}
