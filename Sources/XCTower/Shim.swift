import Core
import Foundation

// The client owns the stdio session. The Xcode bridge and its trust lock are shorter lived.
// Each bridge has a distinct epoch so a late reply can never complete the next bridge's call.

func encode(_ obj: [String: Any]) -> String? {
    guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
    return String(data: d, encoding: .utf8)
}
func decode(_ line: String) -> [String: Any]? {
    guard let d = line.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}

@MainActor
final class Shim {
    let lease: Lease
    let requiresLease: Bool
    let directory: URL
    let bridgePath: (pid_t) -> String?
    let emit: @MainActor (String) -> Void
    private let log: FileHandle?
    private let debug: Bool
    private let waitLimit: TimeInterval
    private let readLimit: TimeInterval

    convenience init(home: URL) throws {
        let directory = home.appendingPathComponent(".xctower")
        let log = try PrivateLog.shim.open(in: directory)
        self.init(
            directory: directory,
            lease: SetupState.lease(home: home),
            requiresLease: FileManager.default.fileExists(atPath: directory.appendingPathComponent("lease-required").path),
            log: log
        )
    }

    init(
        directory: URL,
        lease: Lease,
        requiresLease: Bool,
        bridgePath: @escaping (pid_t) -> String? = XcodeMCP.bridgePath,
        log: FileHandle? = nil,
        waitLimit: TimeInterval = 30,
        readLimit: TimeInterval = 60,
        emit: @escaping @MainActor (String) -> Void = Shim.writeLine
    ) {
        self.directory = directory
        self.lease = lease
        self.requiresLease = requiresLease
        self.bridgePath = bridgePath
        self.emit = emit
        self.log = log
        debug = ProcessInfo.processInfo.environment["XCTOWER_DEBUG"] != nil
        self.waitLimit = waitLimit
        self.readLimit = readLimit
    }

    // All outbound requests share one numeric sequence. Client IDs are opaque.
    let initID = 1
    var nextID = 2
    var discoveryID: Int?
    var initialized = false

    var bridge: Process?
    var bridgeStdin: FileHandle?
    var bridgeReady = false        // internal handshake + a warm tools/list succeeded → tools available
    private var state: XcodeLifecycle.State = .closed
    private var trustLock: TrustLock?
    private var helper: ApprovalConnection?
    var activeApproval: ApprovalOwner? { trustLock?.owner }
    private var handoffDuringStartup = false
    private var waitDiagnostic: DispatchSourceTimer?
    private var bridgeExit: DispatchSemaphore?
    private var readDeadlines = [Int: DispatchSourceTimer]()
    private(set) var overdue = false
    var windowRequests: [Int: TimeInterval] = [:]
    var listedTurn: TimeInterval?
    var epoch = 0                  // invalidates callbacks from a superseded bridge
    private(set) var pendingToolLists: [(line: String, deadline: DispatchSourceTimer)] = []
    var isCodex = false
    var catalogURL: URL { directory.appendingPathComponent("tool-catalog.json") }
    let toolListHoldLimit: TimeInterval = 10
    var inFlight: [Int: AnyHashable] = [:]    // ids of the agent's requests the bridge hasn't answered

    private(set) var lastSpawnFailure: String?
    private var failureStage = ConnectionStage.failed
    private let rejected = "Xcode closed the connection before discovery. Check that a project is open and focused."

    var connectionStage: ConnectionStage {
        switch state {
        case .closed: return .closed
        case .ambiguous: return .ambiguous
        case .launching: return .launching
        case .ready:
            if lastSpawnFailure != nil { return failureStage }
            if helper != nil && bridge == nil { return .approver }
            if bridge != nil { return initialized ? .discovering : .initializing }
            return trustLock == nil ? .disconnected : .queued
        }
    }

    func dlog(_ s: String) { if debug { FileHandle.standardError.write(Data("[shim \(ProcessInfo.processInfo.systemUptime)] \(s)\n".utf8)) } }

    func shimLog(_ s: String) {
        dlog(s)
        guard let log else { return }
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] [pid \(getpid())] \(s)\n"
        _ = line.withCString { write(log.fileDescriptor, $0, strlen($0)) }
    }

    // MARK: agent-facing output

    static func writeLine(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    func sendAgentRaw(_ line: String) {
        emit(line)
    }
    func sendAgent(_ obj: [String: Any]) { if let s = encode(obj) { sendAgentRaw(s) } }
    func listChanged() { sendAgent(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"]) }

    // MARK: bridge lifecycle

    /// The newline commits a request. Recheck ownership before each nonblocking
    /// chunk, and never wait for pipe capacity under the cross-process lock.
    func writeBridge(_ line: String, turn: TimeInterval? = nil) {
        guard let handle = bridgeStdin else {
            stopBridge()
            return
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        let fd = handle.fileDescriptor
        do {
            try Data((line + "\n").utf8).withUnsafeBytes { data in
                var offset = 0
                while offset < data.count {
                    let writeChunk = {
                        let n = Darwin.write(fd, data.baseAddress! + offset, data.count - offset)
                        return (n, errno)
                    }
                    let (written, failure) = try turn.map { try lease.asOwner(since: $0, writeChunk) } ?? writeChunk()
                    if written > 0 {
                        offset += written
                        continue
                    }
                    if failure == EINTR { continue }
                    guard failure == EAGAIN else { throw Failure(String(cString: strerror(failure))) }
                    var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let remaining = deadline - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0, poll(&descriptor, 1, Int32(remaining * 1000)) > 0 else {
                        throw Failure("Xcode stopped reading MCP requests.")
                    }
                }
            }
        } catch {
            if bridgeReady {
                shimLog("Bridge write ended.")
                stopBridge()
            } else {
                failStartup("Bridge write ended: \(error.localizedDescription)")
            }
        }
    }

    func forward(_ line: String, turn: TimeInterval? = nil) {
        guard var msg = decode(line) else { return }
        if let method = msg["method"] as? String, let id = msg["id"] as? AnyHashable {
            let params = msg["params"] as? [String: Any]
            let windows = method == "tools/call" && params?["name"] as? String == "XcodeListWindows"
            if windows || method == "tools/list" { boundRead(nextID) }
            if windows, requiresLease {
                listedTurn = nil
                windowRequests.removeAll()
                windowRequests[nextID] = try? lease.listingTurn()
            }
            inFlight[nextID] = id
            msg["id"] = nextID
            nextID += 1
        } else if msg["method"] as? String == "notifications/cancelled",
                  var params = msg["params"] as? [String: Any],
                  let id = params["requestId"] as? AnyHashable {
            guard let sent = inFlight.first(where: { $0.value == id })?.key else { return }
            inFlight.removeValue(forKey: sent)
            windowRequests.removeValue(forKey: sent)
            readDeadlines.removeValue(forKey: sent)?.cancel()
            params["requestId"] = sent
            msg["params"] = params
        }
        if let encoded = encode(msg) { writeBridge(encoded, turn: turn) }
    }

    /// Only bound discovery reads. Project operations can be long-running and have side effects.
    private func boundRead(_ request: Int) {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + readLimit)
        timer.setEventHandler { [weak self] in
            guard let self, let client = inFlight.removeValue(forKey: request) else { return }
            readDeadlines.removeValue(forKey: request)?.cancel()
            windowRequests.removeValue(forKey: request)
            sendError(client.base, "Xcode did not answer the listing request. Check Xcode and reconnect this client.", state: "timeout")
            sendBridgeInternal(["method": "notifications/cancelled", "params": ["requestId": request]])
        }
        readDeadlines[request] = timer
        timer.activate()
    }

    func sendBridgeInternal(_ fields: [String: Any]) {
        var m = fields; m["jsonrpc"] = "2.0"
        if let s = encode(m) { writeBridge(s) }
    }
    func toolCatalog(_ value: Any?) -> [[String: Any]]? {
        guard let tools = value as? [[String: Any]], tools.isEmpty == false,
              tools.allSatisfy({ tool in
                  guard let name = tool["name"] as? String, name.isEmpty == false,
                        let schema = tool["inputSchema"] as? [String: Any] else { return false }
                  return schema["type"] as? String == "object"
              }) else { return nil }
        return tools
    }

    func rememberCatalog(_ tools: [[String: Any]]) {
        do {
            let data = try JSONSerialization.data(withJSONObject: tools, options: .sortedKeys)
            if (try? Data(contentsOf: catalogURL)) != data {
                try data.write(to: catalogURL, options: .atomic)
            }
        } catch {
            shimLog("Could not save Xcode tool catalog.")
        }
    }

    func cachedCatalog() -> [[String: Any]]? {
        guard isCodex, let data = try? Data(contentsOf: catalogURL),
              let cached = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return toolCatalog(cached)
    }

    func sendOfflineList(_ id: Any) {
        sendAgent(["jsonrpc": "2.0", "id": id, "result": ["tools": cachedCatalog() ?? []]])
    }

    func flushPendingToolLists() {
        let pending = pendingToolLists
        pendingToolLists.removeAll()
        for request in pending {
            request.deadline.cancel()
            forward(request.line)
        }
    }

    /// A tools/list held for the trust dialog gets answered with no tools after `toolListHoldLimit`,
    /// because an agent that waits too long on it marks the server failed. list_changed brings the
    /// tools once Xcode allows the connection.
    func holdToolList(_ line: String) {
        let deadline = DispatchSource.makeTimerSource(queue: .main)
        deadline.schedule(deadline: .now() + toolListHoldLimit)
        deadline.setEventHandler { [weak self] in
            guard let self, let i = pendingToolLists.firstIndex(where: { $0.line == line }) else { return }
            pendingToolLists.remove(at: i).deadline.cancel()
            guard let id = decode(line)?["id"] else { return }
            sendOfflineList(id)
        }
        pendingToolLists.append((line, deadline))
        deadline.activate()
    }

    func resolvePendingToolListsOffline() {
        let pending = pendingToolLists
        pendingToolLists.removeAll()
        for request in pending {
            request.deadline.cancel()
            guard let id = decode(request.line)?["id"] else { continue }
            sendOfflineList(id)
        }
    }

    private func spawnBridge(_ pid: pid_t) {
        // Resolved on every spawn, never cached: an agent session can keep this shim alive across
        // Xcode updates, renames, and xcode-select switches, any of which strands an old path.
        guard let bridgePath = bridgePath(pid) else {
            clearApproval()
            failStartup("Cannot verify Xcode or locate mcpbridge for pid \(pid).", stage: .bridge)
            return
        }
        epoch += 1
        let myGen = epoch
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bridgePath)
        var env = ProcessInfo.processInfo.environment
        env["MCP_XCODE_PID"] = String(pid)
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice

        let stopped = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in stopped.signal() }
        let output = outPipe.fileHandleForReading
        do { try p.run() } catch {
            clearApproval()
            failStartup(ConnectionStage.bridge.advice, stage: .bridge)
            return
        }
        dlog("spawned mcpbridge (gen \(myGen)) for Xcode pid \(pid)")
        bridge = p
        bridgeExit = stopped
        // Drain every complete line before announcing EOF. Termination can precede a final reply.
        Thread.detachNewThread { [weak self] in
            var buffer = Data()
            while true {
                let chunk = output.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = String(decoding: buffer[..<newline], as: UTF8.self)
                    buffer.removeSubrange(...newline)
                    DispatchQueue.main.async { [weak self] in
                        self?.handleBridgeLine(line, myGen: myGen)
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in self?.bridgeDied(myGen: myGen) }
        }
        bridgeStdin = inPipe.fileHandleForWriting
        // Without this, a write to a bridge that just exited raises SIGPIPE, which ends the shim.
        let fd = inPipe.fileHandleForWriting.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
              fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else {
            failStartup("Cannot configure the bridge pipe.")
            return
        }
        bridgeReady = false
        monitorStartup()

        sendBridgeInternal(["id": initID, "method": "initialize",
            "params": ["protocolVersion": "2025-06-18", "capabilities": [:],
                       "clientInfo": ["name": "xctower", "version": "1.0"]]])
    }

    func handleBridgeLine(_ line: String, myGen: Int) {
        guard myGen == epoch else { return }
        guard let msg = decode(line) else { return }
        if msg["method"] != nil {
            sendAgentRaw(line)
            return
        }
        guard let id = msg["id"] as? Int else { return }
        if id == initID && initialized == false {
            guard msg["error"] == nil, let result = msg["result"] as? [String: Any],
                  let version = result["protocolVersion"] as? String,
                  version.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil,
                  result["capabilities"] is [String: Any] else {
                rejectHandshake("initialization")
                return
            }
            initialized = true
            sendBridgeInternal(["method": "notifications/initialized"])
            guard epoch == myGen else { return }
            let request = nextID
            discoveryID = request
            nextID += 1
            sendBridgeInternal(["id": request, "method": "tools/list"])
            return
        }
        if id == discoveryID {
            guard msg["error"] == nil, let result = msg["result"] as? [String: Any],
                  let tools = toolCatalog(result["tools"]) else {
                rejectHandshake("tool discovery")
                return
            }
            if result["nextCursor"] == nil { rememberCatalog(tools) }
            discoveryID = nil
            if let owner = activeApproval, helper != nil {
                do {
                    _ = try owner.finishPress(in: directory)
                } catch {
                    failStartup("Cannot reconcile the pending Allow action.", stage: .local)
                    return
                }
            }
            clearApproval()
            bridgeReady = true
            handoffDuringStartup = false
            dlog("Xcode supplied a live tool catalog")
            releaseTrustLock()
            flushPendingToolLists()
            if bridgeReady { listChanged() }
            return
        }
        guard let original = inFlight.removeValue(forKey: id) else { return }
        readDeadlines.removeValue(forKey: id)?.cancel()
        if let turn = windowRequests.removeValue(forKey: id),
           let result = msg["result"] as? [String: Any], result["isError"] as? Bool != true,
           let content = result["content"] as? [[String: Any]], content.isEmpty == false {
            listedTurn = turn
        }
        var reply = msg
        reply["id"] = original.base
        sendAgent(reply)
    }

    private func rejectHandshake(_ step: String) {
        let failure = "Xcode \(step) failed."
        shimLog(failure)
        if bridgeExit != nil {
            failStartup(ConnectionStage.unresolved.advice, stage: .unresolved)
        } else {
            failStartup(failure)
        }
    }

    private func clearApproval() {
        do { try trustLock?.finishApproval() }
        catch { shimLog("Could not clear the approval record.") }
    }

    private func failStartup(_ reason: String, stage: ConnectionStage = .failed) {
        let handoff = handoffDuringStartup
        stopBridge()
        lastSpawnFailure = reason
        failureStage = stage
        shimLog("Startup failed (\(stage.rawValue)). \(stage.advice)")
        resolvePendingToolListsOffline()
        if handoff { connect() }
    }

    func bridgeDied(myGen: Int) {
        guard myGen == epoch else { return }
        dlog("mcpbridge (gen \(myGen)) closed its output")
        if bridgeReady {
            stopBridge()
        } else {
            if bridgeExit != nil {
                failStartup(ConnectionStage.unresolved.advice, stage: .unresolved)
            } else {
                failStartup(rejected)
            }
        }
    }

    func stopBridge() {
        epoch += 1
        if bridge == nil && helper != nil { clearApproval() }
        trustLock?.interruptApproval()
        let wasReady = bridgeReady
        if let input = bridgeStdin, bridgeExit != nil {
            do { try input.close() } catch { shimLog("Cannot close bridge input.") }
        }
        bridgeStdin = nil
        if let child = bridge, let stopped = bridgeExit, child.isRunning {
            // EOF can precede process exit. Keep the startup lock until the child has stopped.
            if stopped.wait(timeout: .now() + .milliseconds(250)) == .timedOut && child.isRunning {
                child.terminate()
                if stopped.wait(timeout: .now() + 1) == .timedOut && child.isRunning {
                    kill(child.processIdentifier, SIGKILL)
                    if stopped.wait(timeout: .now() + 1) == .timedOut && child.isRunning {
                        shimLog("Could not confirm mcpbridge shutdown. Inspect Xcode before reconnecting.")
                    }
                }
            }
        }
        bridgeExit = nil
        bridge = nil
        bridgeReady = false
        handoffDuringStartup = false
        releaseTrustLock()
        initialized = false
        discoveryID = nil
        for id in inFlight.values {
            sendError(id.base, "Xcode closed the connection before it answered. The action may still have happened, so check before you repeat it.")
        }
        for timer in readDeadlines.values { timer.cancel() }
        readDeadlines.removeAll()
        inFlight.removeAll()
        windowRequests.removeAll()
        listedTurn = nil
        if wasReady { listChanged() }
    }

    /// Report the blocked step without revoking a human's pending decision.
    private func monitorStartup() {
        waitDiagnostic?.cancel()
        overdue = false
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let generation = epoch
        timer.schedule(deadline: .now() + waitLimit)
        timer.setEventHandler { [weak self] in
            guard let self, generation == epoch, trustLock != nil else { return }
            overdue = true
            let message = "Xcode connection blocked (\(connectionStage.rawValue)). \(connectionStage.advice)"
            shimLog(message)
            diagnostic(message)
            resolvePendingToolListsOffline()
            if bridge != nil, let helper, let owner = activeApproval {
                helper.prepare(owner) { [weak self] status in
                    if status != .ready { self?.shimLog(status.message) }
                }
            }
        }
        waitDiagnostic = timer
        timer.activate()
    }

    private func releaseTrustLock() {
        overdue = false
        waitDiagnostic?.cancel()
        waitDiagnostic = nil
        helper?.close()
        helper = nil
        trustLock?.release()
        trustLock = nil
    }

    // MARK: errors

    func sendError(_ id: Any, _ message: String, state: String = "lost") {
        sendAgent(["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": message, "data": ["state": state]]])
    }

    /// Expose connection failures as stable, machine-readable states.
    func sendUnavailable(_ id: Any) {
        defer { connect() }
        switch state {
        case .closed:
            sendError(id, "Xcode is closed. Open a project in it to get its tools.", state: "closed")
        case .ambiguous(let pids):
            sendError(id, "Multiple Xcode instances are open \(pids). Choose one.", state: "ambiguous")
        case .launching:
            sendError(id, "Xcode is still launching.", state: "waiting")
        case .ready:
            if let reason = lastSpawnFailure {
                let failure = failureStage == .unresolved ? "unresolved" : "broken"
                sendError(id, reason, state: reason == rejected ? "rejected" : failure)
            } else if bridge == nil && trustLock == nil {
                sendError(id, "Xcode is disconnected. Starting discovery. The action was not sent.", state: "waiting")
            } else {
                sendError(id, connectionStage.advice, state: overdue ? connectionStage.rawValue : "waiting")
            }
        }
    }

    // MARK: agent instructions

    var instructions: String {
        let cache = isCodex ? " Codex may show cached tool definitions instead." : ""
        let project: String
        if requiresLease {
            let command = XCTower.command
            project = """
                For project work, run `\(command) take <project> --pid \(lease.pid)` in your shell even \
                with no tools listed. Replace <project> with the .xcodeproj or .xcworkspace path. \
                This waits for your turn and opens the project. Continue only on success.

                \(XCTower.windowGuidance) When finished, even on error, run \
                `\(command) release --pid \(lease.pid)`. Each new MCP session has its own take command and server PID.
                """
        } else {
            project = """
                For project work, open the target .xcodeproj or .xcworkspace in Xcode. \(XCTower.windowGuidance)
                """
        }
        return """
            XCTower keeps this MCP session open while Xcode is closed. An empty tool list is normal \
            until Xcode connects.\(cache) When Xcode opens or restarts, XCTower connects and signals \
            your client to refresh the list once Xcode supplies its tools.

            \(project)

            Tool calls require a live connection. A successful XcodeListWindows reply confirms it. \
            If tools are missing or calls can’t connect, focus the project and check for an Allow prompt. \
            Refresh missing tools or reconnect if your client can’t refresh. For persistent failures, \
            check ~/.xctower/logs/shim.log. Check what an interrupted action did before retrying.
            """
    }

    /// These tools can run before a session chooses a workspace.
    let openToAll: Set<String> = ["XcodeListWindows", "DocumentationSearch"]

    // MARK: Xcode watcher

    func receive(_ event: XcodeLifecycle.Event) {
        switch event {
        case .changed(let next):
            guard next != state else { return }
            stopBridge()
            lastSpawnFailure = nil
            state = next
            dlog("Xcode state: \(next)")
            if case .ambiguous(let pids) = next { shimLog("Multiple Xcode instances: \(pids)") }
            if case .ready = next {
                connect()
            } else {
                resolvePendingToolListsOffline()
            }
        case .activated, .woke:
            connect()
        }
    }

    func projectOpened() {
        if bridge != nil && bridgeReady == false {
            handoffDuringStartup = true
        } else {
            connect()
        }
    }

    private func prepareApproval(_ pid: pid_t, lock: TrustLock) throws {
        let home = directory.deletingLastPathComponent()
        let registered = FileManager.default.fileExists(atPath: ApprovalInstallation.agent(in: home).path)
        let install = try ApprovalInstallation.load(in: directory)
        guard registered || install != nil else {
            try lock.beginApproval(for: pid)
            spawnBridge(pid)
            return
        }
        guard registered, let install, install.clientRule(pid: getpid()) != nil,
              XcodeMCP.loadTrustedPaths(at: directory.appendingPathComponent("config.json").path).contains(where: install.matchesEntry)
        else {
            failStartup(ApprovalStatus.untrusted.message, stage: .approver)
            return
        }
        let client: ApprovalConnection
        do {
            client = try ApprovalConnection(home: home, installation: install)
        } catch {
            failStartup(ApprovalStatus.unavailable.message, stage: .approver)
            return
        }
        try lock.beginApproval(for: pid)
        helper = client
        client.interrupted = { [weak self] in
            guard let self, bridge != nil else { return }
            shimLog("Approval helper disconnected. Inspect the current Xcode prompt.")
            diagnostic(ApprovalStatus.unavailable.message)
        }
        client.prepare(lock.owner) { [weak self, weak client] status in
            guard let self, let client, helper === client else { return }
            guard status == .ready else {
                clearApproval()
                failStartup(status.message, stage: .approver)
                return
            }
            spawnBridge(pid)
        }
    }

    private func connect() {
        guard case .ready(let pid, _) = state, bridge == nil, trustLock == nil else { return }
        lastSpawnFailure = nil
        do {
            trustLock = try TrustLock(directory: directory) { [weak self] result in
                guard let self, let lock = self.trustLock else { return }
                do {
                    try result.get()
                    dlog("Acquired trust lock for Xcode pid \(pid)")
                    if let pending = try lock.pendingApproval() {
                        if pending.blocksStartup(for: pid) {
                            failStartup(ConnectionStage.unresolved.advice, stage: .unresolved)
                            return
                        }
                        try lock.finishApproval()
                        try XCTowerSignal.approvalCleared.post(in: directory)
                    }
                    try prepareApproval(pid, lock: lock)
                } catch {
                    failStartup(error.localizedDescription, stage: .local)
                }
            }
            monitorStartup()
        } catch {
            failStartup(error.localizedDescription, stage: .local)
        }
    }

    // MARK: agent-facing router

    func handleAgentLine(_ line: String) {
        guard let msg = decode(line) else { return }
        let id = msg["id"] ?? NSNull()
        let method = msg["method"] as? String
        dlog("Agent message (bridgeReady=\(bridgeReady))")
        // A post-disconnect list_changed refresh must never create a cycle of bridge launches.
        if method == "tools/list" && lastSpawnFailure != nil {
            connect()
        }
        switch method {
        case "initialize":
            let params = msg["params"] as? [String: Any]
            let client = params?["clientInfo"] as? [String: Any]
            isCodex = (client?["name"] as? String)?.lowercased().contains("codex") == true
            let pv = params?["protocolVersion"] as? String ?? "2025-06-18"
            sendAgent(["jsonrpc": "2.0", "id": id, "result": [
                "protocolVersion": pv,
                "capabilities": ["tools": ["listChanged": true]],
                "serverInfo": ["name": "xctower", "version": "1.0"],
                "instructions": instructions]])
        case "notifications/initialized":
            return
        case "ping":
            sendAgent(["jsonrpc": "2.0", "id": id, "result": [:]])
        case "resources/list":
            sendAgent(["jsonrpc": "2.0", "id": id, "result": ["resources": []]])
        case "resources/templates/list":
            sendAgent(["jsonrpc": "2.0", "id": id, "result": ["resourceTemplates": []]])
        case "tools/call" where requiresLease:
            let tool = (msg["params"] as? [String: Any])?["name"] as? String ?? ""
            if openToAll.contains(tool) {
                if bridgeReady { forward(line) } else { sendUnavailable(id) }
                return
            }
            do {
                let turn = try lease.currentTurn()
                guard bridgeReady else { sendUnavailable(id); return }
                if let params = msg["params"] as? [String: Any],
                   let arguments = params["arguments"] as? [String: Any],
                   arguments["tabIdentifier"] != nil {
                    guard listedTurn == turn else {
                        sendError(id, XCTower.windowGuidance, state: "windows")
                        return
                    }
                }
                forward(line, turn: turn)
            } catch {
                let command = "\(XCTower.command) take <project> --pid \(lease.pid)"
                sendError(id, "\(error.localizedDescription) Run \(command) before project calls.", state: "lease")
            }
        case "notifications/cancelled":
            if let params = msg["params"] as? [String: Any],
               let id = params["requestId"] as? AnyHashable {
                pendingToolLists.removeAll { request in
                    guard decode(request.line)?["id"] as? AnyHashable == id else { return false }
                    request.deadline.cancel()
                    return true
                }
            }
            if bridgeReady { forward(line) }
        case "tools/list":
            if bridgeReady {
                forward(line)
            } else if let tools = cachedCatalog() {
                sendAgent(["jsonrpc": "2.0", "id": id, "result": ["tools": tools]])
            } else if trustLock != nil && overdue == false {
                holdToolList(line)
            } else if case .launching = state {
                holdToolList(line)
            } else {
                sendAgent(["jsonrpc": "2.0", "id": id, "result": ["tools": []]])
            }
        default:
            if bridgeReady { forward(line) }
            else if method != nil, msg["id"] != nil { sendUnavailable(id) }
            // else: a notification or a response with no bridge → drop
        }
    }

    // MARK: run

    func observePromptRecovery() throws -> XCTowerSignal.Observation {
        try XCTowerSignal.approvalCleared.observe(in: directory) { [weak self] in
            guard let self, connectionStage == .unresolved else { return }
            connect()
        }
    }

    func run() throws {
        let lifecycle = XcodeLifecycle { [weak self] event in self?.receive(event) }
        let handoffs = try XCTowerSignal.projectOpened.observe(in: directory) { [weak self] in
            self?.projectOpened()
        }
        let cleared = try observePromptRecovery()
        lifecycle.start()
        let reader = Thread { [self] in
            while let line = readLine(strippingNewline: true) { DispatchQueue.main.async { self.handleAgentLine(line) } }
            DispatchQueue.main.async { self.stopBridge(); exit(0) }
        }
        reader.stackSize = 1 << 20
        reader.start()

        withExtendedLifetime((lifecycle, handoffs, cleared)) { CFRunLoopRun() }
        stopBridge()
        throw Failure("Xcode event processing stopped.")
    }
}
