# 🩺 Troubleshoot a connection

**If a tool call failed mid-action, check the workspace before retrying.** Xcode may have
acted already. XCTower never replays the request or quits Xcode to recover.

1. **Run `xctower doctor`**. It checks the installed package and Xcode’s `mcpbridge` first.
   If either fails, follow the fix on the `!` line and rerun. Once both pass, it checks
   agent settings, helper registration, leases, active startups and unconfirmed Allow clicks. Errors exit with code 1.
   It never connects to Xcode, asks for permissions or changes your settings.
2. **Check [external access](../README.md#requirements) in Xcode.** The reminder in
   `doctor` appears even when access is enabled. XCTower leaves this check to you.
3. **Using Auto Approve?** Run `xctower approver-status` to check the running helper and
   [Accessibility access](xcode-trust.md). If a prompt stays open, [check what the helper recognizes](xcode-trust.md#what-gets-approved)
   before deciding whether to approve it manually.
4. **Check the connection in your agent.** Open a project in Xcode, verify any access request
   and ask the agent to call `XcodeListWindows`. Confirm the project path. Agents can cache
   tool names even when Xcode is closed. [Check client permissions](clients.md#codex-permissions).

**Which Xcode does doctor check?** With Xcode open, only the running copy counts.
Multiple project windows are fine. With Xcode closed, one compatible copy known to macOS
is enough. To check a specific copy, open just that one and rerun `xctower doctor`.

## If a connection is stuck

| Stage | Next step |
| --- | --- |
| `closed`, `launching` | Wait for a project window, then focus it. |
| `ambiguous` | Choose one running Xcode instance. |
| `queued` | Look for an earlier client’s Allow prompt. Check that client for unfinished work. |
| `initializing`, `discovering` | Check for a prompt and enable external agents in Xcode’s Intelligence settings. |
| `approver` | Run `xctower approver-status`. Check [Accessibility, enrollment and helper version](xcode-trust.md). |
| `local` | Check access to `~/.xctower` and its logs. |
| `bridge` | Use full Apple Xcode with `mcpbridge`. |
| `failed`, `disconnected` | Check Xcode, external access and `shim.log`. Reconnect the affected client after fixing the cause. |

## Stale prompts

With [Auto Approve](xcode-trust.md#expired-requests) enabled, the helper clicks **Don’t Allow**
when it recognizes an XCTower access request and confirms its process has exited. It checks
each request separately. A waiting connection can start when the earlier client releases
the startup lock, even if the client crashed. There is no cleanup command.

If a prompt stays open, check the requester in Xcode. A live client may still be waiting
for your decision. With manual approval, a custom executable or an unrecognized prompt,
review the request yourself. Decline expired requests in Xcode. Leave lock files intact.

If an **Allow** click is unconfirmed, finish or close the original connection when safe.
A live discovery reply or a confirmed process exit resolves that separate safeguard.
A successful `doctor` check says nothing about visible dialogs or live connectivity.

## Private diagnostics

Share the failed check or connection stage and a short description of what happened.
Remove personal paths and client settings first. **Keep raw logs private.** Older logs and
window dumps may contain paths or editor text.

- `~/.xctower/logs/shim.log` records bridge startup and discovery.
- `~/.xctower/logs/approver.log` records permissions, rejected requests and button presses.
  After `Scheduling one retry`, look for `Observing Xcode` or `Blocked:`.
- To compare accessible and visible window counts without reading editor text, run
  `"$HOME/Library/Application Support/XCTower/xctower-approver" dump`.
  [Update the helper](xcode-trust.md#update-or-remove-the-helper) first if you use an older version.

XCTower restricts its log directory and files to your account. If it can’t secure a log,
check ownership and permissions under `~/.xctower`. Use regular files without links.

## Startup lock

Each client keeps a local stdio server and its own bridge to the running Xcode process.
The server answers initialization locally. It waits for valid Xcode initialization and a
usable tool list before forwarding project calls.

- **One client starts at a time.** Before launching a bridge, XCTower records both process IDs,
  start times and a unique attempt in `trust.lock`. A busy lock means wait. An inaccessible
  lock is an error. A filesystem unlock event wakes waiters without granting a project lease.
- **An abandoned lock does not block startup.** The next owner replaces the interrupted
  attempt under the exclusive lock. Only a live, authenticated startup can authorize
  automatic approval of an XCTower connection.
- **A disconnect ends the attempt.** XCTower drains final replies before handling EOF,
  preserves client IDs even when the bridge needs numeric IDs, and ignores obsolete replies.
  If Xcode exits, pending actions report an uncertain result.

[Event timing and limits](events.md) · [Back to XCTower](../README.md)
