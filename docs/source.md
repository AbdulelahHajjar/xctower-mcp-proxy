# 🛠️ Build from source

Check the [requirements](../README.md#requirements), then install for your account.

```sh
git clone https://github.com/AbdulelahHajjar/xctower-mcp-proxy.git
cd xctower-mcp-proxy
swift setup.swift
~/bin/xctower setup
```

A fresh install uses ad hoc signing, manual approval and parallel sessions.
You can start without a certificate or Accessibility access.
Use `~/bin/xctower` wherever these guides say `xctower` if that directory is outside your `PATH`.

Run `~/bin/xctower doctor` to [check prerequisites and settings](troubleshooting.md). Open a project and
[confirm the connection in your agent](clients.md#review-the-changes).

## Installer options

Run `swift setup.swift` from the checkout. You can combine options or add them later.

| Option | Effect |
| --- | --- |
| `--self-sign` | Reuse a local signing identity across source builds. |
| `--lease` / `--no-lease` | Enable or disable [Serialize](serialize.md). |
| `--auto-approve` / `--no-auto-approve` | Attach or remove the [approval helper](xcode-trust.md). |

**Before enabling Auto Approve**, review its [Accessibility access](xcode-trust.md).
Every client using a trusted executable shares approval. This example enables all three options.

```sh
swift setup.swift --self-sign --auto-approve --lease
```

Grant the helper Accessibility access, then run `~/bin/xctower approver-status`.

## Update

Finish active work and release any lease. Update from the checkout.

```sh
git pull --ff-only
swift setup.swift
```

Setup remembers signing, approval and lease preferences. A CLI-only update leaves a matching
helper running. If setup reports a new helper, review the changes and run
`swift setup.swift --auto-approve` in a terminal. Confirm any extra trusted paths.
Reconnect clients and use their new server PIDs.

Disabling approval removes its LaunchAgent and keeps the trust list. Revoke Accessibility
separately in System Settings.

## Local development signing

`swift setup.swift --self-sign` gives the CLI a stable local identity without an Apple account
or paid membership. The helper has its own identity and needs Accessibility access.

**Build only source you trust.** New builds can inherit earlier permissions. Local signing
leaves system trust settings unchanged and grants no permissions by itself.

1. On first use, setup creates **XCTower Local Development** in your login keychain.
   It imports a non-exportable private key and saves only the certificate fingerprint in
   `~/.xctower/signing-identity`.
2. Setup authorizes `codesign` to use the key. Other programs running as you can invoke it.
   Check the tool and key name in any Keychain prompt. **Allow** covers this use.
   **Always Allow** permits reuse.
3. Later installs verify the signature against the saved identity. A signing failure leaves
   the existing CLI in place. Retry setup if you canceled the prompt.

Homebrew users can [attach the helper](xcode-trust.md) without a checkout. Attachment uses
the same signing preference and leaves Homebrew’s CLI unchanged.

<details>
<summary>Choose a certificate or recover a missing identity</summary>

Check the login keychain first. Setup won’t silently replace a missing identity or select
one by name. A local certificate may show `CSSMERR_TP_NOT_TRUSTED`. Leave its trust settings
alone. Setup checks that exact certificate directly.

For an existing self-signed identity, run `security find-identity -p codesigning`. Verify
ownership. The following replaces your signing preference. Substitute the 40-character
SHA-1 fingerprint. The `local:` prefix requires the same certificate as signer and root.

```sh
mkdir -p ~/.xctower
printf 'local:%s\n' 'YOUR_CERTIFICATE_FINGERPRINT' > ~/.xctower/signing-identity
swift setup.swift
```

- **Apple Development** · Use `security find-identity -v -p codesigning`. Check the team.
  Save only the fingerprint, omitting `local:`. Run setup without `--self-sign`.
- **Ad hoc** · Detach the helper first. Remove `~/.xctower/signing-identity` and rerun
  `swift setup.swift`. The key stays in Keychain. Use the steps above to select it again.

</details>

Keep locally signed builds on your Mac. [Distribution](reliability.md#distribution) needs separate
verification.

[Back to XCTower](../README.md)
