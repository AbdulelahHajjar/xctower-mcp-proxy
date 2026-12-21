import Foundation

/// An attempt is valid only while its startup holds the exclusive lock
/// and its authenticated XPC peer is connected.
package struct ApprovalOwner: Equatable, Sendable {
    package static let size = 5 * MemoryLayout<Int64>.size
    package let xcode: pid_t
    package let requester: pid_t
    package let attempt: Int64
    private let xcodeBirth: Int64
    private let requesterBirth: Int64

    package init(xcode: pid_t, requester: pid_t, attempt: Int64 = .random(in: 1 ... .max)) {
        self.xcode = xcode
        self.requester = requester
        self.attempt = attempt
        xcodeBirth = (try? Self.birth(xcode)) ?? 0
        requesterBirth = (try? Self.birth(requester)) ?? 0
    }

    package static func birth(_ pid: pid_t) throws -> Int64? {
        guard pid > 0 else { throw POSIXError(.EINVAL) }
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, 4, &process, &size, nil, 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard size > 0, process.kp_proc.p_stat != SZOMB else { return nil }
        let time = process.kp_proc.p_starttime
        return Int64(time.tv_sec) * 1_000_000 + Int64(time.tv_usec)
    }

    /// Only a live catalog from this exact startup can retire its press record.
    package func finishPress(in directory: URL) throws -> Bool {
        let record = directory.appendingPathComponent("pending-press.json")
        guard let press = try ApprovalRecord.read(record), press.attempt == attempt,
              press.requester == requester, press.xcode == xcode, isActive(in: directory) else { return false }
        guard unlink(record.path) == 0 else { throw POSIXError(.EIO) }
        return true
    }

    package func write(to fd: Int32) -> Bool {
        words.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) == $0.count }
    }

    package func isActive(in directory: URL) -> Bool {
        guard attempt > 0, xcodeBirth > 0, requesterBirth > 0,
              (try? Self.birth(xcode)) == xcodeBirth, (try? Self.birth(requester)) == requesterBirth else {
            return false
        }
        let file = directory.appendingPathComponent("trust.lock")
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, info.st_size == Self.size,
              flock(fd, LOCK_SH | LOCK_NB) == -1, errno == EWOULDBLOCK else { return false }
        var record = [Int64](repeating: 0, count: 5)
        let count = record.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        return count == Self.size && record == words
    }
}

// MARK: - Private

private extension ApprovalOwner {
    var words: [Int64] {
        [Int64(xcode).littleEndian, Int64(requester), xcodeBirth, requesterBirth, attempt]
    }
}
