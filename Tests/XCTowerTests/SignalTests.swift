import Core
import Foundation
import Testing
@testable import XCTower

@MainActor
struct SignalTests {
    @Test func successfulOpenSignalsOnlyItsOwnDirectory() async throws {
        let home = try TestHome()
        let other = try TestHome()
        let project = try home.project("sample")
        let (stream, events) = AsyncStream<String>.makeStream()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { events.finish() }
        let openings = try XCTowerSignal.projectOpened.observe(in: home.url) { events.yield("opened") }
        let elsewhere = try XCTowerSignal.projectOpened.observe(in: other.url) { events.yield("other") }
        defer { withExtendedLifetime((openings, elsewhere)) {} }
        var iterator = stream.makeAsyncIterator()
        var handoff = ProjectHandoff(
            directory: home.url,
            lease: home.lease(),
            open: { _ in throw Failure("Cannot open project") }
        )
        #expect(throws: Failure.self) { try handoff.take(project) }
        try XCTowerSignal.projectOpened.post(in: other.url)
        let first = await iterator.next()
        #expect(first == "other")

        handoff.open = { _ in nil }
        try handoff.take(project)
        let second = await iterator.next()
        #expect(second == "opened")
    }

    @Test func requestingProcessMustHaveAnExecutablePath() {
        #expect(XcodeMCP.executablePath(getpid())?.hasPrefix("/") == true)
        #expect(XcodeMCP.executablePath(-1) == nil)
    }
}
