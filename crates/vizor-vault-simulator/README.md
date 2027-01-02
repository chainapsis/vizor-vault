# Vault simulator

## Desktop window

Run the Vault mobile UI in a portrait macOS window. It opens a disposable,
**public Testnet vault** with PIN **012345**. Anyone can reproduce this
account. Never fund it or enter a real PIN, recovery phrase or wallet data.

Use macOS 14 or later, Xcode, Python 3.11+, FVM with the Flutter version in
[app/.fvmrc](../../app/.fvmrc) and the pinned Rust toolchain. Run from the
repository root. The first build may download dependencies.

```sh
# Build and open a new device in the background. Click it to interact.
python3 scripts/vault-gui.py

# Build without opening a window. Launch the local app separately when ready.
python3 scripts/vault-gui.py --build-only
open -g -n 'artifacts/vault-desktop/Vizor Vault Simulator.app'
```

The local build is ad hoc signed for the host architecture. No mobile runtime
or desktop automation permission is needed. The content starts at 390 × 844
points and fits smaller displays. Each launch or lock makes a fresh device.

### Pair with Vizor Wallet and sign

1. Unlock with **012345**. On Home choose **My address** to see the shielded
   or post-quantum receive address. The gear opens Vault Settings.
2. In Vizor Wallet on **Testnet**, choose **Import account → Connect Vizor
   Vault**. In Vault choose **Connect Vizor Wallet**, select the account
   option, tap **Show QR** and enter the test PIN. Scan the rotating frames
   from Wallet. **Scan not working?** provides manual playback. Tap **Done**.
3. Display a signing request for this account in Wallet. In Vault tap
   **Scan request** and slide the key up. On the Mac, choose the Wallet
   window in the system picker. Keep the QR playing until review appears.
4. Check the parsed details, network, recipients, amount and fee. Close the
   review to reject it. To approve, use **Slide to sign** and enter the test
   PIN again. A refused PIN or cancelled credential retires the device.
5. Have the originating Wallet scan the response on the Vault display. Keep
   it visible until the current round is accepted. Tap **Done**. If Wallet
   requests another round, repeat the scan and review. To lock explicitly,
   choose **Settings → Lock Vizor Vault**.

### Camera inputs

Use **Camera** in the macOS menu bar before or during a scan. There are no
file pickers, example requests or developer controls in the mobile screens.

| Direction | How to scan |
| --- | --- |
| Wallet window → Vault | **Camera → Screen** is the default. The [system sharing picker](https://developer.apple.com/documentation/screencapturekit/sccontentsharingpicker) grants a single window. Choose the Wallet window displaying the QR. The simulator excludes itself and captures neither audio nor the cursor. |
| Phone → Vault | Choose **Camera → Webcam**. Allow camera access and hold the phone's animated QR in view. The simulator prefers the built-in camera and can use the default video device. |
| Vault → phone | Scan the account or response QR directly from the simulator window using Wallet on the phone. |
| Vault → Wallet on the same Mac | Wallet's desktop scanner uses a camera. Select a compatible virtual camera in Wallet that shows only the simulator window, or use an external camera pointed at that window. Vault's **Screen** setting controls its own input. It does not install a system camera or change Wallet. |

If macOS denies access, use **Open Settings** or **System Settings →
Privacy & Security**. Check **Camera** for webcam access or **Screen &
System Audio Recording** for restricted capture. Grant access only to the
local simulator and restart it if macOS asks. Cancel the picker to return
home. If a window has several QR codes, isolate the intended request.

The simulator keeps an optical exchange visible when switching between
Wallet and Vault. Hiding or minimizing the device ends the session.
Unsubmitted PIN digits do not survive losing focus. The fixture supports
one temporary base wallet. Its profile edits last only for that session.
Hardware-backed custody, biometrics, real recovery, and changing the
device's credential or network are outside this host.

### Offscreen checks

```sh
# No desktop window, screen or webcam capture, mouse control or focus change.
python3 scripts/vault-gui.py --test

# Also verify the native Metal renderer and retain public fixture images.
python3 scripts/vault-gui.py --test --screenshots

# Run both checks and build the interactive app without opening it.
python3 scripts/vault-gui.py --test --screenshots --build-only
```

`--test` decodes synthetic video frames with the same Vision byte-mode
reader as both live inputs. The Flutter test binding drives mobile controls
against the release Rust child. It exercises cancellation, denial, stale
frames, refusal, loss of focus, hiding and restoration. It reads QR pixels
back from the display, reassembles the account, and verifies six first-round
responses against their original requests, including all 142 primary frames
of a 16-signature post-quantum payment.

`--screenshots` adds a separate, background-only macOS test build. It drives
only Flutter-local events, exercises the camera menu, 3D home, key gesture
and native texture path, and decodes and verifies a freshly rendered
response. Public fixture images go in a new
`artifacts/vault-desktop/screens-*` directory. Keep them local. These checks do not
exercise physical optics, the OS sharing prompt or the actual camera.

### Isolation

The launcher builds a fresh macOS runner from the pinned app. The mobile
`ProductShell`, controller, credential route, review and QR players all
come from [`app/`](../../app). The Swift and Dart host lives in
[`simulator/`](../../simulator), with offscreen tests in
[`simulator/test/`](../../simulator/test). This crate contains the Rust
backend and CLI.

AVFoundation and ScreenCaptureKit deliver in-memory buffers to a native
preview texture and Vision. Only bounded QR bytes cross the camera channel.
Capture stops and drains before the hidden scan is acknowledged. Approval
requires a rendered review, its exact Rust binding and a fresh credential.

The sandboxed app has no network or user-selected-file entitlement. The
private, per-window Rust child uses anonymous pipes. It holds the native
session, review lease and response matrices. PINs travel as mutable binary
input after a native prompt. The build rejects `test-authorization`. Test
generators and synthetic capture are linked only into isolated tests.
The CLI below remains independent.

## CLI v2

Use public synthetic fixtures only. The host creates temporary custody storage.
It accepts no real seed or passcode. Keep addresses, review data and frames out
of logs. Run one process per device and restart after a terminal reply.

- `vault-sim stdio` reads one JSON object per line and writes one reply.
- `vault-sim serve --listen 127.0.0.1:0 --port-file <new-path>` writes the
  bound port. POST one JSON object to `/command` with the numeric Host and port,
  Content-Type application/json and Content-Length. Read the event even on HTTP 200.

Both transports require `v: 2` and consecutive `seq` numbers starting at 1.

```json
{"v":2,"seq":1,"op":"open","account":"base","pq_keys":false,"network":"mainnet"}
{"v":2,"seq":2,"op":"switch_network","network":"testnet"}
{"v":2,"seq":3,"op":"verify_address","payload":"<synthetic address>"}
{"v":2,"seq":4,"op":"close"}
```

Omitting network on open selects Testnet. Accounts are base, pass-a, pass-a-nfd
and pass-b. Switch only while idle and use the new ready.account_commitment
for subsequent requests. Mobile owns switch authorization and admission.

### One-time receive check

An idle verify_address runs a fresh address-only scan and retires the result
before replying. The address_verified event echoes the exact address and
returns the mobile ABI verdict, address_kind, active_network, detected_network,
receiver_mask, unsupported_mask, orchard_state, sapling_state, transparent_state,
search_limit and orchard_keys. Mainnet is 1 and Testnet is 2 in this result.
orchard_keys is 1 when the canonical UFVK key owns the Orchard receiver, 2 when
the switched key does, and 0 otherwise.

Only verdict 1 means owned receive. Preserve 2 change, 3 mixed ownership,
4 foreign, 5 inconclusive, 6 partial, 7 mixed mismatch, 8 unsupported,
9 wrong network and 10 unavailable network. Transparent and TEX searches are
bounded. Only the prepared PQ receive address gets the PQ ownership mask.
Malformed inputs can produce a terminal refusal.

Request account QR frames with `{"v":2,"seq":2,"op":"account_qr","density":0}`
after opening the account. The simulator replies with `account_ready`.
Use the next sequence number for each command. For `next`, set `render` to
`bytes`, `png` or `both`. Optional `density` overrides the current cycle
(0 for primary). Optional `slot` selects a zero-based index in that cycle.
Use `done` to retire the account display and return to idle.

### Signing rounds

Send one frame per `feed` command. Its JSON field `frame` is an array of
integers from 0 to 255 and contains the exact Protobuf bytes read from the QR.
Each frame is at most 1,568 bytes. To test Reed-Solomon recovery, omit a
primary frame, reorder or duplicate others and continue with repair frames.
The progress event reports unique and expected shard counts. `cancel`
retires the current state and ends the session, even during a partial scan.
The reviewed event includes the original review_json string
(parse it as JSON), purpose (payment or voting_delegation) and binding.
Use review to read it again, reject to return to idle, or approve with the
observed binding. Read response_ready.frame_count primary slots using next
with `render` set to `bytes`, `png` or `both`. The simulator reads the actual
mobile QR grid. It returns the decoded byte array in `frame`, the Base64
image in `png`, or both fields.
Use redisplay to restart the response or done to retire it and return to idle.

Terminal refused replies (exit 10) carry stage, code policy and the specific
status, including NetworkMismatch, BindingMismatch, UnsupportedRequest,
ResourceLimit and InvalidInput. Handle error separately for invalid control
commands, bad session state and simulator failures.
