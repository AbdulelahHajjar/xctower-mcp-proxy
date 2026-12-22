# 🪄 Auto Approve

Xcode can ask you to click **Allow** when an agent connects. The optional
[approval helper](../Sources/approver) listens for Xcode window events and clicks Allow
for trusted executables. It also declines [expired XCTower requests](#expired-requests).
It starts when attached and at each login.

When you use [Serialize](serialize.md#what-happens-to-the-previous-project), the same
helper can close the previous agent’s window during a handoff. Only the enrolled XCTower
installation can request a handoff. Additional trusted paths grant no window control.
The helper leaves save and running-task prompts to you.

> [!IMPORTANT]
> Accessibility grants broader control than the helper uses. Every client using the
> trusted installation shares approval, including after updates. Keep manual approval
> if you prefer to inspect requests yourself.

## Enable the helper

1. Run `xctower attach-approver` or enable Auto Approve in `xctower setup`.
   If you have extra trusted paths, review every executable. Type `yes` in the terminal
   or choose **Apply** in the wizard. Piped input can’t confirm extra paths.
   Check the [local signing key](source.md#local-development-signing) if Keychain asks.
2. In **System Settings → Privacy & Security → Accessibility**, enable only
   `xctower-approver`. In the wizard, **O** opens Settings and **C** copies the path.
   If the helper is missing, click **+**, press **⌘⇧G** and paste this path.

   ```text
   ~/Library/Application Support/XCTower/xctower-approver
   ```

3. Wait for the helper to confirm access. The wizard waits up to five minutes.
   If the standalone command exited with a permission warning, rerun it.
4. Run `xctower approver-status` to confirm the helper has access. Reconnect your agent and
   [check the project path](clients.md#review-the-changes). Xcode may already trust this client.

**Access takes effect immediately.** A running helper can approve requests as soon as you grant
permission. On the wizard’s permission screen, **Q** leaves the helper installed and skips the
remaining changes. Press **M** and confirm removal to return to manual approval.

Codex has its own [tool permissions](clients.md#codex-permissions).

## Update or remove the helper

| Situation | What to do |
| --- | --- |
| Routine CLI upgrade | Reconnect existing clients. A matching helper stays installed. |
| Helper is older | Review changes, then run `xctower attach-approver` again. |
| Helper is newer | Upgrade the CLI before reconnecting. |
| Switching installs | Check `command -v xctower` and your trusted paths. Detach the previous installation first. |
| Return to manual approval | Run `xctower detach-approver` and revoke Accessibility separately. |

If an old copy comes first on `PATH`, select the Homebrew installation explicitly.

```sh
"$(brew --prefix sevenbitstools/tap/xctower)/bin/xctower" attach-approver
```

Migrating from the combined CLI? Finish old MCP connections, grant the separate helper access,
check the connection in your agent and revoke the old CLI’s grant.

## What gets approved

XCTower asks macOS to verify Xcode’s signature and signing identifier (`com.apple.dt.Xcode`).
It accepts Apple’s platform signature or a Mac App Store signature for Xcode’s team
(`59GAB85EFG`). The same check applies to installed apps and running processes.

The helper looks for one untitled dialog with a single
**Allow** button. It reads `PID:` and `Path:` together from the same text field. The running
executable must match the displayed path exactly and be on your trust list.

**For XCTower connections**, the helper checks that the process is actively connecting to
that copy of Xcode. It ignores the question’s wording. A different permission with the same
process details and **Allow** button during startup could also be approved.

**For extra trusted executables**, the question must still contain `to access Xcode?`
because those processes can connect without XCTower. A path cannot identify which client
started the executable.

[Apple lists English as Xcode’s language](https://apps.apple.com/us/app/xcode/id497799835?mt=12).
If the labels or button change, review the request in Xcode. If you trust it, you can
approve it manually until an XCTower update supports the change.

- **Trust list** · The helper reads `trustedPaths` in `~/.xctower/config.json` on each
  request. An empty list approves nothing. Remove any paths you don’t trust. Canceling attachment
  leaves a running helper and its existing permissions in place.
- **Source** · Initial enrollment uses the exact CLI path. Keep it and its directories under
  your control.
- **Homebrew** · Attachment verifies the installation and signs a copy of the helper from
  `libexec` in Application Support. The helper resolves the stable opt path against the
  formula’s Cellar directory and checks the live code on each request without running Homebrew.
  If the target changes during approval, inspect the old prompt and reconnect.
- **Signing** · A local key gives continuity. It cannot establish who published an update
  or protect a compromised account.

## Expired requests

A request from a process that has exited cannot finish connecting. The helper clicks
**Don’t Allow** to close that request without granting access. The next live connection
must pass the usual checks. No assumption about how long Xcode remembers a decision is
needed to decide which button to press.

The helper requires one verified Xcode dialog with the English XCTower access question,
both button titles, a single PID, the XCTower signing identifier and a path in the
enrolled installation. A previous Homebrew version in the same formula rack qualifies
only for dismissal. The helper checks the process again and reads the dialog twice.
A live or reused PID, an unreadable process or conflicting fields prevent dismissal.

The helper leaves custom executables and unfamiliar prompts for you to review.
A successful button press only means Accessibility accepted the action. Confirm that
Xcode is available with a live `XcodeListWindows` reply.

<details>
<summary>How XCTower prevents duplicate approvals</summary>

1. The CLI and helper verify each other over a per-user XPC connection. The helper checks its
   revision, Accessibility access and observer state before startup. A missing or incompatible
   enrolled helper blocks startup.
2. A managed request needs both a matching [startup record](troubleshooting.md#startup-lock)
   and a live connection to its owner. A disconnect withdraws authority. A handoff notification grants no permissions.
3. The helper remembers attempted dialogs for each Xcode lifetime. Before a press it records
   process lifetimes and the attempt in `~/.xctower/pending-press.json`.
4. Only matching live discovery or a confirmed process exit retires that record. An interrupted
   or failed press survives helper restarts. A custom executable lacks XCTower’s discovery
   handshake and may block further presses until it exits.

</details>

If a press times out, Xcode may have received it. Inspect Xcode and finish or close the original
client when safe. Dismissing a dialog cannot clear an uncertain Allow press.

[Diagnose a connection](troubleshooting.md) · [Back to XCTower](../README.md)
