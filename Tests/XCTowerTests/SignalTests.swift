import Core
import Foundation
import Testing
@testable import XCTower

@MainActor
struct SignalTests {
    @Test func verifiedHandoffSignalsOnlyItsOwnDirectory() async throws {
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
            windows: { throw Failure("No window") },
            open: { _ in nil }
        )
        #expect(throws: Failure.self) { try handoff.take(project) }
        try XCTowerSignal.projectOpened.post(in: other.url)
        let first = await iterator.next()
        #expect(first == "other")

        let window = ProjectWindow(pid: 55, id: 7, path: project.path)
        handoff.windows = { [window] in [window] }
        try handoff.take(project)
        let second = await iterator.next()
        #expect(second == "opened")
    }

    @Test func requestingProcessMustHaveAnExecutablePath() {
        #expect(XcodeMCP.executablePath(getpid())?.hasPrefix("/") == true)
        #expect(XcodeMCP.executablePath(-1) == nil)
    }
}
