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

> [!IMPORTANT]
> Switching projects can require macOS Automation permission. XCTower may stop the active
> scheme and close the previous agent’s project with saving enabled. It leaves manually opened
> projects and windows that have changed alone.

## Follow a handoff

A **lease** gives one connection the right to use project tools on this Mac.
For a manual handoff, replace `12345` with this connection’s server PID and
`MyApp.xcodeproj` with your project or workspace.

1. Run `xctower take MyApp.xcodeproj --pid 12345`. Wait for it to succeed.
   If opening fails, check the error and `xctower status` to see whether you own the lease.
2. Call `XcodeListWindows`. Wait for the result, match the exact `workspacePath` and use
   that row’s `tabIdentifier`. Repeat after switching windows or reconnecting.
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
- A separate lock protects project changes. `~/.xctower/window` records the Xcode process,
  window IDs and absolute path for projects XCTower opened. It never adopts an existing project.
- XCTower asks Xcode for windows that display workspace documents. Other windows can stay
  open without supplying a project path. A window that closes during the listing drops out.
  If Xcode cannot return one absolute path for a remaining workspace window, the handoff stops.
- Before stopping a scheme and again before closing its workspace, XCTower checks the
  process, path and window IDs against the windows it identified as its own.

</details>

[Back to XCTower](../README.md)
