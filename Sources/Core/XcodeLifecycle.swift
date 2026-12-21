import AppKit

/// NSWorkspace updates its application list as the main run loop advances.
@MainActor
package final class XcodeLifecycle {
    private let receive: @MainActor (Event) -> Void
    private var applications: NSKeyValueObservation?
    private var launch: NSKeyValueObservation?
    private var notifications = [NSObjectProtocol]()
    private var current: NSRunningApplication?
    private var lastReady: NSRunningApplication?
    private var generation: UInt64 = 0
    private var state: State?

    package init(receive: @escaping @MainActor (Event) -> Void) {
        self.receive = receive
    }

    package func start() {
        let workspace = NSWorkspace.shared
        applications = workspace.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        let center = workspace.notificationCenter
        notifications.append(
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == XcodeMCP.xcodeIdentifier else { return }
                DispatchQueue.main.async {
                    guard let self, self.current == app, app.isTerminated == false else { return }
                    self.receive(.activated)
                }
            }
        )
        notifications.append(
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.refresh()
                    self.receive(.woke)
                }
            }
        )
        refresh()
    }

    isolated deinit {
        for token in notifications {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
    }
}

// MARK: - Private

private extension XcodeLifecycle {
    func refresh() {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == XcodeMCP.xcodeIdentifier && $0.isTerminated == false
        }
        let selected = apps.count == 1 ? apps.first : nil
        if selected != current {
            launch = nil
            current = selected
            launch = selected?.observe(\.isFinishedLaunching) { [weak self] _, _ in
                DispatchQueue.main.async { self?.refresh() }
            }
        }
        let next: State
        if let selected, selected.isFinishedLaunching {
            // A second Xcode can temporarily suspend selection. NSRunningApplication
            // equality identifies the original launch even if a new process reuses its PID.
            if selected != lastReady {
                generation += 1
                lastReady = selected
            }
            next = .ready(selected.processIdentifier, generation: generation)
        } else if let selected {
            next = .launching(selected.processIdentifier)
        } else if apps.isEmpty {
            lastReady = nil
            next = .closed
        } else {
            next = .ambiguous(apps.map(\.processIdentifier).sorted())
        }
        guard next != state else { return }
        state = next
        receive(.changed(next))
    }
}
