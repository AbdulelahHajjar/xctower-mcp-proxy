<p align="center">
  <img src="docs/assets/xctower.png" width="128" height="128" alt="XCTower control tower with a glowing terminal prompt and white sparkles on blue">
</p>

# XCTower

**Stop manually approving Xcode MCP connections.**

XCTower is a local proxy for Apple’s Xcode MCP tools. Enable **[Auto Approve](docs/xcode-trust.md)** to let it click **Allow** when your agent connects. XCTower reconnects your agent when Xcode restarts.

[Install](#install-with-homebrew) · [Set up agents](docs/clients.md) · [Troubleshoot](docs/troubleshooting.md) · [Test results](docs/reliability.md)

**30-second demo** · Two agents. Five projects. No manual Xcode approvals or reconnects.

https://github.com/user-attachments/assets/ace6027b-a69f-4a53-ad6c-7c3b6104431b

## ✨ What you can do

- 🪄 **[Auto Approve](docs/xcode-trust.md#what-gets-approved)** approves verified connections and declines recognized XCTower requests after the requester exits.
- 🔌 **Start with Xcode closed.** XCTower connects when you open a project.
- 🚦 **[Serialize](docs/serialize.md)** lets sessions take turns in Xcode while you keep editing code.
- 🩺 **[Doctor](docs/troubleshooting.md)** checks prerequisites, duplicate servers and active startups.

Homebrew builds XCTower on your Mac. Auto Approve and Serialize are off by default.
[See tested configurations](docs/reliability.md).

## Install with Homebrew

### Requirements

- macOS 26 or later and full Xcode 26.3 or later from Apple Developer or the Mac App Store,
  with Swift 6.2+ and `mcpbridge`.
- In **Xcode → Settings → Intelligence → Model Context Protocol**, set
  [Allow External Agents to Use Xcode Tools](https://developer.apple.com/documentation/xcode/giving-external-agents-access-to-xcode)
  to **While Xcode is Open**. **Always** also works.

### Set up your first session

[Review the formula](https://github.com/SevenBitsTools/homebrew-tap/blob/main/Formula/xctower.rb) · [Install from source](docs/source.md)

```sh
brew install sevenbitstools/tap/xctower
xctower setup
```

1. Connect your agent.
   - **Claude Code or Codex** · Select either or both with **Space**.
   - **Other agents** · If your agent supports local MCP servers over stdio, [configure `xctower serve` manually](docs/clients.md#manual-configuration).
2. Choose how to handle Xcode access prompts.
   - **Enable Auto Approve** starts a helper when you apply changes and at login.
     Grant [Accessibility](docs/xcode-trust.md) to `xctower-approver` in System Settings.
     All clients using the trusted installation share approval, including after updates.
   - **Setup later** keeps approval manual.
   - With [Serialize](docs/serialize.md), Auto Approve can also close the previous
     agent’s window. Manual approval leaves windows open. Neither needs macOS Automation.
3. Review and apply the changes, then reconnect your agent.

Your agent’s tool permissions still apply.

### Check your connection

Run [`xctower doctor`](docs/troubleshooting.md) even with Xcode closed.

1. Open a project in Xcode. If prompted, verify the app and path before clicking **Allow**.
2. Ask your agent to call `XcodeListWindows` and confirm the project path.

## 🧭 Quick reference

| I want to… | Run |
| --- | --- |
| [Check prerequisites and settings](docs/troubleshooting.md) | `xctower doctor` |
| [Set up agents](docs/clients.md) | `xctower setup` |
| [Check Accessibility](docs/xcode-trust.md) | `xctower approver-status` |
| Return to manual approval | `xctower detach-approver` |
| [See who has Xcode](docs/serialize.md) | `xctower status` |
| List commands | `xctower -h` |

## Upgrade or remove

- **Upgrade** with `brew upgrade sevenbitstools/tap/xctower`. Reconnect existing sessions.
  If XCTower reports an older helper, [review and update it](docs/xcode-trust.md#update-or-remove-the-helper).
- **Remove** the helper first with `xctower detach-approver` if attached. Revoke its Accessibility
  grant separately. Then run `brew uninstall sevenbitstools/tap/xctower`.
- **Already uninstalled?** Homebrew leaves your settings, keys and LaunchAgents in place.
  Reinstall the formula to detach a leftover helper.

## 📚 More guides

- [Codex permissions](docs/clients.md#codex-permissions) · [Local signing](docs/source.md#local-development-signing) · [How reconnects work](docs/events.md)
- [Run the tests](docs/testing.md)
- [Contribute](CONTRIBUTING.md) · [Report a security issue privately](SECURITY.md)

## License

[MIT](LICENSE)
