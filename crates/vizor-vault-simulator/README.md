# Vault simulator

## Desktop window

Run a standalone macOS app with the Vault home, keypad, transaction review,
approval slider and animated response QR. It uses a fresh, **public Testnet
fixture**. Never enter a real PIN, recovery phrase or private wallet data.
Anyone can reproduce this account. Never fund it.

Build from the repository root on a Mac with Xcode, Python 3.11+, the pinned
Rust toolchain and FVM with the Flutter SDK in [app/.fvmrc](../../app/.fvmrc).
The desktop host runs directly on macOS. No phone, emulator, simulator
runtime, camera permission or desktop automation permission is required.

```sh
# Build and open a new device in the background. Click it to interact.
python3 scripts/vault-gui.py

# Build only, or reopen the self-contained local build later.
python3 scripts/vault-gui.py --build-only
open -g -n 'artifacts/vault-desktop/Vizor Vault Simulator.app'

# No window, foreground switch, screen recording or system mouse input.
python3 scripts/vault-gui.py --test
python3 scripts/vault-gui.py --test --screenshots
```

The app is ad hoc signed for local use on the build host's architecture.
The first build downloads dependencies if needed. The running GUI has no
network entitlement. Each launch creates a separate temporary device.

### Connect, review and sign

1. Enter **012345** on the keypad. This public fixture uses the simulator's
   base account. **My address** shows its shielded and post-quantum addresses.
2. Choose **Connect Vizor Wallet** and enter the test PIN again. In Vizor
   Wallet on Testnet, scan the two rotating account frames. Use **Scan not
   working?** for slower manual playback or a coarser QR. Choose **Done**.
3. Start **Scan request** with the key gesture on Home or press **⌘O**.
   Pick **Send payment** for a self-contained demo. Other examples cover
   Sapling, voting and a 16-input post-quantum payment. To scan your own
   public fixture, choose **Open request file**. Add more frames if asked.
4. Inspect the parsed request and its details. Close the review to reject it
   and return home. To approve, drag **Slide to sign** and enter the test
   PIN again. An incorrect PIN or cancelled credential ends the session.
5. Scan the response from the window in the originating Wallet, then choose
   **Done**. The bundled samples are for local verification. Only a matching
   request from the paired Wallet can complete that Wallet's pending round.
   Lock with **⌘L** on Home or **Lock test vault** in settings.

### Request files and E2E

Choose **one JSON file** up to 4 MiB, or up to **32 PNGs** with one binary
QR per image (up to 4096 × 4096, 16 MiB each and 64 MiB total per selection).
Use separate screenshots for successive frames of an animated request. No
live desktop capture, clipboard watcher or socket is involved.

JSON contains `{"frames":[[...],[...]]}` or the bare array of frames. Each
inner array holds 1–1,568 integer bytes (0–255) of a Vault Protobuf QR.
At most 512 observations are accepted per file. Only the frame bytes enter
the native scan. Additional JSON fields cannot supply review or approval.
Use **Open more frames** for the same request or **Cancel scan** to discard it.

To produce a matching set of synthetic request files, use a fresh output path.

```sh
cargo run --locked -p vizor-vault-test-host --bin package_signing_round_app_e2e -- artifacts/public-rounds
# In the picker, open artifacts/public-rounds/base-ordinary-ironwood/rounds/000-request-frames.json
```

`--test` exercises the real release Rust helper and the same Flutter pages
with virtual input. It decodes pixels from the offscreen QR, reassembles the
account and verifies the responses to all six examples against the original
requests, including all 142 primary frames and 16 signatures of the
post-quantum payment. Other checks cover cancellation, rejection, incorrect
PIN, multi-file input and PNG decoding. Hiding the window locks the vault.
The tests check the first frame on return for any stale addresses, review
or response QR. Losing focus clears unsubmitted PIN digits without requiring
the window to stay in front. The renderer lacks the Home 3D
padlock's Impeller backend. Use the app for the Metal rendering check.
`--screenshots` with `--test` saves only public fixture screens in a new
`artifacts/vault-desktop/screens-*` directory. All other test captures are
temporary. Treat even synthetic QR captures as local test data.

To independently read one saved payment response screen, use a synthetic
screenshot from the **Send payment** sample and a fresh output directory.

```sh
out=$(mktemp -d artifacts/response.XXXXXX)
swift scripts/decode-qr-screenshot.swift response.png "$out/decoded.json"
jq -c '.frames' "$out/decoded.json" > "$out/frames.json"
cargo run --locked -p vizor-vault-test-host --bin verify_signing_round_app_response -- base-ordinary-ironwood 0 "$out/frames.json"
```

### Isolation

The launcher stages a temporary macOS runner from the pinned Flutter app
and packages a sandboxed Rust child. The private pipes carry bounded QR
frames, review state and display matrices. PINs travel as mutable binary
input after a native credential prompt. The native review lease stays in
Rust. The build rejects the `test-authorization` feature. The desktop UI,
file picker, sample requests and automation stay outside the mobile app.
This fixture cannot establish device custody, camera reliability or physical
screen protection. The v2 CLI below remains a separate automation interface.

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
receiver_mask, unsupported_mask, orchard_state, sapling_state, transparent_state
and search_limit. Mainnet is 1 and Testnet is 2 in this result.

Only verdict 1 means owned receive. Preserve 2 change, 3 mixed ownership,
4 foreign, 5 inconclusive, 6 partial, 7 mixed mismatch, 8 unsupported,
9 wrong network and 10 unavailable network. Transparent and TEX searches are
bounded. Only the prepared PQ receive address gets the PQ ownership mask.
Malformed inputs can produce a terminal refusal.

Request account QR frames with `{"v":2,"seq":2,"op":"account_qr","density":0}`
after opening the account. The simulator replies with `account_ready`.
Use the next sequence number for each command. For `next`, optional `density`
selects the primary cycle (0) or a coarser cycle, and optional `slot`
selects a zero-based index within that cycle.

### Signing rounds

Send one frame per `feed` command. Its JSON field `frame` is an array of
integers from 0 to 255 and contains the exact Protobuf bytes read from the QR.
Each frame is at most 1,568 bytes. To test Reed-Solomon recovery, omit a
primary frame, reorder or duplicate others and continue with repair frames.
The progress event reports unique and expected shard counts. Use cancel to
end a partial scan. The reviewed event includes the original review_json string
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
