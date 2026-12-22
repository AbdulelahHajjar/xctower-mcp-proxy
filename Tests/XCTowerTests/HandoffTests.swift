import Core
import Foundation
import Testing
@testable import XCTower

@MainActor
struct HandoffTests {
    @Test func openDoesNotRedirectXcodeIntoTheTestHome() throws {
        let home = try TestHome()
        let environment = try XcodeLauncher.launchEnvironment(
            from: ["HOME": home.url.path, "CFFIXED_USER_HOME": home.url.path, "PATH": "/usr/bin"]
        )
        #expect(environment["CFFIXED_USER_HOME"] == nil)
        #expect(environment["HOME"]?.hasPrefix("/") == true)
        #expect(environment["HOME"] != home.url.path)
        #expect(environment["PATH"] == "/usr/bin")
    }

    @Test func detachedDoesNotClaimSuccessOrTrustAnOldRecord() throws {
        let home = try TestHome()
        let project = try home.project("Manual approval")
        let record = home.url.appendingPathComponent("window")
        try Data("obsolete".utf8).write(to: record)
        var requested = [URL]()
        let handoff = ProjectHandoff(
            directory: home.url,
            lease: home.lease(),
            open: { requested.append($0); return nil }
        )
        let message = try handoff.take(project)
        #expect(requested == [project])
        #expect(message.contains("Requested"))
        #expect(message.contains("existing windows stay open"))
        #expect(try home.lease().status()?.pid == getpid())
    }

    @Test func waitsUntilTheHelperConfirmsBothWindows() throws {
        let home = try TestHome()
        let project = try home.project("Shared")
        var requested = false
        var steps: [WorkspaceStatus] = [.opening, .closing, .open]
        let handoff = ProjectHandoff(
            directory: home.url,
            lease: home.lease(),
            observe: { path in
                if let path {
                    #expect(path == project.path)
                    #expect(requested == false)
                    return .prepared
                }
                #expect(requested)
                return try #require(steps.isEmpty ? nil : steps.removeFirst())
            },
            open: { _ in requested = true; return nil }
        )
        #expect(try handoff.take(project).contains("open."))
        #expect(steps.isEmpty)
    }

    @Test(arguments: [WorkspaceStatus.opening, .closing])
    func unconfirmedWindowsKeepTheLease(_ status: WorkspaceStatus) throws {
        let home = try TestHome()
        let handoff = ProjectHandoff(
            directory: home.url,
            lease: home.lease(),
            observe: { $0 == nil ? status : .prepared },
            open: { _ in nil },
            timeout: 0
        )
        do {
            try handoff.take(home.project("Pending"))
            Issue.record("Reported an unverified window")
        } catch {
            #expect(error.localizedDescription.contains("You still hold Xcode"))
            #expect(error.localizedDescription.contains("running-task") == (status == .closing))
        }
        #expect(try home.lease().status()?.pid == getpid())
    }

    @Test func transferAndFailedListing() throws {
        let home = try TestHome()
        let a = try home.project("a")
        let owner = home.lease()
        var handoff = ProjectHandoff(
            directory: home.url,
            lease: owner,
            observe: { _ in throw Failure("Xcode denied access") },
            open: { _ in Issue.record("Unexpected open"); return nil }
        )
        #expect(throws: Failure.self) { try handoff.take(a) }
        #expect(try owner.status()?.pid == getpid())
        handoff.observe = { _ in
            try home.lease(getppid()).acquire(wait: 0, force: true)
            return .prepared
        }
        #expect(throws: Failure.self) { try handoff.take(a) }
        #expect(try owner.status()?.pid == getppid())
    }

    @Test func reacquiringUnderTheSamePIDDoesNotAuthorizeAnOldHandoff() throws {
        let home = try TestHome()
        let owner = home.lease()
        let handoff = ProjectHandoff(
            directory: home.url,
            lease: owner,
            observe: { _ in
                try owner.release()
                try owner.acquire(wait: 0)
                return .prepared
            },
            open: { _ in Issue.record("Opened under a later lease"); return nil }
        )
        #expect(throws: Failure.self) { try handoff.take(home.project("later")) }
    }
}
