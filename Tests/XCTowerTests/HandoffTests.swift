import Foundation
import Testing
@testable import XCTower

struct HandoffTests {
    @Test func openDoesNotRedirectXcodeIntoTheTestHome() throws {
        let home = try TestHome()
        let environment = try XcodeEvents.launchEnvironment(
            from: ["HOME": home.url.path, "CFFIXED_USER_HOME": home.url.path, "PATH": "/usr/bin"]
        )
        #expect(environment["CFFIXED_USER_HOME"] == nil)
        #expect(environment["HOME"]?.hasPrefix("/") == true)
        #expect(environment["HOME"] != home.url.path)
        #expect(environment["PATH"] == "/usr/bin")
    }

    @Test func preserveUserWindowsAndRecheckOwnership() throws {
        let home = try TestHome()
        let a = try home.project("a")
        let b = try home.project("b")
        let user = try home.project("mine")
        let mine = ProjectWindow(pid: 11, id: 33, path: user.path)
        var visible = [mine]
        var nextID: Int32 = 100
        let handoff = ProjectHandoff(
            directory: home.url,
            lease: home.lease(),
            windows: { visible },
            close: { windows, _ in visible.removeAll { $0.path == windows.first?.path } },
            open: { path in
                if visible.contains(where: { $0.path == path.path }) == false {
                    visible.append(ProjectWindow(pid: 11, id: nextID, path: path.path))
                    nextID += 1
                }
                return nil
            }
        )
        try handoff.take(a)
        try handoff.take(a)
        #expect(visible.count == 2)
        try handoff.take(b)
        #expect(visible.map(\.path) == [user.path, b.path])
        visible.append(ProjectWindow(pid: 11, id: 300, path: b.path))
        try handoff.take(a)
        #expect(visible.filter { $0.path == b.path }.count == 2)
        try handoff.take(user)
        try handoff.take(b)
        #expect(visible.contains(mine))
    }

    @Test(arguments: [true, false])
    func onlyConfirmedWindowIDsReachClose(_ addedWindow: Bool) throws {
        let home = try TestHome()
        let a = try home.project("a")
        let b = try home.project("b")
        let original = [1, 2].map { ProjectWindow(pid: 11, id: $0, path: a.path) }
        let record = original.map(\.description).joined(separator: "\n")
        try record.write(to: home.url.appendingPathComponent("window"), atomically: true, encoding: .utf8)
        var visible = original
        var closed = [ProjectWindow]()
        let handoff = ProjectHandoff(
            directory: home.url,
            lease: home.lease(),
            windows: {
                let listing = visible
                if addedWindow && visible == original {
                    visible.append(ProjectWindow(pid: 11, id: 3, path: a.path))
                }
                return listing
            },
            close: { windows, _ in
                closed = windows
                visible.removeAll { $0.path == a.path }
            },
            open: { project in
                visible.append(ProjectWindow(pid: 11, id: 4, path: project.path))
                return nil
            }
        )
        try handoff.take(b)
        #expect(closed == (addedWindow ? [] : original))
        #expect(visible.count == (addedWindow ? 4 : 1))
    }

    @Test(arguments: [true, false])
    func changedWindowIsNeverClosed(_ restart: Bool) throws {
        let home = try TestHome()
        let a = try home.project("a")
        let b = try home.project("b")
        var visible = [ProjectWindow]()
        let handoff = ProjectHandoff(
            directory: home.url,
            lease: home.lease(),
            windows: { visible },
            close: { _, _ in Issue.record("Closed a user-owned window") },
            open: { path in
                visible.append(ProjectWindow(pid: visible.first?.pid ?? 1, id: 7, path: path.path))
                return nil
            }
        )
        try handoff.take(a)
        visible = [ProjectWindow(pid: restart ? 2 : 1, id: restart ? 7 : 8, path: a.path)]
        try handoff.take(b)
        #expect(visible.count == 2)
    }

    @Test func transferAndFailedListing() throws {
        let home = try TestHome()
        let a = try home.project("a")
        let owner = home.lease()
        var handoff = ProjectHandoff(
            directory: home.url,
            lease: owner,
            windows: { throw Failure("Xcode denied access") },
            close: { _, _ in Issue.record("Unexpected close") },
            open: { _ in Issue.record("Unexpected open"); return nil }
        )
        #expect(throws: Failure.self) { try handoff.take(a) }
        #expect(try owner.status()?.pid == getpid())
        handoff.windows = {
            try home.lease(getppid()).acquire(wait: 0, force: true)
            return []
        }
        #expect(throws: Failure.self) { try handoff.take(a) }
        #expect(try owner.status()?.pid == getppid())
    }

    @Test func transferAfterDispatchStillRecordsNewWindow() throws {
        let home = try TestHome()
        let a = try home.project("a")
        var launched = false
        var reads = 0
        let handoff = ProjectHandoff(
            directory: home.url,
            lease: home.lease(),
            windows: {
                guard launched else { return [] }
                reads += 1
                if reads == 1 {
                    try home.lease(getppid()).acquire(wait: 0, force: true)
                    return []
                }
                return [ProjectWindow(pid: 42, id: 14, path: a.path)]
            },
            close: { _, _ in Issue.record("Unexpected close") },
            open: { _ in launched = true; return nil },
            timeout: 2
        )
        #expect(throws: Failure.self) { try handoff.take(a) }
        #expect(try String(contentsOf: home.url.appendingPathComponent("window"), encoding: .utf8).contains(a.path))
        #expect(try home.lease().status()?.pid == getppid())
    }
}
