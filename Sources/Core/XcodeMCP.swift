import AppKit
import Foundation
import LightweightCodeRequirements
import Security

// Shared logic for XCTower: the shim uses the bridge-resolution helpers; the approver uses
// the constants and the trusted-path allowlist.
package enum XcodeMCP {
    package static let stateDir = (NSHomeDirectory() as NSString).appendingPathComponent(".xctower")
    package static var configPath: String { (stateDir as NSString).appendingPathComponent("config.json") }
    package static let pathLinePrefix = "Path:"
    package static let xcodeIdentifier = "com.apple.dt.Xcode"

    private static let signingRequirement = try? appleAppRequirement(
        identifier: xcodeIdentifier,
        appStoreTeam: "59GAB85EFG"
    )

    // Apple signs direct downloads as platform code. The App Store signs for many teams.
    static func appleAppRequirement(identifier: String, appStoreTeam: String) throws -> OnDiskCodeRequirement {
        try .allOf {
            SigningIdentifier(identifier)
            anyOf {
                ValidationCategory(.platform)
                allOf {
                    ValidationCategory(.appStore)
                    TeamIdentifier(appStoreTeam)
                }
            }
        }
    }

    package static func runningXcodePIDs() -> [pid_t] {
        NSRunningApplication.runningApplications(withBundleIdentifier: xcodeIdentifier)
            .filter { $0.isTerminated == false }
            .map(\.processIdentifier)
    }

    package static func isXcode(_ pid: pid_t) -> Bool {
        var application: SecCode?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard let signingRequirement,
              SecCodeCopyGuestWithAttributes(nil, attributes, [], &application) == errSecSuccess,
              let application else { return false }
        let result = SecCodeCheckValidityWithOnDiskRequirement(
            code: application,
            flags: [],
            requirement: signingRequirement
        )
        return result.signatureIsValid && result.requirementMatched
    }

    package static func isXcode(at app: URL) -> Bool {
        var code: SecStaticCode?
        guard let signingRequirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        // Check the executable offline without scanning every SDK in the bundle.
        let result = SecStaticCodeCheckValidityWithOnDiskRequirement(
            code: code,
            flags: [.noNetworkAccess, SecCSFlags(rawValue: kSecCSDoNotValidateResources)],
            requirement: signingRequirement
        )
        return result.signatureIsValid && result.requirementMatched
    }

    /// The mcpbridge inside the bundle of the running Xcode `pid`, so the bridge always matches the
    /// Xcode it talks to, whatever that bundle is named and whichever Xcode `xcode-select` points at.
    package static func bridgePath(forXcodePID pid: pid_t) -> String? {
        guard isXcode(pid) else { return nil }
        if let executable = executablePath(pid) {
            let bundle = URL(fileURLWithPath: executable)   // …/Xcode.app/Contents/MacOS/Xcode
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let path = bundle.appendingPathComponent("Contents/Developer/usr/bin/mcpbridge").path
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    package static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let count = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard count > 0 else { return nil }
        return String(validating: buffer.prefix(Int(count)).map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    /// An absent, invalid or empty allowlist grants no permissions.
    package static func loadTrustedPaths(at path: String = configPath) -> [String] {
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let paths = obj["trustedPaths"] as? [String]
        else { return [] }
        return paths
    }

    /// Xcode inserts invisible line-break marks into the displayed path.
    package static func approvedPath(in texts: [String], trusted: [String]) -> String? {
        guard let path = displayedPath(in: texts),
              trusted.contains(where: { $0.utf8.elementsEqual(path.utf8) }) else { return nil }
        return path
    }

    package static func displayedPath(in texts: [String]) -> String? {
        var match: String?
        for text in texts {
            for line in text.split(whereSeparator: \.isNewline) {
                guard line.hasPrefix(pathLinePrefix) else { continue }
                let raw = String(line.dropFirst(pathLinePrefix.count).drop(while: { $0 == " " || $0 == "\t" }))
                let path = raw.replacingOccurrences(of: "/\u{200B}", with: "/")
                guard path.hasPrefix("/"),
                      match == nil || match?.utf8.elementsEqual(path.utf8) == true else { return nil }
                if raw != path, FileManager.default.fileExists(atPath: raw) { return nil }
                match = path
            }
        }
        return match
    }
}
