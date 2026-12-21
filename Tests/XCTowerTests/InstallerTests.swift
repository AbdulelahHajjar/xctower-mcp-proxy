import Core
import Foundation
import Testing
@testable import XCTower

struct InstallerTests {
    let home: TestHome
    let source: URL

    private var command: [String] { [ApprovalInstallation.helper(in: home.url).path] }

    init() throws {
        home = try TestHome()
        source = home.url.appendingPathComponent("artifacts")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        try Data("xctower".utf8).write(to: source.appendingPathComponent("xctower"))
        try Data("helper".utf8).write(to: source.appendingPathComponent("xctower-approver"))
    }

    @Test(arguments: [[], ["--lease"], ["--auto-approve"], ["--auto-approve", "--lease"]])
    func options(_ options: [String]) throws {
        var loaded: [String]?
        var changes = 0
        let installer = try fixture(
            service: { args in
                if args[0] == "print" { return loaded }
                changes += 1
                loaded = args[0] == "bootstrap" ? try arguments(at: args[2]) : nil
                return nil
            },
            verify: { _, _ in }
        )
        try installer.install(options)
        let enabled = options.contains("--auto-approve")
        let marker = home.url.appendingPathComponent(".xctower/lease-required")
        let config = home.url.appendingPathComponent(".xctower/config.json")
        let cli = home.url.appendingPathComponent("bin/xctower")
        #expect(FileManager.default.fileExists(atPath: cli.path))
        #expect(loaded == (enabled ? command : nil))
        #expect(try FileManager.default.contentsOfDirectory(atPath: cli.deletingLastPathComponent().path) == ["xctower"])
        #expect(FileManager.default.fileExists(atPath: marker.path) == options.contains("--lease"))
        #expect(FileManager.default.fileExists(atPath: config.path) == enabled)
        if enabled {
            #expect(XcodeMCP.loadTrustedPaths(at: config.path) == [cli.path])
        }
        let original = try FileManager.default.attributesOfItem(atPath: cli.path)[.systemFileNumber] as? Int
        try installer.install([])
        #expect(try FileManager.default.attributesOfItem(atPath: cli.path)[.systemFileNumber] as? Int == original)
        #expect(changes == (enabled ? 1 : 0))
        if enabled { #expect(XcodeMCP.loadTrustedPaths(at: config.path) == [cli.path]) }
        try installer.install(["--no-lease", "--no-auto-approve"])
        #expect(loaded == nil)
        #expect(FileManager.default.fileExists(atPath: marker.path) == false)
    }

    @Test func updateRespectsExistingServiceAndTrustSettings() throws {
        let cli = home.url.appendingPathComponent("bin/xctower")
        let agent = home.url.appendingPathComponent("Library/LaunchAgents/io.github.sevenbitstools.xctower.approver.plist")
        let config = home.url.appendingPathComponent(".xctower/config.json")
        var loaded: [String]?
        var events = [String]()
        let installer = try fixture(
            service: { args in
                if args[0] == "print" { return loaded }
                events.append(args[0])
                loaded = args[0] == "bootstrap" ? try arguments(at: args[2]) : nil
                return nil
            },
            verify: { _, identifier in
                #expect([ApprovalInstallation.identifier, ApprovalInstallation.label].contains(identifier))
            }
        )
        try installer.install(["--lease", "--auto-approve"])
        var dictionary = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
        dictionary["anotherSetting"] = 42
        let settings = try JSONSerialization.data(withJSONObject: dictionary)
        try settings.write(to: config)
        let current = try Data(contentsOf: agent)
        var custom = try #require(try PropertyListSerialization.propertyList(from: current, format: nil) as? [String: Any])
        #expect(custom["Label"] as? String == "io.github.sevenbitstools.xctower.approver")
        #expect(custom["StandardErrorPath"] == nil)
        custom["ProgramArguments"] = [cli.path, "serve"]
        let modified = try PropertyListSerialization.data(fromPropertyList: custom, format: .xml, options: 0)
        try modified.write(to: agent)
        events.removeAll()
        #expect(throws: Failure.self) { try installer.install([]) }
        #expect(events.isEmpty)
        #expect(try Data(contentsOf: agent) == modified)
        try current.write(to: agent)
        loaded = [cli.path, "serve"]
        #expect(throws: Failure.self) { try installer.install(["--no-auto-approve"]) }
        #expect(events.isEmpty)
        loaded = command
        try Data("new version".utf8).write(to: source.appendingPathComponent("xctower"))
        try installer.install([])
        #expect(events.isEmpty)
        #expect(loaded == command)
        #expect(try Data(contentsOf: config) == settings)
        #expect(FileManager.default.fileExists(atPath: home.url.appendingPathComponent(".xctower/lease-required").path))
        #expect(try Data(contentsOf: cli) == Data("new version".utf8))
    }

    @Test func previouslyCombinedServiceMigratesOnce() throws {
        let cli = home.url.appendingPathComponent("bin/xctower")
        let plist = ApprovalInstallation.agent(in: home.url)
        let state = home.url.appendingPathComponent(".xctower")
        var current: [String]? = [cli.path, "approve"]
        var calls: [String] = []
        var installer = try fixture(
            service: { args in
                if args[0] == "print" { return current }
                calls.append(args[0])
                current = args[0] == "bootstrap" ? try arguments(at: args[2]) : nil
                return nil
            },
            verify: { _, _ in }
        )
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old: [String: Any] = [
            "Label": ApprovalInstallation.label,
            "ProgramArguments": [cli.path, "approve"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ThrottleInterval": 5,
            "StandardErrorPath": state.appendingPathComponent("logs/approver.log").path
        ]
        try PropertyListSerialization.data(fromPropertyList: old, format: .xml, options: 0).write(to: plist)
        let config = state.appendingPathComponent("config.json")
        let settings: [String: Any] = ["trustedPaths": [cli.path, "/other"], "extra": true]
        try JSONSerialization.data(withJSONObject: settings).write(to: config)
        installer.confirmTrust = { trust in
            #expect(trust.paths == [cli.path, "/other"])
        }
        try installer.install([])
        try installer.install([])
        #expect(calls == ["bootout", "bootstrap"])
        #expect(current == command)
        #expect(XcodeMCP.loadTrustedPaths(at: config.path) == [cli.path, "/other"])
        let data = try Data(contentsOf: config)
        #expect((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["extra"] as? Bool == true)
    }

    @Test func previousLogRedirectMigratesOnceAndRejectsOtherDestinations() throws {
        var current: [String]?
        var calls = [String]()
        var installer = try fixture(
            service: { args in
                if args[0] == "print" { return current }
                calls.append(args[0])
                current = args[0] == "bootstrap" ? try arguments(at: args[2]) : nil
                return nil
            },
            verify: { _, _ in }
        )
        try installer.install(["--auto-approve"])
        installer.source = home.url.appendingPathComponent("bin")
        let plist = ApprovalInstallation.agent(in: home.url)
        let original = try Data(contentsOf: plist)
        var fields = try #require(try PropertyListSerialization.propertyList(from: original, format: nil) as? [String: Any])
        func setLog(_ path: String) throws {
            fields["StandardErrorPath"] = path
            try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0).write(to: plist)
        }
        calls.removeAll()
        try setLog("/tmp/other")
        #expect(throws: Failure.self) { try installer.configure(approval: true) }
        #expect(calls.isEmpty)
        try setLog(home.url.appendingPathComponent(".xctower/logs/approver.log").path)
        try installer.configure(approval: true)
        try installer.configure(approval: true)
        #expect(try Data(contentsOf: plist) == original)
        #expect(calls == ["bootout", "bootstrap"])
    }

    @Test func extraTrustRequiresReviewBeforeSigningOrStarting() throws {
        var current: [String]?
        var installer = try fixture(
            service: { args in
                if args[0] == "print" { return current }
                current = args[0] == "bootstrap" ? try arguments(at: args[2]) : nil
                return nil
            },
            verify: { _, _ in }
        )
        try installer.install([])
        installer.source = home.url.appendingPathComponent("bin")
        let config = home.url.appendingPathComponent(".xctower/config.json")
        let entry = installer.source.appendingPathComponent("xctower").path
        let accepted = ApprovalTrust(entry: entry, paths: [entry, "/custom tool"])
        let original = try JSONEncoder().encode(["trustedPaths": accepted.paths])
        try original.write(to: config)
        var signed = false
        installer.signHelper = { _, _, _ in signed = true }
        var reviews = 0
        installer.confirmTrust = { trust in
            reviews += 1
            #expect(trust.review.contains { $0.contains("/custom tool") })
            #expect(trust.review.contains { $0.contains("without") })
            throw Failure("Declined")
        }
        #expect(throws: Failure.self) { try installer.configure(approval: true) }
        #expect(reviews == 1)
        #expect(try Data(contentsOf: config) == original)
        let changed = try JSONEncoder().encode(["trustedPaths": [entry, "/unreviewed"]])
        installer.confirmTrust = { _ in try changed.write(to: config) }
        #expect(throws: Failure.self) { try installer.configure(approval: true) }
        installer.confirmTrust = { try $0.requireMatch(accepted) }
        #expect(throws: Failure.self) { try installer.configure(approval: true) }
        #expect(try Data(contentsOf: config) == changed)
        #expect(signed == false)
        #expect(current == nil)
        try original.write(to: config)
        installer.signHelper = { _, _, _ in try changed.write(to: config) }
        #expect(throws: Failure.self) { try installer.configure(approval: true) }
        #expect(try Data(contentsOf: config) == changed)
        #expect(try InstallTransaction.inode(ApprovalInstallation.helper(in: home.url)) == nil)
        #expect(current == nil)
        installer.signHelper = { _, _, _ in signed = true }
        try original.write(to: config)
        try installer.configure(approval: true)
        #expect(signed)
        #expect(current == command)
        #expect(XcodeMCP.loadTrustedPaths(at: config.path) == accepted.paths)
        installer.confirmTrust = { _ in throw Failure("Declined") }
        #expect(throws: Failure.self) { try installer.configure(approval: true) }
        #expect(current == command)
        try installer.configure(approval: false)
        #expect(current == nil)
    }

    @Test func trustCannotHideAPathOrSubstituteEquivalentUnicode() throws {
        let entry = "/bin/xctower"
        let original = ApprovalTrust(entry: entry, paths: [entry, "/caf\u{e9}"])
        let changed = ApprovalTrust(entry: entry, paths: [entry, "/cafe\u{301}"])
        #expect(throws: Failure.self) { try changed.requireMatch(original) }
        let installation = ApprovalInstallation(entry: "/caf\u{e9}", cellar: nil, signer: "")
        #expect(installation.matchesEntry("/cafe\u{301}") == false)
        for invalid in ["relative", "/two\nlines", "/hide\u{1b}[2J", "/a\u{202e}b"] {
            let trust = ApprovalTrust(entry: entry, paths: [entry, invalid])
            #expect(throws: Failure.self) { try trust.validate() }
        }
    }

    @Test func attachAndDetachAreIndependentOfTheLeaseAndKey() throws {
        var current: [String]?
        var changes: [String] = []
        var installer = try fixture(
            service: { args in
                if args[0] == "print" { return current }
                changes.append(args[0])
                current = args[0] == "bootstrap" ? try arguments(at: args[2]) : nil
                return nil
            },
            verify: { _, _ in }
        )
        try installer.install(["--lease"])
        installer.source = home.url.appendingPathComponent("bin")
        let lock = home.url.appendingPathComponent(".xctower/trust.lock")
        try [getpid()].withUnsafeBytes { try Data($0).write(to: lock) }
        try installer.configure(approval: true)
        let helper = ApprovalInstallation.helper(in: home.url)
        let inode = try InstallTransaction.inode(helper)
        #expect(inode != nil)
        try installer.configure(approval: true)
        #expect(try InstallTransaction.inode(helper) == inode)
        let logs = home.url.appendingPathComponent(".xctower/logs")
        try FileManager.default.removeItem(at: logs)
        try FileManager.default.createSymbolicLink(at: logs, withDestinationURL: home.url)
        #expect(throws: (any Error).self) { try installer.configure(approval: true) }
        #expect(try InstallTransaction.inode(home.url.appendingPathComponent("approver.log")) == nil)
        #expect(current == command)
        try FileManager.default.removeItem(at: home.url.appendingPathComponent(".xctower/signing-identity"))
        try FileManager.default.removeItem(at: home.url.appendingPathComponent(".xctower/libexec/xctower-approver"))
        try installer.configure(approval: false)
        try installer.configure(approval: false)
        #expect(changes == ["bootstrap", "bootout"])
        #expect(try InstallTransaction.inode(helper) == nil)
        #expect(try InstallTransaction.inode(home.url.appendingPathComponent(".xctower/lease-required")) != nil)
    }

    @Test func invalidEnrollmentAndOutstandingApprovalsDoNotReplaceFiles() throws {
        let installer = try fixture(
            service: { args in
                #expect(args.first == "print")
                return nil
            },
            verify: { _, _ in }
        )
        let state = home.url.appendingPathComponent(".xctower")
        let config = state.appendingPathComponent("config.json")
        let cli = home.url.appendingPathComponent("bin/xctower")
        try installer.install([])
        let original = try Data(contentsOf: cli)
        try Data("new".utf8).write(to: source.appendingPathComponent("xctower"))
        for contents in ["broken", #"{"trustedPaths":[]}"#, #"{"trustedPaths":["/other"]}"#] {
            try Data(contents.utf8).write(to: config)
            #expect(throws: (any Error).self) { try installer.install(["--auto-approve"]) }
            #expect(try Data(contentsOf: cli) == original)
            #expect(try Data(contentsOf: config) == Data(contents.utf8))
        }
        try FileManager.default.removeItem(at: config)
        let lock = state.appendingPathComponent("trust.lock")
        _ = try withFileLock(lock) {
            #expect(throws: Failure.self) { try installer.install(["--auto-approve"]) }
        }
        let record = ApprovalRecord(xcode: getpid(), requester: getpid())
        try JSONEncoder().encode(record).write(to: state.appendingPathComponent("pending-press.json"))
        #expect(throws: Failure.self) { try installer.install(["--auto-approve"]) }
        #expect(try Data(contentsOf: cli) == original)
        #expect(try InstallTransaction.inode(config) == nil)
    }

    @Test func detachStopsTheOwnedJobEvenIfSettingsAreDamaged() throws {
        var current: [String]?
        var installer = try fixture(
            service: { args in
                if args[0] == "print" { return current }
                current = args[0] == "bootstrap" ? try arguments(at: args[2]) : nil
                return nil
            },
            verify: { _, _ in }
        )
        try installer.install(["--auto-approve"])
        installer.source = home.url.appendingPathComponent("bin")
        let config = home.url.appendingPathComponent(".xctower/config.json")
        let original = try Data(contentsOf: config)
        try Data("broken".utf8).write(to: config)
        #expect(throws: (any Error).self) { try installer.configure(approval: false) }
        #expect(current == nil)
        #expect(try InstallTransaction.inode(ApprovalInstallation.agent(in: home.url)) == nil)
        #expect(try Data(contentsOf: config) == Data("broken".utf8))
        try original.write(to: config)
        try installer.configure(approval: false)
        #expect(try InstallTransaction.inode(ApprovalInstallation.helper(in: home.url)) == nil)
    }

    @Test func signerFailureAndRevisionMismatchLeaveServiceIntact() throws {
        var current: [String]?
        var changes = 0
        var installer = try fixture(
            service: { args in
                if args[0] == "print" { return current }
                changes += 1
                current = args[0] == "bootstrap" ? try arguments(at: args[2]) : nil
                return nil
            },
            verify: { _, _ in }
        )
        try installer.install(["--auto-approve"])
        let helper = ApprovalInstallation.helper(in: home.url)
        let original = try InstallTransaction.inode(helper)
        for old in [0, ApprovalInstallation.revision + 1] {
            installer.revision = { $0.path == helper.path ? old : ApprovalInstallation.revision }
            installer.signHelper = { _, _, _ in throw Failure("Keychain denied") }
            #expect(throws: Failure.self) { try installer.install([]) }
            #expect(throws: Failure.self) { try installer.install(["--auto-approve"]) }
            #expect(try InstallTransaction.inode(helper) == original)
            #expect(changes == 1)
            #expect(current == command)
        }
    }

    @Test func launchAgentCommand() throws {
        let path = home.url.appendingPathComponent("bin/xctower").path
        let text = "program = \(path)\n\targuments = {\n\t\t\(path)\n\t\tapprove\n\t}\n"
        #expect(try Installer.registeredCommand(text) == [path, "approve"])
        #expect(throws: Failure.self) { try Installer.registeredCommand("program = \(path)") }
        #expect(throws: Failure.self) {
            try Installer.registeredCommand("program = /other\narguments = {\n\(path)\napprove\n}")
        }
    }

    @Test @MainActor
    func invalidApprovalArgumentsDoNotLaunchTheWatcher() {
        for args in [["approve"], ["attach-approver", "--lease"], ["detach-approver", "extra"],
                     ["setup", "--auto-approve"], ["setup", "--lease", "--no-lease"]] {
            #expect(throws: Failure.self) { try XCTower.run(args) }
        }
        #expect(throws: Failure.self) { try XCTower.run(["approve", "--lease"]) }
        #expect(throws: Failure.self) { try XCTower.run(["approve", "dump", "extra"]) }
        #expect(throws: Failure.self) { try XCTower.run(["serve", "approve"]) }
    }

    @Test func refusesUnrelatedFilesAndUnknownFlags() throws {
        let bin = home.url.appendingPathComponent("bin")
        let cli = bin.appendingPathComponent("xctower")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        try Data("other".utf8).write(to: cli)
        let installer = Installer(home: home.url, source: source, verify: { path, _ in
            if path == cli { throw Failure("Wrong signing identifier") }
        })
        for flags in [["--unknown"], ["--lease", "--no-lease"], ["--lease"]] {
            #expect(throws: Failure.self) { try installer.install(flags) }
        }
        #expect(try String(contentsOf: cli, encoding: .utf8) == "other")
        #expect(FileManager.default.fileExists(atPath: home.url.appendingPathComponent(".xctower").path) == false)
    }

    @Test func recoverFromFailedBootstrap() throws {
        var attempts = 0
        let installer = try fixture(
            service: { command in
                if command.first == "bootstrap" {
                    attempts += 1
                    if attempts == 1 { throw Failure("service failed") }
                }
                return attempts == 2 ? self.command : nil
            },
            verify: { _, _ in }
        )
        #expect(throws: Failure.self) { try installer.install(["--auto-approve"]) }
        try installer.install(["--auto-approve"])
        #expect(attempts == 2)
    }

    @Test func trustRequiresAnExactUniquePath() throws {
        let config = home.url.appendingPathComponent("settings")
        for input in ["bad", "{}", #"{"trustedPaths":42}"#, #"{"trustedPaths":["/bin/app",10]}"#] {
            try Data(input.utf8).write(to: config)
            #expect(XcodeMCP.loadTrustedPaths(at: config.path).isEmpty)
        }
        let trusted = ["/bin/app", "/bin/b"]
        #expect(XcodeMCP.approvedPath(in: ["Path: /\u{200b}bin/app\nPID: 4"], trusted: trusted) == "/bin/app")
        for input in ["", "Path: /bin/app ", "Path: /bin/a\u{200B}pp", "Path: /bin/app-extra", "Path: /bin/app\nPath: /bin/b", "Path: /bin/app\nPath: /bad"] {
            #expect(XcodeMCP.approvedPath(in: [input], trusted: trusted) == nil)
        }
    }

    @Test func unexpectedDirectoriesSurviveRemoval() throws {
        let lease = home.lease()
        let marker = home.url.appendingPathComponent(".xctower/lease-required")
        for directory in [lease.record, marker] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("mine".utf8).write(to: directory.appendingPathComponent("keep"))
        }
        let installer = Installer(home: home.url, source: source, verify: { _, _ in })
        #expect(throws: Failure.self) { try installer.install(["--no-lease"]) }
        #expect(throws: Failure.self) { try lease.release(force: true) }
        for directory in [lease.record, marker] {
            #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("keep").path))
        }
    }
}

// MARK: - Private

private extension InstallerTests {
    func fixture(
        service: @escaping ([String]) throws -> [String]?,
        verify: @escaping (URL, String) throws -> Void
    ) throws -> Installer {
        let state = home.url.appendingPathComponent(".xctower")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let signer = "local:" + String(repeating: "A", count: 40)
        try Data(signer.utf8).write(to: state.appendingPathComponent("signing-identity"))
        return Installer(
            home: home.url,
            source: source,
            service: service,
            verify: verify,
            trustedHelper: { _, _ in true },
            revision: { _ in ApprovalInstallation.revision },
            signHelper: { _, _, _ in }
        )
    }

    func arguments(at path: String) throws -> [String] {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require((plist as? [String: Any])?["ProgramArguments"] as? [String])
    }
}
