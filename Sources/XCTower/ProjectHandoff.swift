import Core
import Foundation

struct ProjectHandoff {
    let directory: URL
    let lease: Lease
    var windows: () throws -> [ProjectWindow] = XcodeEvents().windows
    var close: ([ProjectWindow], Lease) throws -> Void = XcodeEvents().close
    var open: (URL) throws -> Process? = XcodeEvents().openProject
    var timeout: TimeInterval = 120

    func take(_ project: URL) throws {
        var isDirectory: ObjCBool = false
        guard ["xcodeproj", "xcworkspace"].contains(project.pathExtension),
              project.path.contains("\n") == false,
              FileManager.default.fileExists(atPath: project.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw Failure("Expected an existing .xcodeproj or .xcworkspace.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try lease.acquire(wait: 86_400)
        do {
            try withFileLock(directory.appendingPathComponent("window.lock")) {
                try handoff(project)
            }
        } catch {
            let retained = try lease.status()?.pid == lease.pid
            let advice = retained ? "You still hold Xcode. Release with \(XCTower.command) release --pid \(lease.pid)." : "You no longer hold Xcode."
            throw Failure("\(error.localizedDescription) \(advice)")
        }
    }

    // MARK: - Private

    private func handoff(_ project: URL) throws {
        let record = directory.appendingPathComponent("window")
        let before = try windows()
        try lease.asOwner {}
        let previous: [ProjectWindow]
        do {
            previous = try String(contentsOf: record, encoding: .utf8)
                .split(separator: "\n")
                .map(ProjectWindow.init(record:))
        } catch CocoaError.fileReadNoSuchFile {
            previous = []
        }
        if let last = previous.first, last.path != project.path {
            let visible = before.filter { $0.path == last.path }
            if visible.isEmpty == false, Set(visible).isSubset(of: Set(previous)),
               Set(try windows().filter { $0.path == last.path }) == Set(visible) {
                try lease.asOwner {}
                try close(visible, lease)
                try wait("Xcode didn't close \(last.path).") {
                    try windows().allSatisfy { $0.path != last.path }
                }
            }
        }
        if let task = try lease.asOwner({ try open(project) }) {
            let deadline = ProcessInfo.processInfo.systemUptime + 15
            while task.isRunning {
                if ProcessInfo.processInfo.systemUptime >= deadline {
                    task.terminate()
                    throw Failure("macOS did not finish the open request. Check the workspace before retrying.")
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard task.terminationStatus == 0 else { throw Failure("Could not open \(project.path).") }
        }
        try wait("Xcode didn't open \(project.path). Check the project window and any approval prompt.") {
            let opened = try windows().filter { $0.path == project.path }
            guard opened.isEmpty == false else { return false }
            if let pid = before.first?.pid, opened.contains(where: { $0.pid != pid }) {
                throw Failure("Xcode changed during the handoff. Left the resulting windows unclaimed.")
            }
            if before.contains(where: { $0.path == project.path }) == false {
                let lines = opened.map(\.description).joined(separator: "\n") + "\n"
                try lines.write(to: record, atomically: true, encoding: .utf8)
            }
            return true
        }
        try lease.asOwner { try XCTowerSignal.projectOpened.post(in: directory) }
    }

    private func wait(_ problem: String, until done: () throws -> Bool) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if try done() { return }
            Thread.sleep(forTimeInterval: 0.25)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw Failure(problem)
    }
}
