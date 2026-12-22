import ApplicationServices
import Core
import Foundation
import Testing
@testable import Approver

struct WorkspaceHandoffTests {
    private let a = WorkspaceWindow(
        element: AXUIElementCreateApplication(getpid()),
        path: "/one/Same.xcodeproj",
        closeButton: AXUIElementCreateSystemWide()
    )
    private let b = WorkspaceWindow(
        element: AXUIElementCreateApplication(getppid()),
        path: "/two/Same.xcodeproj",
        closeButton: AXUIElementCreateApplication(1)
    )

    @Test func closesOnlyTheExactOwnedWindowAndConfirmsItsDisappearance() throws {
        var handoff = try ownA()
        var request = WorkspaceHandoff.Request(path: b.path, before: view([a]))
        var presses = [AXUIElement]()
        var windows = [a]
        func next() throws -> WorkspaceStatus {
            try handoff.advance(
                &request,
                snapshot: { view(windows) },
                press: { presses.append($0); return .success }
            )
        }
        #expect(try next() == .opening)
        windows = [b, a]
        #expect(try next() == .closing)
        #expect(try next() == .closing)
        windows = [b]
        #expect(try next() == .open)
        #expect(throws: XcodeLook.Error.self) { try next() }
        #expect(presses == [try #require(a.closeButton)])
    }

    @Test func preexistingWindowsAreNeverAdopted() throws {
        var handoff = WorkspaceHandoff()
        var first = WorkspaceHandoff.Request(path: a.path, before: view([a]))
        #expect(try handoff.advance(&first, snapshot: { view([a]) }, press: unexpected) == .unclaimed)
        var second = WorkspaceHandoff.Request(path: b.path, before: view([a]))
        #expect(try handoff.advance(&second, snapshot: { view([a, b]) }, press: unexpected) == .open)
    }

    @Test func repeatedTakeKeepsOriginalOwnershipUntilHelperOrXcodeRestarts() throws {
        var handoff = try ownA()
        var same = WorkspaceHandoff.Request(path: a.path, before: view([a]))
        #expect(try handoff.advance(&same, snapshot: { view([a]) }, press: unexpected) == .open)
        handoff.reset()
        var next = WorkspaceHandoff.Request(path: b.path, before: view([a]))
        #expect(try handoff.advance(&next, snapshot: { view([a, b]) }, press: unexpected) == .open)
    }

    @Test func aReusedWindowWithoutTheOriginalPaneCannotBeClaimed() throws {
        var handoff = WorkspaceHandoff()
        let unknown = WorkspaceSnapshot(pid: 5, birth: 99, windows: [a.element], projects: [])
        var first = WorkspaceHandoff.Request(path: a.path, before: unknown)
        #expect(try handoff.advance(&first, snapshot: { view([a]) }, press: unexpected) == .unclaimed)
    }

    @Test func changesAtAnyInspectionProtectThePreviousWindow() throws {
        let replacement = WorkspaceWindow(element: AXUIElementCreateApplication(1), path: a.path, closeButton: a.closeButton)
        let blocked = WorkspaceWindow(element: a.element, path: a.path, closeButton: nil)
        let buttonChanged = WorkspaceWindow(element: a.element, path: a.path, closeButton: b.closeButton)
        for different in [[replacement], [a, replacement], [blocked], [buttonChanged], []] {
            for change in 0...2 {
                var handoff = try ownA()
                var request = WorkspaceHandoff.Request(path: b.path, before: view(change == 0 ? different : [a]))
                var read = 0
                let status = try handoff.advance(
                    &request,
                    snapshot: {
                        read += 1
                        return view((read == change ? different : [a]) + [b])
                    },
                    press: unexpected
                )
                #expect(status == .keptPrevious)
            }
        }
    }

    @Test func restartDuringHandoffFailsEvenWithPIDReuse() throws {
        var handoff = try ownA()
        var request = WorkspaceHandoff.Request(path: b.path, before: view([a]))
        #expect(throws: XcodeLook.Error.self) {
            try handoff.advance(&request, snapshot: { view([a, b], birth: 100) }, press: unexpected)
        }
    }

    @Test func restartBetweenHandoffsForgetsOwnershipEvenIfTheWindowMatches() throws {
        var handoff = try ownA()
        var next = WorkspaceHandoff.Request(path: b.path, before: view([a], birth: 100))
        #expect(try handoff.advance(&next, snapshot: { view([a, b], birth: 100) }, press: unexpected) == .open)
    }

    @Test func missingWorkspaceInformationBlocksCloseAndOwnership() throws {
        var handoff = try ownA()
        var next = WorkspaceHandoff.Request(path: b.path, before: view([a]))
        var incomplete = view([a, b])
        incomplete.complete = false
        #expect(try handoff.advance(&next, snapshot: { incomplete }, press: unexpected) == .keptPrevious)
        var back = WorkspaceHandoff.Request(path: a.path, before: view([a, b]))
        #expect(try handoff.advance(&back, snapshot: { view([a, b]) }, press: unexpected) == .unclaimed)
    }

    @Test func aVanishingTargetNeverConfirmsOrClosesThePreviousProject() throws {
        var handoff = try ownA()
        var request = WorkspaceHandoff.Request(path: b.path, before: view([a]))
        var reads = 0
        #expect(throws: XcodeLook.Error.self) {
            try handoff.advance(
                &request,
                snapshot: {
                    reads += 1
                    return view(reads == 1 ? [a, b] : [a])
                },
                press: unexpected
            )
        }
        #expect(reads == 2)
    }

    @Test func onlyAbsoluteProjectBundlesAreAccepted() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let project = base.appendingPathComponent("Two words.xcodeproj")
        let alias = base.appendingPathComponent("Link.xcodeproj")
        let file = base.appendingPathComponent("Not a directory.xcworkspace")
        let files = FileManager.default
        try files.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: base) }
        try files.createSymbolicLink(at: alias, withDestinationURL: project)
        try Data().write(to: file)
        let full = try #require(WorkspaceSnapshot.projectPath(project.path))
        #expect(WorkspaceSnapshot.projectPath(alias.path) == full)
        for invalid in [project.lastPathComponent, file.path, base.path, project.path + "\0suffix", project.absoluteString] {
            #expect(WorkspaceSnapshot.projectPath(invalid) == nil)
        }
    }

    @Test func uncertainCloseIsNeverRepeated() throws {
        var handoff = try ownA()
        var request = WorkspaceHandoff.Request(path: b.path, before: view([a]))
        var presses = 0
        #expect(throws: XcodeLook.Error.self) {
            try handoff.advance(
                &request,
                snapshot: { view([a, b]) },
                press: { _ in presses += 1; return .cannotComplete }
            )
        }
        #expect(presses == 1)
        var retry = WorkspaceHandoff.Request(path: b.path, before: view([a, b]))
        #expect(try handoff.advance(&retry, snapshot: { view([a, b]) }, press: unexpected) == .open)
    }

    @Test func aPromptAfterCloseStopsTheHandoff() throws {
        var handoff = try ownA()
        var request = WorkspaceHandoff.Request(path: b.path, before: view([a]))
        let blocked = WorkspaceWindow(element: a.element, path: a.path, closeButton: nil)
        #expect(try handoff.advance(&request, snapshot: { view([a, b]) }, press: { _ in .success }) == .closing)
        #expect(throws: XcodeLook.Error.self) {
            try handoff.advance(&request, snapshot: { view([blocked, b]) }, press: unexpected)
        }
    }
}

// MARK: - Private

private extension WorkspaceHandoffTests {
    func view(_ windows: [WorkspaceWindow], birth: Int64 = 99) -> WorkspaceSnapshot {
        WorkspaceSnapshot(pid: 5, birth: birth, windows: Set(windows.map(\.element)), projects: windows)
    }

    func ownA() throws -> WorkspaceHandoff {
        var handoff = WorkspaceHandoff()
        var first = WorkspaceHandoff.Request(path: a.path, before: view([]))
        #expect(try handoff.advance(&first, snapshot: { view([a]) }, press: unexpected) == .open)
        return handoff
    }

    func unexpected(_ button: AXUIElement) -> AXError {
        Issue.record("Unexpected window close")
        return .failure
    }
}
