# 📡 How XCTower reconnects

The server and [approval helper](xcode-trust.md) watch macOS events. They react to launch
completion, activation, Xcode replacement and system wake on the main run loop. Each Xcode
lifetime gets fresh observers, even when macOS reuses a process ID.

## What triggers work

- **Server** · When one Xcode instance is ready, `serve` starts a bridge through the
  [startup lock](troubleshooting.md#startup-lock). Multiple instances block automatic selection.
- **Discovery** · Each bridge sends one initialization sequence and one discovery request.
  An accepted open request during startup can trigger one new attempt after a definitive failure.
  An unanswered request stays in place.
- **Recovery** · Activation, wake, a handoff, a tool call or a list refresh after failure
  can restart discovery. The call that encountered a disconnect returns an error.
- **Approval** · The helper observes window creation and focus changes. It also inspects
  current windows at attachment, activation, wake and a connection signal. While a recognized
  XCTower request is visible it watches for the requester to exit, even if focus never changes.

There’s no periodic scan while idle. During a handoff, the CLI asks the attached helper
to check the windows until the handoff completes or times out.
Opening a project from Welcome while Xcode stays active may produce
no activation. If the server stays offline, focus the project and request a fresh tool list.
A missed event or an incomplete dialog can leave a prompt open.

## When Xcode is slow

| Time | What it means |
| --- | --- |
| 10 s | Maximum initial tool-list wait before an offline list. A cached catalog can return immediately. |
| 30 s | A queued client or a bridge waiting for discovery reports its stage on stderr and in the log. |
| 60 s | A forwarded tool or window listing times out. XCTower sends cancellation and drops late replies. |
| 90 s | The Accessibility watchdog reports a stalled operation. Inspect Xcode manually. |

At the 30-second warning, only the lock holder signals the helper once more.
A late answer can resume discovery. New calls report `queued`, `initializing` or `discovering`.
Long project actions follow the client’s cancellation policy. Commands like `take` have separate waits.

### Observer registration

- The two subscriptions share **10 seconds** from attachment. Each first attempt gets at most
  five seconds. A synchronous macOS call can return late. No new call starts after expiry.
- On `AX -25204` with time left, the helper schedules one fresh registration after 250 ms.
  The delay and both retry calls share the remaining budget. New events join that attempt.
- The helper rechecks permissions and the target before retrying. A different or ambiguous
  Xcode, exit or detected loss of access cancels it. After failure, it waits for a new event.
- Window reads and button presses each get two seconds per call. If an element disappears or
  a read times out, the helper discards the partial snapshot and reads once more.
  Only a complete snapshot can trigger a press. Neither retry repeats a press or MCP action.

## Verify event delivery

Use a [disposable test setup](testing.md#live-trials) and one watcher. Set `XCTOWER_DEBUG=1`
separately for the server and helper. The LaunchAgent has its own environment.
Failed subscriptions log elapsed time. Debug mode also times successful ones.

1. Set `trustedPaths` to an empty array in the test account. Confirm the prompt stays open.
   Record the event, candidate PID and counts of paths and buttons.
2. Dismiss it, trust only the test executable and connect one client, then five together.
   Match each PID to one accepted press and a live `XcodeListWindows` reply. Check that
   each trust lock follows the previous client’s usable catalog.
3. Start at Welcome. Open a project with Xcode frontmost and keep the client idle until
   the test deadline. Record a miss if another event or manual approval was needed.
   Test `take` separately.
4. Leave a connection idle for ten minutes. Count inspections, bridge launches, discovery
   requests and external events separately. Request another live listing.
5. For a delayed launch, verify `AX -25204`, one retry against the same process, one press
   per prompt and a live listing. A slow first-attempt success doesn’t exercise the retry.

Include OS and Xcode versions, event order and the last successful step when reporting a miss.
Remove project details and keep raw logs local.

[Troubleshooting](troubleshooting.md) · [Measured results](reliability.md) · [Back to XCTower](../README.md)
