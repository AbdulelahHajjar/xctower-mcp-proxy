import Darwin
import notify
import Foundation

/// These notifications are hints. They contain neither authority nor a reliable event count.
package enum XCTowerSignal: String {
    case projectOpened

    package func post(in directory: URL) throws {
        let status = notify_post(try name(in: directory))
        guard status == NOTIFY_STATUS_OK else { throw Error.post(rawValue, status) }
    }

    package func observe(
        in directory: URL,
        receive: @escaping @MainActor @Sendable () -> Void
    ) throws -> Observation {
        var token: Int32 = 0
        let status = notify_register_dispatch(try name(in: directory), &token, .main) { _ in
            DispatchQueue.main.async { receive() }
        }
        guard status == NOTIFY_STATUS_OK else { throw Error.observe(rawValue, status) }
        return Observation(token: token)
    }
}

// MARK: - Private

private extension XCTowerSignal {
    func name(in directory: URL) throws -> String {
        // Different homes, including temporary test homes, must never wake one another.
        var info = stat()
        guard stat(directory.path, &info) == 0 else { throw Error.directory(errno) }
        return "user.uid.\(getuid()).io.github.sevenbitstools.xctower.\(info.st_dev).\(info.st_ino).\(rawValue)"
    }
}

// MARK: - XCTowerSignal.Observation

extension XCTowerSignal {
    package final class Observation {
        private let token: Int32

        fileprivate init(token: Int32) {
            self.token = token
        }

        deinit { notify_cancel(token) }
    }
}

// MARK: - XCTowerSignal.Error

extension XCTowerSignal {
    private enum Error: LocalizedError {
        case directory(Int32)
        case post(String, UInt32)
        case observe(String, UInt32)

        var errorDescription: String? {
            switch self {
            case .directory(let code): "Cannot identify XCTower's state directory: \(String(cString: strerror(code)))"
            case .post(let name, let code): "Cannot post \(name) notification (\(code))."
            case .observe(let name, let code): "Cannot observe \(name) notification (\(code))."
            }
        }
    }
}
