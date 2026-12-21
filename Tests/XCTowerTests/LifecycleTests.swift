import Core
import Foundation
import Testing
@testable import XCTower

@MainActor
struct LifecycleTests {
    @Test func clientSurvivesClosedLaunchingAndReplacedXcode() async throws {
        let home = try TestHome()
        let lease = home.lease()
        try lease.acquire(wait: 0)
        let turn = try lease.currentTurn()
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/bridge.py")
        let (changes, events) = AsyncStream<String>.makeStream()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { events.finish() }
        var messages = changes.makeAsyncIterator()
        var launches = [pid_t]()
        let server = Shim(
            directory: home.url,
            lease: lease,
            requiresLease: true,
            bridgePath: { pid in
                launches.append(pid)
                return fixture.path
            },
            emit: { line in events.yield(line) }
        )
        defer { server.stopBridge() }

        server.receive(.changed(.closed))
        server.handleAgentLine(#"{"id":1,"method":"initialize"}"#)
        let initialized = try #require(await messages.next())
        let response = try #require(try JSONSerialization.jsonObject(with: Data(initialized.utf8)) as? [String: Any])
        let result = try #require(response["result"] as? [String: Any])
        let info = try #require(result["serverInfo"] as? [String: Any])
        #expect(info["name"] as? String == "xctower")
        let instructions = try #require(result["instructions"] as? String)
        let take = try #require(instructions.range(of: "\(XCTower.command) take <project> --pid \(lease.pid)"))
        let listing = try #require(instructions.range(of: "XcodeListWindows"))
        let path = try #require(instructions.range(of: "workspacePath"))
        let tab = try #require(instructions.range(of: "tabIdentifier"))
        let release = try #require(instructions.range(of: "\(XCTower.command) release --pid \(lease.pid)"))
        #expect(take.upperBound <= listing.lowerBound)
        #expect(listing.upperBound <= path.lowerBound)
        #expect(path.upperBound <= tab.lowerBound)
        #expect(tab.upperBound <= release.lowerBound)
        server.handleAgentLine(#"{"id":2,"method":"tools/list"}"#)
        let offline = try #require(await messages.next())
        #expect(offline.contains("[]"))
        server.receive(.changed(.launching(73)))
        server.handleAgentLine(#"{"id":3,"method":"tools/list"}"#)
        server.receive(.activated)
        server.receive(.woke)
        #expect(launches.isEmpty)
        #expect(server.pendingToolLists.count == 1)

        server.receive(.changed(.ready(73, generation: 1)))
        let up = try #require(await messages.next())
        #expect(up.contains("list_changed"))
        let tools = try #require(await messages.next())
        #expect(tools.contains("Example"))
        #expect(server.pendingToolLists.isEmpty)
        let epoch = server.epoch
        server.receive(.changed(.ready(73, generation: 1)))
        server.receive(.activated)
        server.receive(.woke)
        server.projectOpened()
        #expect(server.epoch == epoch)

        server.receive(.changed(.closed))
        let down = try #require(await messages.next())
        #expect(down.contains("list_changed"))
        #expect(server.bridge == nil)
        server.receive(.changed(.ready(74, generation: 2)))
        server.bridgeDied(myGen: epoch)
        let restored = try #require(await messages.next())
        #expect(decode(restored)?["method"] as? String == "notifications/tools/list_changed")
        server.handleAgentLine(#"{"id":4,"method":"tools/list"}"#)
        let refreshed = try #require(await messages.next())
        let reply = try #require(decode(refreshed))
        #expect(reply["id"] as? Int == 4)
        let catalog = try #require(reply["result"] as? [String: Any])
        let entries = try #require(catalog["tools"] as? [[String: Any]])
        #expect(entries.first?["name"] as? String == "Example")
        #expect(server.bridgeReady)
        #expect(launches == [73, 74])
        #expect(try lease.currentTurn() == turn)
    }

    @Test func handoffAfterMissingBridgeResumesDiscoveryWithoutClientTraffic() async throws {
        let home = try TestHome()
        let project = try home.project("test")
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/bridge.py")
        let (stream, events) = AsyncStream<String>.makeStream()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { events.finish() }
        var messages = stream.makeAsyncIterator()
        var attempts = 0
        let server = Shim(
            directory: home.url,
            lease: home.lease(),
            requiresLease: true,
            bridgePath: { _ in
                attempts += 1
                return attempts == 1 ? nil : fixture.path
            },
            emit: { line in events.yield(line) }
        )
        let token = try XCTowerSignal.projectOpened.observe(in: home.url) { server.projectOpened() }
        defer {
            server.stopBridge()
            withExtendedLifetime(token) {}
        }
        server.receive(.changed(.ready(21, generation: 1)))
        server.handleAgentLine(#"{"id":1,"method":"tools/list"}"#)
        let offline = try #require(await messages.next())
        #expect(offline.contains("[]"))
        #expect(server.lastSpawnFailure != nil)
        #expect(attempts == 1)
        let handoff = ProjectHandoff(
            directory: home.url,
            lease: home.lease(),
            windows: { [ProjectWindow(pid: 21, id: 12, path: project.path)] },
            close: { _, _ in Issue.record("Unexpected window close") },
            open: { _ in nil }
        )
        try handoff.take(project)
        let ready = try #require(await messages.next())
        #expect(ready.contains("list_changed"))
        #expect(server.bridgeReady)
        #expect(attempts == 2)
    }
}
