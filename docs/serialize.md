# 🚦 Share Xcode with Serialize

Enable Serialize when several chats compete for Xcode or running multiple copies slows down
your Mac. Even two sessions in the same agent can take turns. Parallel access is the default.

**Example** · One session builds App A. Another can edit code while it waits for Xcode.
When the first session releases its turn, the second can open App B.

## Turn it on or off

Finish active work and release any current turn before changing the setting.
Reconnect your clients afterward.

| Action | Command |
| --- | --- |
| Take turns | `xctower setup --lease` |
| See the current owner | `xctower status` |
| Allow parallel sessions | `xctower setup --no-lease` |

XCTower gives each agent instructions and a server process ID (PID) through MCP.
Agents that follow them handle the handoff automatically. No extra skill or `AGENTS.md` edit
is needed. Allow the agent to run the take and release commands in its shell.

## What happens to the previous project?

Serialize uses the standard macOS open command. It needs no Automation grant. Opening a
project can bring Xcode forward. XCTower never quits Xcode or sends a global shortcut.

- **Manual approval** · Existing windows stay open. A successful `take` means macOS
  accepted the request. Confirm the project through MCP before working.
- **[Auto Approve](xcode-trust.md)** · The helper uses its existing Accessibility grant
  to check the requested path. Once the new project appears, the helper can press Close
  on the previous window if it can still identify the one XCTower opened.
  It leaves pre-existing, replaced and ambiguous windows alone.

Finish builds and stop running apps before releasing Xcode. XCTower doesn’t stop a scheme
or answer save and stop prompts. If a close is unconfirmed, check the old window and
resolve any prompt before retrying. A failed handoff can leave both projects open.

## Follow a handoff

A **lease** gives one connection the right to use project tools on this Mac.
For a manual handoff, replace `12345` with this connection’s server PID and
`MyApp.xcodeproj` with your project or workspace.

1. Run `xctower take MyApp.xcodeproj --pid 12345`. Wait for it to succeed.
   If opening fails, check the error and `xctower status` to see whether you own the lease.
2. Call `XcodeListWindows`. Wait for the result, match the exact `workspacePath` and use
   that row’s `tabIdentifier`. While Xcode opens the project, allow up to two minutes for it
   to appear. Stop if there’s no exact match. List again after switching windows or reconnecting.
3. Complete the project work. Wait for builds and runs to finish.
4. Run `xctower release --pid 12345`.

Other connections can still call `XcodeListWindows` and `DocumentationSearch`.
A project call without ownership fails immediately. Direct connections to Apple’s bridge
bypass Serialize.

## Recover a turn

- **Xcode restarted.** The server can keep its lease. List windows again before project work.
- **The server exited.** The next check frees its turn. A reconnected client has a new PID.
- **A session needs to reserve Xcode.** Run `xctower hold --pid 12345` without opening a project.
- **A transfer is necessary.** Check the holder first. Use `xctower hold --pid 12345 --force`
  with the new owner’s PID only for an intentional transfer. Use `xctower release --force`
  only to clear damaged ownership. Neither command cancels actions Xcode already accepted.

A lease cannot clear a [stale Allow prompt](troubleshooting.md#stale-prompts).

<details>
<summary>How XCTower tracks ownership and windows</summary>

- The preference lives in `~/.xctower/lease-required`. A file lock protects an atomic record at
  `~/.local/state/agent-lease/xcode.json`. The server PID and start time distinguish clients
  sharing a parent and guard against PID reuse.
- A window listing reads the published lease without taking the mutex. Each new listing
  invalidates the old tab authorization. Only the latest successful listing in the current
  turn can authorize a tab. Project calls recheck that turn under the mutex before dispatch.
- A separate lock protects project changes. The enrolled CLI sends the requested path to
  the helper over a verified XPC connection. The helper compares windows before and after
  opening. It keeps the previous window and its Close button in memory for one Xcode
  process. Restarting the helper or Xcode clears ownership.
- Xcode’s workspace pane exposes the project path through Accessibility. The window’s
  document URL can point to the selected source file. The helper ignores titles, editor
  URLs and focus. It requires a unique matching workspace and rechecks both windows
  immediately before pressing Close. If Xcode stops exposing the requested path, the
  helper cannot confirm the handoff and `take` reports the failure.
- The helper sends at most one press and checks that the old window disappeared while
  the requested one stayed open. The agent still checks the full path through MCP.

</details>

[Back to XCTower](../README.md)
