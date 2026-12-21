import Foundation
import Testing
@testable import XCTower

struct ClientTests {
    let home: TestHome

    init() throws { home = try TestHome() }
    let entry = "/example/# A&B/bin/xctower"

    @Test func preservesNestedAndEscapedValues() throws {
        let data = Data(#"""
        {"projects":{"here":{"mcpServers":{"xcode":{"command":"xcrun","args":["mcpbridge"]}}}},
         "mcpServers":{"apple-tools":{"args" : ["mcpbridge"], "env":{"T":"\\,\"[]}"}, "command":"xcrun"}}}
        """#.utf8)
        let updated = try ClaudeSettings(data).update(key: "apple-tools", path: entry, adding: nil)
        let string = String(decoding: updated, as: UTF8.self)
        #expect(string.contains(#""xcode":{"command":"xcrun","args":["mcpbridge"]}"#))
        #expect(string.contains(#""args" : ["serve"], "env":{"T":"\\,\"[]}"}, "command":"#))
        let settings = try ClaudeSettings.servers(updated)
        #expect(settings.count == 1)
        #expect((settings["apple-tools"] as? [String: Any])?["command"] as? String == entry)
    }

    @Test func duplicateAndDisabledEntriesBlockChanges() throws {
        let file = try UserFile(home.url.appendingPathComponent("config"))
        let direct = ["command": "xcrun", "args": ["mcpbridge"]] as [String: Any]
        let cases: [[String: Any]] = [
            ["xcode": direct, "second": direct],
            ["xcode": ["command": "other"]],
            ["blocked": direct.merging(["enabled": false]) { _, new in new }]
        ]
        for servers in cases {
            #expect(throws: Failure.self) {
                try ClientConnection(client: .claude, file: file, executable: nil, entry: entry, servers: servers)
            }
        }
        for text in [#"{"mcpServers":{},"mcpServers":{}}"#, #"{"mcpServers":{"x":{"command":"a","command":"b"}}}"#] {
            #expect(throws: Failure.self) { try ClaudeSettings.servers(Data(text.utf8)) }
        }
    }

    @Test func protectedPublicationAndRollback() throws {
        let url = home.url.appendingPathComponent("settings")
        let missing = try UserFile(url)
        let data = Data("original".utf8)
        try data.write(to: url)
        #expect(throws: Failure.self) { try missing.publish(Data()) {} }
        let saved = try UserFile(url)
        #expect(throws: Failure.self) { try saved.publish(Data()) { throw Failure("verify") } }
        #expect(try UserFile(url) == saved)
        try Data("concurrent".utf8).write(to: url)
        #expect(throws: Failure.self) { try saved.publish(Data()) {} }
        #expect(try String(contentsOf: url, encoding: .utf8) == "concurrent")
        let other = try UserFile(url)
        try FileManager.default.removeItem(at: url)
        #expect(throws: Failure.self) { try other.publish(Data()) {} }
        #expect(FileManager.default.fileExists(atPath: url.path) == false)
    }

    @Test func readOnlySettingsAndAliasedFilesAreProtected() throws {
        let url = home.url.appendingPathComponent("settings")
        try Data("existing".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        let protected = try UserFile(url)
        #expect(throws: Failure.self) { try protected.publish(Data()) {} }
        let alias = home.url.appendingPathComponent("other")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: url)
        #expect(throws: Failure.self) { try UserFile(alias) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "existing")
    }

    @Test func projectCommandsAndRelativeHomesAreIgnored() throws {
        let project = try home.project("Local")
        let executable = project.appendingPathComponent("bin/codex")
        let files = FileManager.default
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: false)
        try Data("#!/bin/sh\nexit 1".utf8).write(to: executable)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let custom = ["PATH": ".:bin::" + executable.deletingLastPathComponent().path, "CODEX_HOME": "project"]
        #expect(CodingClient.codex.executable(home: home.url, environment: custom) == nil)
        #expect(throws: Failure.self) { try CodingClient.codex.settings(home: home.url, environment: custom) }
    }

    @Test func codexSettingsAloneDoNotRegisterAClient() throws {
        let config = home.url.appendingPathComponent("config.toml")
        let settings = Data("[mcp_servers.xcode]\ncommand = 'other'\n".utf8)
        try settings.write(to: config)
        let client = try CodingClient.codex.inspect(
            home: home.url,
            entry: entry,
            environment: ["PATH": "/usr/bin:/bin", "CODEX_HOME": home.url.path]
        )
        #expect(client == nil)
        #expect(try Data(contentsOf: config) == settings)
    }

    @Test func optionalClientRoundTrips() throws {
        let env = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "",
                   "CLAUDE_CONFIG_DIR": home.url.path, "CODEX_HOME": home.url.path]
        let account = FileManager.default.homeDirectoryForCurrentUser
        for client in CodingClient.allCases {
            guard client.executable(home: account, environment: env) != nil else { continue }
            func read() throws -> ClientConnection {
                try #require(try client.inspect(home: account, entry: entry, environment: env))
            }
            let fresh = try read()
            #expect(fresh.action == .add)
            try fresh.apply()
            #expect(try read().action == .configured)
            #expect(throws: Failure.self) { try fresh.apply() }
            let fixture = client == .codex
                ? "# keep\n[mcp_servers.apple-tools]\ncommand='xcrun'\nargs=['mcpbridge']\ntool_timeout_sec=7\n"
                : #"{"other":true,"mcpServers":{"apple-tools":{"args":["mcpbridge"],"command":"xcrun"}}}"#
            try Data(fixture.utf8).write(to: fresh.file.url)
            let migrate = try read()
            #expect(migrate.action == .migrate)
            try migrate.apply()
            let after = try read()
            #expect(after.action == .configured && after.key == "apple-tools")
            let result = try String(contentsOf: fresh.file.url, encoding: .utf8)
            #expect(result.contains(client == .codex ? "# keep" : #""other":true"#))
        }
    }
}
