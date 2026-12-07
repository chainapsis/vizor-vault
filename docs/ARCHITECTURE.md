# Architecture guidance

Unreleased. Software checks do not establish physical custody, release or
paired-Vizor acceptance. Working rules are in [AGENTS.md](../AGENTS.md);
Rust navigation and tests are in [crates/AGENTS.md](../crates/AGENTS.md).

## Responsibility boundaries

| Layer | Responsibility |
| --- | --- |
| Vizor / online test host | Sync, note selection, proposal/PCZT, proofs, original-PCZT signature verification, finalization and broadcast |
| Flutter | Screen selection, transitions, copy, layout, errors, completion screens and verified review |
| `vault-core` | Ownership/policy validation, immutable requests/reviews and response verification; no custody dependency |
| `vault-store` | Custody, storage, native session authority and secret signing; depends on core |
| `vault-protocol` | Bounded QR framing, schemas and request/response binding |
| Android / iOS native | Only the six native responsibilities below |
| JNI / C ABI | Direct native secret access and shared Rust owners; Flutter receives opaque handles and non-secret results |

### Native responsibilities

Native production code is limited to these six responsibilities:

1. **Secret verification and storage.** Accept each submitted credential once,
   bind its operation to a one-use, purpose-bound token, and use Rust for
   verification and storage, attempt limits, key derivation and zeroization.
   Never return secrets or keys to Dart.
2. **OS-only features.** Camera frames, biometric system prompts,
   Keychain/Keystore and file protection, observed connectivity state, and the
   iOS keyboard checkmark toolbar belong in native code when they require an
   OS API.
3. **One app-wide privacy cover.** Synchronously cover the app on inactivity,
   backgrounding, app switching and capture, and enforce Android `FLAG_SECURE`.
   Use one cover for the whole app, not a cover per screen.
4. **Lifecycle authority.** Observe actual background, device-lock and capture
   state, enforce Auto-lock timing, and revoke tokens when locking.
5. **Remaining secret-word surfaces until the Phase 2 decision.** Keep native
   24-word display, quiz, recovery-word entry and extra-word entry until their
   ownership is decided separately.
6. **Minimal glue** required for the five responsibilities above.

Native code must not own screen selection, transitions, copy, layout, error
presentation or completion screens. Ordinary screen transitions must not use
per-screen presentation tickets or conceal/show acknowledgement round trips.
Native UI is limited to the app-wide privacy cover, OS system prompts and the
remaining secret-word surfaces above.

Before adding native code, ask: **Does this need an OS API or handle a secret?
If neither, implement it in Flutter.**

Every PR that changes native code must report iOS and Android production-code
additions, deletions and net change in its description, excluding tests. Each
stage must actually reduce native production LOC from its preceding stage.

The existing Flutter credential presentation protocol conflicts with this
policy and will be replaced in the forthcoming credential simplification PR.
Existing presentation-lease descriptions below record the current implementation;
they do not authorize adding native responsibilities outside this policy.

Both platforms use Flutter; Android and iOS/iPadOS remain product targets.
Keep host proving/network dependencies out of mobile builds and verify their
feature graphs independently. Pinned versions live in manifests and Cargo.lock.
Vizor uses protocol/core only; mobile uses store/core, and the fixture host
enables store test authorization.

## Coordination ownership

```mermaid
flowchart TD
  Scan[Native bounded scan] --> Hidden[Capture stopped and rendered-hidden ACK]
  Hidden --> Review[Verified immutable request and review]
  Review --> Approve[Deliberate approval]
  Approve --> Auth[Native credential authorization, optional OS biometrics and one-use read grant]
  Auth --> Sign[Fresh identity check and signing]
  Sign --> Response[Native response publication fence]
  Response --> Retained[Retained response and accepted prefix]
  Retained -->|continuation or verified replay| Scan
  Retained -->|Done or terminal exit| Retire[Revoke, hide, acknowledge and drain]
  Lifecycle[Background, Lock or selection replacement] --> Retire
```

- Flutter's presentation lease follows opening, native ownership, closing and
  exact child cleanup. Unknown cleanup blocks replacement. A retained response
  settles presentation while its native session remains owned.
- Native camera and response owners require actual capture stop, publication
  fences and rendered-hidden acknowledgements; see [QR transport](QR_TRANSPORT.md).
- `ViewingOwner` owns selected identity and continuation authority;
  process-wide `SessionOwner` excludes concurrent signing, phrase, address,
  export and scan operations. Rust lock/drain rules are in `crates/AGENTS.md`.
- The native authorization owner registers and admits credential presentation
  and owns revoked pending-grant cleanup. Flutter renders only the bounded
  PIN/app-password input under the protocol below. Custody retrieval and
  read-grant consumption remain separate operations under
  [security authorization](SECURITY.md#wallet-custody-and-authorization).
- Security log observers are bounded, best-effort observers. They cannot
  authorize or delay signing; see [local security activity](SECURITY.md#local-security-activity).

Storage observation is triggered by cold entry, protected-storage return,
actual foreground return or explicit retry. Cold entry retains the launch
surface until a verified public route or opaque credential entry frame is
available. Credential completion releases authentication/storage ownership
normally while retaining only wiped public waiting chrome. A separate native
epoch event and matching final rendered Home/failure reply release that visual
lease; they never grant native open or inventory authority. Later checks retain
the last verified surface while pending and block on real faults.
Busy/inactive checks wait for owner-settled or lifecycle events, without
polling or replaying protected actions. Keyless scan cancellation and unused
consent exit schedule no observation; authentication-only inactivity is not a
foreground return.

### Flutter credential presentation protocol

This current-only contract covers PIN/app-password input and public waiting or
lock guidance. Recovery words/indices, quiz, extra words, roots, keys, Rust read
grants and native setup tokens never travel through it. Credential rendering
does not move attempts, comparison, biometrics, KDF, storage or Rust authority
out of the existing native owner. The approved
[credential-entry security exception](SECURITY.md#flutter-credential-entry)
applies only to that bounded input path. Both native cutovers must accompany
it; an intermediate stack is not a releasable alternative renderer.

Use `com.keplr.vizor.vault/secret`, StandardMethodCodec-compatible method calls,
and exactly one Dart client/presenter above the wallet Navigator. Bind it before
the first inventory/authentication call. Native registers private presentation,
installs its cover and checks foreground/capture state before publishing a
credential frame. Android keeps FLAG_SECURE before Flutter creation; iOS keeps
the native cover before the first Flutter frame. No timer or Dart-only lifecycle
callback can release protection.

#### Identity and public frame

Every private call carries exactly `version:1`, `id`, `generation`, `revision`.
The latter three are positive signed 64-bit integers, issued by the native
presentation registry. They are public correlation, never Rust tokens, pointers
or custody authority. Native binds them to the original engine/window/scene,
operation, purpose, selection/mutation and original applicable deadline. IDs do
not repeat in one process; revisions increase without wrap. Engine replacement
revokes the old binding instead of replaying a secret route.

`presentCredential` adds exactly these fields to that identity:

| Field | Closed values / bounds |
| --- | --- |
| `flow` | `unlock`, `setupCreate`, `setupRestore`, `change`, `signing`, `phrase`, `account`, `removal`, `biometricRemoval`, `signingPolicy` |
| `purpose` | `unlock`, `current`, `set`, `confirm`, `delete`, `authorize` |
| `method` | `pin`, `password` |
| `actions` | At most three unique entries: `back`, `cancel`, `switchToPin`, `switchToPassword`; never both switches |
| `feedback` | `none`, `mismatch`, `confirmationMismatch`, `duplicate`, `delayed` |
| `remainingMs` | Integer 0..3,600,000; positive only with `delayed`. Display interpolation grants no retry. |
| `vault` | Null, or exactly `{name,number}`: native selected name at most 128 UTF-8 bytes without controls, number 1..5. Null for unlock/setup/signing. No inventory list. |
| `signing` | Null outside signing; otherwise exactly `{kind:'amount',display:<native formatted amount>}`, `{kind:'vote'}` or `{kind:'request'}` |

The amount display is at most 32 ASCII bytes, digits with an optional decimal
fraction of at most eight digits, followed by ` ZEC` (or ` TAZ` only for the
existing isolated Testnet fixture build). Native supplies the same
verified `content.total_leaving_zat` shown on the preceding review, including
its existing debit/fee meaning; Dart only displays it. A fee-only internal
transfer uses `amount` with that verified total; voting without an amount uses
`vote`. The existing missing-display error path retains `request`. No fee, address,
recipient count or action summary is sent. Signing PIN shows small **Enter your
PIN** and large **To sign <display>**, **To sign the vote** or **To sign this
request**. Display metadata never authorizes the request.

Unknown/extra fields, invalid enum combinations, bools used as integers and
oversized values fail closed. Setup has `set`/PIN `confirm`; password `set`
collects the two existing fields together. Native owns the first PIN candidate
and matching/duplicate decisions. Only standalone unlock offers method switches.
Native chooses existing Back/cancel behavior through the allowed actions;
changes retain the original change deadline. After its exact disabled frame
ACK, a delayed revision may admit one advertised Back/cancel action. Input,
submission and method switches remain disabled until native publishes a ready
revision after its clock/budget check. Exiting does not reset that budget.

#### Calls and ordering

| Direction / method | Exact arguments after common identity | Meaning |
| --- | --- | --- |
| Dart → native `attach` | Only `{version:1}`; no identity | Idempotent readiness for this same engine binding, after the subscribed presenter is mounted and Dart is resumed. Reply promptly; publish pending presentation asynchronously afterward. No authentication or input admission. |
| Native → Dart `presentCredential` | Full public frame above | Native is covered/armed. Replace only an already concealed predecessor. Mount empty, disabled input; reply after its exact opaque frame. |
| Native → Dart `activateCredential` | Identity only | Same armed revision, after native accepted its frame ACK and rechecked owner/capture/lifecycle. Only now enable input/focus. |
| Dart → native `submitCredential` | Identity plus `primary:Uint8List`, `confirmation:Uint8List?` | One complete submission. PIN is six ASCII digit bytes; password keeps 8–64 visible ASCII bytes. Confirmation is present only for combined password set and separately bounded. No String/JSON/base64/hex payload or edit stream. |
| Dart → native `credentialAction` | Identity plus `action` from current allowed actions | Fence/drop current input before requesting Back/cancel/switch. Native alone transitions phase/method, compares nothing for an edit and renews no deadline. |
| Dart → native `retireCredential` | Identity only | Once per current input frame when Dart leaves resumed state without a completed hidden proof. Native covers/revokes only that exact owner and uses its existing cancellation/drain. Unlock also retires native entry/selection and requests its existing Lock handoff, so fresh inspection follows the native retirement event. No input, hidden proof, authentication or admission is returned. |
| Native → Dart `concealCredential` | Identity plus `reason`: `completed`, `back`, `cancelled`, `biometric`, `background`, `capture`, `expired`, `replaced`, `unavailable` | Native covers/revokes first. Higher revision fences old callbacks. Remove all input/semantics, then ACK the opaque hidden frame. |
| Native → Dart `releaseCredential` | Identity only | After secret-hidden ACK and actual native handoff/drain, remove the inert Dart barrier and ACK its release frame. Public waiting, when installed, stays opaque. This is not custody completion. |
| Dart → native `detach` | Only `{version:1}` | Unregister this engine, cover/revoke its route and retain native work through actual drain. Dart disposal does not free a worker borrow. |

`presentCredential` replies exactly
`{version:1,id,generation,revision,surface:'pin'|'password',rendered:bool}`.
An `activateCredential` reply is exactly
`{version:1,id,generation,revision,accepted:bool}`.
Conceal/release replies use the rendered shape with `surface:'hidden'` or
`surface:'released'` respectively. Wrong/stale/duplicate/disposed/inactive
requests NACK and cannot hide a successor. A frame ACK is an application
protocol assertion after `endOfFrame`, not GPU-presentation or erasure proof.
Uncertain input retirement latches the renderer closed for that messenger's
engine lifetime. Later concealment, lifecycle, readiness or a replacement Dart
controller cannot turn that uncertainty into a hidden/release proof. Owned
cleanup attempts all remaining buffers even if an earlier step fails.

Native lifecycle activation may precede Dart resumed readiness. An exact-tuple
`rendered:false` reply preserves a covered pending visual transition instead
of treating an ordinary inactive renderer as a malformed ACK. Dart sends one
idempotent `attach` after the mounted resumed frame, including each real resume;
there is no polling or timer retry. Native may then publish a fresh revision
for concealment and an otherwise still-authorized empty route, or finish the
terminal public handoff. A ticket revoked by actual background is never
rearmed by readiness. Wrong tuples, malformed replies and unknown fields still
fail closed; readiness never renews the owner, attempt or deadline.
If Dart retires an input frame without a native hidden ACK, it sends the exact
identity-only `retireCredential` once. This also covers a Dart lifecycle event
that never pauses the native Activity/scene. Native rejects stale/foreign
identities, covers/revokes the current owner, and completes its existing drain
and public handoff. Unlock's native selection-retirement event drives fresh
inspection; non-entry operations keep their existing cancellation successors.
An already acknowledged empty hidden frame for an OS prompt is preserved and
does not send retirement. Neither notification nor resumed readiness restores
old input, authorization or a revoked presentation.
If the first presentation was NACKed before Dart adopted any ticket, a fresh
monotonic native conceal identity may install only an empty opaque barrier in
the absent renderer. Its hidden proof permits cleanup/release, never activation.
It cannot replace a live/newer owner or reuse an already retired identity.

OS biometric prompts begin only after the exact secret-hidden ACK. A native
credential worker may wait boundedly for that proof, then recheck its current
owner and original deadline before invoking the OS. The native main thread
never waits. Async setup enrollment also starts after hidden proof. Timeout,
revocation or uncertain cleanup retains native protection and cannot start a
prompt from stale input.

Native accepts a submit into its existing owned buffer and promptly replies
only that adoption was accepted. The existing serial worker, attempt reservation,
durable checkpoint, comparison, enrolled factor and terminal API remain in
charge. Repeated packets cannot compare twice. No native main-thread handler
waits for a worker or blocks an attach reply on a Flutter frame. Ambiguous
delivery never triggers automatic resubmission.

On submit the form disposes actual input and fences navigation immediately.
It may retain six fixed PIN dots or empty disabled password chrome with busy
activity; it never retains a submitted credential String for that paint. Native
feedback requires a new empty frame/revision and fresh activation. Method
switch, concealment, background and disposal discard buffers, controllers,
selection/composition and undo history. PIN never becomes a String. Password
input must not mount EditableText's retained UndoHistory path. Native Set/Confirm
and original attempts/cleanup semantics are preserved across these UI changes.

#### Bounds, fixed replies and buffer ownership

Cap each secret-channel request/reply envelope at 4 KiB before generic codec
decoding. The closed header, 128-byte name, 32-byte amount, three actions and two
64-byte inputs fit within this cap; boundary tests encode legal maxima and
reject max+1. This grants no QR/resource increase. Native handlers inspect raw
message size before decoding and reject unknown methods/schema without echo.

Dart→native control/submit replies use only a success envelope containing the
two-byte Uint8List `[1,status]`: wire bytes `[0,8,2,1,status]`. Status is exactly
0 accepted, 1 invalidRequest, 2 staleRoute, 3 denied, 4 unavailable,
5 cleanupUncertain, 6 busy, 7 inactive, 8 expired. These are adoption/control
results, never credential success or a grant. Null, wrong size/header/status or
an error envelope is one fixed transport failure; never decode arbitrary
PlatformException message/details/stack. Native sends no credential-bearing
reply, free-text error or provider details.

The dedicated client synchronously encodes an owned payload once, then clears
its source bytes. It retains the explicitly owned encoded ByteData immutable
until the messenger borrow ends and wipes it in finally on every outcome,
including a stale/disposed caller. An abandoned Future is not cleanup. Never
wipe a borrowed read-only engine view or claim that wiping a copy erased it.
Native adopts/wipes decoded mutable input and retains worker borrows until
their actual end, including rejected/stale requests and cancellation. Dart
strings, codec growth copies, engine/text-input/keyboard caches remain outside
zeroization assurance. No payload enters logs, restoration, exceptions or a
general provider/cache.

#### Public waiting and lock guidance

Upgrade the shared-channel `walletEntryPresentation` to current-only version 2:
exactly `{version:2,epoch,revision,surface}`, with positive int64 epoch/revision
and `surface:waiting|home|welcome|entryFailure|lockFailure`. Reply exactly
`{version:2,epoch,revision,surface,rendered:bool}` after that full opaque frame.
The reply surface matches the request, with one closed safe downgrade: a
requested `home` may acknowledge `entryFailure` on the same epoch/revision when
the mandatory Dart inventory/context/bootstrap checks produced that actual safe
failure successor after native open. Native validates only that exact pair or
an exact match. An `entryFailure`, waiting or guidance ticket cannot acknowledge
Home, and an old identity cannot replace a successor. Failure paint grants no
wallet access and clears no custody fault.
No v1 compatibility decoder. Install its subscriber before the shared-channel
`attachPublicPresentationClient({version:2})`; native promptly returns exactly
`{version:2,attached:true}` then publishes its pending public ticket. Readiness
is idempotent for the same engine binding and is repeated only after an actual
mounted Dart resume. It grants no storage, authentication or visual release.

The normal handoff order is native cover/revoke → secret hidden ACK → public waiting
or guidance frame ACK → credential-barrier release ACK → native safe-cover
decision. One arbiter composes these surfaces, so waiting/guidance never exposes
old input or a second live credential renderer. A native successor can instead
install its own opaque presentation before credential release. Waiting contains
no credential controls or private metadata. Lock guidance never clears its
native custody fault. Initial Flutter-frame deferral must allow a mounted armed
opaque credential/public frame without waiting for Home authentication.

Waiting and final Home/failure are separate revisions. The native entry result
and the final rendered frame may arrive in either order. Existing AppController
inventory/context proof must agree before final Home/failure ACK; a waiting ACK
cannot substitute. Guidance/replacement supersedes any pending old ACK. Native
keeps the cover on missing listener, bad ACK or uncertain cleanup. On Android,
an exact acknowledged opaque `lockFailure` frame may uncover public guidance
after the exact secret-hidden ACK even when native cleanup failed. This removes
only the current window's visual cover: the hidden credential owner, pending
native drain, custody fault and blocked credential admission remain in place;
it does not release the credential barrier or acknowledge native handoff. A
later lifecycle cover requires fresh guidance proof. No timer, frame
acknowledgement or public signal grants a protected action.

Non-entry credential operations do not reinterpret their public successor as
`home`. Waiting is bound to the existing caller lease, native credential owner,
route, section and selection. A caller records only its checked result: Settings
API completion, signing authorization result, validated account display, exact
removal receipt, drained cancellation, or setup's validated next public frame.
The account, signing or setup parent can remain live after this credential child
ends; waiting does not require abandoning the QR/response/setup owner.

Native cleanup and public-result publication progress independently. After the
waiting ACK and actual credential cleanup, native releases the secret barrier
while waiting remains opaque. Flutter retires waiting only after that release,
the exact caller result and a matching safe successor frame. Setup's existing
public-frame ACK is fenced until that successor actually paints; native must
not wait for that final ACK before releasing the credential barrier. Waiting is
the already-painted safe handoff, never a final setup/Home proof. A changed
route/selection, retired caller or custody fault cannot reuse an old proof. The
entry inventory/context checks and final `home`/`entryFailure` ACK stay separate.

An exact `welcome` successor is separate from Home and entry failure. Native
binds it to a successful EMPTY inspection and the same current inspection,
window, owner and storage guards. Dart acknowledges only after that inspection
has settled as EMPTY without cleanup/custody failure and the actual Welcome
screen has painted. An inventory hint, readiness attach or setup cancellation
alone is insufficient. Welcome cannot substitute for any other surface in
either direction, including entry failure; it grants no setup, wallet or
protected-action authority and never forces navigation to Welcome.
After a completed Lock, a current EMPTY hint therefore enters native inspection
before that proof is eligible; busy hints and LOCKED admission keep their
existing observation and retry rules.

## Validation and signing

Validate the same immutable request that is reviewed and signed. Fresh native
authorization and an intent-bound one-use grant precede protected retrieval;
store derives a fresh context from that material and compares it with the
current authorization identity. Plain completion APIs are fixture-only.
Cancellation, Lock, background, expiry and replacement invalidate approval.

| Boundary | Required checks |
| --- | --- |
| Structure/policy | Bounded parsing; supported pool, branch, version, flags and action set; opaque metadata only under the protocol policy |
| Real spends | Required note fields, nullifier/rk verification with the local FVK and actual ownership |
| Values/outputs | Value and note commitments, cross-address restrictions, checked totals/fee/value balance |
| Review | Actual receiver and amount, derived change ownership, ordinary memo bound to signed ciphertext; auxiliary UA only after receiver match |
| Dummy/padding | Verify zero value and version-specific dummy rules before excluding actions; no host dummy flag or ordinary-output verification bypass |

Follow the pinned upstream rules for dummy signing principals and zero-value
random ciphertext; do not reject valid padding solely because it cannot be
decrypted. Refuse formats whose ordinary memo cannot be verified/displayed.
Signing API success alone is not semantic validation.

Admission selects exactly NU6.3 or NU7 from bounded PCZT data. Unknown or mixed
round branches fail closed. Governance also binds the selected network's
snapshot-height branch. Nonzero NU7 expiry before that network's activation is
invalid; zero keeps its consensus no-expiry meaning. Signer-side NU7 support
does not establish support in the pinned online voting producer.

Reference-vector shape does not limit the current validator to one input,
recipient or change output. Ordinary self/Max and multiple-owned-output cases,
Immediate migration and ordered rounds have explicit local policies. Preserve
the baseline ordinary flow and the [protocol pool policy](../crates/vault-protocol/PROTOCOL.md#pool-policy).

Each vault currently derives account 0; five vault slots hold different seeds.
Do not add dormant account selection. A future account policy must change
derivation, identity/generation, authorization, continuation and disclosure
together, retiring old grants/requests/responses before replacement. Account QR
name metadata at key 21 remains deferred.

## QR messages

Use the canonical [message schemas](../crates/vault-protocol/PROTOCOL.md#message-schemas)
and [hash definitions](../crates/vault-protocol/PROTOCOL.md#hash-definitions).
Do not redeclare preimages or invent compatibility formats here. Mobile signing
intake admits only `vv-round-request`; TEX dependencies travel inside rounds.
Account export uses `vv-account`. Plain address verification has its own native
purpose and preserves complete receiver coverage.

Response action indices are untrusted selectors: the host matches its original
PCZT and verifies each required signature against the actual rk/sighash.
Request IDs, fingerprints, vendor metadata and transport/review hashes do not
authenticate a peer or replace consensus signature verification. UFVK disclosure
grants viewing capability; account pairing does not authenticate either app.

Account QR and paired-context hashes have no feature words or capability
negotiation. Unsupported wire/review schemas fail closed. Same-account reconnect
replaces invalid pairing data without losing account history/funds; no legacy
decoder, migration or feature default is provided.

## Offline verification limits

Vault checks local key ownership, commitments, policy and request/response
binding. It cannot establish current balances, note existence/unspent state,
chain tip, anchor freshness, mined/confirmed state, release freshness or peer
identity. Completion means Signed, not Sent or Confirmed. Ordinary economic
shape does not reveal whether the host will use it in a swap.

Receive verification uses the selected viewing account, supports exact scoped
Orchard/Sapling and bounded P2PKH/TEX public-child membership, and preserves
partial, unsupported, mixed, inconclusive and network outcomes. Unknown UA,
Sprout and P2SH coverage cannot become whole-address ownership. The native
candidate, cancellation/drain and hidden-frame rules are in [QR transport](QR_TRANSPORT.md#plain-receive-address-scan).

Limits and camera/display contracts are in [QR transport](QR_TRANSPORT.md#bounds).
Custody, privacy, offline-device and distribution requirements are in the
[security baseline](SECURITY.md). Synthetic fixture/proof success does not prove
physical QR exchange, actual OS protection, paired-app acceptance or safe funds.

## Auto-lock lifecycle

The iOS process owner captures the app-wide native preference at actual process
background: 0, 30 (fresh-install default) or 60 seconds. It uses the existing
sleep-inclusive monotonic clock and rechecks expiry on foreground return and
native protected admission, including queued worker currentness. Duplicate
Scene/AppDelegate callbacks share one background epoch. Temporary inactivity
does not start a grace period. A stale timer cannot lock a newer epoch.

The global cover and private-input/operation retirement remain immediate during
grace, including closure of the hidden passphrase context. Only the selected
vault session may survive. Expiry, protected-data unavailability and preference
failure fence admission before invoking the existing native selection lock and
worker drain. Public cleanup/guidance uses OS foreground truth independently
of protected admission, so a lock fence cannot hold its own cleanup hostage.
Device unlock alone grants no vault access. No deadline or unlocked state is
persisted; actual device-lock notification/quick-return behavior needs physical
verification under the [security contract](SECURITY.md).

The shared native channel accepts `autoLockRead` with exactly `{version:1}` and
`autoLockSet` with exactly `{version:1,delaySeconds:0|30|60}`. A successful reply
is exactly `{version:1,delaySeconds:0|30|60}` after native persistence/readback.
Booleans, floats, extra keys and unsupported values return `invalid_argument`.
Unreadable/corrupt preferences or failed writes force immediate lock and return
`auto_lock_unavailable`; Dart must not substitute a grace default. The nonsecret
preference uses the existing protected, backup-excluded app directory. A new
setting applies to the next background epoch, never extends an existing one.
