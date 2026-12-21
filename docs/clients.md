# 🔌 Set up your agents

Run `xctower setup` in an interactive terminal from any directory. Choose Claude Code, Codex
or both. You can also [edit your MCP settings manually](#manual-configuration).

## Review the changes

1. Use the arrows and **Space** to select the agents to change. Agents marked
   **Already using XCTower** keep their settings.
2. Check what will change. Setup can add Xcode MCP, switch from Apple’s bridge or repair
   an XCTower path. Updates keep the server name and change only the command and arguments.
3. Review and apply, then reconnect the affected clients. Existing chats can keep the old process.
4. Open a project in Xcode. Ask each agent to call `XcodeListWindows` and confirm the full path.

Use **Enter** to continue, **Esc** to go back and **Page Up / Page Down** to scroll.
**Q** quits without writing before you apply. Set `NO_COLOR` for plain output.

<details>
<summary>What setup reads and writes</summary>

- Setup looks for `claude` and `codex` in standard install locations on `PATH`.
  It respects `CLAUDE_CONFIG_DIR` and `CODEX_HOME`. If the Codex CLI is unavailable,
  setup and `doctor` skip Codex without reading its settings.
- It reads user settings only. It never scans projects, enumerates apps or starts
  configured MCP servers. A project override can still take precedence.
- Codex works on a private temporary copy of your TOML settings. For a new Claude Code
  connection, Claude creates a user entry in an empty temporary home. XCTower inserts
  only that entry.
- If settings change during review, rescan. Resolve duplicate, disabled or custom entries
  in the client. Keep unrelated servers named `xcode` intact.

</details>

## Manual configuration

Replace `/Users/you/bin/xctower` with your installed path. For Homebrew, get the stable path
with `echo "$(brew --prefix sevenbitstools/tap/xctower)/bin/xctower"`.

If you already have an Xcode MCP entry, keep its name and update its command and arguments
in place. Otherwise add the entry below. Reconnect the client after saving.

**Claude Code** · `~/.claude.json` by default. Other JSON clients can use the same entry.

```json
{
  "mcpServers": {
    "xcode": {
      "command": "/Users/you/bin/xctower",
      "args": ["serve"]
    }
  }
}
```

**Codex** · `~/.codex/config.toml`

```toml
[mcp_servers.xcode]
command = "/Users/you/bin/xctower"
args = ["serve"]
```

## Codex permissions

Codex controls tool use separately from Xcode’s **Allow** prompt. If `codex exec` reports
`interactive approval is unavailable in exec mode`, you can approve just the window listing
for one invocation. The tool result includes local project paths.

Replace `xcode` if your server has a different name.

```sh
codex exec -c 'mcp_servers.xcode.tools.XcodeListWindows.approval_mode="approve"' \
  'Call XcodeListWindows and report whether Xcode answered.'
```

For unattended tasks, review [Codex’s per-tool settings](https://developers.openai.com/codex/config-reference/).
[Serialize](serialize.md) also needs shell access to `xctower take` and `xctower release`.

## Missing tools?

An empty tool list is normal when Xcode is closed or still connecting. XCTower sends
instructions at startup even then. Open the project in Xcode or, with [Serialize](serialize.md),
let the agent run the `take` command in those instructions.

When Xcode supplies its tools, XCTower sends `notifications/tools/list_changed` so your
client can refresh the list in the same session. If tools are missing or calls can’t connect,
focus the project window and check for an **Allow** prompt. Refresh missing tools in your
client. If it can’t refresh, reconnect it. With Serialize, use the new session’s `take`
command and server PID after reconnecting.

Codex can show tools while Xcode is closed. `~/.xctower/tool-catalog.json` caches complete
tool definitions only, without arguments or results. A successful `XcodeListWindows` call
confirms Xcode is responding. Match the full project path before using its tab.

[Diagnose a connection](troubleshooting.md) · [Back to XCTower](../README.md)
