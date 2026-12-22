enum SetupCopy {
    static func approval(_ on: Bool, attached: Bool, repair: String?) -> [String] {
        var lines = [
            "🪄 Enable XCTower Auto Approve?", "",
            "Xcode can ask you to click Allow when a session connects.",
            "Auto Approve declines expired XCTower requests for you.",
            "On handoff it can close a window XCTower opened.", "",
            "💭 Why you might need this",
            "If you step away and your session reconnects, it can keep",
            "working without waiting for you to click Allow.", "",
            "🔐 Requires Accessibility",
            "A helper starts when you apply this change and at each login.",
            "It listens for Xcode window events and clicks Allow when the",
            "PID and path match the connecting XCTower process, regardless",
            "of the question. All clients using this install share approval.",
            "Accessibility grants broader control than the helper uses.", "",
            "Only grant access if you’re comfortable. XCTower is open source.",
            "You can review the code first and enable this later.", ""
        ]
        if let repair { lines.append("! " + repair) }
        let enable = repair != nil ? "Repair Auto Approve" : attached ? "Keep enabled" : "Enable Auto Approve"
        lines.append(choices(on, enable, attached ? "Turn off Auto Approve" : "Setup later"))
        return lines
    }

    static func serialize(_ on: Bool, enabled: Bool) -> [String] {
        [
            "🚦 Enable XCTower Serialize?", "",
            "Serialize lets sessions take turns using Xcode. Each session",
            "can reserve Xcode until it’s done. That’s called a lease.", "",
            "💭 Why you might need this",
            "Two chats in Claude Code might both need Xcode at once.",
            "Running multiple copies of Xcode for different projects can",
            "slow your Mac down, especially when memory is tight.", "",
            "While one chat builds App A, the other waits. When the first",
            "releases Xcode, the second opens App B.", "",
            "XCTower sends each agent instructions when it connects.",
            "Agents that follow them take turns automatically. No reminders,",
            "extra skills or AGENTS.md changes needed.", "",
            choices(on, enabled ? "Keep enabled" : "Enable Serialize", enabled ? "Turn off Serialize" : "No, let sessions work in parallel")
        ]
    }

    private static func choices(_ first: Bool, _ yes: String, _ no: String) -> String {
        "(\(first ? "•" : " ")) \(yes)       (\(first ? " " : "•")) \(no)"
    }
}
