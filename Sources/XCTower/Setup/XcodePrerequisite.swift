import AppKit
import Core

@MainActor
struct XcodePrerequisite {
    var runningPIDs: () -> [pid_t] = XcodeMCP.runningXcodePIDs
    var runningBridge: (pid_t) throws -> String? = { pid in
        if let path = XcodeMCP.bridgePath(forXcodePID: pid) { return path }
        guard XcodeMCP.isXcode(pid) else { throw unverified }
        return nil
    }
    var installedApps: () -> [URL] = {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: XcodeMCP.xcodeIdentifier)
    }
    var isAppleXcode: (URL) -> Bool = XcodeMCP.isXcode(at:)

    func inspect() throws -> String {
        let pids = runningPIDs().sorted()
        let result = Result { try inspect(pids) }
        guard runningPIDs().sorted() == pids else {
            throw Failure("Xcode changed during the check. Wait for it to finish opening or closing.")
        }
        return try result.get()
    }
}

// MARK: - Private

private extension XcodePrerequisite {
    static let unverified = Failure("Couldn’t verify Xcode’s identity. Open a trusted copy from Apple.")
    static let missingBridge = Failure("Couldn’t use mcpbridge. Open full Xcode 26.3 or later, or update Xcode.")

    func inspect(_ pids: [pid_t]) throws -> String {
        guard pids.count <= 1 else {
            throw Failure("Multiple copies of Xcode are running. Leave only the one you want to use open.")
        }
        if let pid = pids.first {
            guard let path = try runningBridge(pid), usableBridge(path) else { throw Self.missingBridge }
            return "Running copy has mcpbridge"
        }

        var seen = Set<URL>()
        var verified = false
        for url in installedApps() where url.isFileURL {
            guard let app = ApprovalInstallation.canonical(url.path), seen.insert(app).inserted,
                  isAppleXcode(app) else { continue }
            verified = true
            if usableBridge(app.appendingPathComponent("Contents/Developer/usr/bin/mcpbridge").path) {
                return "Found an installed copy with mcpbridge. Xcode is closed."
            }
        }
        if verified { throw Self.missingBridge }
        if seen.isEmpty == false { throw Self.unverified }
        throw Failure("Couldn’t find Xcode. Open it once or install Xcode 26.3 or later.")
    }

    func usableBridge(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && access(path, R_OK | X_OK) == 0
    }
}
