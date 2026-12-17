# Mobile QR transport

Use the canonical [protocol schemas and limits](../crates/vault-protocol/PROTOCOL.md).
Camera input, reassembly and response conversion stay native; Dart receives
bounded progress/review/status and typed QR matrices. QR is the only product
transport. Apply the [evidence policy](SECURITY.md#threat-model-and-evidence).

## Accepted request intake

- Signing admits `vv-round-request`, and `vv-pq-request` on
  [both networks](SECURITY.md#experimental-post-quantum-transparent-signing).
  Both use one owner and the rules below. Refuse flat `vv-sign-request`,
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

Flutter's [ScanHandoffOwner](../app/lib/features/scanning/state/scan_handoff_owner.dart)
assembles prepared request/address selections and sequences scan close effects.
AppController retains admission, the same private-operation lease, lifecycle
classification and route publication. UnifiedScanController retains native
delivery and reconciliation; the selected child retains cleanup
and rendered-content confirmation. This Dart separation changes no native
capture or hidden-frame acknowledgement boundary below.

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
  finite camera-start budget cannot replace or revive the presentation owner.
- Images, textures and raw fragments never enter Dart, storage, diagnostics or
  accessibility. Only the deliberately verified full-address result crosses
  into Dart for address presentation.

Use one shared incoming native-channel handler with purpose/id subscribers;
service construction cannot replace another consumer's handler, and stale
revocation cannot hide a successor.

Rust request refusals use a numeric `nativeStatus` in local error results and
the fixed `vault_native_status` method-error code with closed numeric details.
Dart derives its status enum and refusal names from Rust's explicit discriminants.
Native code retains status-dependent custody, rollback and cleanup decisions;
local OS and permission failures retain their own codes. Review checks that gate
native replacement adoption also remain native: downstream Dart rejection occurs
too late to preserve an already replaced owner or erased predecessor response.

## QR presentation lifetime

QR screens stay open until their completion or exit action, Lock, replacement
or process death retires their exact owner. Actual background retires them
except for [eligible signing displays](SECURITY.md#auto-lock-and-background-privacy). Elapsed display time does not close
an exchange. Review and QR display retain no seed or spending key.

Retained responses and replay preserve exact request, round and account
bindings. Redisplaying a retained response reopens the same signed response
without approval or signing. Every other scanned request is independent and
needs its own review and approval. Complete final-candidate classification
selects the original replay or fresh replacement owner before ready/hidden
publication. A signed response's preparing placeholder and its player share one
playback profile: up to 219 frames at 167 ms each.
The temporary intake role never reaches review, response or protected action.
No closed or retired owner can be revived by redisplay, retry, privacy
cover or frame activity. Cleanup and hidden-frame barriers settle before another
private operation. Home offers no completion notice or response redisplay.

Local replies carry the exact owner and binding descriptors without a QR
lifetime tag or remaining-time field. Reassemblers use monotonic elapsed time
from one epoch and reject clock regression without imposing a presentation
deadline. Transaction expiry and all fragment, attempt, allocation and action
caps remain independent.

Protected read/authentication/signing actions keep a finite 120s cap. Setup,
recovery/passphrase input and cleanup budgets follow the
[security contract](SECURITY.md#qr-presentation-and-protected-actions).

Request scanning, response QR and account QR keep the screen awake for their
visible presentation ownership, independently of user input or elapsed idle
time. Scan adoption transfers that grant only to a still-scanning request;
rendered-hidden review handoff releases it. Dismissal, Lock and background
release the exact presentation grants. Any inactivity revokes them;
[transient inactivity](SECURITY.md#transient-inactivity) reacquires them on
return only for retained live work. This does not renew the protected approval-to-signing action deadline.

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

The exact scan owner binds verification, derivation and presentation.
Exact Rust cancellation/worker drain precedes result delivery. Revoke,
rendered-hidden frame and matching native ACK precede another private action or
Home inventory refresh. Stale cancellation or results preserve a successor.

## Bounds

The [protocol encoding limits](../crates/vault-protocol/PROTOCOL.md#encoding-and-limits)
and `vault-protocol/src/lib.rs` constants are authoritative. These are software
caps, not measured device capacity; do not raise them from fixture success.
The ordinary member and signature caps equal the largest counts measured on
devices, and every ordinary response bound is derived from them.

| Limit | Ordinary and PQ signing, both directions | Account transport |
| --- | ---: | ---: |
| UR text per fragment | 4,096 bytes | 4,096 bytes |
| Source parts | 256 | 128 |
| Sequence number | 1,024 | 1,024 |
| Accepted unique fragments | 512 | 256 |
| Ingest attempts, including duplicates | 1,024 | 512 |
| Cumulative UR text | 1.5 MiB | 512 KiB |
| Envelope | 128 KiB; an ordinary response 57,570 bytes | 70 KiB |

Within these envelopes, ordinary rounds allow 64 KiB per signer PCZT and
130,843 bytes across all signer PCZTs. A PQ PCZT is at most 8 KiB. The
account body is at most 2 KiB. QR displays retire on owner exit or revocation.

Native scan results and one-member review are capped at 128 KiB; round review
at 256 KiB. Reject oversized/non-ASCII input before Rust parsing. A bounded
non-ASCII frame ends a signing scan; the unified scan shows unsupported-QR
guidance and the receive-address scan skips the frame, and both keep
scanning. Enforce allocation/nesting/action/metadata caps before allocation.
No compression, alternate transport, protocol downgrade or blind signing.

### Intake and byte-boundary fixtures

Regenerate from current code, then run the owned-device verifiers:

- `vault-test-host intake-budget-fixtures <fresh-directory>`: alternating
  primary carriers isolate attempt/cumulative limits; an unmodified fountain
  carrier isolates the unique limit. A 4,097-byte synthetic input exercises the
  pre-parser length boundary. Read current counts from the generated manifest;
  require exact producer review and fresh cancellation/recovery after refusal.
- `vault-test-host byte-boundary-fixtures <fresh-directory>`: valid 65,536-byte
  signer PCZT, 65,537-byte refusal, 131,072-byte raw-envelope semantic refusal
  and max+1 resource refusal. Keep malformed framing/trailing CBOR separate.
- Entry points: `scripts/verify-{android,ios}-intake-budgets.py` and
  `scripts/verify-{android,ios}-byte-boundaries.py`. These inject decoded input
  with synthetic custody; they do not measure sensors or maximum producer size.

### Core-request resource measurement contract

Budget the canonical request that crosses QR, not the proved PCZT retained by
Vizor. Derive source-part count from actual canonical bytes and chosen fragment
size. As a calculation example, under the 256-source-part round limit,
200-byte fragments permit at most 51,200 bytes before other caps; this is not
a Wallet send profile. Parser text bounds do not prove renderability.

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

### Wallet request send profiles

For a post-quantum payment, the online Wallet chooses MobileWide when the
available QR square including the quiet zone is at least 320 logical pixels.
Smaller screens and ordinary mobile requests use Mobile. Desktop always uses
Desktop. Freeze the profile for the signing session.

| Request family | Mobile | Desktop / MobileWide | Source-part cap |
| --- | ---: | ---: | ---: |
| Ordinary round | 300 B | 600 B | 256 |
| Post-quantum | 300 B | 600 B | 256 |

Every signing request must fit both the encoded byte and source-part caps.
Mobile admits 76,800 bytes. MobileWide and Desktop admit 131,072 bytes.
A payment spends at most 16 post-quantum coins. A larger payment needs a new
proposal and review. The response always uses 600-byte primary fragments.

The envelope and family-specific inner limits still apply; the profile is not
permission to fill every source part or an optical capacity measurement.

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
matrices before publication. The local receipt includes `protocolVersion:1`,
network/account index, primary/coarser frames and square row-major binary
modules, and `quantumStorage:true` only when the QR carries
[Quantum-Safe keys](../crates/vault-protocol/PROTOCOL.md#quantum-safe-keys).
Keep viewing data out of diagnostics.

| Limit | Cap |
| --- | ---: |
| Canonical account CBOR | 2 KiB |
| Generated density cycle frames | 2, 4, 8 |
| QR side / typed presentation | 117 modules / 96 KiB |

Use Orchard + Sapling + P2PKH UFVK, EC M, black square modules, white background
and four-module quiet zone. Account disclosure includes no proof-generation
key. On both networks, base and hidden accounts offer the Quantum-Safe keys
variant under fresh purpose-6 authorization and the plain variant under its
existing verification-only authorization.
Ordinary receive addresses use only Orchard. The Quantum-Safe address
is prepared with its viewing identity and shown as soon as Quantum-Safe is
selected on My address, with no second tap, fresh authentication or protected
retrieval. Its export kind 3 renders
only the selected paired address, with the same private publication and cleanup
rules; the cache contains no QR. See the
[viewing lifetime](SECURITY.md#one-custody-record-and-derived-networks).
Native generates and validates all three cycles. New disclosure starts at
2 frames; **Scan not working?** selects the 4-frame cycle at frame 1 within
the same lease. Flutter offers that change once. The generated 8-frame cycle
is not selectable in the current screen.
Playback is 500 ms with pause/play and next controls. Privacy, hidden ACK
and owned-buffer cleanup apply at every density. Hiding cannot revoke a copy.
Clear owned mutable module buffers without writing borrowed read-only engine
views or promising erasure of codec copies and garbage-collected strings.

See the [account schema](../crates/vault-protocol/PROTOCOL.md#vv-account).

## Native signed-response QR conversion

Convert only the canonical response of the current completed round lease.
Verify retained response hash, approved bindings and the current owner, reserve
one conversion and recheck owner after generation. Dart cannot supply arbitrary
response bytes; raw CBOR stays native. EC M, square binary modules and explicit
white quiet zone are mandatory. Like the account QR, the UR is drawn in uppercase.

Round responses are lazy metadata plus one regenerated indexed frame, with
600-byte fragment data and 117-module sides. An ordinary round's response is at
most 57,570 bytes (96 primary frames). A post-quantum response is at most
131,072 bytes (219 primary frames). Rust applies each family's limit before
review. Kotlin, Swift and Dart bound shared metadata at 219 frames and classified
reviews at their family's limit. Kotlin and Swift show only the
response whose geometry was reviewed. A 16-input payment produces 209 primary
frames and no coarser cycle. A 200-byte cycle fits through 25,600 bytes and
a 100-byte cycle through 12,800 bytes.

A round allows up to 64 members and 817 aggregate signatures, with at most
64 signatures per child. These equal the largest counts measured on devices:
64 members, and 817 signatures in a 96-frame response. The 57,570-byte response
limit is the widest response those counts admit: two-byte action indices below
64, the most two-byte signature counts and both Sapling proof keys. Wallet
should pack the fewest requests that fit the encoded request, projected
response, review and action budgets. The actual encoder frame count is
authoritative.

Before review, project exact canonical byte count and `UrFragmentEncoder` frame
count. Finish encodes real signatures, requires those two counts to match,
generates real frames serially and rejects any side above 117. Projected maximum
side is informational and may differ from real maximum side. Response metadata
is at most 4 KiB of JSON and has no frame list. No eager flat/batch/linked
response is a product fallback.

The Rust SDK exposes `vault_protocol::signing_limits`. Wallet plans use
`MAX_PLAN_ORIGINALS` across requests and `MEMBERS` within one request.
`ACCOUNTED_REVIEW_BYTES` covers the reservation, while `REVIEW_JSON_BYTES`
bounds serialization. The SDK generates the [response limits](../fixtures/mobile/response-limits.json)
and the Kotlin, Swift and Dart constants compiled into the app and test targets.
The same [Rust generator](../crates/vault-mobile/src/display/limits_tests.rs)
maps the emitted review purposes to these constants. Payment and voting
delegation use ordinary limits. PQ transparent uses PQ limits. Unknown
purposes fail closed. Unclassified response metadata keeps its structural ceilings.
The ABI and signing UI scripts read the same fixture. After a limit changes, run
`VAULT_WRITE_RESPONSE_LIMITS_FIXTURE=1 cargo test -p vault-mobile response_limits_fixture_matches_rust`
to regenerate all four files. The test fails on drift without the flag.

Frame slots run through the primary cycle of N frames, the coarser cycles, and
then a repair tail that continues the primary playback; frame count stays N.
For N = 1 there is no tail. Otherwise the tail consists of complete groups of
m = max(2, round(N / 7)) slots. Each group repeats the next primary frame in
cycle order, starting with frame 1, then shows m − 1 repair frames. Repair frames
are taken from sequences N+1 to 1024 that mix 3 to 5 primary frames, each time
the one whose primary frames the repair frames before it mixed least per
primary frame (lowest sequence on a tie), then the rest in sequence order.
The order depends only on N and the payload CRC32, using upstream's fragment
choice. Subtract all density cycles from 512 unique fragments. Use at most
the remaining unique fragments and 1024 − N repairs. Fit complete groups
including repeats in 512 total slots across all cycles so that two passes
fit the attempt budget. Restart playback after the last group.
The `repairFrameCount` includes primary repeats. For example, the 40- and
120-frame cycles leave 352 slots. With m = 6, 58 complete groups use 290
repairs and 58 repeats for 348 slots. Finish also renders the
widest tail frame, the one with the largest sequence number, into the maximum
side. **Scan not working?** cycles stay pure. Rust sends the schedule in the
response metadata, as `coarserFrameCounts` and `repairFrameCount`, and Kotlin,
Swift and Dart look slots up in it instead of deriving it. They admit up to
two coarser cycles, each longer than the one before and at most 128 frames.
When both cycles are present, the first has at most 64 frames. The repair tail
has at most two slots per fragment left in the receiver's budget. The side of
a tail frame is bounded by the primary maximum.

Generation and selection are separate: Flutter's response player allows one
change from primary playback to the first generated coarser cycle. A second
coarser cycle, when generated, is not selectable; it still reserves unique
fragments in the repair budget. For a 7,890-byte post-quantum response, Rust
generates 14/40/79 frames and Flutter selects 14 then 40. At 23,524 bytes the
cycles are 40/118, with no 100-byte cycle. The primary player goes directly
from its primary frames to the repair tail; coarser slots are selected only
through the density action, not inserted into primary playback.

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
