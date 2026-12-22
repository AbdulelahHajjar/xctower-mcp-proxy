import AppKit
import Core
import Foundation

/// Object specifiers and event codes come from Xcode's scripting dictionary.
struct XcodeEvents {
    typealias Descriptor = NSAppleEventDescriptor

    func windows() throws -> [ProjectWindow] {
        guard let pid = try instance() else { return [] }
        return try workspaceWindows(pid: pid) { try get($0, pid: pid) }
    }

    /// Xcode can report "no such object" for the document of a non-workspace window.
    /// Select workspace windows in Xcode and keep each path tied to its ID across reordering.
    func workspaceWindows(pid: pid_t, read: (Descriptor) throws -> Descriptor) throws -> [ProjectWindow] {
        guard let window = Descriptor(descriptorType: typeObjectBeingExamined, bytes: nil, length: 0) else {
            throw Failure("Could not construct the window selector.")
        }
        let documentClass = try property("pcls", of: property("docu", of: window))
        let workspaces = try windows(where: documentClass, equals: Descriptor(typeCode: code("wksd")))
        let ids = try read(property("ID  ", of: workspaces))
        guard ids.descriptorType == code("list") else { throw Failure("Invalid Xcode window list.") }
        var result = [ProjectWindow]()
        for offset in 0..<ids.numberOfItems {
            guard let id = ids.atIndex(offset + 1)?.int32Value, id != 0 else {
                throw Failure("Xcode returned an invalid window ID.")
            }
            let matching = try windows(where: property("ID  ", of: window), equals: Descriptor(int32: id))
            let paths = try read(property("ppth", of: property("docu", of: matching)))
            guard paths.descriptorType == code("list") else { throw Failure("Invalid Xcode window path list.") }
            // A window closed after enumeration has no match. A missing path in a match is an error.
            if paths.numberOfItems == 0 { continue }
            guard paths.numberOfItems == 1, let value = paths.atIndex(1) else {
                throw Failure("Xcode did not identify a unique workspace for window \(id).")
            }
            result.append(ProjectWindow(pid: pid, id: id, path: try projectPath(value)))
        }
        return result
    }

    /// macOS open passes its environment to a newly launched app. The CLI's
    /// settings can be isolated without redirecting Xcode's preferences and caches.
    static func launchEnvironment(from environment: [String: String]) throws -> [String: String] {
        guard let account = getpwuid(getuid()), let directory = account.pointee.pw_dir,
              let home = String(validatingCString: directory), home.hasPrefix("/") else {
            throw Failure("Cannot determine the account home for launching Xcode.")
        }
        var result = environment
        result.removeValue(forKey: "CFFIXED_USER_HOME")
        result["HOME"] = home
        return result
    }

    func openProject(_ project: URL) throws -> Process {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.environment = try Self.launchEnvironment(from: ProcessInfo.processInfo.environment)
        if let pid = try instance() {
            guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL else {
                throw Failure("Cannot locate the running Xcode application.")
            }
            task.arguments = ["-F", "-a", bundle.path, project.path]
        } else {
            task.arguments = ["-F", "-b", XcodeMCP.xcodeIdentifier, project.path]
        }
        try task.run()
        return task
    }

    func close(_ original: [ProjectWindow], lease: Lease) throws {
        guard let window = original.first else { throw Failure("No workspace window to close.") }
        let target = try document(window.id)
        let commands: [(StaticString, StaticString)] = [("xcod", "stop"), ("core", "clos")]
        for (suite, action) in commands {
            if code(action) == code("clos") {
                let deadline = ProcessInfo.processInfo.systemUptime + 15
                while try actionInProgress(target, pid: window.pid) {
                    guard ProcessInfo.processInfo.systemUptime < deadline else {
                        throw Failure("The previous scheme is still running. Its window stays open.")
                    }
                    Thread.sleep(forTimeInterval: 0.2)
                }
            }
            let current = try windows().filter { $0.path == window.path }
            guard Set(current) == Set(original),
                  try projectPath(get(property("ppth", of: target), pid: window.pid)) == window.path else {
                throw Failure("The previous workspace changed. Left it open.")
            }
            let event = event(suite, action, pid: window.pid)
            event.setParam(target, forKeyword: code("----"))
            if code(action) == code("clos") {
                event.setParam(Descriptor(enumCode: code("yes ")), forKeyword: code("savo"))
            }
            try lease.asOwner {
                _ = try event.sendEvent(options: [.noReply, .neverInteract], timeout: 5)
            }
        }
    }

    // MARK: - Private

    private func instance() throws -> pid_t? {
        let pids = XcodeMCP.runningXcodePIDs()
        guard pids.count <= 1 else { throw Failure("Multiple Xcode instances are open. Choose one before taking a turn.") }
        guard let pid = pids.first else { return nil }
        guard XcodeMCP.isXcode(pid) else { throw Failure("Cannot verify the running Xcode signature.") }
        return pid
    }

    private func actionInProgress(_ document: Descriptor, pid: pid_t) throws -> Bool {
        // A workspace with no scheme history reports errAENoSuchObject for this property.
        let last = try get(property("lsar", of: document), pid: pid, absentActionAllowed: true)
        if last.descriptorType == code("msng") || last.typeCodeValue == code("msng") { return false }
        return try get(property("sarc", of: last), pid: pid).booleanValue == false
    }

    private func code(_ text: StaticString) -> UInt32 {
        text.withUTF8Buffer { $0.reduce(0) { ($0 << 8) | UInt32($1) } }
    }

    private func event(_ suite: StaticString, _ action: StaticString, pid: pid_t) -> Descriptor {
        Descriptor(
            eventClass: code(suite),
            eventID: code(action),
            targetDescriptor: Descriptor(processIdentifier: pid),
            returnID: -1,
            transactionID: 0
        )
    }

    private func object(
        _ type: StaticString,
        form: StaticString,
        selection: Descriptor,
        container: Descriptor = .null()
    ) throws -> Descriptor {
        let record = Descriptor.record()
        record.setDescriptor(Descriptor(typeCode: code(type)), forKeyword: code("want"))
        record.setDescriptor(Descriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(selection, forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        guard let result = record.coerce(toDescriptorType: code("obj ")) else {
            throw Failure("Cannot encode the Xcode object specifier.")
        }
        return result
    }

    private func property(_ name: StaticString, of container: Descriptor) throws -> Descriptor {
        try object("prop", form: "prop", selection: Descriptor(typeCode: code(name)), container: container)
    }

    private func windows(where property: Descriptor, equals value: Descriptor) throws -> Descriptor {
        let comparison = Descriptor.record()
        comparison.setDescriptor(Descriptor(enumCode: code("=   ")), forKeyword: code("relo"))
        comparison.setDescriptor(property, forKeyword: code("obj1"))
        comparison.setDescriptor(value, forKeyword: code("obj2"))
        guard let test = comparison.coerce(toDescriptorType: typeCompDescriptor) else {
            throw Failure("Cannot encode the Xcode window comparison.")
        }
        return try object("cwin", form: "test", selection: test)
    }

    private func document(_ id: Int32) throws -> Descriptor {
        try property("docu", of: object("cwin", form: "ID  ", selection: Descriptor(int32: id)))
    }

    private func projectPath(_ value: Descriptor) throws -> String {
        guard let path = value.stringValue, path.hasPrefix("/") else {
            throw Failure("Xcode returned a window without a valid project path.")
        }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func get(_ target: Descriptor, pid: pid_t, absentActionAllowed: Bool = false) throws -> Descriptor {
        let request = event("core", "getd", pid: pid)
        request.setParam(target, forKeyword: code("----"))
        let reply = try request.sendEvent(options: [.waitForReply, .neverInteract], timeout: 10)
        if let error = reply.paramDescriptor(forKeyword: code("errn"))?.int32Value, error != 0 {
            if absentActionAllowed && error == errAENoSuchObject { return Descriptor(typeCode: code("msng")) }
            let reason = reply.paramDescriptor(forKeyword: code("errs"))?.stringValue ?? "Apple event failed"
            throw Failure("Xcode: \(reason) (\(error))")
        }
        guard let value = reply.paramDescriptor(forKeyword: code("----")) else {
            throw Failure("Xcode did not return a window description.")
        }
        return value
    }
}
