import AppKit
import LightweightCodeRequirements
import Security
import Testing
@testable import Core

struct XcodeIdentityTests {
    @Test @MainActor
    func acceptsInstalledXcode() throws {
        let apps = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "com.apple.dt.Xcode")
        #expect(apps.contains(where: XcodeMCP.isXcode(at:)))
    }

    @Test func rejectsAnotherPlatformExecutable() {
        #expect(XcodeMCP.isXcode(at: URL(fileURLWithPath: "/usr/bin/true")) == false)
        #expect(XcodeMCP.isXcode(getpid()) == false)
    }

    @Test func rejectsAnAdHocSignatureWithXcodesIdentifier() throws {
        let home = try TestHome()
        let file = home.url.appendingPathComponent("Xcode")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: file)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", "--identifier", "com.apple.dt.Xcode", file.path]
        try sign.run()
        sign.waitUntilExit()
        try #require(sign.terminationStatus == 0)
        #expect(XcodeMCP.isXcode(at: file) == false)
    }

    // Exercise a real App Store signature even on a Mac with a direct download of Xcode.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/iMovie.app"), "Requires iMovie"))
    func appStoreRequiresBothTheSigningIdentifierAndTeam() throws {
        let app = URL(fileURLWithPath: "/Applications/iMovie.app")
        var code: SecStaticCode?
        try #require(SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess)
        let signedApp = try #require(code)
        func matches(_ identifier: String, _ team: String) throws -> Bool {
            let result = SecStaticCodeCheckValidityWithOnDiskRequirement(
                code: signedApp,
                flags: [.noNetworkAccess, SecCSFlags(rawValue: kSecCSDoNotValidateResources)],
                requirement: try XcodeMCP.appleAppRequirement(identifier: identifier, appStoreTeam: team)
            )
            try #require(result.signatureIsValid)
            return result.requirementMatched
        }
        #expect(try matches("com.apple.iMovieApp", "PTN9T2S29T"))
        #expect(try matches("com.apple.iMovieApp", "59GAB85EFG") == false)
        #expect(try matches("com.apple.dt.Xcode", "PTN9T2S29T") == false)
        #expect(XcodeMCP.isXcode(at: app) == false)
    }
}
