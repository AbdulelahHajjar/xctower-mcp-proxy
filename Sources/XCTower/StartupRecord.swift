import Core
import Foundation

/// Only the lock holder owns a startup. Bytes left by a crash cannot prove a
/// dialog is open. An unconfirmed Allow press has its own durable record.
enum StartupRecord {
    static func validate(_ fd: Int32) throws {
        var info = stat()
        let pidSize = MemoryLayout<pid_t>.size
        guard fstat(fd, &info) == 0, info.st_nlink == 1, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFREG,
              [0, pidSize, 2 * pidSize, ApprovalOwner.size].contains(Int(info.st_size)) else {
            throw Failure("Unknown Xcode approval record. Leave the lock intact and check its format.")
        }
        if info.st_size == 0 { return }
        var pid: pid_t = 0
        guard pread(fd, &pid, pidSize, 0) == pidSize, pid > 1 else {
            throw Failure("Invalid interrupted approval record.")
        }
    }

    static func requireResolvedPress(_ directory: URL) throws {
        if try ApprovalRecord.read(directory.appendingPathComponent("pending-press.json"))?.expired == false {
            throw Failure("An Allow click is unresolved. Check Xcode and finish the earlier connection.")
        }
    }

    static func inspect(_ directory: URL) throws {
        try requireResolvedPress(directory)
        for name in ["window.lock", "trust.lock"] {
            let path = directory.appendingPathComponent(name)
            guard try InstallTransaction.inode(path) != nil else { continue }
            let fd = open(path.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw Failure("Cannot inspect \(name).") }
            defer { close(fd) }
            guard flock(fd, LOCK_SH | LOCK_NB) == 0 else {
                throw Failure(name == "window.lock" ? "An Xcode handoff is in progress." : "Another connection is starting. Check Xcode for an Allow prompt.")
            }
            defer { flock(fd, LOCK_UN) }
            if name == "trust.lock" { try validate(fd) }
        }
    }
}
