import Core
import Foundation
import Testing
@testable import XCTower

struct SetupTests {
    @Test func readOnlyChecksNeverCleanAnAbandonedLease() throws {
        let home = try TestHome()
        let lease = SetupState.lease(home: home.url)
        #expect(try lease.inspect() == nil)
        #expect(FileManager.default.fileExists(atPath: lease.directory.path) == false)
        try FileManager.default.createDirectory(at: lease.directory, withIntermediateDirectories: true)
        let stale = Data(#"{"pid":2147483647,"acquired_at":10}"#.utf8)
        try stale.write(to: lease.record)
        #expect(try lease.inspect() == nil)
        #expect(try Data(contentsOf: lease.record) == stale)
        try lease.acquire(wait: 0)
        #expect(throws: Failure.self) { try SetupState.setLease(true, home: home.url) }
        #expect(try lease.inspect()?.pid == getpid())
        try lease.release()
        try SetupState.setLease(true, home: home.url)
        let marker = Installer(home: home.url).marker
        let inode = try InstallTransaction.inode(marker)
        try SetupState.setLease(true, home: home.url)
        #expect(try InstallTransaction.inode(marker) == inode)
        try SetupState.setLease(false, home: home.url)
    }

    @Test func abandonedStartupDoesNotBlockSetupOrMaskAnUncertainPress() throws {
        let home = try TestHome()
        let path = home.url.appendingPathComponent("trust.lock")
        try StartupRecord.inspect(home.url)
        #expect(FileManager.default.fileExists(atPath: path.path) == false)
        let interrupted = [getpid()].withUnsafeBytes { Data($0) }
        try interrupted.write(to: path)
        try StartupRecord.inspect(home.url)
        _ = try withFileLock(path) {
            #expect(throws: Failure.self) { try StartupRecord.inspect(home.url) }
        }
        let pending = home.url.appendingPathComponent("pending-press.json")
        try JSONEncoder().encode(ApprovalRecord(xcode: getpid(), requester: getppid())).write(to: pending)
        #expect(throws: Failure.self) { try StartupRecord.inspect(home.url) }
        try JSONEncoder().encode(ApprovalRecord(xcode: getpid(), requester: 2147483647)).write(to: pending)
        try StartupRecord.inspect(home.url)
        #expect(try Data(contentsOf: path) == interrupted)
    }

    @Test func inspectionRejectsLinksAndInvalidRecords() throws {
        let home = try TestHome()
        let path = home.url.appendingPathComponent("trust.lock")
        let original = home.url.appendingPathComponent("original")
        try Data().write(to: original)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: original)
        #expect(throws: (any Error).self) { try StartupRecord.inspect(home.url) }
        try FileManager.default.removeItem(at: path)
        for words: [pid_t] in [[0], [getpid(), getppid(), 1]] {
            let data = words.withUnsafeBytes { Data($0) }
            try data.write(to: path)
            #expect(throws: Failure.self) { try StartupRecord.inspect(home.url) }
            #expect(try Data(contentsOf: path) == data)
        }
    }

    @Test func helperGuidanceAndFirstRunDefaults() throws {
        let home = try TestHome()
        let installer = Installer(home: home.url, service: { args in
            #expect(args.first == "print")
            return nil
        })
        #expect(try installer.inspectApproval() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.url.path).isEmpty)
        let approval = SetupCopy.approval(false, attached: false, repair: nil)
        let lease = SetupCopy.serialize(false, enabled: false)
        #expect(approval.last?.contains("( ) Enable Auto Approve") == true)
        #expect(approval.last?.contains("(•) Setup later") == true)
        #expect(lease.last?.contains("( ) Enable Serialize") == true)
        #expect(lease.last?.contains("(•) No, let sessions work in parallel") == true)
        #expect(approval.count <= 21 && lease.count <= 21)
        for status in [ApprovalStatus.access, .newer, .unavailable, .untrusted, .outdated, .observing] {
            #expect(throws: Failure.self) { try status.requireReady(home: home.url) }
        }
        try ApprovalStatus.ready.requireReady(home: home.url)
        #expect(ApprovalStatus.access.guidance(home: home.url).contains(ApprovalInstallation.helper(in: home.url).path))
    }

    @Test func permissionNeedsFreshEvidenceAfterGrant() throws {
        let home = try TestHome()
        let start = ContinuousClock.now + .seconds(1)
        var check = PermissionCheck(now: start)
        var reads = 0
        func update(_ seconds: Int, _ status: ApprovalStatus, enter: Bool = false) throws -> Bool {
            try check.update(home: home.url, now: start + .seconds(seconds), continuing: enter) {
                reads += 1
                return status
            }
        }
        #expect(try update(0, .access) == false)
        #expect(try update(0, .ready, enter: true) == false)
        #expect(try update(0, .ready) == false)
        #expect(reads == 1)
        #expect(try update(1, .ready) == false)
        #expect(check.ready)
        #expect(try update(3, .access) == false)
        #expect(reads == 2)
        #expect(try update(4, .access, enter: true) == false)
        #expect(check.ready == false)
        #expect(try update(5, .ready) == false)
        #expect(try update(6, .ready, enter: true))
        #expect(throws: Failure.self) { try update(7, .unavailable, enter: true) }
        #expect(throws: Failure.self) { try update(301, .access) }
    }
}
