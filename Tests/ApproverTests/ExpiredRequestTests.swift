import ApplicationServices
import Core
import Foundation
import Testing
@testable import Approver

struct ExpiredRequestTests {
    private let install = ApprovalInstallation(
        entry: "/brew/opt/xctower/bin/xctower",
        cellar: "/brew/Cellar/xctower",
        signer: ""
    )
    private let window = AXUIElementCreateApplication(getpid())
    private let allow = AXUIElementCreateSystemWide()
    private let decline = AXUIElementCreateApplication(getppid())

    @Test func anExitedRequesterCanOnlyBeDeclinedOnceAcrossAnUpgrade() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        let pid = child.processIdentifier
        let prompt = dialog(pid: pid)
        var session = ApprovalSession()
        var actions = [AXUIElement]()
        for expected in [ScanResult.declined(pid), .alreadyAttempted] {
            let result = try session.declineIfExpired(
                prompt,
                install: install,
                exited: { try ApprovalOwner.birth($0) == nil },
                reread: { prompt },
                press: { actions.append($0); return .success }
            )
            #expect(result == expected)
        }
        #expect(actions == [decline])
    }

    @Test func aLiveOrReusedPIDAndAChangedDialogPreventDenial() throws {
        let original = dialog(pid: getpid())
        var session = ApprovalSession()
        let live = try session.declineIfExpired(
            original,
            install: install,
            exited: { try ApprovalOwner.birth($0) == nil },
            reread: { original },
            press: unexpected
        )
        #expect(live == nil)
        var checks = 0
        let reused = try session.declineIfExpired(
            original,
            install: install,
            exited: { _ in checks += 1; return checks == 1 },
            reread: { original },
            press: unexpected
        )
        #expect(checks == 2)
        guard case .blocked = reused else { Issue.record("Missed PID reuse"); return }
        var changed = original
        changed.declineButtons = [window]
        for fresh in [nil, changed, dialog(pid: getppid()), dialog(pid: getpid(), path: install.entry)] {
            let result = try session.declineIfExpired(
                original,
                install: install,
                exited: { _ in true },
                reread: { fresh },
                press: unexpected
            )
            guard case .blocked = result else { Issue.record("Missed dialog change"); return }
        }
        #expect(throws: POSIXError.self) {
            try session.declineIfExpired(
                original,
                install: install,
                exited: { _ in throw POSIXError(.EPERM) },
                reread: { original },
                press: unexpected
            )
        }
    }

    @Test func onlyTheEnrolledAccessQuestionIsEligible() {
        for path in ["/custom", "/brew/Cellar/xctower2/v/bin/xctower", "/brew/Cellar/xctower/../bin/xctower"] {
            #expect(dialog(pid: 42, path: path).managedRequest(for: install) == nil)
        }
        let prompt = dialog(pid: 42)
        #expect(prompt.managedRequest(for: install) == 42)
        #expect(dialog(pid: 42, path: install.entry).managedRequest(for: install) == 42)
        for extra in ["PID: 99", "Signed by: Other", "Path: /other"] {
            let conflict = ApprovalDialog(
                window: window,
                texts: prompt.texts + [extra],
                buttons: [allow],
                declineButtons: [decline]
            )
            #expect(conflict.managedRequest(for: install) == nil)
        }
        for buttons in [[], [allow], [decline, decline]] {
            var invalid = prompt
            invalid.declineButtons = buttons
            #expect(invalid.managedRequest(for: install) == nil)
        }
        #expect(dialog(pid: 42, question: "Allow another permission?").managedRequest(for: install) == nil)
        #expect(dialog(pid: 42, signer: "other").managedRequest(for: install) == nil)
    }

    @Test func aNewHandshakeCannotAdoptAnOldWindowWithTheSamePID() throws {
        var session = ApprovalSession()
        let original = dialog(pid: 42, path: install.entry)
        session.excludeExistingRequests([original], from: 42)
        let approval = session.decide(
            [original],
            trusted: [install.entry],
            executable: { _ in install.entry },
            press: unexpected
        )
        #expect(approval == .alreadyAttempted)
        let expired = try session.declineIfExpired(
            original,
            install: install,
            exited: { _ in true },
            reread: { original },
            press: { button in
                #expect(button == decline)
                return .success
            }
        )
        #expect(expired == .declined(42))
    }

    @Test func uncertainDenialCannotTurnIntoApproval() throws {
        var session = ApprovalSession()
        let prompt = dialog(pid: 42, path: install.entry)
        let result = try session.declineIfExpired(
            prompt,
            install: install,
            exited: { _ in true },
            reread: { prompt },
            press: { _ in .cannotComplete }
        )
        guard case .blocked = result else { Issue.record("Lost uncertain press"); return }
        let duplicate = try session.declineIfExpired(
            prompt,
            install: install,
            exited: { _ in true },
            reread: { prompt },
            press: unexpected
        )
        #expect(duplicate == .alreadyAttempted)
        let approval = session.decide([prompt], trusted: [install.entry], executable: { _ in install.entry }, press: unexpected)
        #expect(approval == .alreadyAttempted)
    }
}

// MARK: - Private

private extension ExpiredRequestTests {
    func dialog(
        pid: pid_t,
        path: String = "/brew/Cellar/xctower/old/bin/xctower",
        question: String = "Allow “xctower” to access Xcode?",
        signer: String = ApprovalInstallation.identifier
    ) -> ApprovalDialog {
        ApprovalDialog(
            window: window,
            texts: [question, "Path: \(path)\nPID: \(pid)\nSigned by: \(signer)"],
            buttons: [allow],
            declineButtons: [decline]
        )
    }

    func unexpected(_ button: AXUIElement) -> AXError {
        Issue.record("Unexpected button press")
        return .failure
    }
}
