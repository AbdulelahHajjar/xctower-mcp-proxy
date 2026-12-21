import Foundation
import Testing
@testable import XCTower

@MainActor
struct BridgeTests {
    let home: TestHome
    let output = Pipe()
    let responses: Responses
    let shim: Shim
    let tools = #"[{"name":"XcodeListWindows","inputSchema":{"type":"object"}}]"#

    init() throws {
        let folder = try TestHome()
        let responses = Responses()
        self.responses = responses
        home = folder
        shim = Shim(
            directory: folder.url,
            lease: folder.lease(),
            requiresLease: false,
            emit: { responses.lines.append($0) }
        )
        shim.bridgeStdin = output.fileHandleForWriting
    }

    @Test(arguments: ["codex", "another"], [false, true])
    func handshakeExplainsToolDiscovery(client: String, requiresLease: Bool) throws {
        let server = Shim(
            directory: home.url,
            lease: home.lease(),
            requiresLease: requiresLease,
            emit: { [responses] line in responses.lines.append(line) }
        )
        server.handleAgentLine(
            #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"\#(client)"}}}"#
        )
        let response = try #require(responses.lines.first.flatMap(decode))
        let result = try #require(response["result"] as? [String: Any])
        let capabilities = try #require(result["capabilities"] as? [String: Any])
        #expect((capabilities["tools"] as? [String: Bool])?["listChanged"] == true)
        let instructions = try #require(result["instructions"] as? String)
        #expect(instructions.contains("empty tool list"))
        #expect(instructions.contains("Xcode is closed"))
        #expect(instructions.contains("refresh the list"))
        #expect(instructions.contains("live connection"))
        #expect(instructions.contains("cached") == (client == "codex"))
        #expect(instructions.contains("Codex") == (client == "codex"))
        #expect(instructions.contains(".xcworkspace"))
        #expect(instructions.contains(XCTower.windowGuidance))
        #expect(instructions.contains("--pid") == requiresLease)
    }

    @Test func opaqueIDsAndCancellation() throws {
        shim.bridgeReady = true
        for literal in ["2147483647", "2100000001", "2100000003", "102", "\"102\"", "\"hello\""] {
            shim.handleAgentLine(#"{"id":\#(literal),"method":"tools/call"}"#)
            let key = try #require(shim.inFlight.keys.first)
            #expect(key < 100)
            shim.handleBridgeLine(#"{"id":\#(key),"result":{}}"#, myGen: 0)
            let reply = try #require(responses.lines.last.flatMap(decode))
            let expected = decode(#"{"id":\#(literal)}"#)?["id"] as? AnyHashable
            #expect(reply["id"] as? AnyHashable == expected)
        }
        shim.handleAgentLine(#"{"id":"a","method":"tools/call"}"#)
        let id = try #require(shim.inFlight.keys.first)
        shim.handleAgentLine(#"{"method":"notifications/cancelled","params":{"requestId":"a"}}"#)
        shim.handleBridgeLine(#"{"id":\#(id),"result":{}}"#, myGen: 0)
        #expect(shim.inFlight.isEmpty)
        #expect(responses.lines.count == 6)
        let sent = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let cancel = try #require(sent.split(separator: "\n").last.flatMap { decode(String($0)) })
        #expect((cancel["params"] as? [String: Int])?["requestId"] == id)
    }

    @Test func failedHandshake() {
        shim.handleBridgeLine(#"{"id":1,"error":{"message":"denied"}}"#, myGen: 0)
        #expect(shim.initialized == false)
        #expect(shim.bridgeReady == false)
        #expect(shim.lastSpawnFailure == "Xcode initialization failed.")
        #expect(responses.lines.isEmpty)
    }

    @Test func invalidProtocolVersion() {
        shim.handleBridgeLine(#"{"id":1,"result":{"protocolVersion":"invalid","capabilities":{}}}"#, myGen: 0)
        #expect(shim.initialized == false)
        #expect(shim.bridgeReady == false)
        #expect(shim.lastSpawnFailure != nil)
    }

    @Test func reacquiringCannotDispatchAQueuedRequest() throws {
        let lease = home.lease()
        try lease.acquire(wait: 0)
        let turn = try lease.currentTurn()
        try lease.release()
        try lease.acquire(wait: 0)
        try #require(try lease.currentTurn() != turn)
        shim.bridgeReady = true
        shim.forward(#"{"id":42,"method":"tools/call","params":{"name":"BuildProject"}}"#, turn: turn)
        try output.fileHandleForWriting.close()
        #expect(output.fileHandleForReading.availableData.isEmpty)
        #expect(responses.lines.filter { $0.contains("lost") }.count == 1)
        #expect(shim.inFlight.isEmpty)
    }

    @Test func failedDiscovery() {
        start()
        shim.handleBridgeLine(#"{"id":2,"error":{"message":"no workspace"}}"#, myGen: 0)
        #expect(shim.bridgeReady == false)
        #expect(responses.lines.isEmpty)
        #expect(shim.lastSpawnFailure == "Xcode tool discovery failed.")
    }

    @Test func discoveryAndColdStart() throws {
        start()
        shim.handleBridgeLine(#"{"id":2,"result":{"tools":\#(tools),"private":"unrelated"}}"#, myGen: 0)
        #expect(shim.bridgeReady)
        #expect(responses.lines.last?.contains("list_changed") == true)
        #expect(try String(contentsOf: shim.catalogURL, encoding: .utf8).contains("unrelated") == false)
        shim.stopBridge()
        shim.handleAgentLine(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"codex"}}}"#)
        shim.handleAgentLine(#"{"id":2,"method":"tools/list"}"#)
        #expect(responses.lines.last?.contains("XcodeListWindows") == true)
        shim.handleAgentLine(#"{"id":3,"method":"tools/call"}"#)
        #expect(responses.lines.last?.contains("closed") == true)
        shim.handleAgentLine(#"{"id":4,"method":"initialize","params":{"clientInfo":{"name":"another"}}}"#)
        shim.handleAgentLine(#"{"id":5,"method":"tools/list"}"#)
        #expect(responses.lines.last?.contains("XcodeListWindows") == false)
    }

    @Test func invalidAndPartialCatalog() throws {
        shim.isCodex = true
        for value in ["", "[]", "{}", "[{\"name\":\"a\"}]"] {
            try Data(value.utf8).write(to: shim.catalogURL)
            #expect(shim.cachedCatalog() == nil)
        }
        try Data(tools.utf8).write(to: shim.catalogURL)
        start()
        shim.handleBridgeLine(#"{"id":2,"result":{"tools":[{"name":"New","inputSchema":{"type":"object"}}],"nextCursor":"a"}}"#, myGen: 0)
        #expect(try String(contentsOf: shim.catalogURL, encoding: .utf8) == tools)
    }

    @Test func noReplayOrLateReplies() throws {
        shim.bridgeReady = true
        shim.handleAgentLine(#"{"method":"tools/call","id":"build"}"#)
        let id = try #require(shim.inFlight.keys.first)
        shim.stopBridge()
        shim.handleBridgeLine(#"{"id":\#(id),"result":{}}"#, myGen: 0)
        #expect(responses.lines.filter { $0.contains("build") }.count == 1)
        #expect(shim.inFlight.isEmpty)
        #expect(responses.lines.contains { $0.contains("lost") })
    }

    @Test func transferBeforeDispatch() throws {
        let protected = Shim(
            directory: home.url,
            lease: home.lease(),
            requiresLease: true,
            emit: { [responses] line in responses.lines.append(line) }
        )
        protected.bridgeStdin = output.fileHandleForWriting
        protected.bridgeReady = true
        try protected.lease.acquire(wait: 0)
        try home.lease(getppid()).acquire(wait: 0, force: true)
        protected.handleAgentLine(#"{"id":8,"method":"tools/call","params":{"name":"BuildProject"}}"#)
        #expect(protected.inFlight.isEmpty)
        #expect(responses.lines.last?.contains("lease") == true)
        for name in ["XcodeListWindows", "DocumentationSearch"] {
            protected.handleAgentLine(#"{"id":"\#(name)","method":"tools/call","params":{"name":"\#(name)"}}"#)
        }
        #expect(protected.inFlight.count == 2)
    }

    @Test func reconnectRequiresANewWindowListing() throws {
        let protected = Shim(
            directory: home.url,
            lease: home.lease(),
            requiresLease: true,
            emit: { [responses] line in responses.lines.append(line) }
        )
        try protected.lease.acquire(wait: 0)
        protected.bridgeStdin = output.fileHandleForWriting
        protected.bridgeReady = true
        protected.handleAgentLine(#"{"id":9,"method":"tools/call","params":{"name":"XcodeListWindows"}}"#)
        let id = try #require(protected.inFlight.keys.first)
        protected.handleBridgeLine(#"{"id":\#(id),"result":{"content":[{"text":"a"}]}}"#, myGen: 0)
        #expect(protected.listedTurn != nil)
        protected.stopBridge()
        protected.bridgeReady = true
        protected.handleAgentLine(#"{"id":10,"method":"tools/call","params":{"name":"BuildProject","arguments":{"tabIdentifier":"1"}}}"#)
        #expect(protected.inFlight.isEmpty)
        #expect(responses.lines.last?.contains(XCTower.windowGuidance) == true)
    }

    @Test func reconnectAfterEOFAndDrainFinalReply() async throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/bridge.py")
        let (changes, events) = AsyncStream<Void>.makeStream()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { events.finish() }
        var availability = changes.makeAsyncIterator()
        let proxy = Shim(
            directory: home.url,
            lease: home.lease(),
            requiresLease: true,
            bridgePath: { _ in fixture.path },
            emit: { [responses] line in
                responses.lines.append(line)
                if line.contains("list_changed") { events.yield() }
            }
        )
        defer { proxy.stopBridge() }
        try proxy.lease.acquire(wait: 0)
        let turn = try proxy.lease.status()?.acquiredAt
        proxy.receive(.changed(.ready(99, generation: 1)))
        for name in ["Disconnect", "Example"] {
            if name == "Example" { proxy.projectOpened() }
            try #require(await availability.next() != nil)
            #expect(proxy.bridgeReady)
            #expect(proxy.inFlight.isEmpty)
            proxy.handleAgentLine(#"{"id":"\#(name)","method":"tools/call","params":{"name":"\#(name)"}}"#)
            try #require(await availability.next() != nil)
            #expect(proxy.bridge == nil)
            proxy.handleAgentLine(#"{"id":"list","method":"tools/list"}"#)
            #expect(proxy.pendingToolLists.isEmpty)
            #expect(try proxy.lease.status()?.acquiredAt == turn)
        }
        let replies = responses.lines.compactMap(decode).filter { $0["id"] != nil && $0["id"] as? String != "list" }
        #expect(replies.compactMap { $0["id"] as? String } == ["Disconnect", "Example"])
        #expect(replies.first?["error"] != nil)
        #expect(replies.last?["result"] != nil)
    }

    @Test func ambiguousXcodeNeverStartsABridge() {
        shim.receive(.changed(.ambiguous([41, 42])))
        shim.receive(.woke)
        shim.handleAgentLine(#"{"id":1,"method":"tools/call"}"#)
        #expect(responses.lines.last?.contains("ambiguous") == true)
        #expect(responses.lines.last?.contains("41, 42") == true)
        #expect(shim.bridge == nil)
    }

    @Test func parkedDiscoveryIsNeverResent() throws {
        start()
        shim.receive(.activated)
        shim.receive(.woke)
        shim.handleBridgeLine(#"{"id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{}}}"#, myGen: 0)
        let lines = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let methods = lines.split(separator: "\n").compactMap { decode(String($0))?["method"] as? String }
        #expect(methods == ["notifications/initialized", "tools/list"])
        #expect(shim.bridgeReady == false)
    }

    @Test func handoffDuringStartupIsConsumedOnceAfterFailure() async throws {
        let (attempts, events) = AsyncStream<pid_t>.makeStream()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { events.finish() }
        var iterator = attempts.makeAsyncIterator()
        let proxy = Shim(
            directory: home.url,
            lease: home.lease(),
            requiresLease: false,
            bridgePath: { pid in
                events.yield(pid)
                return nil
            },
            emit: { [responses] line in responses.lines.append(line) }
        )
        defer { proxy.stopBridge() }
        proxy.receive(.changed(.ready(41, generation: 1)))
        proxy.stopBridge()
        proxy.bridge = Process()
        proxy.projectOpened()
        proxy.projectOpened()
        let generation = proxy.epoch
        proxy.bridgeDied(myGen: generation)
        proxy.bridgeDied(myGen: generation)
        let first = await iterator.next()
        try #require(first == 41)
        #expect(proxy.lastSpawnFailure != nil)
        #expect(responses.lines.isEmpty)
        proxy.receive(.changed(.ready(42, generation: 2)))
        let second = await iterator.next()
        #expect(second == 42)
        proxy.handleAgentLine(#"{"id":4,"method":"tools/call"}"#)
        #expect(responses.lines.count == 1)
        #expect(responses.lines.first?.contains("broken") == true)
        #expect(proxy.inFlight.isEmpty)
        proxy.receive(.changed(.closed))
        proxy.receive(.activated)
        proxy.receive(.woke)
        proxy.projectOpened()
        proxy.handleAgentLine(#"{"id":5,"method":"tools/call"}"#)
        #expect(responses.lines.last?.contains("closed") == true)
        #expect(responses.lines.last?.contains("Retrying") == false)
    }

    @Test func cancelledListingAndReplacedProcessCannotUseAnOldReply() throws {
        shim.receive(.changed(.launching(12)))
        shim.handleAgentLine(#"{"id":99,"method":"tools/list"}"#)
        #expect(shim.pendingToolLists.count == 1)
        let deadline = try #require(shim.pendingToolLists.first?.deadline)
        shim.handleAgentLine(#"{"method":"notifications/cancelled","params":{"requestId":99}}"#)
        #expect(shim.pendingToolLists.isEmpty)
        #expect(deadline.isCancelled)
        shim.receive(.changed(.ready(12, generation: 1)))
        let original = shim.epoch
        shim.receive(.changed(.ready(12, generation: 2)))
        shim.handleBridgeLine(#"{"id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{}}}"#, myGen: original)
        #expect(shim.initialized == false)
        shim.receive(.changed(.closed))
        #expect(responses.lines.isEmpty)
    }

    @Test func completedToolListsCancelTheirDeadlines() throws {
        let request = #"{"id":17,"method":"tools/list"}"#
        shim.holdToolList(request)
        let offline = try #require(shim.pendingToolLists.first?.deadline)
        shim.resolvePendingToolListsOffline()
        #expect(offline.isCancelled)
        #expect(responses.lines.count == 1)

        shim.holdToolList(request)
        let live = try #require(shim.pendingToolLists.first?.deadline)
        shim.flushPendingToolLists()
        #expect(live.isCancelled)
        #expect(shim.inFlight.count == 1)
        #expect(shim.pendingToolLists.isEmpty)
    }

    @Test func resourceProbes() {
        shim.handleAgentLine(#"{"id":1,"method":"resources/list"}"#)
        shim.handleAgentLine(#"{"id":2,"method":"resources/templates/list"}"#)
        #expect(responses.lines.count == 2)
        #expect(responses.lines.allSatisfy { $0.contains("[]") })
    }

    private func start() {
        shim.handleBridgeLine(#"{"id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{}}}"#, myGen: 0)
    }
}

extension BridgeTests {
    @MainActor final class Responses {
        var lines: [String] = []
    }
}
