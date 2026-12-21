# 🩺 Troubleshoot XCTower

## Homebrew fails to compile `terminal.c`

If you see `CompileC` and a missing `terminal.dia`, update the tap and retry the install.
The fixed formula uses the standard build environment so Swift Build can run Clang directly.

```sh
brew update
brew install sevenbitstools/tap/xctower
xctower doctor
```

If the build still fails, [report the first compiler error](https://github.com/SevenBitsTools/homebrew-tap/issues)
with your Xcode and Homebrew versions. Remove personal paths before sharing.

## Check the connection

**If a tool call failed mid-action, check the workspace before retrying.** Xcode may have
acted already. XCTower never replays the request or quits Xcode to recover.

1. **Run `xctower doctor`**. It checks the installed package and Xcode’s `mcpbridge` first.
   If either fails, follow the fix on the `!` line and rerun. Once both pass, it checks
   agent settings, helper registration, leases and pending approvals. Errors exit with code 1.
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
| `unresolved` | Follow [stale prompt recovery](#stale-prompts). |
| `local` | Check access to `~/.xctower` and its logs. |
| `bridge` | Use full Apple Xcode with `mcpbridge`. |
| `failed`, `disconnected` | Check Xcode, external access and `shim.log`. Reconnect the affected client after fixing the cause. |

## Stale prompts

An unanswered request keeps later clients waiting. Silence alone cannot tell you whether
a prompt is open. Releasing a [project lease](serialize.md) cannot clear it.

1. Find the original client. If abandoned, check for outstanding work before closing or
   reconnecting **its MCP connection**.
2. Inspect Xcode and decline any expired request. If you cannot confirm all prompts are gone,
   leave the connection blocked. Avoid restarting the helper or deleting lock files.
3. **Only after confirming the prompt is gone**, allow waiting clients to retry. Check
   `xctower -h` for the recovery command if you’re using an earlier release.

   ```sh
   xctower prompt-cleared
   ```

This clears the interrupted startup record under an exclusive lock. It cannot dismiss a dialog
or clear an uncertain press. Waiting clients may trigger a new Xcode prompt when they retry.
If a [press was interrupted](xcode-trust.md#what-gets-approved), inspect Xcode yourself.
Wait for a live reply before sending another project action.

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
- **A reply resolves uncertainty.** A usable catalog or a failure before spawn clears
  the record. A crash or ambiguous handshake failure can leave a block for this Xcode lifetime.
  A late reply can resume discovery and wake waiters. Restart older clients after an upgrade
  so all respect the same record.
- **A disconnect ends the attempt.** XCTower drains final replies before handling EOF,
  preserves client IDs even when the bridge needs numeric IDs, and ignores obsolete replies.
  If Xcode exits, pending actions report an uncertain result.

[Event timing and limits](events.md) · [Back to XCTower](../README.md)
