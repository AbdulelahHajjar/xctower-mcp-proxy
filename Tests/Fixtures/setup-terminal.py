"""Exercise the installed CLI in an isolated pseudo-terminal, never a live account."""
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

binary = Path(sys.argv[1]).resolve()
prefix = binary.parent.parent
payload = prefix / "libexec/xctower-approver" if prefix.parent.parent.name == "Cellar" else (
    prefix / ".xctower/libexec/xctower-approver"
)


def doctor(home, command):
    result = subprocess.run(
        [command, "doctor"],
        env=dict(HOME=str(home), CFFIXED_USER_HOME=str(home), PATH="/usr/bin:/bin",
                 DEVELOPER_DIR=str(home / "missing-developer-tools")),
        capture_output=True,
        text=True,
        timeout=10,
    )
    assert result.returncode == 1, result
    assert "\033" not in result.stdout, result.stdout
    return result.stdout


def run(home, steps, args=("setup",), term="xterm-256color", expected=0):
    master, slave = pty.openpty()
    env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), TERM=term,
               PATH=str(home / "bin") + ":/usr/bin:/bin", LANG="en_US.UTF-8",
               NO_COLOR="1", CODEX_HOME=str(home / ".codex"), CLAUDE_CONFIG_DIR=str(home))
    saved = termios.tcgetattr(slave)

    def resize(rows, columns):
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, columns, 0, 0))

    resize(24, 80)
    task = subprocess.Popen([str(home / "bin/xctower"), *args], cwd=home, env=env,
                            stdin=slave, stdout=slave, stderr=slave)
    try:
        for prompt, key in steps:
            output = b""
            deadline = time.monotonic() + 15
            while prompt.encode() not in output:
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not select.select([master], [], [], min(remaining, 1))[0]:
                    if remaining <= 0 or task.poll() is not None:
                        raise RuntimeError((prompt, task.poll(), output[-1500:]))
                    continue
                output += os.read(master, 8192)
            if callable(key):
                key = key()
            if isinstance(key, tuple):
                resize(*key)
                task.send_signal(signal.SIGWINCH)
            elif isinstance(key, int):
                task.send_signal(key)
            else:
                os.write(master, key)
        end = time.monotonic()+4
        while task.poll() is None and time.monotonic()<end:
            if select.select([master], [], [], 0.1)[0]: output += os.read(master, 8192)
        if task.poll() is None: raise RuntimeError(("still running",output[-1200:]))
        assert task.wait(timeout=2) == expected, task.returncode
        if args == ("doctor",):
            assert b"\033" not in output, output
        restored = termios.tcgetattr(slave)
        # The kernel sets PENDIN while reprocessing queued input on a mode change.
        restored[3] &= ~termios.PENDIN
        assert restored == saved, (saved, restored)
    finally:
        if task.poll() is None:
            task.kill()
            task.wait()
        os.close(master)
        os.close(slave)


with tempfile.TemporaryDirectory(prefix="xctower-test-") as directory:
    home = Path(directory).resolve()
    (home / "bin").mkdir()
    shutil.copy2(binary, home / "bin/xctower")
    for command in ("connect", "setup"):
        for client in ("claude", "codex"):
            run(home, [("Usage: xctower", b"")], (command, client), expected=1)
    assert list(home.iterdir()) == [home / "bin"]
    run(home, [("interactive terminal", b"")], term="dumb", expected=1)
    run(home, [("interactive terminal", b"")], term="xctower-unknown-term", expected=1)
    run(home, [("Connect manually", b"q")], term="screen-256color")
    run(home, [("Connect manually", signal.SIGINT)], expected=1)
    run(home, [("Connect manually", (7, 25)), ("Enlarge", (24, 80)), ("Connect manually", b"q")])
    run(home, [("Connect manually", b"\r"), ("Enable Auto Approve", b"\r"),
               ("parallel", b"\r"), ("No changes", b"\r")])
    assert not (home / ".xctower").exists()

    # Even a regressed command cannot open a bridge with an unusable state path.
    state = home / ".xctower"

    def block_state():
        state.touch()
        return b"t\r"

    run(home, [("Connect manually", b"\r"), ("Enable Auto Approve", b"\r"),
               ("parallel", b"\r"), ("Enter Finish", block_state)])
    for args in [("check",), ("doctor", "--live"), ("doctor", "--prompt-cleared"),
                 ("doctor", "--live", "--prompt-cleared"), ("prompt-cleared",),
                 ("serve", "--live"), ("serve", "--prompt-cleared")]:
        run(home, [("Usage: xctower", b"")], args, expected=1)
    state.unlink()
    state.mkdir()
    lock = state / "trust.lock"
    interrupted = struct.pack("i", 2147483647)
    lock.write_bytes(interrupted)
    duplicate = home / ".claude.json"
    bridge = {"command": "xcrun", "args": ["mcpbridge"]}
    original = json.dumps({"mcpServers": {"first": bridge, "second": bridge}})
    duplicate.write_text(original)
    cli = home / "bin/xctower"
    failed = doctor(home, cli)
    assert failed.startswith("! Installation · ") and "swift setup.swift" in failed, failed
    assert "xctower-approver" in failed and str(home) not in failed, failed
    assert len(failed.splitlines()) == 2 and "Settings skipped" in failed, failed
    assert list(state.iterdir()) == [lock] and lock.read_bytes() == interrupted

    companion = state / "libexec/xctower-approver"
    companion.parent.mkdir()
    shutil.copy2(payload, companion)
    checked = doctor(home, cli)
    assert checked.startswith("✓ Installation · Source verified\n✓ Xcode · "), checked
    assert checked.count("· Check manually in Xcode") == 1 and "While Xcode is Open" in checked, checked
    assert "! Claude Code · Multiple Xcode entries" in checked and "✓ Startup · No active startup" in checked, checked
    assert "Local checks only." in checked and "xcode-select" not in checked, checked
    assert duplicate.read_text() == original and lock.read_bytes() == interrupted
    print(checked.splitlines()[1])

    with tempfile.TemporaryDirectory(prefix="xctower-brew-") as temporary:
        brew = Path(temporary).resolve()
        keg = brew / "Cellar/xctower/1.0"
        (keg / "bin").mkdir(parents=True)
        (brew / "opt").mkdir()
        (brew / "opt/xctower").symlink_to(keg)
        command = brew / "opt/xctower/bin/xctower"
        shutil.copy2(binary, command)
        failed = doctor(home, command)
        assert "brew reinstall sevenbitstools/tap/xctower" in failed and "Settings skipped" in failed, failed
        (keg / "libexec").mkdir()
        shutil.copy2(payload, keg / "libexec/xctower-approver")
        checked = doctor(home, command)
        assert checked.startswith("✓ Installation · Homebrew verified\n✓ Xcode · "), checked
        assert "! Claude Code · Multiple Xcode entries" in checked and "✓ Startup · No active startup" in checked

    duplicate.unlink()
    # A real Allow attempt still blocks startup after the startup lock is released.
    pending = state / "pending-press.json"
    press = json.dumps({"xcode": os.getpid(), "requester": os.getppid()})
    pending.write_text(press)
    run(home, [("! Startup · An Allow click is unresolved", b"")], ("doctor",), expected=1)
    assert pending.read_text() == press
    pending.unlink()
    companion.unlink()
    companion.parent.rmdir()
    assert list(state.iterdir()) == [lock] and lock.read_bytes() == interrupted
    assert not (home / ".local").exists()
    lock.unlink()
    state.rmdir()
    print("Setup summary, read-only doctor, argument validation and prompt recovery passed.")

    run(home, [("Connect manually", b"\r"), ("Enable Auto Approve", b"\r"),
               ("parallel", b" \r"), ("Enter Apply", b"\r"), ("Summary", b"\r")])
    marker = home / ".xctower/lease-required"
    assert marker.is_file()
    run(home, [("Connect manually", b"\r"), ("Enable Auto Approve", b"\r"),
               ("Turn off Serialize", b" \r"), ("Enter Apply", b"q")])
    assert marker.is_file()
    run(home, [("Connect manually", b"\r"), ("Enable Auto Approve", b"\r"),
               ("Turn off Serialize", b" \r"), ("Enter Apply", b"\r"), ("Summary", b"\r")])
    assert not marker.exists()
    assert not (home / "Library/LaunchAgents").exists()
    print("Terminal setup, resize, cancellation, restoration and Serialize round trip passed.")

    settings = home / ".xctower/config.json"
    entry = str(home / "bin/xctower")
    extra = "/custom executable"
    original = json.dumps({"trustedPaths": [entry, extra]})
    settings.write_text(original)
    run(home, [("Connect manually", b"\r"), ("Enable Auto Approve", b" \r"),
               ("parallel", b"\r"), (extra, b"q")])
    assert settings.read_text() == original
    attach = ("attach-approver",)
    run(home, [(extra, b"\r"), ("Approval settings unchanged", b"")], attach, expected=1)
    assert settings.read_text() == original
    blocked = subprocess.run(
        [entry, *attach],
        env=dict(HOME=str(home), CFFIXED_USER_HOME=str(home)),
        input=b"yes\n",
        capture_output=True,
        timeout=5,
    )
    assert blocked.returncode == 1 and b"require review" in blocked.stderr
    assert extra.encode() not in blocked.stderr + blocked.stdout

    def change_trust():
        settings.write_text(json.dumps({"trustedPaths": [entry, "/changed"]}))
        return b"yes\r"

    run(home, [("Type yes", change_trust), ("Settings changed", b"")], attach, expected=1)
    assert "/changed" in settings.read_text()
    assert not (home / "Library/LaunchAgents").exists()
    assert not (home / ".xctower/signing-identity").exists()
    settings.unlink()
    print("Extra trust review, cancellation, redirected input and concurrent edit passed.")

    defaults = [("Enable Auto Approve", b"\r"), ("parallel", b"\r")]
    apply = [("Enter Apply", b"\r"), ("configured in user settings", b"\r")]

    # An in-place Claude migration must work without launching either client.
    for name in ("claude", "codex"):
        program = home / "bin" / name
        program.write_text('#!/bin/sh\ntouch "$(dirname "$0")/invoked"\nexit 1\n')
        program.chmod(0o700)
    claude = home / ".claude.json"
    codex = home / ".codex/config.toml"
    apple = {"command": "xcrun", "args": ["mcpbridge"], "env": {"KEEP": "yes"}}
    claude.write_text(json.dumps({"mcpServers": {"apple-tools": apple}}))
    run(home, [("Switch from Apple", b" \r"), *defaults, *apply])
    updated = dict(apple, command=entry, args=["serve"])
    assert json.loads(claude.read_text()) == {"mcpServers": {"apple-tools": updated}}
    assert not codex.exists() and not (home / "bin/invoked").exists()
    assert not marker.exists() and not (home / "Library/LaunchAgents").exists()
    claude.unlink()
    for name in ("claude", "codex"):
        (home / "bin" / name).unlink()
    print("Setup migrated only the selected agent and preserved its server name and settings.")

    for client in ("claude", "codex"):
        tool = shutil.which(client)
        if not tool:
            continue
        # Bundled CLIs need their signed Info.plist and resources to launch on macOS.
        local = home / "bin" / client
        executable = Path(tool).resolve()
        bundle = next((parent for parent in executable.parents if parent.suffix == ".app"), None)
        if bundle and executable.parent == bundle / "Contents/MacOS":
            copy = home / ".local" / bundle.name
            shutil.copytree(bundle, copy, symlinks=True)
            local.symlink_to(copy / executable.relative_to(bundle))
        else:
            shutil.copy2(executable, local)
        settings = codex if client == "codex" else claude
        choose = [("Add Xcode connection", b" \r"), *defaults]
        run(home, [*choose, ("Enter Apply", b"q")])
        assert not settings.exists()
        run(home, [*choose, *apply])
        saved = settings.read_bytes()
        if client == "claude":
            server = json.loads(saved)["mcpServers"]["xcode"]
            assert server["command"] == entry and server["args"] == ["serve"]
        else:
            assert b"serve" in saved and entry.encode() in saved
        run(home, [("Already using XCTower", b"\r"), *defaults, ("No changes", b"\r")])
        assert settings.read_bytes() == saved
        settings.write_text("[mcp_servers.xcode]\ncommand='other'\n" if client == "codex"
                            else '{"mcpServers":{"xcode":{"command":"other"}}}')
        conflict = settings.read_bytes()
        run(home, [("occupied name", b"q")])
        assert settings.read_bytes() == conflict
        settings.unlink()
        local.unlink()
        print(client, "wizard cancellation, install, repeated setup and conflict passed.")
