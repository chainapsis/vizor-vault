# Mobile QR transport

Use the canonical [protocol schemas and limits](../crates/vault-protocol/PROTOCOL.md).
Camera input, reassembly and response conversion stay native; Dart receives
bounded progress/review/status and typed QR matrices. QR is the only product
transport. Apply the [evidence policy](SECURITY.md#threat-model-and-evidence).

## Accepted request intake

- Signing admits `vv-round-request`, and `vv-pq-request` and `vv-pq-keys-request`
  with the
  [post-quantum setting](SECURITY.md#experimental-post-quantum-transparent-signing) on.
  All use one owner and the rules below. Refuse flat `vv-sign-request`,
  `vv-batch-request`, linked-TEX and transparent-operation envelopes before
  adoption/review/protected retrieval. TEX dependencies inside rounds remain
  supported under their local policy.
- Round children retain exact request, account, network, policy and review
  bindings. A QR cannot select the native network or change the local account.
- The bounded JSON bridge accepts only `reset`; it cannot replace a live round
  owner or invalidate selected viewing identity. Use closed native APIs for
  round/address/unified admission and exact cancellation.
- Permission precedes scan admission. Keep keyless exclusion through the OS
  permission callback and active-app return; actual background cancels the
  intent and never automatically restarts capture. On iOS, first-use permission
  requires both callback and observed inactive-to-active return, in either order;
  already-authorized access completes immediately.

## Native scan presentation handoff

- Bind camera, callback and presentation tickets to the exact operation,
  selected handle, storage/viewing generation and native epoch. Close frame
  admission immediately on stop and use single-flight/backpressure.
- Actual capture CLOSED, removal of live input, rendered-hidden adoption and
  selection delivery ACK precede route commit. Android observes CLOSED after
  OPEN; iOS completes the serial `stopRunning` callback. Starting capture must
  finish before asynchronous shutdown can finish; sensor latency is unmeasured.
- Revocation/cancellation and hidden-frame ACK are separate calls. Reject an
  early ACK while presentation is active; terminal ACK joins worker cleanup and
  keeps replacement blocked until the exact barrier settles.
- A neutral-to-selected handoff may retain one bounded native-only inert image
  of the already-visible preview. It is not hidden and grants no input or key
  authority. Apply allocation bounds before copies, including temporary images.
- Bind that image lease once to the same logical operation and exact selected
  owner. A matching selected native first-presented frame retires it for
  multipart capture. Ready review/address content starts no camera and reports
  `acknowledgeScanPresentation` only after delivery ACK and route commit.
  Native drains/removes the image before confirming absence; actions remain
  disabled until that confirmation.
- Selection progress comes from native adoption counters, never prefix
  recognition. Validate bounds and preserve counters across selection.
- Privacy/capture, exit, cancellation, expiry, background, replacement and lost
  reply cleanup remove pixels and join pending image/video work before terminal
  hidden ACK or root release. Stale callbacks cannot affect a successor. The
  finite camera-start budget never renews the QR lifetime.
- Images, textures and raw fragments never enter Dart, storage, diagnostics or
  accessibility. Only the deliberately verified full-address result crosses
  into Dart for address presentation.

Use one shared incoming native-channel handler with purpose/id subscribers;
service construction cannot replace another consumer's handler, and stale
revocation cannot hide a successor.

## QR presentation lifetime

**Close QR screens automatically** is native-authoritative, app-wide, OFF by
default and independent of vault/network/hidden context. It survives ordinary
wallet removal. OFF captures Untimed; ON captures the original monotonic 120s
scan/address/account-reveal or signing-round deadline. Untimed has no countdown;
timed review/response countdown appears only in the last minute.

Changes affect new logical exchanges only. Retained responses and dependent
continuations keep their captured policy/deadline. Redisplay, retries, privacy
cover and frames cannot renew it or revive an expired owner. Done, Cancel, Back,
background, replacement and process death retire the exact request/round through
cleanup and hidden-frame barriers before another private operation. Home offers
no completion notice or response redisplay. Untimed still owns the open flow.
Intermediate-response redisplay after expiry remains deferred; do not add a
separate display timer or revive authority when confirming abandonment.

For a retained final response, replay or distinct round-zero replacement may
start only while the request screen owns the flow. Native captures both the
original lifetime and fresh scan-admission lifetime. Temporary final-candidate
intake uses their union: Untimed if either is Untimed, otherwise the later
original deadline. Only native sets this role (`frame_state=4`, local
`stagedFinalCandidate:true`). Complete classification selects the original
replay lifetime or fresh replacement lifetime before ready/hidden publication;
the union never reaches review, response or protected action. Local outcomes are
1 ordinary/successor, 2 replay and 3 replaced. Expiry of one candidate cannot
expire the other, rollback/replay cannot revive a predecessor, and an old
Untimed response cannot extend a fresh Timed request. Nonfinal successor intake
uses only its predecessor's lifetime.

Local replies encode exactly `lifetime:{kind:"untimed"}` or
`lifetime:{kind:"timed",remainingMs:<positive bounded integer>}`. C/JNI tags
are 1 timed and 2 untimed; zero padding with tag 2 is not expiry. Reassemblers
use actual monotonic elapsed time from one epoch and reject regression in both
`new()` (Timed) and explicit `new_untimed()` modes. Transaction expiry and all
fragment, attempt, allocation and action caps remain independent.

Preference ON/OFF commits use exact native write/readback without authentication
or custody read. Failure displays authoritative native state; retry reads it.
The backup-excluded canonical ON record has verified absence = OFF. Invalid or
unreadable storage means conservative ON plus presentation retry, not custody
corruption. OFF commits at exact removal. Postcommit directory-sync failure is
committed with uncertain durability, not unchanged; ON recovery after power loss
is allowed. Do not add rollback or a journal; follow the
[current-contract policy](SECURITY.md#current-contract).

Protected read/authentication/signing actions keep a finite 120s cap, tightened
by a timed parent. Setup, recovery/passphrase input and cleanup budgets follow
the [security contract](SECURITY.md#optional-qr-auto-close-boundary). Review and
QR display retain no seed or spending key.

Request scanning, response QR and account QR keep the screen awake for their
visible presentation ownership, independently of user input or elapsed idle
time. Scan adoption transfers that grant only to a still-scanning request;
rendered-hidden review handoff releases it. Dismissal, Lock and background
release the exact presentation grants. This does not renew the captured QR
auto-close lifetime or the protected approval-to-signing action deadline.

## Plain receive-address scan

Bind the native preview purpose separately from UR accumulation. Recognition
examines at most 4,096 printable ASCII bytes; freeze only an exact canonical
address of at most 512 bytes. Admit no URI interpretation, whitespace/case
repair, receiver selection or network switching. Oversized valid UAs remain
inline guidance; malformed input retrieves no key.

Freeze natively, release the source frame and await capture stop before the
version/id-only viewing verification. No credential/protected read is needed.
Check scoped Orchard/Sapling and bounded external/internal P2PKH/TEX membership
independently. P2SH, Sprout and unknown receivers remain unsupported, bounded
transparent misses are inconclusive, and whole-address ownership requires every
present receiver category to be supported and owned. Peer identity is unproven.

The captured lifetime spans scan, verification, derivation and presentation.
Exact Rust cancellation/worker drain precedes result delivery. Revoke,
rendered-hidden frame and matching native ACK precede another private action or
Home inventory refresh. Stale cancellation or results preserve a successor.

## Bounds

The [protocol encoding limits](../crates/vault-protocol/PROTOCOL.md#encoding-and-limits)
and `vault-protocol/src/lib.rs` constants are authoritative. These are software
caps, not measured device capacity; do not raise them from fixture success.

| Limit | Round request | Account / other protocol families |
| --- | ---: | ---: |
| UR text per fragment | 4,096 bytes | 4,096 bytes |
| Source parts | 180 | 128 |
| Sequence number | 1,024 | 1,024 |
| Accepted unique fragments | 512 | 256 |
| Ingest attempts, including duplicates | 2,048 | 512 |
| Cumulative UR text | 2 MiB | 512 KiB |
| Envelope / signer PCZT | 70 KiB / 64 KiB aggregate | 70 KiB / 64 KiB where applicable |
| QR lifetime | Untimed; original 120s if auto-close ON | Untimed; original 120s if auto-close ON |

Native scan results and one-member review are capped at 128 KiB; round review
at 256 KiB. Reject oversized/non-ASCII input before Rust parsing and enforce
allocation/nesting/action/metadata caps before allocation. No compression,
alternate transport, protocol downgrade or blind signing.

### Intake and byte-boundary fixtures

Regenerate from current code, then run the owned-device verifiers:

- `vault-test-host intake-budget-fixtures <fresh-directory>`: alternating
  primary carriers isolate attempt/cumulative limits; an unmodified fountain
  carrier isolates the unique limit. A 4,097-byte synthetic input exercises the
  pre-parser length boundary. Read current counts from the generated manifest;
  require exact producer review and fresh cancellation/recovery after refusal.
- `vault-test-host byte-boundary-fixtures <fresh-directory>`: valid 65,536-byte
  signer PCZT, 65,537-byte refusal, 71,680-byte raw-envelope semantic refusal
  and max+1 resource refusal. Keep malformed framing/trailing CBOR separate.
- Entry points: `scripts/verify-{android,ios}-intake-budgets.py` and
  `scripts/verify-{android,ios}-byte-boundaries.py`. These inject decoded input
  with synthetic custody; they do not measure sensors or maximum producer size.

### Core-request resource measurement contract

Budget the canonical request that crosses QR, not the proved PCZT retained by
Vizor. Derive source-part count from actual canonical bytes and chosen fragment
size; under the 180-source-part round limit, 200-byte fragments permit at most
36,000 bytes before other caps. Parser text bounds do not prove renderability.

Preflight every primary frame and bounded fountain sequence at error correction
M before ownership transfer; emit iteratively. A measured scan profile must fit
at least one complete display cycle plus camera-start grace. Keep review and
protected-signing phase windows distinct from scan and transaction expiry.
`resource_policy.rs` exports pure calculations; mobile still uses compiled
phase limits rather than a measured cycle-derived scan window. Independent
batch item/aggregate policy is separate from transport capacity.

Resource rejection uses non-secret `resource_limit` for byte/source/fragment/
sequence/unique/attempt/cumulative and preflight resource caps. Malformed or
inconsistent framing remains malformed. Retire the matched scan before a fresh
request; never expose payload/raw parser errors. Signing/response failures keep
their separate possible-handoff meaning.

## Platform adapters and privacy

Android uses QR-only CameraX latest-frame analysis and zxing-cpp. Close every
accepted `ImageProxy` and release owned resources on stop/disposal. iOS uses
AVFoundation metadata output with explicit permission and lifecycle tickets.
Retain existing secure-screen/overlay, background cover and backup controls;
iOS screenshot detection is after capture and has no general INTERNET switch.
Inspect final platform artifacts under the [security baseline](SECURITY.md#offline-app-and-offline-device).

The native camera channel returns bounded typed progress/results; stopping or
disposing a view releases capture/callbacks but does not cancel a completed
review. The native session/controller lifecycle owns discard. Include no
telemetry, downloaded decoder/model or remote diagnostics.

## Account QR display

Explicit acknowledgement reveals the selected account-0 viewing export as
`vv-account`; it grants no signing authority. Native prepares and validates
matrices before publication. The local receipt includes `protocolVersion:2`,
network/account index, nullable `walletStartHeight`, primary/coarser frames and
square row-major binary modules. Keep viewing data out of diagnostics.

| Limit | Cap |
| --- | ---: |
| Canonical account CBOR | 2 KiB |
| Density cycle frames | 2, 4, 8 |
| QR side / typed presentation | 117 modules / 96 KiB |

Use Orchard + Sapling + P2PKH UFVK, EC M, black square modules, white background
and four-module quiet zone. No proof-generation key is in account disclosure;
receive generation stays Orchard-only. New disclosure starts at original density;
**Scan not working?** begins the coarser cycle at frame 1 within the same lease.
Playback is 500 ms with pause/play and next controls. Expiry, privacy, hidden ACK
and owned-buffer cleanup apply at every density. Hiding cannot revoke a copy.
Clear owned mutable module buffers without writing borrowed read-only engine
views or promising erasure of codec copies and garbage-collected strings.

Wallet-start key 22 is non-authority Mainnet information, omitted for restored
unknown, Testnet and hidden contexts. Resolve it once from the exact selected
identity/network/activation generation without a new protected read. Local
`walletStartHeight` comes from the decoded native receipt; Dart never infers it
from UFVK/CBOR. See the [account schema](../crates/vault-protocol/PROTOCOL.md#vv-account).

## Native signed-response QR conversion

Convert only the canonical response of the current completed round lease.
Verify retained response hash, approved bindings and original lifetime, reserve
one conversion and recheck owner after generation. Dart cannot supply arbitrary
response bytes; raw CBOR stays native. EC M, square binary modules and explicit
white quiet zone are mandatory.

Round responses are lazy metadata plus one regenerated indexed frame: at most
32 frames with 400-byte fragment data, or 600-byte for a post-quantum response, and
117-module sides. Protocol policy
caps the round at 40 members, 96 aggregate signatures, 64 signatures per child
and 64 KiB aggregate signer PCZT. The envelope/review caps remain 70/256 KiB.
Actual encoder frame count is authoritative; not every maximum-member shape fits.

Before review, project exact canonical byte count and `UrFragmentEncoder` frame
count. Finish encodes real signatures, requires those two counts to match,
generates real frames serially and rejects any side above 117. Projected maximum
side is informational and may differ from real maximum side. Metadata has no
frame list. No eager flat/batch/linked response is a product fallback.

Flutter strictly parses native matrices for the immutable response. Deliberate
scan acknowledgement/discard clears modules before exact revoke, rendered-hidden
frame and matching ACK; only successful cleanup permits another request.

## Verification and remaining acceptance

```bash
bash scripts/verify.sh host
bash scripts/verify.sh android
bash scripts/verify.sh ios
VAULT_IOS_TEST_DESTINATION='platform=iOS Simulator,id=<UDID>' bash scripts/verify.sh ios-tests
VAULT_SIGNING_UI_CONFIG=<run-config.json> VAULT_SIGNING_UI_RECEIPTS=<new-directory> bash scripts/verify.sh signing-ui
```

Follow the [gate rules](../AGENTS.md#verification): compile every required native
target first and preserve the first runtime failure. Signing UI must decode
actual response captures and verify signatures against original public PCZTs.
Classify decoded-input/synthetic-custody results under the
[evidence policy](SECURITY.md#threat-model-and-evidence); name which layer was
actually exercised.

The `vault-test-host` `qr_scan_replay` example models decoded capture timing,
loss, deduplication and single-flight admission. Exact reassembly is not signing
admission or measured optical performance; its scenario format belongs in code.
