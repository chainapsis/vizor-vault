# Mobile QR Transport

The vault signing route connects native request ownership, immutable review from the cold-entry viewing context, explicit approval, fresh protected signing and a transient response QR. Protected account reveal displays canonical account data derived from the local vault. Excluded Android/iOS app lanes exercise these product routes with public fixture custody, substituted authentication and injected decoded camera input; they do not establish sensor acquisition, real OS key-access enforcement or physical phone-to-phone usability. The product name is Vizor Vault; Vault is the internal name.

## Accepted request intake

The application admits only `vv-round-request` for signing. `vv-sign-request`
and `vv-batch-request` are retired outer intake kinds: both platforms refuse
these typed URs, in every ASCII letter case, with the existing
`unifiedScanUnsupported` guidance (`unsupported_qr`) before native
adoption, review, protected retrieval or signing. They have no alternate JSON,
legacy scan, shared-spend owner or C/JNI signing entry point in the app.

Round children still use `SigningRequest` and the existing binding, policy,
review and original-PCZT signature validators. Protocol encoders, frozen
historical material and its independent verifier remain; retaining those
formats does not admit a flat request into the application. Account exchange
and receive-address verification are unchanged.

The bounded JSON bridge now retains only the shared `reset` command. Reset
refuses to replace a live round owner and does not invalidate the selected
viewing identity. Request collection and exact cancellation use the closed
native round/address/unified APIs, not a JSON request owner.

## Native scan presentation handoff

One neutral-to-selected scan may retain one bounded, native-only inert image
of its already-visible preview. It is presentation state of the same logical
operation; it grants no camera, decoder or signing authority, and its pixels
are not described as hidden. Actual capture CLOSED, removal of the original
live input surface, rendered-hidden adoption and the existing selection
delivery acknowledgement before route commit remain required. Images, frames,
fragments and textures never enter Dart, persistent storage or diagnostics.

Native associates the image lease once with the exact selected owner, source
admission, storage/viewing generation and presentation epoch. Multipart capture
retires it only after the matching selected preview is actually presented.
Ready requests and address results start no additional camera. Their selected
widget reports its matching rendered content through the strict internal
`acknowledgeScanPresentation` lifecycle method, after the existing delivery ACK
and route commit. Native verifies the ready owner and removes/drains the image
before confirming absence; approval and content actions remain disabled until
that confirmation. This introduces no user action or QR acknowledgement.

Request selection replies include actual native adoption counters in
`progress:{uniqueFragments,expectedFragments}`; prefix recognition supplies no
progress. Flutter validates the bounded counters and preserves them across
selection. Privacy, exit, cancellation, capture, expiry, background and exchange
replacement remove every image pixel and join pending image work before exact
terminal hidden acknowledgement or root release, including lost-delivery-reply
cleanup. Old view/copy/first-frame callbacks cannot affect a successor. The
existing finite camera-start budget bounds presentation startup; it does not
renew any QR lifetime. Physical no-blink acceptance remains separate.

The iOS bundle identifier and Android application ID are local platform identities. The QR message types, hash domains and encoders are defined independently in the protocol crate.

The published source-part fixtures and the producer-backed intake-budget and byte-boundary fixtures replay with their original synthetic labels. Those labels are inputs to the pinned fixture digests or appear in the serialized test payloads. The fixture verifiers check those identities independently of the app ID.

## QR presentation lifetime

**Close QR screens automatically** is one app-wide setting, OFF by default and
independent of wallet, network and base/passphrase context. It survives ordinary
wallet removal. OFF captures an explicit **Untimed** policy for a new logical QR
exchange. ON captures the existing monotonic limits: 120s scans/address/account
reveal; signing-round exchanges retain their original 120s deadline. No countdown is shown when
Untimed. With ON, review/response countdowns appear only in the final minute.

A preference change applies only to new logical exchanges. Existing owners,
responses and dependent continuation rounds keep their captured policy and
original deadline while the request screen owns the flow. Redisplay and retry
cannot revive or extend an expired owner. Done, Cancel, Back, background,
replacement and process death terminally retire the exact request and round
through the cleanup and hidden-frame barriers before another route or private
operation proceeds. Home has no completion notice or response redisplay action.
Untimed does not mean no owner while the request flow remains open.

Redisplaying an intermediate response after its presentation expires is deferred.
No separate 30-second or other display timer is introduced. Automatic closing
remains OFF by default, and the original request authority deadline is unchanged.
Confirmation before abandoning remaining rounds is a separate behavior; it does
not retain or revive an expired owner.

A response can be scanned again or replaced by a distinct round zero only
while the request screen still owns the flow. Before classification, native
keeps both its original lifetime and the
fresh snapshot captured at the new scan admission. The temporary final-candidate
intake uses their union: Untimed if either is Untimed, otherwise the later of
their original deadlines. This role is native-authored (`frame_state=4` on round
begin, local `stagedFinalCandidate:true`), never supplied by a request. Once the
complete request is classified, ready/hidden results select only the original
replay lifetime or the fresh replacement lifetime; the union never reaches a
review, response or protected action. Replacement reports local outcome 3
(`replaced`), while ordinary review/successor is 1 and replay is 2. Expiry of one
candidate cannot expire the other, but replay/rollback cannot revive an expired
predecessor and an old Untimed response cannot extend a fresh Timed request.
Nonfinal successor intake continues to use only its predecessor's lifetime.

Native local replies use exactly `lifetime:{kind:"untimed"}` or
`lifetime:{kind:"timed",remainingMs:<positive bounded integer>}`. C/JNI use
explicit lifetime tags (1 timed, 2 untimed); zero padding with tag 2 is not an
expiry sentinel. No QR bytes, protocol version, chain expiry height, fragment,
attempt, allocation or action limit changes. The shared reassembler keeps
`new()` as Timed and adds explicit `new_untimed()`; both use actual monotonic
elapsed time from one original epoch and reject backward time.

Enabling and disabling save the app-wide preference through the same exact
native commit/readback boundary, without a device-credential prompt, custody read
or signing authorization. A failed commit leaves the authoritative preference
visible; retry reads that native state. Existing exchanges retain their captured
lifetime and never change with this setting.

The bounded backup-excluded preference uses a canonical ON record; verified
absence means OFF. Invalid or unreadable storage is conservatively ON with a
presentation retry, never a custody-corruption diagnosis. OFF commits at exact
record removal. A postcommit directory-sync failure is reported as committed
with uncertain durability, not unchanged; conservative ON recovery after a
power cut is allowed. No rollback, journal, migration or compatibility path.

Protected read/authentication/signing actions always retain a finite 120s cap,
bounded further by a timed parent. Recovery-word, setup, passphrase and cleanup
timeouts are unchanged. Account QR still uses viewing context without another
OS prompt. No seed/spending key is held during review or QR display.

## Data and ownership

The online-only `vault-test-host qr-fixture` command reads the frozen synthetic request compiled into the host, wraps it with the existing canonical `ur:bytes` encoder, and writes six primary fragments using a 250-byte maximum fragment-data setting. It renders black square modules on white with a four-module quiet zone, error-correction level M and four-pixel modules. These are software test settings, not measured camera limits.

```bash
cargo run --locked -p vault-test-host -- qr-fixture
open artifacts/qr-fixture/index.html
```

The local HTML display embeds all generated SVGs and cycles primary fragments every 250 ms. Pause/resume is explicit; hiding the document pauses animation. It has no network dependencies, request upload, camera access, signature generation or broadcast. SVG, PGM rasters and the frame manifest remain ignored local artifacts. The `qrcode` dependency is pinned to 0.14.1: the online host enables SVG, while mobile account presentation disables default features and reads the bounded module matrix directly. The independently selected mobile graph still excludes proving, database and network clients. See its [rendering API](https://docs.rs/qrcode/0.14.1/qrcode/render/struct.Renderer.html) and [source/license](https://github.com/kennytm/qrcode-rust).

On the prototype, select **Scan QR request**. Camera permission is requested before creating a scan session. An OS permission prompt may temporarily make the app inactive. The UI stays covered and waits for an active app before creating a native scan; no request session exists during the prompt. Actual background/hidden/detached transitions discard this intent. An interrupted scan is never automatically resumed. The local fixture-load action remains available for development without a camera.

On iOS, a first-use permission callback can precede the prompt's scene inactivity. The native permission owner retains its keyless exclusion until both the OS result and the observed inactive-to-active return arrive, in either order. Already-authorized access returns immediately. Actual background cancels the intent and retains exclusion only until an outstanding OS callback drains; it never starts or restores a scan.

The camera preview and raw image/QR decoding stay native. Only a bounded native progress/review/error response crosses into Flutter. Flutter never receives raw frames or fragments. The offline app does not sync, contact RPC, prove, finalize or broadcast.

## Native scan contract

The existing process-wide Rust owner and C ABI/JNI are reused; there is no second Rust request owner. Android camera admission metadata only binds a view and lifecycle generation to the existing native handle. The strict JSON API adds:

```json
{"op":"scanbegin","account":"<bundled synthetic AccountExport CBOR hex>"}
{"op":"scanframe","handle":"<64 lowercase hex characters>","fragment":"ur:bytes/..."}
```

`scanbegin` verifies an AccountExport and local account context for the native-selected network, captures the monotonic start time, and returns `ok`, a random opaque `handle`, and `status:"scanning"`. The app supplies its frozen local account; an incoming QR cannot replace it. The native API is a review prototype and is not proof that a user controls that account's spending key.

`scanframe` returns native `status:"incomplete"` or `"duplicate"`, `uniqueFragments`, and `expectedFragments` with the same handle. These counts describe transport progress, not a guaranteed completion percentage. Completion accepts only a canonical SigningRequest, validates its account/network/policy/PCZT, and returns the existing review and three bindings. It retains **the same handle and original deadline**. No request or PCZT is returned to Dart.

The scan stages are Idle, Scanning and Reviewing. The same owner also has direct-native Authorizing, Signing and Responded stages; JSON scanning cannot advance into them. Exactly one operation exists. Existing `open` and a second `scanbegin` fail while occupied. Existing `cancel` targets any active stage by exact handle; `reset` clears the owner for lifecycle cleanup. A wrong handle never discards another session. Extra camera frames after completion cannot modify the review. Malformed transport, resource-limit failure, wrong completed message type or transaction validation failure discard the matched accumulator and invalidate its handle. Native error codes contain no payload details.

With automatic closing ON, the 120-second lifetime begins at `scanbegin`, includes frame accumulation and review, and never extends on a frame, duplicate, completion or repeated review. Native dispatch enforces expiry. Flutter mirrors the captured native lifetime; with automatic closing OFF neither layer imposes QR wall-clock expiry. Cancel, inactive/background, timeout and disposal remove the camera and invalidate pending UI callbacks. Native platform lifecycle gates independently reject stale/background calls.

## Selected-network linked-TEX scan routing

Scan request also admits the selected-network linked-TEX envelope through the
same keyless Rust accumulator. After public structural preflight and exact
stopped-capture/rendered-hidden acknowledgements, Android/iOS use the coherent
process viewing identity to validate the account and complete funding/payment
pair without a protected read. A typed native profile selects the linked review
and approval APIs; the ordinary wire format and seven-field binding do not change.
Mainnet and Testnet validate against the native-selected derived transaction network after validating the sole canonical Mainnet custody record before viewing-only review; a foreign-network request fails closed.

The linked review mirrors Amount, To and Tx fee from the normal send review,
with the full canonical TEX address, a plain public-output disclosure and one
combined fee. Verified change and one account debit follow under Not shown on
Vizor. The transaction dependency, temporary output/input and individual fees
remain reachable under collapsed support details. Slide approval requires a fresh protected read.
Both signatures must be produced together. Native rendering binds the canonical
response to the exact lease, linked digest and review hash, then publishes lazy
QR matrices. Concealment and exact acknowledgement precede replacement. The
120-second review grant continues through signing and response without renewal;
preflight scan/stop/validation retain their separate native phase limits. The post-approval PIN-authorized protected read has its own bounded native signing phase.

## Protected local-account scan admission

The Android native adapter accepts a purpose-specific version/id start after camera permission and checks native process viewing readiness without retrieving protected material. After the camera stops, the complete viewing identity validates ownership and produces the immutable review. The exact operation/handle and original native deadline remain authoritative; a stale cancellation cannot reset a replacement, and unconfirmed cleanup blocks further custody. After approval, signing performs its separate fresh PIN-authorized protected read, compares the complete identity and generation, and revalidates the original request before signing. Native covers remain until the matching hidden-content acknowledgement.

This adapter does not change the QR wire format or authorize signing. iOS also binds the process-viewing generation into a native id/handle/deadline owner and process-wide camera registry. Exact view/handle/generation checks gate frame dispatch and final review handoff. Capture, inactivity, expiry and disposal synchronously cover/revoke private presentation before exact cancellation. Its cancellation request and hidden-frame acknowledgement are distinct calls: an early ACK cannot retire an active presentation, and a matching terminal ACK waits for native worker cleanup.

JVM ownership tests, direct-JNI checks and iOS coordinator/C-ABI plus real native channel/codec tests establish narrower software boundaries. The iOS channel lane uses synthetic Keychain, messenger and permission/presentation predicates; its malformed-frame dispatch does not prove successful AVFoundation camera/review composition. Shared controller/widget tests connect the real-vault scan action, immutable payment presentation and hidden-frame consumer using substituted custody/camera services. Permission precedes scanning, callbacks match the exact operation/handle and the native phase deadlines bind frame accumulation, validation and review. Review performs no authentication; fresh signing access follows approval. Leaving the route removes private content before revoke/hidden-frame/ACK completes; stale results preserve a replacement. Neither platform has whole-app signing E2E or physical QR acceptance from these results.

The Android isolated app lane uses the actual Flutter platform-view channel and production native camera admission/dispatch/completion with injected decoded UR frames from the excluded e2e source set. `vault-test-host vault-request-qr-fixture` generates frames for the restored native-vault account; the ordinary `qr-fixture` remains a different synthetic account. `verify-vault-request-frames` requires exact original request bytes after bounded reassembly. The app verifier retrieves the installed test APK, checks its identity across execution and extracts these frames from that artifact. It independently compares the native final review and request/review/effect bindings, checks bounded monotonic progress, and requires a second distinct protected request after discard/hidden ACK. CameraX acquisition, ZXing pixel decoding and actual permission prompts are outside this injected-input lane.

The isolated iOS app lane exercises the same Flutter review/discard/replacement through the real native camera registry, `IOSQrFrameCoordinator`, Rust dispatch and final commit. Only its explicit Debug/Simulator test build substitutes custody and injects decoded public UR frames. Actual camera permission and production presentation-safety predicates remain active; the verifier requires an authorized camera status without claiming that a system prompt appeared on every run. It binds pre-build source, exact test-run manifest/test runner and built/installed/post-run app hashes, then verifies the two distinct native reviews/bindings and original request frames from the installed app. AVFoundation sensor acquisition, pixel decoding, unsafe-capture/background transitions in this app lane, real Keychain authentication and physical screen-to-camera exchange remain outstanding.

## Plain receive-address scan

Receive checking uses the same native preview type with a purpose bound by the native registry, separate from UR signing-request accumulation. Network-independent recognition examines at most 4,096 printable ASCII bytes; only an exact canonical address of at most 512 bytes can be frozen and verified. It recognizes Unified, transparent, TEX, Sapling and Sprout forms without URI interpretation, case conversion, whitespace repair, receiver selection or network switching. Oversized valid Unified Addresses remain inline guidance and never become a retained ownership result. Invalid addresses do not retrieve a key.

The owner freezes the candidate natively, releases the source frame and waits for acknowledged capture shutdown before accepting the version/id-only viewing-context verification call. Android observes `CLOSED` after an actual `OPEN` observation; iOS completes its stop callback after serial `stopRunning`. Only a bounded handle/status event crosses the camera channel. The full original address appears in Dart only as the deliberately verified result. Orchard, Sapling and P2PKH membership are checked independently against the selected viewing account; external and internal Sapling receivers are proven by exact scoped address equality, unsupported categories remain explicit, a bounded transparent miss is inconclusive, and whole-address verification requires every present category to be supported and owned. Address ownership does not authenticate the peer.

With automatic closing ON, the original 120-second lifetime covers scan, viewing-only verification, derivation and private presentation; OFF retains the exact owner without a QR deadline. Exact Rust cancellation and worker drain precede result delivery. Revoke, a rendered hidden frame and matching native ACK retire the remaining presentation before another custody operation or Home inventory refresh.

`scripts/receive-address-qr.swift` generates black-on-white QR rasters with a four-module quiet zone for all six public native-vault address vectors and independently decodes each with macOS Vision. Only the excluded Android/iOS app test views package and inject this decoded manifest. The historical app verifiers before the process-viewing boundary compared it with the original fixture from the installed test artifact, required four distinct native operations for denial and the three ownership states, and captured full-address Flutter results. That protected-address receipt does not establish the current viewing-only path. This establishes software input and app composition; it does not exercise device sensors, native pixel decoding or physical screen-to-camera exchange. Production artifacts exclude these test views and fixtures.

## Bounds

The [reference protocol](../crates/vault-protocol/PROTOCOL.md) remains authoritative for canonical framing, envelope and transaction parsing. The scan path reuses `UrReassembler` without a Dart transport implementation or unbounded duplicate cache.

| Limit | Current software cap |
| --- | ---: |
| QR fragment UTF-8 bytes | 4,096 |
| Source parts | 128 |
| Sequence number | 1,024 |
| Accepted unique fragments | 256 |
| Total ingest attempts, including duplicates | 512 |
| Cumulative ingested fragment bytes | 512 KiB |
| Envelope / PCZT | 70 KiB / 64 KiB |
| Session lifetime, scan through review | Untimed by default; 120 seconds when automatic closing is ON |
| Native camera scan result | 128 KiB |
| One member review | 128 KiB |
| Native signing round review result | 256 KiB |

The camera adapters close frame admission immediately on stop. Hardware capture shutdown uses asynchronous OS APIs; a framework startup already in progress must return before capture can stop, and physical sensor-off latency remains unverified. The camera adapters use local single-flight admission/backpressure; raw images cannot create an unbounded callback queue. Oversized/non-ASCII decoded input fails before Rust parsing. These caps bound software work and allocation; they have not been calibrated against the user's Samsung phone or a physical iPhone. There is no compression, alternate transport, protocol downgrade or blind-sign escape hatch.

### Intake-budget application cases

`vault-test-host intake-budget-fixtures <fresh-directory>` produces deterministic
carriers from the unchanged public Testnet Immediate-17 request. The compact
carrier format retains bounded fragment seeds and zero-based schedules; it does
not allocate a raw response log in either app adapter.

The alternating two-primary-fragment cases avoid consecutive-repeat suppression.
They admit 512 attempts before rejecting attempt 513, and admit 523,740 cumulative
UR-text bytes before the next 2,030-byte fragment exceeds the 512 KiB budget.
The cumulative case rejects at attempt 259, before the separate attempt limit.
Both cases retain only two unique fragments. A separate upstream fountain
carrier omits source index zero: 256 distinct unmodified parts remain incomplete
and the 257th distinct ingested fragment reaches the unique-fragment budget.
Its source count, sequence, attempt and cumulative-byte bounds remain below
their respective limits.

A synthetic 4,097-byte ASCII string separately probes decoded-input rejection.
It is neither a producer UR carrier nor a renderable QR. The Android app case
calls the direct-native/JNI length boundary through its excluded decoded-input
adapter; it does not exercise the normal Android camera guard. The iOS app case
uses the production frame coordinator and rejects before native submission.
Both must produce the resource-limit guidance with no protected review read.

After every rejected owner, a fresh 104-part carrier must restore the exact
producer review and cancel without signing or rendering a response. Independent
commands are `scripts/verify-android-intake-budgets.py` and
`scripts/verify-ios-intake-budgets.py`, each restricted to its explicitly owned
emulator or Simulator and a fresh evidence directory. These cases establish
admission, cleanup and recovery using injected decoded input and synthetic
custody/authentication. Maximum-byte PCZT/envelope admission and physical camera
throughput remain separate acceptance requirements.

### Exact PCZT and envelope byte cases

`vault-test-host byte-boundary-fixtures <fresh-directory>` generates a valid
65,536-byte PCZT by adding bounded unknown global metadata to the public
Immediate-17 vector. It validates unchanged transaction effects and economic
fields while deriving a distinct request digest and exact native review. This
is an explicit test mutation, not a new transaction producer or 64-input case.

Separate canonical UR byte-string carriers contain a 65,537-byte PCZT field,
a raw 71,680-byte unknown-kind envelope, and that raw envelope plus one byte.
The oversized PCZT/envelope must produce resource-limit guidance; the raw
at-limit envelope must finish reassembly and produce the semantic-error path.
Malformed byte-string framing and trailing CBOR remain malformed-input errors.
These cases do not claim that the unknown-kind envelopes are valid messages.

The boundary carriers use 1,024-byte fragment-data settings and at most 71
source parts. Their largest decoded frame is 2,081 ASCII bytes, within the
unchanged 4,096-byte product cap. Dedicated excluded adapters admit at most
256 KiB per carrier file without widening the older static-fixture contract.
Both `scripts/verify-android-byte-boundaries.py` and
`scripts/verify-ios-byte-boundaries.py` require exact review/cancellation for
the positive case and fresh unchanged 104-part recovery after every rejection.
They are software application cases with synthetic custody and decoded input;
physical scanning and actual 64-input producer capacity remain separate.

### Core-request resource measurement contract

The paired ordinary/Core path must budget the canonical request envelope that
crosses the QR channel. It must not charge Vizor's proved PCZT against that
transport budget. The frozen 17-input producer fixture is 20,786 bytes on
the wire while its proved PCZT is 87,369 bytes and remains local to the online
wallet. The latter therefore cannot determine QR admission.

Vizor currently uses 200-byte fragment data at a 200 ms display interval and
caches only the primary cycle. The exact 17-input envelope produces
104 primary parts under that configuration: a 20.8 second primary cycle and a
25,600-byte effective ceiling under the receiver's 128-source-part bound. The
protocol library's existing 800-byte default produces 26 primary parts for the
same request, but this difference is not yet integrated in Vizor.

`scripts/measure-qr-resource-budget.sh` measures the public synthetic 17-input
request at several fragment sizes. The harness checks canonical decoding,
ordered and reversed primary reception, duplicates, deterministic primary
dropout followed by fountain parts, truncation, mixed sessions and QR matrix
geometry at error-correction level M. It also preflights the first 512 emitted
primary/fountain frames without retaining their strings. Its current host-only
results are:

| Fragment data | Primary parts | Largest UR text | QR side before quiet zone | One cycle at 200 ms |
| ---: | ---: | ---: | ---: | ---: |
| 200 B | 104 | 455 B | 85 modules | 20.8 s |
| 400 B | 52 | 855 B | 109 modules | 10.4 s |
| 600 B | 35 | 1,243 B | 133 modules | 7.0 s |
| 800 B | 26 | 1,655 B | 153 modules | 5.2 s |
| 1,024 B | 21 | 2,031 B | 169 modules | 4.2 s |
| 1,280 B | 17 | 2,497 B | not encodable at M | 3.4 s |
| 1,536 B | 14 | 3,021 B | not encodable at M | 2.8 s |

These figures measure encoding and host reassembly, not camera acquisition,
focus, motion blur, display density, decoder CPU cost or usability. In
particular, 1,024 bytes is only the largest tested setting accepted by the host
QR encoder; it is not a supported physical-camera maximum. Physical Samsung to
iPhone testing must compare at least the 600, 800 and 1,024-byte candidates at
the existing 200 ms interval and faster candidates before Root selects one
paired profile.

The transport phase contract is independent of the envelope schema and does
not require a wire-version change:

- derive primary source parts from canonical transport bytes and the selected
  measured fragment-data size;
- bound source parts, parser fragment text, renderable QR text, unique parts,
  attempts and cumulative input before decoder allocation or ingest; the
  current 4,096-byte parser cap is not a display-capacity guarantee;
- preflight actual error-correction-level M encoding for every primary frame
  and the bounded fountain sequence before transferring proposal ownership, so
  an unrenderable frame cannot strand an accepted proposal;
- emit primary and fountain parts iteratively instead of retaining an unbounded
  sequence of encoded strings;
- calculate a bounded scan window as an explicit number of complete display
  cycles plus camera-start grace; reject admission when the configured cap
  cannot fit even one complete primary cycle plus that grace, while a cap that
  fits at least one cycle may bound a larger requested recovery allowance;
- start a separate visible review window only after complete reassembly and
  native validation; scanning must not silently consume it;
- reserve a bounded keyless scan/review owner before capture and retain its
  exclusivity, replay protection and phase deadlines; start the
  PIN-authorized protected read and signing lease only at deliberate signing
  PIN authorization, and keep transaction expiry height separate from all
  monotonic UI deadlines.

`vault-protocol` exports the pure shape and phase calculations from
`resource_policy.rs`. Exporting those calculations does not integrate a measured
transport profile into the mobile owner: the shared mobile path still uses
compiled phase limits rather than a cycle-derived scan window. The count limits
for signatures, actions, recipients and batch items are transaction-policy
decisions and are not justified by these transport measurements. Independent
batch admission needs per-item and aggregate budgets and remains lower priority
than the ordinary/Core path.

Shared mobile scan/preflight resource rejection has a distinct non-secret
`resource_limit` category. It covers byte, source-part, fragment-data, sequence,
unique-fragment, ingest-attempt, cumulative-input and transaction preflight
allocation/review limits. Malformed or inconsistent framing is not promoted to
that category merely because the parser uses a shared error variant. A matched
scan is retired before a deliberate new request can start; no request data or
raw parser error accompanies the product error. Signing/response failures keep
their separate possible-handoff semantics. This classification changes neither
the numerical limits nor the wire format, and does not establish physical
camera performance at those limits.

## Platform adapters and privacy

Android uses pinned **CameraX 1.6.2** and **zxing-cpp Android 3.1.1**, with QR-only decoding and latest-frame image analysis. The decoder passes each `ImageProxy` directly to zxing-cpp with rotation, inversion, downscale and harder-search enabled. Every accepted `ImageProxy` is closed by the camera owner. Camera permission is explicit, and preview disposal releases its own camera resources. The final release APK must contain only the reviewed permission/library allowlist, including CAMERA, and exclude INTERNET, Bluetooth, microphone and NFC permissions. Existing screen/overlay and backup protections still apply. CameraX and zxing-cpp are Apache-2.0. Consult the [CameraX release notes](https://developer.android.com/jetpack/androidx/releases/camera), [analysis/backpressure API](https://developer.android.com/media/camera/camerax/analyze) and [zxing-cpp 3.1.1 source](https://github.com/zxing-cpp/zxing-cpp/tree/v3.1.1/wrappers/android).

iOS uses AVFoundation's [QR metadata output](https://developer.apple.com/documentation/avfoundation/avcapturemetadataoutput/metadataobjecttypes), `NSCameraUsageDescription`, and an explicit [permission request](https://developer.apple.com/documentation/avfoundation/requesting-authorization-to-capture-and-save-media). It adds no decoder SDK, microphone/photos permission or runtime model download. Native lifecycle tickets gate both Rust dispatch and response delivery. Existing background snapshot cover remains required. iOS has no general INTERNET-permission switch.

Both adapters expose a `com.keplr.vizor.vault/camera` channel with no-argument `permission` returning a boolean. The native preview type is `com.keplr.vizor.vault/qr-camera`, created with the scan handle only. Its per-view channel `com.keplr.vizor.vault/qr-camera/<viewId>` starts only after Flutter installs its result handler and sends a no-argument `start`. Native `result` events contain bounded typed UTF-8 JSON, never image or fragment bytes. The no-argument `stop` command stops local capture even if platform-view destruction is deferred. View disposal stops local resources and detaches callbacks; it does not cancel a completed review. The controller and OS lifecycle boundary own native-session discard.

No telemetry or ML Kit package is included. Google's [ML Kit data disclosure](https://developers.google.com/ml-kit/android-data-disclosure) describes diagnostics/usage collection; that SDK was not selected for this prototype. Static dependency/artifact inspection does not prove runtime network isolation, OS radio state or physical air gap.

## Account QR display

The native reveal validates the selected account-0 export before rendering
typed `vv-account` QR matrices. This is a viewing-only presentation. It does
not grant signing authority or export recovery material.

The account presentation object contains `ok`, `kind`, `protocolVersion:2`,
`network`, `accountIndex`, `walletStartHeight`, `frames` and
`coarserFrames`. Each frame has exactly `size` and a row-major binary
`modules` string. Matrices contain recoverable viewing data and stay out of
production diagnostics.

| Account display limit | Software cap |
| --- | ---: |
| Canonical account CBOR | 2 KiB |
| Frame counts by density | 2, 4, 8 |
| QR side | 117 modules |
| Typed presentation JSON | 96 KiB |
| Original reveal lifetime, including native preparation and publication | Untimed by default; 120 seconds when automatic closing is ON |

The primary account cycle is multipart. The current sole Orchard + Sapling +
P2PKH export is 589 bytes on Mainnet (595 with a wallet-start hint) and 593 on
Testnet for the public entropy-zero vectors; its measured density cycles use
97/73/57-module squares. Account ID changes with the complete UFVK. No
proof-generation key is part of this account disclosure. Scoped proof keys
are disclosed only by an approved signing response that contains Sapling spend signatures; receive
generation remains Orchard-only. The 117-module optical
ceiling is unchanged; the old single-frame presentation is not a fallback.

The display uses error correction M, black square modules on white and a
four-module quiet zone. **Scan not working?** starts the next cycle at frame 1
within the existing display lease. Multipart account playback advances every
500 ms with pause/play and next-frame controls. A new display starts at the
original density. Optional Mainnet wallet-start key 22 is an information
field outside the account identity. Hiding cannot revoke a copied viewing
key. Native expiry, privacy cover, hidden acknowledgement and owned-buffer
cleanup apply at every density.

`python3 scripts/verify-account-qr.py` checks the current Rust display, captures both primary Flutter QR frames at three display widths, decodes those pixels independently with macOS Vision and reassembles the decoded fragments through the bounded host receiver. Success requires exact byte equality with the original canonical public account CBOR. Reports are ignored local artifacts and distinguish pixel decoding from physical camera usability and Vizor import. The fixture is test-only and is not a production account or runtime asset.

## Verification and remaining acceptance

```bash
bash scripts/verify-qr.sh host
python3 scripts/verify-account-qr.py
bash scripts/verify-qr.sh android
bash scripts/verify-qr.sh ios
VAULT_IOS_TEST_DESTINATION='platform=iOS Simulator,id=<simulator UDID>' bash scripts/verify-qr.sh ios-tests
```

The macOS host lane generates actual QR rasters, decodes them independently with Vision, compares each decoded fragment with its exact original, and sends those decoded strings through the real native C ABI to the frozen review and bindings. It exercises reordered/duplicate input, stale frames, malformed input and cancellation. Rust covers owner state transitions and adversarial framing/validation; Flutter covers permissions, progress, deadlines, stale results and narrow large-text layout. Android/iOS build, native test and final-artifact checks remain separate layers. Vision raster decoding is software evidence, not a camera or physical iOS test.

### Native signed-response QR conversion

The direct-native response converter renders only the exact canonical response from the current completed signing lease. It verifies the retained response hash, approved profile bindings and original deadline, reserves one conversion and rechecks ownership after QR generation. It cannot sign, retrieve a protected key, switch networks or accept arbitrary response data through the Dart JSON bridge. Ordinary, multiple-recipient and independent-batch leases retain distinct response schemas and exact immutable bindings. Native matrix output uses square binary modules with error correction M. Presentation must add an explicit white quiet zone; no decorative QR treatment is allowed.

Response admission is profile-specific. Eager ordinary and independent-batch
responses retain their 12-frame and 192-KiB native display limits, the
independent batch remains capped at four items, and transparent-operation
responses retain their separate 12-frame limit. The ordered signing-round
response alone uses lazy metadata plus one regenerated indexed frame and admits
at most 32 frames with 400-byte fragment data. Its protocol policy allows at
most 40 members, 96 aggregate signatures, and 64 signatures in any one child;
the combined signer PCZT across all round children remains capped at 64 KiB,
which also bounds any individual child. The 70-KiB canonical envelope, 256-KiB
bridge review, and 117-module side limits remain unchanged. The arithmetic
canonical-byte edge at this fragment setting is 12,797 bytes, but the actual
encoder frame count is the admission authority.

Before review publication, Rust checks the projected canonical response byte
count and exact `UrFragmentEncoder` frame count. Projected maximum side is
informational because real signature bytes can change fragment CRCs and QR
width. Finish canonically re-encodes the real response, requires its canonical
byte count and frame count to equal the projection, derives each real frame
serially, and rejects any side above 117; projected and final maximum side need
not be equal. Response metadata contains no frame list.

Constructor-valid synthetic capacity fixtures encode to 12,651 and 12,747
bytes at exactly 32 frames and are admitted; the 12,798-byte shape produces 33
frames and is rejected before review. This is bounded software evidence for
the outer response contract. It is not a producer-valid 40-member,
96-signature custody run, signing-time measurement, physical QR result, or
universal claim that every 40-member operation fits. Platform lazy consumers
and the separately approved 250-ms application cadence require their own
implementation and acceptance.

`python3 scripts/verify-response-qr.py` creates a fresh synthetic response through the actual host C ABI, exercises rejection/one-use/free semantics and rasterizes the returned matrices with a four-module quiet zone. The independent online host derives expected UR fragments from that exact response. macOS Vision must decode every native raster to the exact fragment, then a bounded receiver must reassemble the original canonical CBOR. The online verifier checks its signatures against the original PCZT, proofs, finalization and unchanged effects. The runner removes prior pass reports and checks input identity across execution. This is native conversion and software-raster evidence; it does not establish Flutter response rendering, platform buffer transfer, whole-app signing E2E, real OS authentication, a camera exchange or Vizor integration.

The production request route connects deliberate approval, fresh native protected retrieval, one-use signing and exact-lease conversion to a strict Flutter matrix parser. Raw response CBOR and the native lease never enter Dart. The display matches the immutable account commitment and request/review/effect hashes, retains its captured Untimed policy or expires within the original timed request deadline and uses the same bounded module player as account export. A user scan acknowledgement or discard clears the module buffers before exact revoke, a rendered hidden frame and native hidden ACK; only successful cleanup permits handoff guidance or another request.

`python3 scripts/verify-flutter-response-qr.py` separately drives the actual Flutter route in widget tests at dark/light phone sizes and a narrow large-text size. It decodes each freshly captured response QR with Vision, requires exact UR/CBOR equality and independently verifies the public fixture's original PCZT. Source/HEAD identity and capture freshness are checked. This lane uses a previously verified public response fixture and substituted custody; it proves rendering and cleanup behavior, not a fresh app-native signature. The isolated Android/iOS app runners instead capture a fresh response from the actual native signer and decode their actual app screenshots against that response and the original PCZT. Both app lanes retain test-only synthetic custody and injected decoded request frames; physical camera exchange and real OS authentication remain separate.

Full integration remains outstanding: sensor-backed camera composition, protected phrase viewing, physical PIN-authorized protected reads, Vizor account import and birthday-height policy, a distinct Vizor signer kind and bounded Vizor adapter, signature verification against the original PCZT in that paired app flow, separate Vizor regression checks, physical screen-to-camera exchange and maximum-size measurements, and test-chain submission with independent confirmation. Receive ownership has software app evidence on both platforms; this does not establish Vizor or physical acceptance. Vizor's Keystone batch wire is different from this envelope; sharing PCZT/UR libraries does not establish application compatibility. No signed response is faked to bypass these requirements.

## Modeled camera replay

The online-only `qr_scan_replay` example feeds modeled decoded captures through
the existing UR encoder and bounded reassembler. It compares looping primary
parts with a continuous fountain sequence, consecutive-only filtering, fixed
display/capture intervals, capture phase, periodic loss and single-flight
backpressure. Its canonical input can be any supported protocol message,
including existing public independent-batch and linked-TEX fixtures. Transport
reconstruction does not establish transaction validity or signing admission.

```bash
mkdir -p artifacts/qr-scan-replay
cargo test --offline --locked -p vault-test-host --example qr_scan_replay
cargo run --offline --locked -p vault-test-host --example qr_scan_replay -- \
  fixtures/producer-contract/immediate-migration-17-inputs/legacy-request.cbor \
  artifacts/qr-scan-replay/report.json
```

The default comparison uses 200/400/600/800/1,024-byte fragment candidates at
200 ms per display frame. A 40 ms capture interval exposes repeated frames;
a 400 ms interval exposes deterministic sampling alias. These are modeled
inputs, not proposed production defaults or measured camera rates. An optional
third argument supplies a bounded JSON array of explicit scenarios. Each
scenario contains `name`, `fragment_data_bytes`, `frame_interval_ms`,
`capture_interval_ms`, `capture_phase_ms`, `scan_window_ms`, `turnaround_ms`,
`drop_every_capture`, `miss_first_cycle_every_frame`, `display_mode`
(`primary_loop` or `fountain`) and `deduplicate_consecutive`. Loss periods use
one-based counts; `null` disables them. First-cycle loss suppresses all captures
of each selected primary frame during the first cycle only.

Reports separate native calls from accepted calls because the rejecting call
can exceed an attempt or cumulative-byte bound without being charged. They
also record busy/dedup drops, native duplicate results, source parts and actual
error-correction-M QR renderability. Raw UR fragments, account/request hashes,
addresses and input paths are absent. The replay keeps the absolute modeled
scan deadline and existing protocol bounds; a slow or empty scan never obtains
a new window. `turnaround_ms` gates the next admission only; it does not model
native completion latency. A complete outcome means exact canonical message
reconstruction at the last accepted capture timestamp, not a rendered review.

The model has no sensor, pixel decoder, autofocus, motion blur, OS callbacks,
physical display, custody, authentication or signing. Its results cannot choose
a supported phone profile or waive phone-to-phone measurements. It does not
alter product limits or timers, select another transport, or enable Private
migration, denomination splitting or dependent-operation admission.


### Wallet-start informational account field

The versionless `vv-account` map may include key 22, a Mainnet u32 scan-start
hint at or above 419200. It is absent for restored unknown, Testnet and hidden
wallet contexts. Created/selected months resolve in Rust once at disclosure
admission from the same selected identity/network/activation generation; Lock
or a context/network change prevents late publication. No seed or protected
record is newly accessed. The existing no-key vectors and account commitment
are unchanged; older decoders may ignore key 22.

Only the account native display receipt advances to local schema 2, with nullable
`walletStartHeight` copied from the actual decoded export. Response display
schemas remain 1. Dart never decodes UFVK/CBOR to infer a birthday and never
claims a preview was shared when it does not match the receipt. Public native
fixtures exercise absent, floor, selected-month, table-cap and u32::MAX hints;
those historical O+T vectors fit the former one-frame account plate. Current O+S+T account vectors use the bounded 2/4/8-frame presentation described above.

`app/test/fixtures/wire-compaction-provenance.json` records the historical
schema-1 publication, not the current schema-2 adapter receipt checksum.
The historical `account-display.json` adds only nullable `walletStartHeight`
and changes its local `protocolVersion` from 1 to 2; its historical account QR
frames are unchanged. Current presentation tests use the separate
`account-display-current-mainnet.json` / `account-display-current-testnet.json`
O+S+T fixtures. `wallet_start_provenance_test.dart` reconstructs the historical
receipt from the active one and checks its exact published length and SHA-256,
as well as the active receipt checksum. This preserves the publication record
without treating its historical adapter hash as a current fixture hash.
