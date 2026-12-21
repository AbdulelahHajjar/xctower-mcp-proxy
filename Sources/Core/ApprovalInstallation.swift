import Foundation
import Security

/// Consent applies to one selected installation. Only Homebrew may move the
/// executable behind that entry, and only within the enrolled formula rack.
package struct ApprovalInstallation: Codable, Equatable, Sendable {
    package static let label = "io.github.sevenbitstools.xctower.approver"
    package static let identifier = "io.github.sevenbitstools.xctower"
    package static let revision = 6

    package let entry: String
    package let cellar: String?
    package let signer: String

    package init(entry: String, cellar: String?, signer: String) {
        self.entry = entry
        self.cellar = cellar
        self.signer = signer
    }

    package static func helper(in home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/XCTower/xctower-approver")
    }

    package static func agent(in home: URL) -> URL {
        home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    package static func load(in directory: URL) throws -> Self? {
        let file = directory.appendingPathComponent("config.json")
        do {
            guard secure(file, directory: false) else {
                if access(file.path, F_OK) == -1 && errno == ENOENT { return nil }
                throw POSIXError(.EPERM)
            }
            let data = try Data(contentsOf: file)
            let settings = try JSONDecoder().decode(Settings.self, from: data)
            return settings.approval
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    package static func canonical(_ path: String) -> URL? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        guard let name = String(validatingCString: resolved) else { return nil }
        return URL(fileURLWithPath: name)
    }

    package func matchesEntry(_ path: String) -> Bool {
        entry.utf8.elementsEqual(path.utf8)
    }

    package func target() -> String? {
        guard entry.hasPrefix("/") else { return nil }
        let link = URL(fileURLWithPath: entry)
        guard let target = Self.canonical(entry), Self.secure(target, directory: false) else { return nil }
        if let cellar {
            let opt = link.deletingLastPathComponent().deletingLastPathComponent()
            guard let keg = Self.canonical(opt.path), Self.canonical(cellar)?.path == cellar,
                  keg.deletingLastPathComponent().path == cellar,
                  keg.appendingPathComponent("bin/xctower").path.utf8.elementsEqual(target.path.utf8),
                  Self.secure(opt.deletingLastPathComponent(), directory: true) else { return nil }
        } else if entry.utf8.elementsEqual(target.path.utf8) == false {
            return nil
        }
        var parent = target.deletingLastPathComponent()
        while parent.path != "/" {
            guard Self.secure(parent, directory: true) else { return nil }
            parent = parent.deletingLastPathComponent()
        }
        return target.path
    }

    package var helperRule: String? {
        let local = signer.hasPrefix("local:")
        let fingerprint = local ? String(signer.dropFirst(6)) : signer
        guard fingerprint.count == 40, fingerprint.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        let anchor = local ? "anchor = H\"\(fingerprint)\"" : "anchor apple generic"
        return "identifier \"\(Self.label)\" and \(anchor) and certificate leaf = H\"\(fingerprint)\""
    }

    /// Pin a connection to the code actually verified on disk, including ad hoc builds.
    package static func requirement(path: String, rule: String) -> String? {
        var file: SecStaticCode?
        var requirement: SecRequirement?
        var info: CFDictionary?
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &file) == errSecSuccess, let file,
              SecStaticCodeCheckValidity(file, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess,
              SecCodeCopySigningInformation(file, [], &info) == errSecSuccess,
              let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
        let digest = hash.map { String(format: "%02x", $0) }.joined()
        let pinned = "(\(rule)) and cdhash H\"\(digest)\""
        var validated: SecRequirement?
        guard SecRequirementCreateWithString(pinned as CFString, [], &validated) == errSecSuccess else { return nil }
        return pinned
    }

    package func clientRule(pid: pid_t) -> String? {
        guard let path = target(), let actual = XcodeMCP.executablePath(pid),
              actual.utf8.elementsEqual(path.utf8),
              let rule = Self.requirement(path: path, rule: "identifier \"\(Self.identifier)\""),
              Self.matches(pid, rule: rule) else { return nil }
        return rule
    }

    package static func matches(_ pid: pid_t, rule: String) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    package func isManaged(_ path: String, pid: pid_t) -> Bool {
        if path == entry || path == target() { return true }
        if let cellar, path.hasPrefix(cellar + "/") { return true }
        return Self.matches(pid, rule: "identifier \"\(Self.identifier)\"")
    }
}

// MARK: - Private

private extension ApprovalInstallation {
    struct Settings: Decodable {
        let trustedPaths: [String]
        let approval: ApprovalInstallation?
    }

    static let adminGroup = getgrnam("admin")?.pointee.gr_gid

    static func secure(_ url: URL, directory: Bool) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == getuid() || info.st_uid == 0 else { return false }
        if directory {
            // Homebrew shares its prefix with the admin group. Sticky system
            // temporary directories protect entries owned by this user.
            let sticky = info.st_uid == 0 && info.st_mode & S_ISVTX != 0
            return info.st_mode & S_IFMT == S_IFDIR &&
                (sticky || (info.st_mode & 0o002 == 0 && (info.st_mode & 0o020 == 0 || info.st_gid == adminGroup)))
        }
        return info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_mode & 0o022 == 0
    }
}
