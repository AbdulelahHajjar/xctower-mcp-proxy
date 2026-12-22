# 🧪 What we’ve tested

Live trials used one Apple M6 with 16 GiB, macOS 27.2.1 and Xcode 27.2 unless noted.
The stress clients spoke MCP over stdio. They exercised real Xcode and approval prompts
without running interactive Claude Code or Codex sessions.

**These timings describe individual runs.** We still need to test the following cases.

- **Compatibility** · Slower Macs, Intel hardware, memory pressure and other Xcode versions.
- **Prompt language** · [Live prompts](testing.md#check-prompt-language) under different macOS languages.
  Xcode 27.2’s app bundle returned English for all ten preferences tested, including Arabic
  and Japanese. The helper still needs **Allow**, `PID:` and `Path:`.
- **Permissions** · First-time grants in a [fresh login](testing.md#check-a-fresh-login) and revoking Accessibility during a connection.
- **Recovery** · Sleep and wake, restarting Xcode during a lease, and handing off a project with multiple windows or unsaved edits.

## Workspace windows

On Xcode 27.2, two projects with the same name and a workspace each exposed a full path
on the workspace pane. Selecting a Swift file changed the window’s document URL to the
file. The pane still identified the project. A background Close press removed just its
target from `XcodeListWindows`.

A local trial used disposable projects, an isolated home and an anonymous XPC listener
with the handoff client and helper in one signed test executable. Four takes preserved a
pre-existing project, closed the two newly opened windows on subsequent switches and
left the unrelated workspace open. A separate CLI trial with no attached helper opened
each project and left existing windows alone.

The tests simulate replaced windows, changed buttons, incomplete listings, helper and
Xcode restarts, a prompt after Close and an uncertain press. The workspace pane’s
identifier and path format are Xcode-specific. Other versions, a fresh account with the
installed LaunchAgent, live save prompts and running schemes still need verification.

## Setup and doctor

- **Xcode identity** · The Apple Developer download passed both installed and running checks.
  A signed Mac App Store app exercised the store check with matching and mismatched identities.
  We haven’t tested a Mac App Store copy of Xcode end to end.
- Xcode 27.2 showed the PID and path in one field. A separate AppKit alert reused the same
  dialog, text and button identifiers. In a read-only AppKit test with a simulated startup,
  the helper matched an Arabic question and rejected a conflicting PID and a renamed button.
- Disposable homes with Claude Code 2.1.348 and Codex 0.177.4 covered new registrations,
  renamed Apple entries, repeat setup, cancellation and conflicts. Cases included duplicates,
  disabled entries, edited, missing or read-only files and rollback.
- Terminal tests covered two terminal descriptions, resizing, interruption, plain output,
  quitting, repeat setup, Serialize toggles and input restoration. The wizard uses system ncurses.
- A Homebrew upgrade to 0.1.0 passed the formula tests in a separate prefix.
  Claude Code 2.1.352 and Codex 0.177.4 passed connection setup, cancellation, repeat setup
  and name conflicts in disposable homes. These checks used the installed CLIs without signing
  in to new chat sessions.
- Simulated helper responses covered missing, granted, revoked, timed-out and unreachable
  permission states. Registration alone doesn’t establish an interactive agent’s behavior.

## Homebrew and split helper trial

The private trial used a separate Homebrew prefix, disposable projects and the current GUI
login. Both local Git revisions used ad hoc CLI signatures and a locally signed helper.

| Case | Observed result |
| --- | --- |
| First connection | Missing Accessibility reported over XPC. After the grant, one accepted press and a live listing in 195 ms. |
| CLI upgrade and cleanup | The old client still listed windows. The new one read the right marker and a non-owner was refused. One approval each. |
| Helper continuity | PID, inode and SHA-256 stayed the same. This launcher needed no new grant. |
| Helper replacement | Revision mismatch blocked startup. Explicit attachment preserved Accessibility. A live check took 236 ms. Repeat attachment kept the same process and file. |
| Unenrolled CLI | Refused. An initial XPC isolation crash became a reported error with regression coverage. |
| Helper paused for 7 s | Xcode stayed responsive. One press and a live reply in 7.242 s. |
| Source install | A locally signed build connected in 190 ms. Repeat setup preserved the helper. Two detaches left signing, trust and lease settings intact. |
| Idle for 10 min | With a workspace open, debug logs showed no inspections or presses. Both existing and new clients then connected. |

**Contention** · Seeds 847 and 2916 exercised 5 and 32 requests respectively, plus one
extra client holding the queue in each run. In the larger burst, all 33 connections listed
windows within 4.595 s. Four requests were canceled in the queue.

All 28 remaining owners read the right marker. The extra client was denied every protected
read. Four owners exited abruptly after verification. The burst took 35.061 s and left
no test lease or pending press.

## Earlier combined CLI trial

The earlier CLI used Apple Development signing with Accessibility granted.
Each row shows verified handoffs out of all requests. The other requests were canceled
in the queue. In each run, the same number of owners exited after verification.

| Seed | Verified | Longest wait |
| --- | ---: | ---: |
| 702 | 3 of 4 | 3.159 s |
| 704 | 14 of 16 | 25.165 s |
| 718 | 21 of 24 | 40.058 s |
| 721 | 21 of 24 | 40.070 s |
| 847 | 21 of 24 | 42.294 s |
| 2916 | 28 of 32 | 55.738 s |

- **Regression found** · In `before847`, eight reads passed, three clients canceled,
  the ninth owner’s read failed after listing and the harness stopped 12 requests.
  A contended lock could lose the turn. Listings now read the published lease and
  protected calls recheck ownership under lock. A regression test changes turns mid-listing.
- **After the fix** · Seeds 847 and 2916 had 58 live replies with one press each.
  All 49 owners read the correct marker and all 49 non-owner reads were refused.
  Four owners exited abruptly. The slowest first reply took 8.296 s.
- **Cleanup** · Three additional test projects stayed open in larger runs. The original
  window and local settings survived. No automatic quit, leftover test clients or pending approvals.

<details>
<summary>Read the stress trace and compare signing and queue tests</summary>

- Sort the [redacted trace](stress-trace.csv) by the timestamp of interest. Values are seconds
  since burst start. Blank cells mean the event didn’t apply. Clients without a request held
  the queue. Limits were 40 s to connect, 75 s per handoff and 140 s per burst.
  Rounded timestamps can differ from elapsed values by 1 ms. Earlier seeds used intermediate builds.
- Two Apple Development builds retained Accessibility and each approved a fresh live request.
  On macOS 27.2 a dedicated local signature also retained access after changing and restoring
  the embedded version. The Developer ID check rejected that local identity.
- A 34 s block yielded a live reply after 34.434 s despite a cached catalog. An unreleased
  queue failed at 60 s. An untrusted client left a prompt after 60.002 s in the earlier release.
  After manual recovery, live checks
  took 407 and 246 ms with the lease mutex held. Uncertain-press restart tests used simulated AX.

</details>

<details>
<summary>Cold starts, delayed launches and idle measurements</summary>

- Ten cold launches with 1, 3, 5 or 8 active clients returned listings. All 45 startup prompts
  and seven after resuming clients received one press. Two runs used normal logging.
- A 3,005 ms launch stall produced observer registrations in 4,438 and 159 ms. All four
  prompts succeeded. Two 7 s stalls produced `AX -25204` after 5,148 and 5,131 ms.
  Each recovered with one retry. Four and five prompts respectively received one press each.
  A normal-service client received the tool change and a live reply 11.287 s after `take`.
  These stalls tested delayed replies. The original failure’s cause is still unknown.
- Five cold starts logged `AXTitle` error `-25202` during transitions. The next focus event
  led to a press within 283 ms. Recovery without that later event remains unverified.
- A 30 s idle sample measured 0.062 ms CPU for the approver and 0.056 ms for the server.
  Each had one interrupt wakeup and zero package idle wakeups. Earlier 10-minute trials
  observed no discovery or bridge activity with Xcode open or closed. These don’t establish
  battery impact.

</details>

## Distribution

Local packaging verified both executables for arm64 and x86_64 with macOS 26.0 as the
minimum. Xcode 27.2 warned that x86_64 is deprecated. Developer ID distribution, notarization,
Gatekeeper and permission continuity across public updates remain unverified.

[Repeat the checks](testing.md) · [Stage a release](testing.md#distribution) · [Back to XCTower](../README.md)
