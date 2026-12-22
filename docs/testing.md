# 🧪 Test XCTower

A connection passes when Xcode lists a live workspace. A handoff also needs a protected read
of a unique marker in the correct project and a refusal for a different client.

## Local checks

Run from the package root. The Swift tests use temporary state and leave live Xcode windows,
LaunchAgents and leases alone.

```sh
swift test
swift test -c release
```

- **Bridge** · Silent child, late replies, stale windows, queue handoff and 64 reads with
  half canceled and replies in reverse order.
- **Helper** · Replacement, wake, registration timeouts and uncertain presses.
- **[CI](../.github/workflows/ci.yml)** · Repeat installations, unavailable signing identities,
  read-only diagnostics, terminal setup, prompt recovery, helper revision and release packaging.

For the terminal tests, pass an installed CLI with its matching helper. The tests copy both
into temporary source and Homebrew layouts. They check that a broken install stops diagnosis
and a repaired one distinguishes abandoned startup records from unconfirmed Allow clicks. Optional client cases
use the installed Claude Code and Codex executables in temporary homes.

```sh
python3 Tests/Fixtures/setup-terminal.py ~/bin/xctower
```

## Check a fresh login

Use a separate macOS account with no existing XCTower settings or grants. Record the Mac,
macOS, Xcode, both client versions and install method. Use disposable projects only.

1. Follow the [first install](../README.md#install-with-homebrew). Connect both clients.
   Keep manual approval and parallel sessions. Check that `xctower doctor` finds both.
2. Start new Claude Code and Codex sessions with Xcode closed. Open one project, verify each
   prompt and ask both agents to list windows. Record any manual reconnect or client approval.
3. [Enable Auto Approve](xcode-trust.md#enable-the-helper). Confirm Accessibility is required
   and the helper reports ready after you grant it. Reconnect and check for a live reply.
4. [Enable Serialize](serialize.md). Have each session read a unique file in its own project.
   Verify that macOS never requests Automation and the lease is free after both sessions
   release it. Repeat with manual approval and confirm both projects stay open.
5. Log out and back in. Check the helper, upgrade and repeat both connections and the handoff.
   Record any new grants. [Remove the helper](xcode-trust.md#update-or-remove-the-helper)
   and revoke its grant before removing the CLI.

### Check prompt language

Use a test account and a disposable project. Repeat with macOS set to English, Arabic and
Japanese. Omit prompt text, process IDs, paths and screenshots from reports.

1. With Auto Approve off, connect a fresh client. Record the language of the question,
   buttons and requester labels separately from the Mac’s language.
2. Use [Accessibility Inspector](https://developer.apple.com/documentation/accessibility/accessibility-inspector)
   without pressing either button. Compare the request, button and field identifiers across
   clients, Xcode restarts and unrelated dialogs.
3. In a separate run, [enable Auto Approve](xcode-trust.md#enable-the-helper). Confirm one
   approval per fresh prompt and check that `XcodeListWindows` lists the correct project.

## Live trials

**Use a test account and disposable projects.** Start with one full Xcode, external access
enabled, a signed install, Serialize and Auto Approve. Record the initial windows.
Keep personal work out of these trials.

1. Give each dependency-free project a unique source file. Start one `xctower serve` per
   client. Send MCP initialization and `notifications/initialized`. Request the tools and
   a live `XcodeListWindows`. Mix fresh and cached clients. Record launch and reply times.
2. Reserve Xcode with an extra client’s `hold --pid`. Start overlapping `take` requests
   using distinct projects and each server’s own PID. Randomize arrivals over 140 ms.
   In the largest run, start queueing while approvals are in progress.
3. Cancel selected tool-list requests before their replies and disconnect some waiting
   clients. Release the reservation.
4. For each owner, match the full path in `XcodeListWindows`. Call `XcodeLS` on that tab
   and check the marker. Confirm a second client cannot make that read.
5. Mix normal releases and disconnects. Terminate one test server abruptly after its read.
   Record seed, order, durations, press counts and outcomes. OS scheduling can vary.

Set hard deadlines. **Stop** on a wrong project, unexpected press, duplicate action,
missing reply or lost window. Close only test clients and windows. Confirm the lease is
free, original windows remain, test processes have exited and a fresh listing succeeds.

### Check workspace handoffs

1. Open one project manually. Give two disposable projects in separate directories the
   same name. Include a workspace and a source file with the same name in both projects.
2. With Auto Approve attached, take the first project and select its source file.
   Switch to the second project and confirm the exact paths in `XcodeListWindows`.
   Only the previous agent window should disappear. Repeat with the workspace.
3. Manually close and reopen the previous project before the next switch. Check that
   the replacement survives. Repeat after restarting the helper and with an extra window.
4. Trigger a save or stop prompt in a disposable project. Check that the helper never
   answers it and an unconfirmed close doesn’t report success.

### Check expired requests

1. With the helper enrolled, pause a disposable client during startup and let Xcode show
   the request. End that client before approval. Leave the project and Xcode open.
2. Check for one **Don’t Allow** action for that exited client. Check that the dialog
   disappears and that no Allow action occurs for it. Repeat with an older Homebrew keg.
3. Start a new client. Confirm a live workspace reply without any cleanup command.
   A live requester with no authenticated startup must receive neither action.

### Check an upgrade

- Use two CLI revisions with identical helper inputs. Keep one client open through
  Homebrew upgrade and cleanup. Repeat the protected read from a new client.
- Verify the helper’s process, signature and live grant independently.
- Try a different helper revision. Check that the CLI reports the mismatch before
  starting a bridge. Reattach explicitly and repeat the read in your agent.

## Distribution

**Prebuilt releases are unverified.** Keep both signing identifiers and installed paths stable.
The current attachment flow signs the helper locally. Verify a distribution-signed helper
update path before publishing.

1. Run `Scripts/stage-release.sh --verify`. It stages ad hoc universal binaries, checks
   signatures, rejects the Automation entitlement, verifies the disk image, tests two installs
   in a disposable home and discards the image.
2. For a candidate, substitute a Developer ID Application certificate’s SHA-1 fingerprint in
   `Scripts/stage-release.sh --sign FINGERPRINT`. The script checks the certificate type,
   signs with the hardened runtime, verifies both slices and signs the disk image.
3. Check the CLI, `install` command and matching helper payload. Staging ignores the source
   signing preference and uploads nothing. The image requires no privileged installer.
4. For an approved release, follow [Apple’s packaging guide](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution).
   Submit with `notarytool`, inspect the accepted result and log, then staple and validate the ticket.
   Local and Apple Development identities don’t qualify for [Developer ID distribution](https://developer.apple.com/documentation/security/resolving-common-notarization-issues).
5. Test a quarantined download on another Mac. Mount the image and run
   `"/Volumes/XCTower/xctower" install`. Test two different signed versions through the
   intended launchers. Check Gatekeeper, signatures, Accessibility, absence of Automation prompts, a fresh
   prompt, automatic approval, a live reply and a project handoff after upgrade.

[Verify event delivery](events.md#verify-event-delivery) · [Results](reliability.md)
