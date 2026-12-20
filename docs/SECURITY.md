# Offline Signer Security and Operations Baseline

## Current contract

Vizor Vault is unreleased. Implement only the current format; do not add
migration, legacy-state handling, fallback custody or weaker platform profiles
without evidence that a deployed contract requires them.
The [name projection](#wallet-custody-and-authorization) preserves access to
names stored by TestFlight builds. [Old log cleanup](#local-security-activity)
discards obsolete private data without importing it.

## Lifecycle and display custody

Rust computes activity under VIEWING. Observation never authorizes an action.
A private-work registration can precede its own admission. Only its matching
credential child may use the reserved parent slot. Uncertain cleanup blocks
reuse. Native workers must drain before the storage root is released, including
when a Rust deadline has already invalidated publication.

Network switches bind the selected generation before proof. Reveal uses a
purpose-bound ticket and one consuming read. The ordinary payload limit is
1,536 bytes and the quantum account limit is 96 KiB. Erase raw bytes after
transfer and separately retire the rendered view on cancellation or lock.
Setup answers and display reads use the current Rust revision. A confirmed
display erase precedes advancement. Retiring a stale display cannot authorize
a later read.

## Threat model and evidence

Use the [threat model and severity policy](../SECURITY.md#threat-model).
Protect private wallet data as well as spending authority and approved effects.

Use these evidence boundaries:

- Source, host, emulator and simulator results do not prove physical custody,
  real camera behavior, platform key enforcement, release integrity or device
  support.
- A source manifest, entitlement file, platform signature, successful example
  or reproducible build proves only its own layer.
- Report core tests, host/mock QR tests, Flutter builds, native platform builds,
  Keystore/Keychain behavior, camera exchange, paired-Vizor broadcast,
  distribution/update tests and independent build comparison separately.
- Do not claim production readiness, real-funds readiness or supported devices
  before independent review and an explicit delivery decision.

## Wallet custody and authorization

One device-protected 64-byte root record contains a random store ID and root
key. The root key authenticates one 1,652-byte storage document with
ChaCha20-Poly1305 and a fresh 12-byte CSPRNG nonce. The document has five fixed
slots. Each occupied slot contains a random vault ID, slot generation and inner
ciphertext for BIP-39 entropy, name, avatar and setup metadata. Slot occupancy
is public. The unauthenticated empty/nonempty startup hint may choose Welcome or
credential entry under the native owner; it never authorizes Home,
initialization or overwrite.

A vault name has one rule, owned by `vault-store`, on both platforms.
Empty selects the default name. Otherwise a new or edited name
is NFC, at most 128 UTF-8 bytes and 20 extended grapheme clusters (Unicode 16.0),
has no leading or trailing whitespace, and contains no control, format (except ZWJ U+200D),
line or paragraph separator, private-use, noncharacter or reserved
default-ignorable scalar. Emoji, variation selectors and combining marks are
allowed. Native code checks only the transport bounds (128 UTF-8 bytes,
`invalid_argument`); a name refused by the rule reaches Flutter as
`vault_invalid_input`.

TestFlight builds already stored longer names. On read, a stored name that
passes every other check above is projected to its first 20 extended grapheme
clusters, with trailing whitespace left by the cut removed. The complete name
is checked before the cut; invalid suffixes remain invalid. Unlock and reopen
do not write this projection back. The next normal rewrite of that wallet's
plaintext (for example a profile or credential save) persists it. New input
over 20 graphemes is rejected without truncation.

Each vault has one native credential:

- A PIN is exactly six ASCII digits, including leading zeroes.
- A password is 8–64 visible ASCII bytes (`0x21`–`0x7e`) and contains a letter,
  digit and symbol.
- Compare exact bytes without trimming or normalization.
- One Argon2id call uses 65,536 KiB, three iterations and one lane, bound to the
  credential method, store ID and random store salt, and derives five disjoint
  slot subkeys.

Every occupied slot is checked. Exactly one match opens that vault, no match is
a credential mismatch, and multiple matches are a storage fault. The open
base session retains the selected slot key, derived activity log key, wallet
presentation data and non-spending viewing identity. It also tracks the
selection, occupied slot count, document commitment and credential method.
Explicit Lock, observed device lock and selection change start retirement
of that session. Actual background follows
[Auto-lock and background privacy](#auto-lock-and-background-privacy).
Opening a vault never authorizes later signing or phrase display.

OS and explicit Lock use the
[one lifecycle entry](ARCHITECTURE.md#auto-lock-lifecycle): Rust owns the
admission fence, exact drain executor, 120-second attempt budget, completion
receipt and answer. Attempt expiry preserves a retryable fence; a late executor
cannot invalidate or unlock a successor.

Foreground requests received during a running lifecycle Lock are coalesced
until it settles. An expired attempt may consume one such request to claim a
fresh exact executor; a further expiry waits for another foreground return or
Lock request. Inactivity discards the queued request without releasing the fence.

Hidden-context close requests coalesce in the same owner with one frozen budget. Lock and
selection replacement absorb their actual retirement, preserving the exact
hidden-context receipt. Unknown cleanup results retain a sticky fault, while a
known stale receipt cancels only its caller. Raw hidden-close tokens remain
inside Rust. Existing OS work and camera cleanup must still acknowledge their
own resources; a session receipt does not attest that asynchronous OS callbacks
have drained. Trusted one-shot custody cleanup joins an existing managed Lock,
but does not create an orphaned OS executor from its own counted worker.

Transition mutation follows the [Rust lock order](../crates/AGENTS.md). Detach
owned payloads under those guards, destroy them outside the guards, and
revalidate the exact executor before the final receipt. Recovery drafts and
their confirming leases retire in that exact executor's counted payload owner;
fresh draft admission waits for the session fence. A bounded Rust permit
protects Android's short native storage-use acquisition from concurrent Lock;
no OS call runs while a Rust guard is held.

### App appearance

The [appearance contract](ARCHITECTURE.md#app-appearance) defines the public
channel, storage and failure handling.
Theme changes convey no vault authority or private data. They must preserve
the Android Activity, privacy cover, FLAG_SECURE, screenshot shield, input
retirement, authentication and lock policy.

### Auto-lock and background privacy

Auto-lock is one Rust-owned, app-wide preference: Immediately (0s),
After 30 seconds (the fresh-install default), or After 1 minute (60s). The
general native channel accepts exactly `autoLockRead {version:1}` and
`autoLockSet {version:1,delaySeconds:0|30|60}` and returns exactly
`{version:1,delaySeconds:0|30|60}` after persistence and readback. Reject bools,
floats, unknown fields and other values. Errors are `invalid_argument` or
`auto_lock_unavailable`. Only an absent fresh-install preference means 30s;
corrupt/unreadable state enforces immediate lock and an explicit settings error.
Do not silently substitute a Dart preference, migrate development state, or
persist an unlocked session/deadline. A change applies to the next background
epoch; restart begins locked.

Native coalesces lifecycle callbacks and reports them with its sleep-inclusive
monotonic clock to one process-level Rust owner, which starts the deadline only
on actual background, not transient inactivity during Control Center or a known
OS prompt. A timer callback is not deadline authority: recheck expiry before
foreground/protected admission.
Returning before expiry can preserve the already-open selected base-vault
session and its eligible signing display, as confirmed by native ownership.
Flutter cannot infer that authority
from its stored delay, an elapsed timer or public locked-storage inventory.
Stale callbacks cannot affect a successor. Deny admission before entering the
existing idempotent lock/drain path at expiry. On iOS, actual background holds
one OS background task while retirement cleanup, the extra-word close or a Lock
is owed, for at most 30 seconds or until the OS expires it. Waiting for the
grace deadline does not hold the process.

Observed phone/device lock overrides grace immediately. Android observes the
dynamically registered `ACTION_SCREEN_OFF` non-interactive signal and rechecks
`PowerManager.isInteractive` and `KeyguardManager.isDeviceLocked`. iOS observes
`protectedDataWillBecomeUnavailableNotification` and rechecks
`isProtectedDataAvailable`; public protected-data signals do not establish that
every physical quick-lock race was observed. Verify that boundary on the target
phone and retain protection if it cannot be confirmed. Never use private OS
notifications. Unlocking the phone does not open a vault.

Inactivity and background follow [transient inactivity](#transient-inactivity).
Grace covers the selected base session, its immutable pre-approval review
or its already published response without Sapling proof keys. Anyone with
the unlocked phone during grace could read transaction details or scan that
response. Immediately (0s) permits no such return.
Explicit Lock, removal, selection replacement, capture-policy failure and
storage faults still lock immediately. Keep protected-action deadlines
independent of QR presentation time.

Rust's wallet-file owner commits every mutation through a temporary file,
`fsync`, atomic replacement, directory `fsync` and exact readback before it
publishes changed selection or key state; native code no longer writes or scans
wallet files. Commit holds GATE across the counter compare and both storage
writes with only storage-leaf protection callbacks inside, following GATE ->
storage leaf order and never reverse, re-entering Rust or hopping threads. A
rooted store without a document is resumable setup only while no attempt counter
exists. For an external Keychain root this holds with or without a setup journal:
app reinstall removes files while the Keychain item survives, so that root is
reused for a fresh setup. For a wrapped root the journal must be pending or
finished. A surviving counter means setup already finished, so a missing
document is reported as custody missing with setup hidden and nothing deleted
or replaced. A setup
retry rereads a rooted store with no document, validates the journal, store id
and any wrapped root, and continues or reports the stored definite state
without deleting the root. Deleting the last wallet keeps the empty document
present, which remains the ordinary setup-eligible empty-vault state. At
storage-area install Rust removes only
abandoned exact-name temporaries
(`.wallets.bin.<hex>.tmp`, `.attempts.bin.<hex>.tmp`, `.root.prepare.<hex>.tmp`,
`.root.bin.<hex>.tmp`) without following links; old `.wallet-<UUID>.tmp` names
are not used. Never treat a committed name as temporary or claim forensic
erasure from unlinking.

### Transient inactivity

The global native snapshot/capture cover and Android `FLAG_SECURE` apply
immediately on any inactivity. Transient inactivity means the app is covered
but not stopped, the phone is interactive and unlocked, and no capture is
observed: Control Center or the notification shade, opening and closing the app
switcher or Recents, or a system permission or authentication prompt. Android
treats `onPause` with an interactive, unlocked screen as transient; iOS treats
`willResignActive` until `didEnterBackground` as transient. Both platforms
apply the same rule. Rust's camera permission owner decides prompt outcomes and
keeps keyless exclusion through the OS callback; native reads the OS status and
reports its callbacks and foreground transitions.

Transient inactivity immediately discards typed PIN, password and extra-word
values, revealed input, recovery-word display and quiz presentation,
standalone address scans and account QR disclosure, and revokes keep-awake and
brightness leases. Behind the cover it keeps the exact admitted operation and
unused token, the setup restore-input draft and its exact one-use capability,
the immutable signing review, an approval in progress (its typed
input is still discarded), a published signing response QR, and unified and
multi-frame signing scan progress with frame intake paused. On return,
keep-awake and brightness are reacquired only for retained work that is still
live, and capture resumes. Android keeps a retained camera bound until `onStop`
but admits no frames while paused; iOS stops and restarts its capture session.
Both platforms turn a lit flashlight off during transient inactivity, including
an Android window-focus loss without `onPause`, and show only the torch state
native reports after return.

Nothing continues automatically. Approval needs a fresh gesture after the
cover is released. A setup step's action that arrives under transient cover,
including an Android window-focus loss without `onPause`, is refused with
`vault_inactive` before the setup parent changes and needs a fresh tap. Every
original monotonic deadline, including the 120-second protected-action cap and
request lifetimes, is rechecked on return and never renewed. A new approval
attempt is not a renewal: it opens its own window, as
[signing approval](#authorization-and-shared-attempt-budget) describes. Actual
background (Android `onStop`, iOS `didEnterBackground`)
erases response matrices and keeps the cover in place. Only the
[eligible signing display](#auto-lock-and-background-privacy) may resume
after native foreground checks and cover release. Restore the same review
without approval or replay the same response without signing. Retire scans,
pending approval, credential input, hidden sessions and responses carrying
any Sapling proof key immediately. Grace expiry, phone lock or screen off,
capture or recording, explicit Lock, selection replacement and detach retire
the display through the existing cleanup and hidden-frame barriers.

### iOS screenshot shield

iOS has no documented API that excludes an app window from screenshots. From
scene connection, native code grafts the scene window's layer into the private
canvas of a hidden secure-text field. The technique is ported from Vizor
Wallet, which took it from the open-source no_screenshot plugin. It is
undocumented and can break with any iOS release. Validate screenshots,
recording, rotation and iPad compatibility-mode geometry on each target device and OS before
relying on it. A blank `simctl io screenshot` on the iOS 26.3 simulator is not
device evidence. The simulator E2E build (`DEBUG && VAULT_APP_E2E` on the
simulator) never attaches the shield, because the signing UI gate reads response
QRs from screenshots; its screenshots take the unconfirmed route.
One native constant is its kill switch. It is not an air-gap or
a recording guarantee and does not replace the capture policy: recording and
mirroring (`sceneCaptureState`, or `UIScreen.isCaptured` before iOS 17) keep
the global cover and revocation above.

`userDidTakeScreenshotNotification` arrives after the image exists. Native then
checks the live layer structure, not a remembered status: the current scene
window must still sit under the secure canvas with secure entry enabled. With a
confirmed shield every surface keeps its flow, owners, deadlines and cover
state, including recovery-word display, the backup quiz, restore input,
extra-word entry and PIN/password entry or change, as Vizor Wallet's seed
screens only warn. Native sends only a value-free `screenshotBlocked {version:1}`
event. Flutter shows one informational sheet on ordinary screens. Events while
the privacy cover or credential route is up are dropped, with no deferred sheet
after the protected surface closes. This changes only the informational route;
native shield confirmation, cover state and revocation remain unchanged.

A pending, failed, disabled or detached shield fails closed to the termination
that predates it: private presentation is retired and an idle screen is
unchanged. Termination by screenshot reports `vault_screenshot_taken` (and the
`screenshot` credential revocation reason), or the existing exposure cause where
words may be visible, so copy never describes a screenshot as recording or
mirroring. Android keeps `FLAG_SECURE`.

## Platform design principle and protection floor

Android wraps the root with a nonexportable AES-256-GCM Keystore key created
with user authentication disabled. Automatically prefer measured StrongBox,
otherwise separately measured TEE, and verify the actual persistent key level
and policy. Software-backed or unverifiable protection and Android 11 or older
are unsupported. Root, document, attempt checkpoint and journal files live in
no-backup storage under backup and transfer exclusions.

iOS stores the root in a nonsynchronizing
`kSecAttrAccessibleWhenUnlockedThisDeviceOnly` Keychain item without an
authentication ACL. Every inventory, read, add and delete uses a fresh,
never-evaluated `LAContext` with `interactionNotAllowed = true`; a requirement
for authentication is an error, never a prompt. Verify class, identity, policy
marker, nonsynchronizing state and 64-byte length. Document files use complete
file protection and verified backup exclusion.

Neither platform requires a configured device passcode. Reject, without
conversion or migration, root records that require user authentication or the
passcode-set Keychain class. Device credentials and biometrics never release
the custody root. Neither platform signs Zcash transactions inside its hardware
storage boundary.
An additional iOS Secure Enclave wrapper requires evidence of a concrete
benefit. Do not infer interchangeable platform guarantees from chip names.

Roots, seeds, slot keys, entropy, derived keys, read grants and native setup
tokens never cross Dart. Recovery input has the bounded one-way dictionary-index
exception below; extra-word input has its separate transient exception and is
never returned from native. Recovery words cross Dart only as individual
display words under the display/quiz exception; Dart never assembles a phrase
string. Kotlin/Swift passes secret bytes or opaque native sessions directly
across JNI/C ABI to Rust. PIN/app-password input, recovery-word input,
recovery-word display/backup quiz and extra-word entry have the limited Flutter exceptions below;
other Dart traffic remains opaque public handles, fixed statuses, non-secret
review data and selected-vault display metadata.
Entry and inventory responses expose no slot count, vault names, IDs or
credentials; unauthenticated addition reports only `locked` or `full`.

### Flutter credential entry

PIN and app-password entry may use Flutter under these conditions. This permits
input presentation and a bounded submission, not Dart authorization or custody.

- Collect six ASCII digit bytes with Vault's own numeric keypad, without a
  system keyboard, text field or PIN string. Set every key's
  `enableFeedback: false` to suppress the extra app-generated digit click
  broadcast; retain the existing static accessibility labels and value-free
  feedback. This does not hide deliberate accessibility exploration or
  observation of the keypad.
- Fresh installations shuffle the PIN keypad and use the Vault keyboard for
  passwords by default. Users can disable either option in Settings or turn
  off PIN shuffling during initial vault creation.
- A failed [password keyboard read](ARCHITECTURE.md#password-keyboard-preference)
  must neither block password entry nor attach a system text client on its
  own. The prompt opens on the Vault keyboard; only the user's explicit
  per-prompt switch to the system keyboard, which clears typed text and saves
  nothing, may attach one, as it may after a successful read. In Vault
  keyboard mode, focused hardware input uses the same bounded visible-ASCII
  editor as the panel. It grants no additional submission or authorization rights.
- App-password fields are obscured by default. An explicit Show/Hide action may
  reveal text temporarily only with its value excluded from semantics and
  platform text input still using `obscureText: true`; submit, background and
  revocation restore obscuring. Keep
  `autofillHints: null`, `enableSuggestions: false`, `autocorrect: false` and
  `enableIMEPersonalizedLearning: false`. Disable smart punctuation and stylus
  handwriting. Retain native host autofill/content-capture exclusions and iOS
  third-party-keyboard rejection. These settings do not guarantee that an OS
  keyboard retains no copy.
- Keep input only in the active, non-restorable entry owner and its bounded
  in-flight submission buffers. No general Dart provider/cache, persistence,
  logs, exceptions, diagnostics, restoration or undo/redo history may retain it.
  Select and verify widgets/controllers that do not retain credential history:
  `TextEditingController.clear()` alone leaves earlier values in `UndoHistory`.
  On submit, background, concealment/revocation or route exit, drop input,
  selection, composition and history references, remove the input widgets and
  dispose their controllers; a retry creates empty input. Isolate/process death
  does not prove that Dart cleanup ran.
  While a submission is checking, its already-retired form may keep only the
  bounded entry counts (PIN 0–6, each password 0–64) to paint filled PIN dots or
  an always-obscured password mask. Counts are not credential values, validation
  state or authority, and add no semantics value or announcement. Concealment,
  inactivity and route disposal discard those counts; fresh retry input starts
  empty. No outgoing input widget/controller survives for an animation.
- Submit the complete credential once per admitted action through a dedicated,
  bounded MethodChannel credential API with typed byte arrays. Keep the existing
  six-ASCII-digit and 8–64-byte password bounds, including separate bounds for
  confirmation fields. No per-keystroke stream, general-purpose channel,
  reflective Rust command or Dart FRB secret serialization is allowed. Bind the
  closed schema to the same exact native request/session owner, purpose,
  generation and original applicable deadline; reject stale, duplicate or
  expanded submissions.
  Never echo credentials in replies or error details. Keep encoded buffers
  immutable until their transport borrow ends, then clear directly owned
  mutable input/encoded buffers on every exit. Native code retains its owned
  decoded/worker buffers until their last borrow ends and zeroizes them on
  every exit.

Before Flutter can collect input, native code must admit the exact credential
operation and confirm safe foreground/capture state under its existing owner.
Set Android `FLAG_SECURE` before creating Flutter; keep the iOS native privacy
cover in place before the first Flutter frame. The one global privacy tuple,
matching opaque app frame and native recheck control that cover. Ordinary
unlock and same-vault credential changes add no new rendered-frame dependency.
Successful foreground setup settlement likewise observes the opened state without
retiring the selection or adding a logo plate while already uncovered. A
user Cancel/Back from a foreground scan may omit only that transient plate;
preview removal, camera stop, revocation and exact hidden cleanup remain required.
Interruption, expiry, background, screen lock and cleanup failure still protect immediately.
An explicit foreground Lock retires wallet presentation immediately and may
wait at most 100ms for a value-free, disabled opaque PIN frame. The existing
Lock call may then carry `publicFramePainted: true`. Native omits only that
Lock's transient logo plate while active and already uncovered; an existing
required plate is never released by this flag. Lock executes in either case.
OS background/capture protection, Auto-lock and failures remain immediate and
independent, including after Lock begins. The flag grants no input capability,
selection or custody authority and introduces no new privacy handshake.
Native lifecycle and
capture handlers cover and revoke first, independently of Dart callbacks;
background or capture never restores an old input or authorization on resume.
Temporary inactive disposes input while preserving the admitted operation and
unused token. Actual background revokes both even during Auto-lock grace.
Operation revocation drains the existing owner and observes truthful terminal
state; it cannot undo a durable commit. A resumed readiness signal cannot revive
retired input or authorization; unlock re-entry follows native selection
retirement. The exact operation and global-cover schemas live in
[Architecture](ARCHITECTURE.md#exact-operation-wire).

Flutter may compare the two active password entries for live match guidance
and submission readiness. This exposes only a boolean, keeps no comparison
history, and never replaces native format or confirmation validation.

The durable attempt budget, authoritative comparisons, biometrics, Rust calls,
key derivation, grants and zeroization of native/Rust owned buffers remain
native-authoritative.
Flutter input or a frame acknowledgement grants none of them. Dart strings,
text-input/engine buffers and codec copies cannot be reliably overwritten or
zeroized; clearing references or requesting GC is not erasure. This exception
accepts weaker memory assurance than native-only credential entry.

### Flutter recovery-word display

The 24-word recovery-word display (W) may use Flutter under the registration,
capture, cover and revocation conditions of credential entry, plus these:

- Native code sends individual display words once for the exact authorized
  purpose and, for setup, its wordsReady generation/revision. The pending
  purpose terminal observes actual cleanup; it is not a render ticket or ACK.
  Use the bounded [W protocol](ARCHITECTURE.md#recovery-word-display-boundary). Never join words into a phrase or pass them
  back from Dart.
- Semantics never publish a recovery word. Word cells carry position labels
  only. Words are not selectable or copyable.
- Dispose the word list and display state on hide, continue, cancel,
  background, capture and owner replacement.
- Verify on a physical iOS device with VoiceOver and screen
  recording that no word is exposed.

The display can place all 24 words in Dart at once. This accepts weaker memory
assurance than a native-only display for the most sensitive secret Vault holds;
Dart and text-layout copies cannot be zeroized.

The backup quiz uses Flutter under the same accepted immutable display-word
and residual-memory exception as W. Five distractor/answer candidates and the
chosen ordinal introduce additional copies and associations, not a new class
of secret. Native/Rust retains randomization, draft authority, exact generation
and slot checks, the three-mistake budget across all 24 rounds, completion
proof, cleanup and lifecycle protection. No correct slot before answering,
dictionary index, root, native token or read grant reaches Dart.

Keep one route-local disposable choice owner and selected ordinal. After a
wrong pick, keep the five options visible through the existing shake/haptic
feedback and same-position reshuffle; show the remaining attempts, never an
empty option frame or red/X answer mark. Retain wrong-picked words only in
Dart for the current position, render them grey and reject their selection.
Clear those references on position advance, exhausted-quiz restart, cancel,
hide and dispose; retire the old choice owner when its replacement arrives,
and dispose late replies. Keep correct-answer feedback unchanged. No history
beyond that position, restoration, word-derived identifiers, clipboard or
diagnostic words/hashes. Dropping Dart, layout, semantics or transport
references is not erasure. Android options have ordinal-only accessibility;
iOS keeps the native word-title label without an extra word value/hint or
word announcement. Wrong-picked options append public unavailable state to
that label, expose disabled state and have no button, tap or keyboard action.
Feedback adds no selected or checked semantics. Announce only public remaining
tries after a wrong answer. Flutter sets no per-node Android data-sensitive flag. On
API 33 and lower that is the same accepted W delta: non-tool services can see
ordinal-only nodes. On API 34 and higher the decor view's
`filterTouchesWhenObscured` marks the tree data-sensitive, and non-tool
services received no Flutter nodes in an emulator measurement.

The same setup parent's quiz protection scope starts before W release and
continues through feedback and between reads. Transient OS cover preserves that
exact setup parent and its original deadline and attempt budget, but disposes
the word/choice display and selection and releases idle/wake holds. After the
old borrow's settled cleanup, `resumeDisplay` issues a fresh public revision
without waiting for visual readiness; a fresh one-use borrow still requires a
safe foreground and the global cover's normal release. A consumed answer is
applied exactly once before refreshing. Each word position keeps the same five
options for this draft, reshuffled on retry/resume, so comparing sets cannot
isolate the answer. Rust caches only four distractors per issued position and
reconstructs the answer from the draft's word. Only the active five-option set
keeps an answer, in displayed order; advancing, terminal outcomes and issuance
errors erase that set. Completion also erases the distractor cache. No fixed
slot or kept position marks the answer. Actual background, screen-off, Lock,
capture, detach and owner replacement still retire setup independently of Dart progress.
Settings phrase display instead ends on transient cover once its words were
revealed; the same route's show-again action must authenticate a fresh
`launchPhraseView`. Before reveal, native keeps the original bounded grant
until the global cover releases.
Native cleanup uncertainty keeps
the unavailable fence and preserves the specific capture/exposure cause.
Use the [closed quiz protocol](ARCHITECTURE.md#backup-quiz-boundary).

Back from revealed words, the quiz, confirmed backup, or a nonempty restore
draft first asks whether to discard setup. Keeping it preserves the same owner
and content; OS/capture/lifecycle retirement bypasses this prompt. Confirmed
Back retires the local word/quiz surface before requesting exact native cleanup.
Repeated cancellation joins one native receipt and does not republish the retired
surface during widget disposal. Setup shows public Welcome immediately with
its actions disabled through cleanup and any required inventory observation.
After three seconds it offers public restart instructions; this timer does not close
an owner, release the OS privacy cover, or grant another private action. A late
authoritative receipt resumes the normal return. A failed or malformed cleanup
receipt keeps custody blocked and opens recovery guidance without another read
against the unconfirmed native storage owner.

Verify paired native/Flutter accessibility,
capture and keyboard comparisons on the same public fixture, device/OS,
viewport/scale/locale, IME/provider and tool/non-tool observer configuration:
three cold and three warm alternating pairs. An independent reviewer pins
the harness/thresholds and live controls succeed before and after. Compare
each node/event field; the Android ordinal-only visibility delta above is the
sole exception. Cover feedback, exhaustion/show-again, 24 rounds/Save, large
text/tablet, capture/recording/mirroring/Recents/switcher and absence of input,
autofill, learning and clipboard paths. Use the assigned physical iOS VoiceOver
procedure and sanitized RAM-only observations, retaining no word image/audio/
tree. Host tests do not establish this gate. No heap/owner-zero study is required.

### Flutter recovery-word entry

Recovery entry, its suggestions and indexed View entered editing sheet use Flutter.
This input exception is separate from native-to-Dart word display. The public
English BIP39 dictionary is fixed to the existing Rust dependency's ordered
2,048 words. The transient owner holds at most 24 mutable dictionary indices and
one lowercase ASCII prefix of at most eight characters. Never assemble a phrase
string, serialize the owner, restore it, or add clipboard/undo/edit-history paths.

Use the existing value-free `VaultSecretTextField` purpose button with a visibly
clear prefix and excluded accessibility value. Block paste, selection and text
actions; keep correction, suggestions and personalized learning disabled. The
recovery field explicitly hides iOS keyboard accessories. Keep Flutter autofill
disabled while applying the native recovery editor's `oneTimeCode` content type
after the secure input is attached and before it becomes first responder. A
retired, unfocused or replaced client must not show after that asynchronous OS
setup. Do not enable an autofill configuration or group
to obtain that native trait. This per-field policy excludes the app-password
entry's existing keyboard accessory behavior. The suggestion buttons expose
only their ordinal to accessibility, and entered-word
cells expose only their position. Closing the sheet preserves an unfinished
prefix; selecting a position erases that prefix and the selected word and tail,
without prefilling an old word. The same-condition historical
visible-Flutter-field experiment exposed typed text
to Android accessibility-tool services. The purpose-button approach loses the
native edit role; host semantics tests do not prove device/service behavior.
The Android keyboard's microphone visibility must be checked with the actual
provider because Flutter exposes no private IME option for the former native
no-microphone hints. Do not claim dictation recording prevention on either OS.

After the setup credential check, native publishes `restoreInput`. A fresh
random input operation and 32-byte one-use capability bind the exact setup ID,
generation and revision. `recoveryInput.submit` sends only 48 bytes of big-endian
indices (each 0–2,047), once, through the existing 4 KiB secret channel. Native
adopts synchronously before packet erasure and Rust checks the checksum and
stores under the existing setup authorization, attempt budget and worker drain.
Replies contain only fixed statuses and correlation metadata; no input returns
from native. A checksum rejection consumes the capability and erases native
indices; Start over creates an empty Dart owner and a fresh capability.

Word 24 closes the keyboard on the same input page. Continue erases the Dart
draft before awaiting native and keeps constant, inert page paint until the
existing setup termination exchange settles. The submitted indices and
capability stay in the input owner until native replies or input retires,
whichever comes first, and are then erased.
Native refuses a request that arrives under transient cover with
`vault_inactive` before its token check; that refusal moves the indices back
into a complete draft with the same capability, and Continue needs a fresh tap
after the cover lifts. A refused first admission issued no capability and
retries with a new operation after return. The existing app-wide privacy
cover gates admission. Transient OS cover conceals the exact restore-input
owner without replacing its draft/capability or changing its deadline. Actual
background, screen-off, Lock, capture, cancellation, expiry or owner replacement
retires input immediately and joins exact native cleanup.
Unless the [screenshot shield](#ios-screenshot-shield) is confirmed, an iOS
screenshot interrupts restore input with screenshot wording that does not claim
words were captured: native cannot distinguish empty from partial Flutter input
before submission. Do not add an input-progress
RPC or per-route rendering acknowledgment to make that distinction.

This approach leaves Dart/framework/IME memory residue that cannot be
reliably zeroized. Erase every owned mutable index, token, submission and packet
buffer on success, rejection and cancellation; reference retirement is not heap
erasure. See [Flutter extra-word entry](#flutter-extra-word-entry) for its separate exception.

### Flutter extra-word entry

Flutter owns the hidden-vault entry page and its two transient, obscured fields.
Use the value-excluded `VaultSecretTextField` input client. Its static purpose
button activates editing; it deliberately exposes no native editable-text proxy
or entered value. This changes the screen-reader field role and requires actual
usability verification. It has no `EditableText`, undo history, restoration, autofill, clipboard actions,
suggestions, personalized learning or handwriting. Input stays raw: do not trim,
case-fold or normalize in Dart. Bound each field to 1024 well-formed UTF-16 units
before retaining a platform edit and 256 raw UTF-8 bytes for submission. Active
composition blocks submission. Rust retains NFKD comparison, its 1024-byte
normalized bound, hidden-context selection, authentication and the shared
attempt policy. Flutter cannot establish that an extra word is correct.

Begin only after the existing global privacy cover is released. Bind each
submission to the current native-issued 32-byte one-use capability and existing
operation ID. Encode the pair once through the bounded secret channel. Clear
and seal both editors synchronously before async work; wipe owned source,
packet and native direct buffers on every exit. Keep the same page frame and
disabled field shapes while checking, retaining only the two bounded UTF-16
mask counts in the UI, never submitted text or counts in the route controller.
Keep the counts behind the existing opaque cover during temporary inactivity
(such as system authentication), so checking resumes with the same masks.
Clear them on result, retry, cancellation, real background (`hidden`/`paused`)
or exit. Typed values still retire immediately on inactivity or cover. A retry
replaces only the field slots with fresh editors and a fresh
capability. Privacy interruption, cancellation, Lock
and disposal retire the editors/capability and request existing verified native
cleanup. Ambiguous cleanup blocks further input and wallet actions.

Typed text can remain in Dart memory until reused and cannot be reliably wiped.
Engine/IME copies and codec internals cannot be reliably erased either.
Android holds the root, the 80-byte protected record and the PIN in heap
`ByteArray`s cleared with `fill(0)`; copies the JVM garbage collector already
moved can remain. The iOS biometric presence item is never copied into an
app-owned buffer; its OS-returned immutable CFData is a non-secret presence
proof that is released, not erased.
Zeroization claims apply only to explicitly owned mutable buffers. Accessibility value exclusion,
keyboard configuration and global capture protection require actual platform
verification. Host widget tests alone do not establish OS/IME/service behavior,
screen-reader usability or physical-device custody acceptance. Public-fixture
input is kept outside recordings and retained accessibility observations.

## Authorization and shared attempt budget

Unlock, duplicate checks, credential changes, deletion, credential fallback for
biometric removal, signing, account-QR disclosure and recovery-phrase viewing share
one durable attempt budget. Opening or dismissing a prompt costs nothing.
Rust durably reserves and reads back an attempt (with the clock and installed
vault files) before it compares a submitted credential.
A valid credential refunds its reservation and clears historical failures at
most once per hour across all vaults. A success with no remaining history does
not consume this reset opportunity. Within the hour, only the current reservation
is refunded. Unmatched duplicate probes and interrupted reservations stay charged.
This policy deliberately lets a holder who knows one vault credential erase
other vaults' shared failure history once per hour. Compared with refunding only
the current reservation, this restores an additional allowance of five failed
submissions without a wait after each reset; it does not limit the holder to one
additional target guess per hour. The persisted one-hour reset cooldown and the
unchanged shared delay ladder bound this allowance.
The direct OS-biometric Settings paths do not submit a vault credential or
reserve a credential attempt. Their narrowly scoped authorization is specified
below; it never authorizes signing, account disclosure or phrase access.

Failures one through five add no wait; the sixth adds 60 seconds, the seventh
five minutes, the eighth fifteen minutes and every later failure one hour. One
historical failure decays per elapsed hour. The native clock includes sleep and
records boot identity. Reboot or same-boot clock regression restarts the
remaining wait and, if a prior reset exists, restarts its one-hour cooldown.
iOS has no public per-boot identifier, so its boot identity is the kernel boot
time, which can move when the wall clock is set; such a change counts as a
reboot. It never shortens a wait: the remaining wait restarts from the last
checkpoint and failure decay restarts.
Persist the advanced checkpoint before showing its countdown. Seal the
100-byte plaintext under the root key to produce a 128-byte checkpoint.
The authenticated reserved tail of the plaintext stores
a reset-present marker and monotonic reset time; an all-zero tail means no prior
reset and remains readable. A missing or unusable checkpoint beside occupied
slots starts at maximum delay and a new one-hour reset cooldown, never a fresh
budget.

Signing, account-QR disclosure, recovery-phrase viewing and the account QR with
Quantum-Safe keys require a fresh credential for the exact selected vault.
Signing and both account disclosure choices follow the per-vault
authorization policy below; recovery-phrase viewing still requires any enrolled
biometric check. Bind one intent—signing request completion (read purpose 3 for
ordinary, shared, ordered and voting finishes), phrase viewing (4),
account QR with Quantum-Safe keys (6) or verification-only account
disclosure (kind 8)—to the existing
immutable operation token, vault ID, slot generation, document generation,
network, activation and viewing generation. Another vault's valid credential
is a charged mismatch and never changes selection.

For signing, phrase viewing or the account QR with keys, after attempt
settlement Rust issues a random 32-byte one-use read grant.
It releases secret material once for only that intent and unchanged session.
Rust binds Quantum-Safe keys account disclosure to its purpose-6 read, allowing one
reveal call with a record whose bytes have the same SHA-256 digest as the
record it released, for that purpose, before the
grant's deadline and only while the wallet action the read's credential
authorized is still current: the same vault, slot and document generation,
network, activation and session. The grant is published only if that action is
still current when the read completes. Any later read, Lock, other vault or
session, or rewrite of the selected vault ends it, and so does releasing or
cancelling the read's token. Each reveal call takes its grant exactly once,
before pointer or length checks, so argument refusal uses it up too. The call
checks that same grant after the network and selection. A copy of the record kept after its reveal, kept
across Lock, or released for another purpose, reveals nothing. The purpose-6 read
releases the seed once to derive the selected account's post-quantum
public key 0 (ZIP 333 initial `[0, 1)` single-key restriction) and sign only
its locally derived account binding
([keys 23 and 24](../crates/vault-protocol/PROTOCOL.md#quantum-safe-keys)) and
returns only the account QR of the selected viewing export that carries them,
which is neither stored nor logged. Ordinary account-disclosure authorization
permits only the selected viewing export and grants no protected read or
signing authority. Lock, cancellation, expiry or selection change revokes it.
For receive disclosure, see [Quantum-Safe receive address](#quantum-safe-receive-address).
Read purpose 5 has no producer or accepted raw intent; the remaining read purposes
retain their numeric values.
One explicit signing
approval asks once for all members it covers. Closing the prompt before
submission returns to the same immutable review without a signature.
If the 120-second approval window expires before signing, drain credential
work and grants and roll back only the exact authorization lease. Require a
new slide, fresh credentials and a new 120-second window. Every approval
attempt, including one after the prompt was closed before submission, opens
its own 120-second window; the review stays the same immutable request, and
its request lifetime and expiry are never extended. A consumed lease
or unconfirmed rollback cannot authorize a retry. Rust owns this window on the
[sleep-inclusive clock](ARCHITECTURE.md#auto-lock-lifecycle) native reports with
the approval, the signing call, the first display and each lifecycle event. A
signature is shown only if its first display happens inside the window.
Network-switch and hidden-passphrase tokens permit only their narrow
reads and cannot authorize signing or phrase display.

### Signing and account-disclosure policy

**Ask before signing** is native-authoritative and stored per vault. Its two
choices are the vault credential alone (the default), or that same credential
followed by the enrolled biometric. There is no biometric-only choice. The
second choice is available only while Extra security is enabled for that vault.
The same policy governs explicit account-QR reveal; it does not change unlock,
phrase viewing, credential changes, removal or biometric configuration.
Hidden contexts inherit the selected base vault's credential and policy while
authorization remains bound to the exact hidden viewing identity.

Changes to this policy require the exact selected vault's fresh credential and
any enrolled biometric, independently of the current signing choice. Native
code commits and reads back the choice before acknowledging it. Flutter sees
only the non-secret authoritative choice and availability; it cannot select or
omit a factor in an authorization request. An unreadable or uncertain policy
cannot silently select the credential-only default.

Explicitly disabling Extra security atomically commits the credential-only
choice for future actions before acknowledging the change. Confirmed biometric
invalidation retains the retirement rule below. Cancellation before publication,
temporary lockout and provider refusal do not change the persisted choice.
After a verified policy write or verified removal, report success even if
interrupted before delivery. Uncertain storage still blocks. None of these
transitions may downgrade an admitted action.
This dependent policy reset belongs to the explicit biometric-removal action
below. A direct **Ask before signing** policy change still requires the fresh
vault credential and any enrolled factor.

If an admitted signing or account-reveal action captured credential then
biometric and discovers confirmed enrollment invalidation, retire the factor
but end that action as unavailable, without a signature, QR, retry, replacement
owner or renewed deadline. Only future fresh actions use credential-only. Show
the enrollment-change notice and the new policy/Extra security state in
Settings. Unlock, phrase viewing and security changes retain the existing
confirmed-invalidation continuation rule below.

Capture the policy under the exact native operation and selected identity.
Cancel, authentication failure, background, Lock, expiry and owner replacement
cannot publish the QR or a signature. Changing the policy cannot downgrade or
renew an admitted action. The shared attempt budget, original deadline and
intent-bound one-use signing read grant remain mandatory.

### Biometric second factor

Biometrics are optional and OFF by default. Outside their Settings toggle they verify a separate per-vault
challenge after the vault credential succeeds whenever that operation requires
the second factor, on the same native operation and deadline. During unlock,
cancellation, temporary lockout and unavailable hardware return explicit retry
guidance without automatic resubmission or retiring enrollment. Other protected
actions end without removing enrollment or renewing their deadline. Confirmed
invalidation retires the second factor and successful unlock reports that fact,
allowing the already verified first factor to continue. Re-enrollment requires
a successful OS prompt after the required vault credential in setup. Settings
enrollment while that exact vault is open follows the exception below.

Android accepts only Class 3 (`BIOMETRIC_STRONG`) with a per-use Keystore
`CryptoObject` and enrollment invalidation enabled. The key is separate from
the custody key. Removal of one of several enrolled biometrics may not
invalidate it. iOS uses a separate device-only item bound to
`.biometryCurrentSet`, exclude device-passcode fallback and create a fresh
context for every check.

### Settings biometric authorization

While the exact selected vault is open, turning biometrics on goes directly to
a fresh OS biometric prompt. It does not ask for the vault PIN/password or a
separate confirmation. Turning biometrics off first verifies its existing
enrolled factor against the current binding, without automatically retiring an
invalid binding during that check.

Only confirmed biometric unavailability, invalidation or lockout permits a
fresh selected-vault credential instead. User/system/app cancellation, a failed
match and noninteractive-context errors do not permit fallback. Unknown or
malformed storage state fails closed. The fallback retains the shared durable
attempt budget and exact selected-identity comparison; it skips only the
unavailable biometric check for this removal, returns no signing/read/export
authority and drains its native continuation before removal.

Capture the native storage owner, vault identity, selection/mutation, window and
one 120-second deadline at toggle admission. Fallback and foreground return do
not renew it. Revalidate these bindings before removal and native readback;
hold the owner until every accepted OS/worker/token cleanup has drained.
Cancellation, background, expiry or replacement revokes further work. A late
successful enable retires its exact newly owned enrollment before completion;
uncertain release, retirement or readback blocks storage. Only authoritative
native readback may update the Settings switch. Signing, account QR, phrase
viewing, credential changes, deletion and direct signing-policy changes keep
their existing fresh-credential and enrolled-factor rules.

The Prepare screen-lock check is advisory only: Android
`KeyguardManager.isDeviceSecure`; iOS
`LAContext.canEvaluatePolicy(.deviceOwnerAuthentication)` without evaluation.
Only `passcodeNotSet` is "not set" on iOS; other unavailable states are unknown.
It never gates setup, Home, review or signing.

### Entry, addition, credential change and removal

An occupied store exposes only PIN/password entry under the native
authorization owner. Addition starts from an opened vault's Settings action,
which opens the public addition explanation and Welcome without retiring the
selection. Back returns through the explanation to Settings before native
transfer, without authentication. A full precheck can likewise return to the
opened source's Settings without entering setup. Welcome reads public capacity,
then native atomically transfers the exact selected-vault action into a keyless,
post-lock, one-use setup ticket and locks the selection.
Both native recovery paths and Rust kind-6 reservation consume it. Locked
inventory alone grants no setup authority. Empty storage retains ordinary
Create/Restore. No setup token crosses Dart.

Before recovery claims that ticket, Back from preparation returns to Welcome
within the same locked addition session. Deliberate cancellation from credential
setup, revealed words, the quiz, confirmed backup or restore input first drains
the exact admitted native/Rust attempt. While cleanup is pending, public Welcome
has no actionable setup authority. Only confirmed cancellation with no durable
publication, unchanged selection/network activation and healthy storage/capacity
may issue one fresh pending setup ticket for that same addition session. The
consumed ticket is never revived; duplicate or stale completion cannot issue
another ticket. Keep going retains the current attempt and issues no ticket.
Errors, malformed receipts or uncertain cleanup issue no successor.

The retry permission lives only in native/Rust and holds no key or permission
to open, read, sign with or modify the existing vault. No ticket or retry
capability crosses Dart. After exact cleanup, an explicit Create or Import
from the same Welcome may consume the new ticket without asking for the
existing vault's credential. Recheck capacity at admission and final add. The
source vault remains locked throughout all retries; cancellation never opens
Home or reuses a consumed claim.

Exiting the addition through Welcome Back or another route, actual background,
device lock or the existing auto-lock retirement, selection or network
replacement, storage/capacity failure, uncertain cleanup or process death
revokes all remaining retry permission. Forward navigation from Welcome into
its setup flow is not an exit from this addition session. A completion arriving
after retirement must drain without issuing a successor. Return to the existing
vault uses ordinary fresh credential entry and its normal Home proof. After
revocation, another addition requires fresh authorization; public inventory or
a remembered Dart mode never restores permission. Temporary OS credential
prompt inactivity follows the existing lifecycle classification and cannot
extend or revive a retired session.

An addition transfer may reuse explicit Lock's `publicFramePainted` hint only
after Flutter has painted its opaque, callback-free public Welcome.
The initial Welcome drops any outgoing private page before that frame and waits
at most 100ms; absent current paint proof, the transfer uses the required cover.
The hint omits only the transfer's transient logo plate, grants no native
authority and cannot release an existing OS, capture, background or fault cover.
Native transfer admission, retirement, capacity and stale-result checks remain
mandatory. Transfer failure restores the required cover.

Setup confirms and checks the new credential before word display or optional
biometric enrollment. The method-page biometric switch is the explicit
opt-in. After the confirmed credential passes its native check, invoke the OS
prompt directly without a second opt-in page. During optional setup enrollment,
cancellation or temporary failure continues without biometrics after exact pending-enrollment
cleanup, with a Settings reminder; storage or uncertain cleanup fails closed. Any
enrollment binds durably to the exact vault identity before publishing the
wallet document. Android forces the temporary biometric binding file before
atomic replacement and its parent directory afterward; removing that record
also synchronizes the directory before acknowledgement. iOS publishes the
binding synchronously through Keychain. If document publication may have
occurred, failure or a missing ACK preserves the required factor; retire it only
after proof that publication did not occur. Home opens only after durable
storage proof, a fresh native open and inventory check. Pending setup has no
wall-clock expiry, but explicit exit, actual background/lock, selection
replacement or process death revokes it. A charged duplicate-credential result continues only within that same
admitted flow using a fresh one-use token.
Finite native action/drain budgets and the shared attempt budget still apply.

Capacity is checked at Welcome, under native transfer ownership and again at
final add. Early full refusal preserves the opened source; late refusal after
locking returns to credential entry. Never replace existing slots to admit a
new vault. A holder of one credential can fill available slots and infer prior
occupancy from successful additions; this is an accepted limitation.

Credential changes verify the current credential and any biometric, then probe
the replacement against every other slot under the shared budget. The verified
current credential opens one 120-second change window; when it ends, native
closes the change as expired whatever phase is shown. Adding a
vault likewise refuses a credential that opens another slot.

Removal requires a distinct native final intent, the exact selected vault's
credential and any biometric. It binds vault ID, slot and document generations,
zeroes only that slot and preserves every other slot byte. It never deletes the
shared root key or runs automatically after a fault. Cancellation before commit
removes nothing; a durable or uncertain write drains to a truthful terminal
receipt. Dart accepts only the exact receipt and shows the same close/reopen
surface regardless of remaining occupancy. No forgotten or locked vault can be
removed without opening and re-entering its own credential.

Removal support diagnostics may retain only the first failed phase as a fixed
enum and, where available, a raw Keychain/native status number. Exclude payloads,
attributes, addresses, seeds and provider text. If the last slot is removed,
reset empty selection to Mainnet only after exact cleanup; failed or uncertain
cleanup remains blocked.

If all credentials are forgotten, the app cannot add, restore or delete a
vault. Recovery uses the words on another prepared offline signer. Reinstall is
an app reset, not an automatic storage repair or proof that Keychain/Keystore
material was erased.

## Native ownership, lifecycle and secret memory

Native coordinators and Rust share the same request/session owner. Every
operation binds an exact opaque ID, generation, selected vault and foreground
owner. Deadline-bearing requests retain the original captured monotonic
deadline; authorization cannot renew it. Each signing approval attempt has its
own protected-action window under the
[signing approval rule](#authorization-and-shared-attempt-budget). Untimed
setup, recovery/passphrase input, retry-ready authentication and successful
phrase display instead retain their explicit finite action and cleanup budgets. Custody admission invalidates
older camera/generic ownership without changing the immutable review being
signed. Stale callbacks, handles, receipts and cleanup cannot affect a
successor.

A successful fixed native begin result has a nonzero token; every documented
failure has a zero token. A rejected known handle cannot reset another review.
Unknown or malformed begin output has no confirmed lease, faults custody and
never triggers a broad-reset fallback.

Conceal content on every interruption. Actual background retires private work
except as specified under [Auto-lock](#auto-lock-and-background-privacy).
Phone lock, capture-policy termination, explicit discard and owner replacement
retire the exact operation. Expiry retires the authority whose deadline elapsed.
Terminal cleanup waits behind running native work, erases owned answers and
buffers, detaches the exact owner and reaches its acknowledgement before
replacement custody. An unknown begin, delivery or cancellation result, or
failed cleanup, latches a custody/storage fault; never broad-reset a possibly
different owner. Mutex poison is process-sticky. Only terminal cleanup may
detach and erase poisoned state, and the process must restart before further
custody work.

Receive-address verification reports its exact work registration and cleanup
faults to the Rust viewing owner. An unknown registration-end receipt is a
cleanup fault, including when the other cleanup already succeeded; the hidden
acknowledgement must report that failure. Lock and owner replacement cannot
clear the fault. The [registry contract](ARCHITECTURE.md#private-work-cleanup-registry)
does not replace other features' existing native cleanup gates.

Signing and recovery work use serial native workers. Expensive validation and
signing occur outside viewing/session locks; generation checks fence
publication. Exact lease abort is allowed only for the accepted owner. Flutter
must hide revoked content and acknowledge the same ID before native releases
the presentation root. Duplicate callbacks within one inactive interval do not
trigger independent reset.

Secrets may exist in native/Rust memory during authorized work. Minimize copies
and lifetime; zeroize every owned secret buffer on success, error and
cancellation. Do not promise erasure of compiler registers, framework/OS/FFI
copies, dependency allocations or data after OS compromise. Lock, actual
background, timeout and cancellation revoke pending approval immediately
and retire the affected private work. Clear its owned secret buffers as
that work drains. The configured Auto-lock delay of 0, 30 or 60
seconds limits how long the session can resume without unlocking. It does
not set a deadline for erasing in-flight references.

Seed generation and signing randomness come from the native OS CSPRNG.
QR input and request IDs cannot select them. Deterministic seeds/RNGs are test
only.

A failed Lock requested by the user keeps its admission fence and requires a
deliberate retry before new custody work. When only the app lifecycle requested
Lock, one foreground return may wait behind an in-flight attempt and retry it
once after expiry. Starting that retry consumes the request; expiry alone never
schedules another attempt. When a user Lock request overlaps it, the user request
takes precedence and a failed attempt requires another user request.

Retirement still owed by that exact owner is paid when its
accepted work and references drain; erasure does not turn the failed attempt
into a successful Lock or issue its receipt. A faulted signing-work ledger
causes terminal erasure of the process-owned session/viewing roots while its
fault and exact outstanding work accounting remain latched.

An in-flight native/library call can retain its own secret references until it
returns. If it never returns, those references and any cleanup waiting on that
call can remain in process memory until process termination. Vault does not
forcibly end that call or terminate the process to enforce an erasure deadline.
This is a residual memory-lifetime risk, not successful cleanup; the admission
fence/fault continues to block replacement custody work.

A waiting signing close has a visible end on both platforms. Rust arms one
notice deadline for it at the 120-second protected-action cap, the budget of the
native work it waits behind. Work still draining at that deadline
sends the [`cleanupDelayed` event](ARCHITECTURE.md#signing-cleanup-notice),
repeated to each caller that joins later. A close parked behind review
preparation, commit or a response frame that has not returned gets the same
notice. The notice is not a cleanup result and does not
latch the cleanup fault, which is process-sticky and would prevent recovery
from a late settlement. The installed owner keeps refusing new requests, and
the response stays hidden. Flutter shows that closing is taking longer than
expected and advises closing and reopening the app. The drain has no expiry:
only the real settlement completes the close. Late success recovers without a
fault, and failure latches the existing cleanup fault.

## Bootstrap inventory and custody faults

Dart's [WalletSessionProjectionOwner](../app/lib/features/wallet/state/wallet_session_projection_owner.dart)
owns received session/inventory facts, display publication generations, public
vault counts and storage-problem projections. AppController retains native work,
OS-event classification, read scheduling, private-operation admission, cleanup,
presentation timers and route changes. The projection observes those current
coordination facts without creating another session or authentication cache.

`vaultInventory` returns only `empty`, `locked`, `missing`, `inconsistent`,
`corrupt` or `unavailable`, plus the known profile for locked storage. It cannot
read secrets, initialize/delete keys, repair storage, reset sessions or launch
authentication. `locked` means admissible occupied storage, not an authenticated
document or session. Only definite not-found establishes absence. Provider,
authentication, decode and unknown-format errors preserve data and fail closed;
they are never empty storage or a credential mismatch. Inventory does not read
the attempt checkpoint, so an unusable one never makes storage `corrupt`; it
follows the attempt-budget rule after authentication.

`vaultInspect` requires `{version: 2, operation}`. Native validates and removes
the fresh child `operation` before checking the purpose arguments. Version 1
credential envelopes carry any `needCredential` steps and the terminal
`done` or `failed` step. The version 2 inspection payload in `done.result.value`
reports `opened` after confirming the selected slot key and live viewing
identity, `observed` for a non-locked inventory, or `cancelled` after deliberate
cancellation and drain. Dart also accepts a cancelled credential outcome
with a null value as cancellation. Only `opened` authorizes Home. Initial loading may
inspect once. Cancellation requires an explicit retry. Resume or host
recreation does not automatically read protected storage again. Dart stores
no inventory-authentication cache.

Observe public inventory at cold entry, after protected-storage operations, on
actual foreground return and explicit retry. Temporary busy/inactive results
preserve the current surface and last verified public snapshot. Actual
background immediately revokes protected operations. Selection and display retention follow
[Auto-lock](#auto-lock-and-background-privacy). Native retirement or an
unconfirmed retained session returns to confirmed Lock/credential entry.
Returning from account, phrase, address or signing
pages does not perform another protected read.

Only exact native `vault_custody_missing` and `vault_custody_corrupt` results
from protected preparation/validation become typed custody faults. Generic
operation failures, malformed output, rejected QR data and setup failures do
not prove corruption. Validate the full authenticated 80-byte protected record
before installing viewing context, account disclosure, phrase display or
signing. Retain a confirmed fault for the process and block setup, scans,
account/phrase disclosure and signing; public `locked` cannot clear it. Never
delete, overwrite, repair or replace custody from a fault path.

Keep the first established protection profile for this process. Later empty or
different-profile observations block setup/key access; only an exact matching
public observation may recover that observation fault. This guard is not
persistent key attestation or anti-rollback evidence.

Recovery guidance distinguishes ordinary device/storage failure from possible
phrase exposure. Ordinary failure uses same-phrase recovery on a prepared
offline signer. Possible exposure requires a new phrase and verified asset move;
temporary restoration of the old phrase is only a migration mechanism. Guidance
has no key, deletion, migration, network or retirement authority.

## One custody record and derived networks

Build one production app without a network build flag. It starts on Mainnet;
Settings > Experimental may explicitly select Testnet for the same open vault.
Enabling Testnet requires fresh authorization with that vault's PIN/password and
the biometric factor required by its signing policy. Native code owns the prompt
and Rust verifies a one-use challenge bound to the selected wallet/session,
custody generation and source activation. Network-switch begin consumes this
proof even when the target is already cached. Neither a Dart toggle, an unlocked
phone nor earlier signing authorization can supply it. Cancellation, failure,
expiry and selection replacement leave the previous network selected. Returning
from Testnet to Mainnet needs no credential or biometric prompt.
The choice is process-only and is never persisted. A hidden vault and a
network switch never overlap: Rust refuses switch authorization and begin while
a hidden vault is open and refuses opening one while a switch is pending.
Android (`AndroidWalletSession.kt`) calls `relay.begin` before reserving
`ScopeKind.NETWORK`, while iOS (`VaultStore.swift`) reserves
`storageGate.reserveOwner()` and binds the base cache via
`vault_network_bind_current` before starting `protectedRelay.beginSwitch`.
Settings keeps the Testnet toggle visually available for an open hidden vault,
but interaction opens the shared restriction sheet instead of switching networks.
The switch also requires an open, idle viewing session with no live request,
address or scan owner. One canonical Mainnet custody record derives both networks by
explicit native ZIP32 intent; QR bytes never select a network or custody
namespace. Do not inspect, migrate or adopt old Testnet or single-record
identities. An empty store cannot switch.

Cold entry installs Mainnet viewing data. Same-process Lock preserves the
process network. The first uncached switch reads the same selected slot once
under the network-switch token after the required Testnet authorization,
validates source identity and generation, derives the target and erases owned
spending material. At most two base viewing contexts remain in memory; no UFVK
is persisted or exposed to Dart. Cached switches perform no protected read.
Activation publishes only after target readiness and owner/worker/render
barriers, increments the activation epoch and invalidates prior presentation
authority. Failure preserves the previous selection.

Cold open uses one actual protected read after the vault credential and optional
biometric. Native `begin -> prepare -> erase/release -> commit` installs a
viewing-only identity only after owned seed, entropy and derivation buffers are
cleared. The identity coherently contains network/account, Orchard FVK, all 128
Sapling DFVK bytes, transparent public key, account commitment, seed
fingerprint and TEX context. Comparing only account commitment is insufficient.
No Sapling spending or proof-generation key remains in the process viewing
context.

A prepared round owns a snapshot of the viewing identity binding. Finish
compares it against the freshly authorized identity by reference. Debug output
omits all binding fields. On drop each binding clears its own account commitment,
fingerprint, Orchard FVK, Sapling DFVK and transparent account public key.
This guarantee covers those owned arrays only. Other live viewing contexts,
compiler temporaries, dependency objects and previously scanned QR data have
independent lifetimes.

### Quantum-Safe receive address

On Mainnet and Testnet, anyone with access to the active, unlocked vault
can display its address. Repeated disclosures and public payments to that
address are linkable. Display grants no signing or account QR authority.

During viewing installation, hidden open or an uncached network
switch, Rust derives the account-0, external key-0 Quantum-Safe receive address
from that same existing seed, before erasing the seed and material. Only its
zeroizing address string stays beside the matching viewing identity; no PQ
public keys, secret keys, signer, QR matrices or serialized display are cached.
The identity and address become ready atomically after token, origin, network,
activation and generation checks; failed or cancelled derivation publishes neither.
No keygen runs under viewing/session mutexes. A cached network return or hidden
close rebinds its own retained pair to the new active generation.

Opening My address makes one read, viewing export kind 2, which returns a fresh
shielded address and this Quantum-Safe address together. The read captures the
selected base or hidden pair with a counted disclosure claim, renders outside
owner locks and rechecks publication authority. It requires no credential,
protected read, seed derivation or keygen. If either address is unavailable, the
read returns neither. Dart receives both addresses, including the one the user
has not selected, but paints that one only when the user selects it or swipes
toward it. Switching between them makes no native call and keeps the same
shielded address; Rotate makes a new read. One display id and one lease cover
both addresses, so closing erases both. The existing private
presentation owner, hidden-frame ACK and cleanup apply to the display. Lock,
selection/deletion retirement, faults and whole-owner cleanup drop address pairs
with their identities and reject late publication. Inactive/background admission
revokes display immediately. A base identity retained during the existing
auto-lock grace retains its address, but cannot disclose it while inactive;
expiry clears both. Hidden retirement erases the hidden pair and restores the
retained base pair only after the close drains. No address is persisted or logged.

### Account profile and disclosure

The canonical profile is Orchard + Sapling + P2PKH. Signing re-derives and
compares the complete identity. Current policy permits verified owned Sapling
spends, zero-value padding, and owned or external Ironwood/ordinary transparent
destinations with exact receiver/script binding. Refuse external Sapling
recipients, new Sapling funding and net Orchard inflow for every canonical
payment child. On NU8 also enforce the [Sapling source
restriction](../crates/vault-protocol/PROTOCOL.md#pool-policy) during
preparation and fresh validation of each child. Ordinary receive addresses
use only Orchard. See [Quantum-Safe receive address](#quantum-safe-receive-address) for the separate option.

The [pool policy](../crates/vault-protocol/PROTOCOL.md#pool-policy) permits
only its individually verified, unrecoverable zero Orchard counterparts to
remain opaque with positive Sapling input. Recoverable memos never use that
exception. An opaque count does not establish empty or random ciphertext;
deliberately unrecoverable ciphertext may carry arbitrary bounded bytes.
Native review JSON is checked against verified facts when generated.
Approval binds the immutable native request owner and its original bytes;
it does not accept a caller-edited review JSON as signing authority.

Account QR disclosure follows explicit reveal-button acknowledgement and warns
that the intended Vizor receives non-revocable viewing capability. Before QR
admission or publication, fresh native authorization verifies the exact vault's
credential and, when selected in **Ask before signing**, its biometric second
factor. This reveal-only authorization uses the shared attempt budget and binds
the selected account, network, generations, activation, owner and original
deadline. Cancellation or failure shows no QR.
The stored name is included in either account QR as informational key 21 (at
most 64 UTF-8 bytes at a valid original grapheme boundary); if no nonempty
prefix fits, including a first grapheme over 64 bytes, the native persona is used.
Hidden contexts use a stable, device-secret-derived persona name with the same
distribution as generated base names.
Empty stored base names use their own derived persona. Neither account identity nor
key 23 includes this label. No birthday or start height is added.

Plain account QR generation needs both the selected viewing identity and its
selected slot's name/derivation metadata, and reads no seed. The PQ account QR
path separately requires its existing authorized protected read to derive the
public Quantum-Safe keys; this is not authority held by plain reveal.
Credential verification releases nothing, derives nothing from slot plaintext
and issues no protected-read grant. It may authenticate/decrypt a slot inside
Rust solely to verify the credential, immediately zeroizing every owned
plaintext buffer on every exit. It derives no seed or key from that plaintext
and reports success or failure to the reveal flow. When a successful check
clears at least three wrong entries, Rust records the count (capped at 255)
in its security log owner and appends no byte to the native receipt. Ordinary reveal
authorization cannot release a protected record, be reused for signing or
phrase viewing, or borrow hidden-vault spending authority.

On both networks, [Connect](../app/lib/features/account/screens/connect_wallet_screen.dart)
defaults to **Shielded + Quantum-Safe keys** for base and hidden accounts.
Changing the selection alone discloses nothing. **Show QR** starts fresh
authorization for the selected export. Including keys requires a purpose-6
read and adds keys 23 and 24. **Shielded only** uses verification-only kind 8 and
omits both. Both account displays use local `protocolVersion` 1
([`ACCOUNT_DISPLAY_SCHEMA_VERSION`](../crates/vault-mobile/src/display.rs)).
This field is outside the account QR wire format.

Both account QR variants expose only bounded QR matrices to Dart. Keep UFVKs and raw account
payloads out of Dart and storage. Both variants use the same revocation,
hidden-frame ACK and cleanup barriers for private wallet data.

Creation and restore store the local `YYYY-MM` of setup. No screen shows it, and no
date or start height leaves the Vault: an offline clock and a fixed table cannot be
trusted to find every payment, so the importing wallet asks. Birthday data is private
wallet data.

## Review, signing and QR presentation

Derive review from the parsed transaction, never from host summaries. Show
and sign the same immutable request. Before approval, validate request,
network and account binding, outputs and commitments, amount, fee, supported
pool policy and all resource bounds. Verify input and change ownership at
this stage except for post-quantum claims that require the seed. For those
claims, run every seed-independent check and show the full address and a
notice that ownership will be checked at signing. Apply the
[own-address payment rules](#experimental-post-quantum-transparent-signing).
After authorization, recheck the approved review and prove all claimed
post-quantum input and output keys before the first signature. Unknown or
unsupported transactions fail closed. Never expose generic blind/hash signing.

Real shielded spends, including the account-bound governance authorization,
require a non-zero spend-authorization randomizer before approval. Verify the
randomized key against that randomizer and the selected account as usual.
Already-authorized zero-value dummy padding retains its independently verified
dummy identity and signature; it is not a real account spend.

After approval, native code consumes the exact lease, performs one freshly
authorized protected read, compares the full fresh identity and generations,
and revalidates every original PCZT and binding before signing once. Each
scanned [request](../crates/vault-protocol/PROTOCOL.md#vv-round-request)
requires its own review and fresh approval. Wallet tracks the steps of a
larger operation. Vault binds membership and order within each request and
releases only a complete response. Refusing a request during preparation
produces no signatures or response QR for it. Refusal cannot revoke signatures
already released for earlier requests. Vault never schedules, proves, finalizes
or broadcasts.
Clear owned transient signing material before publishing the response.
An approved Sapling response carries [durable proving and viewing
authority](#scoped-sapling-signing-responses). Keep its keys and
encoded bytes in zeroizing owners while the response is available for display
or replay. Clear them when the response owner retires and its outstanding
work drains.

Preserve the public PCZT/CBOR/UR wire and use the
[Vault-owned v1 hash domains](../crates/vault-protocol/PROTOCOL.md#hash-definitions).
Apply the bounds
and ownership rules in [QR_TRANSPORT.md](QR_TRANSPORT.md#bounds) and
[PROTOCOL.md](../crates/vault-protocol/PROTOCOL.md#encoding-and-limits) before allocation and during
reassembly, decoding, parsing, action execution and rendering. Request IDs and
checksums are transport bindings, not peer authentication. Vizor must verify
the signed response against its original PCZT and all scoped key relations.

The local signing review in [`RoundReviewJson`](../crates/vault-mobile/src/spend_api.rs)
uses schema 1 and profile `signing_request`. The envelope carries the
operation ID, request digest, network, account commitment, member count,
review binding, projected response geometry, purpose and content. Payment
and voting members use ordinals local to the request. The
payment member [`SPEND_REVIEW_SCHEMA_VERSION`](../crates/vault-core/src/spend.rs)
and voting member [`VotingMemberJson::new`](../crates/vault-mobile/src/spend_api/voting.rs)
both specify integer schema version 1.
Standalone payment reviews ([`_standaloneSchemaVersion`](../app/lib/core/review/spend_review.dart))
use schema 2.

Rust is the only validator of review content: it rereads the projected JSON
against the typed facts before native receives it. Kotlin and Swift read only
the identifiers, member count and projected response geometry they bind and
bound. Flutter decodes shape and bounds and never recomputes admission,
topology, flags or signing authority; for display only, it derives
presentation-only aggregate getters (`shieldedValueIncreaseZat` in
`SpendReview` and `NativeSigningRoundReview`, clamping net decrease to zero,
and `internalOutputZat` in `NativeSigningRoundReview`) by folding the
verified Rust pool balances or member values. The generated [review display
fixtures](../fixtures/README.md) pin the presented values to the Rust review.
Regenerate the shared review and response samples using the
[adapter fixture instructions](../fixtures/README.md#adapter-contracts).
The required Rust checks compare the same bytes used by Kotlin, Swift and Dart.
Dart receives only the response schedule and opaque aliases from native.

Ordinary and post-quantum signing use one [transport budget](QR_TRANSPORT.md#bounds).
Apply the [round member](../crates/vault-protocol/PROTOCOL.md#vv-round-request)
and [signature limits](../crates/vault-protocol/PROTOCOL.md#vv-round-response).
The [signing limits](../crates/vault-protocol/src/lib.rs) cap a round review
at 5,120 facts and 2,787,347 accounted bytes, the values the measured runs
used. Reserve that fixed byte budget before writing private reviews. Never
multiply it by the member or signature ceiling. The [serialized review limits](QR_TRANSPORT.md#bounds)
apply separately to individual payment reviews and the complete envelope.
The [response schedule](QR_TRANSPORT.md#native-signed-response-qr-conversion)
shares the receiver's unique-fragment and ingest-attempt budgets across
all offered QR densities and the repair tail. A repeated primary consumes
an attempt even when it adds no unique fragment.

### QR presentation and protected actions

Image ownership and capture/hidden acknowledgements follow the
[native scan presentation handoff](QR_TRANSPORT.md#native-scan-presentation-handoff).

The signing response has one completion action, **Done**
([`VaultSemanticIds.responseDone`](../app/lib/features/signing/screens/shared_request_screen.dart)).
It hides the response, ends redisplay and waits for terminal cleanup before
returning Home. Back keeps the response open. See the test
[Back preserves the current response and Done joins cleanup before Home and a fresh request](../app/test/response_redisplay_test.dart).
On cleanup failure, [`hideRequestResponse`](../app/lib/app/scan_routes.dart)
routes to the storage fault screen. A new scan starts a separate request
with no inherited approval or continuation state.

QR presentation does not expire with elapsed time and has no auto-close
preference. Background follows [Auto-lock](#auto-lock-and-background-privacy).
Explicit exit, replacement and privacy revocation retire the exact owner
through cleanup and hidden-frame acknowledgement.
Review/display retains no seed or spending key and carries no QR deadline or
remaining-time metadata. Protected reads,
authentication and signing keep a 120-second action cap.
Recovery/passphrase input, authentication-retry-ready state and successful
phrase display have no app timer, but their protected actions and cleanup
budgets remain finite. Follow [QR presentation lifetime](QR_TRANSPORT.md#qr-presentation-lifetime).
Extra-word input reserves only its platform capability and scope; start the
Rust passphrase context on submission. Retire an unsuccessful input attempt
before admitting a fresh capability, so correction time does not consume the
120-second protected-action budget.

### Experimental one-time address verification

One-time address verification is an explicit Settings opt-in and defaults OFF.
Rust owns its non-secret policy file and publication; native only relays
requests and runs OS protection callbacks. A busy refusal before a change
starts leaves the policy, stored preference and tickets unchanged. Once admitted, the change first sets the live policy to OFF.
Persist a pending marker before writing the new value. Remove the marker
only after verifying the write and publishing the requested native policy.

If the change fails, report the setting as unavailable and immediately
request OFF again. If native code cannot confirm OFF, retry on the next
bootstrap. On restart, a pending marker or a missing or unreadable value
keeps the policy OFF. Without a marker, use the last valid stored value.
If marker creation failed, that value may still be ON even though the live
policy switched OFF. A final unlink with uncertain directory durability
may conservatively recover OFF after power loss.

The account QR is independent and has no capability field; feature words do not
alter account identity or paired contexts, and changing the preference needs no
reconnect. With the setting OFF, native validation rejects one-time address
metadata before review, authentication or signing, including from an already
paired Vizor. Reject unknown request formats before review. Enabling preserves
all transaction, receiver, nullifier, change, ownership, resource and signature
checks; it does not permit blind signing or one-time-note voting. Standard
signing and voting remain independent. The derivation domain is reserved but
not formally released; report physical acceptance separately.

### Experimental post-quantum transparent signing

Post-quantum transparent (shown to users as Quantum-Safe) signing has no global
setting, persisted preference or setting-log event. Supported requests on both networks
use the ordinary credential, approval, ownership and consensus checks.
Status 32 and its setting-unavailable channel code are retired; unknown raw
status 32 is rejected, without renumbering any remaining status.
The separate [one-time address verification](#experimental-one-time-address-verification)
setting, persistence, publication and shared policy checks remain unchanged.

Mainnet and Testnet share the same PQ/Bonsai policy. The QR header selects
the decoder. Before protected retrieval, Rust checks the request against the
selected network and account, including the coin type of each PQ origin.
Signing repeats those checks and uses the same
[per-network NU8 expiry floors](ARCHITECTURE.md#validation-and-signing).
A ZIP 374 version 3 PCZT has no network byte, and Regtest
shares Testnet's coin type, so a Regtest request is reviewed and signed as Testnet;
its coins are not Testnet coins. The same signing owner enforces session,
lease, expiry, cancellation, privacy cover, cleanup and response rules.

Quantum-Safe payments use the same payment review and approval as every
other round. Hreview binds the member reviews, ordered effects, dependency
edges, values kept and total leaving. A spent Quantum-Safe coin contributes
to the Transparent pool. Its review row includes the input index, outpoint,
value, key commitment, key index and exact Bonsai digest. The child hash
binds the PCZT. Ordinary outputs occupy the first Transparent coordinates,
followed by Quantum-Safe outputs in consensus order.

[Rust](../crates/vault-mobile/src/spend_api/presentation.rs) derives the action,
headline and recipient count from reviewed roles and amounts and checks them
again when reading the review. These three display fields are outside the hash.
Native adapters forward the payment review and Flutter displays these facts.
At most 16 Bonsai signatures fit in one round. Rust selects the response
budget from verified inputs. A response cannot raise the pending receiver limit.

#### Linked Bonsai payment to TEX

One round contains the transfer A and payment B as separate v7 members.
A's scope-2 P2PKH output must be output zero and must be consumed by B.
B has one ordinary input naming A's v7 transaction ID and output zero and
one TEX output. Verify the account path, address and amount of the edge.
Only this output is intermediate. Claimed Quantum-Safe payments on A still
count as leaving. The review shows the final TEX recipient and both fees.
Revalidate both members and prove every input and output claim before the
first signature. The same lease covers the Bonsai signatures and B's low-S
SIGHASH_ALL signature. No partial response is released. Wallet checks B
against the signed A before broadcast.

#### Quantum-Safe account and output ownership

The account QR with Quantum-Safe keys spends nothing. It carries the selected
account export's network, account index 0, ZIP 32 seed fingerprint, canonical
Orchard + Sapling + P2PKH UFVK and account ID, plus public key 0 (ZIP 333
initial `[0, 1)` single-key restriction) in field 23 and its
[binding signature](../crates/vault-protocol/PROTOCOL.md#quantum-safe-keys) in field 24.
The single key lets the wallet construct and watch the receive address for index 0
(enabling scope 1 or additional indices requires a future `vv-account` version bump);
the UFVK still discloses the account's viewing authority. A hidden account uses
its native session's extra word for both the account export and these public
keys; the extra word itself is not included in the QR
([account producer](../crates/vault-mobile/src/pq_transparent_api.rs)).

Connect warns that Quantum-Safe payments are public on chain. The
[`AccountScreen`](../app/lib/features/account/screens/account_screen.dart) warning
([`ScreenCopy.accountQrAccessCaution`](../app/lib/core/copy/screen_copy.dart))
explains that anyone who scans the QR can see the vault's activity.

An ordinary review shows only ownership it has verified. A post-quantum one cannot: no
account data names a post-quantum key, so ownership needs the seed, and opening
the seed before the review would mean authenticating twice. Instead:

- Review runs every check that needs no seed. An output that carries a key
  origin for this account's seed is the host's claim that the account owns it.
  Review requires that origin's key to be the one the output pays, and ignores
  origins of other seeds or derivation ZIPs, as ZIP 374 asks. An origin of any seed
  whose coin type is not the PCZT's is still refused. Apart from verified
  zero-value Ironwood padding, review shows every output separately with its
  full address and amount. An output claiming this account's external (scope 0)
  key is labeled "Payment to your own address" and counts in the total leaving,
  even after signing proves the key. Ownership alone does not prove an internal
  return. Vault currently admits and re-derives only scope 0; it cannot prove a
  scope-1 origin and does not treat any post-quantum output as a verified return.
- In a payment, review treats a transparent output without a path as a
  recipient. If a path is present, review must prove ownership from the
  account's public key before labeling the return as verified. A failed
  proof refuses the payment.
- A move-in forbids paths on transparent outputs. Each transparent output
  must match a verified input script. Review labels the match as a verified
  return and refuses the move-in on any mismatch.
- A proven transparent output is shown as the account's own ("Transparent ·
  yours", "Back to you") whether its path is an external receiving address or
  a change address. Proven transparent and shielded returns count as kept.
  An own-address post-quantum payment counts as a recipient and in the payment
  headline; a move-in remains a move-in and includes that payment in its
  headline. A transparent-funded request that also pays another wallet's
  post-quantum address is reviewed as a payment, and its headline counts every
  recipient and own-address payment. The full address is shown for every output. Review warns when a
  returning transparent output's index is unusually high.
- The approved round binds the exact request, input values, fees, expiry
  and each output's kind, role, value and address. The fee and own-address
  Quantum-Safe payments both count toward total leaving.
- Signing, after authentication, repeats every check, requires the same hash,
  and re-derives the key of every spent post-quantum coin and of every claimed
  output. One false claim refuses the request before any signature exists, with
  `PqTransparentNotOwned` (`33`), so the screen can name the cause. A claim whose
  origin names a key the output does not pay is refused at review instead.

So no signature exists for a review that showed a false label. A host can make the
user approve a request that is then refused; it cannot make the vault sign one whose
labels are false.

#### Ironwood payments from Quantum-Safe coins

Shielding is restricted to this account. An external Ironwood output requires
a **Send** review, even alongside a verified return. A shielding approval
cannot authorize it. The signer derives the action from verified output roles
and checks the approved hash again before signing. The hash binds the action,
recipient, amount, fee and total leaving. The host cannot choose the action.

Review checks each action's value commitment
and recomputes the note commitment from its recipient, value, rseed and the
spend nullifier. Every funded ciphertext must authenticate as that version 3
note with the canonical empty memo. For an external receiver, Vault recovers
the memo using the note-derived encryption key, displays the full single-receiver
UA and amount, and counts the payment and fee as leaving. The public inputs
and net amount entering Ironwood remain visible on chain.

Only a note the account's external or internal Orchard viewing key opens
at the committed address and value counts as kept. A failed opening for
an owned address refuses the request. Even zero-value notes opened by the
account must have the canonical empty memo. All spends must be zero-value.

An external Ironwood payment is the
[one external recipient](#one-external-recipient-per-quantum-safe-payment)
of its request.

The post-quantum signature covers the fee and the whole Ironwood bundle except its
anchor, proof and signatures. The wallet supplies the dummy spend signatures.
Before approval and again before signing, Vault verifies the nullifier and
randomized key using the dummy spend's viewing data. It verifies each
signature against that action's Ironwood digest. Vault refuses a request
that still holds a dummy spending key. The network checks the anchor and
proof. Review ignores outputs proven to hold nothing, which only pad the bundle.

#### Transparent-funded Quantum-Safe payments

A move-in spends ordinary transparent coins. Review proves from the
account's public key that every input is ours and that
every transparent output returns to the address of an input, so no transparent output
pays anyone else. A post-quantum output may pay another wallet. One that carries a key
origin of this seed must name the account's first key, and signing proves each such
claim before it signs any input. One without such an origin is an external payment,
exactly as for a [shielded payment to a Quantum-Safe address](#shielded-payment-to-a-quantum-safe-address):
review shows its full Quantum-Safe address and amount, labels it a recipient and
counts it as leaving. Every input signs with SIGHASH_ALL, so each signature commits to
every output and pays only what review showed.

Vault receives no funding transactions for either kind of coin. Wallet keeps
`verify_spent_coins` locally before broadcast. A dishonest request can show a
false input value and fee and can obtain a signature for that review. The v7
signature commits to the spent amounts and scripts. It fails verification
against the actual coins. Vault does not independently attest to their values.

#### One external recipient per Quantum-Safe payment

A transaction that spends Quantum-Safe coins or pays a Quantum-Safe output pays
at most one other wallet. The rule covers every such path:

- a round member spending Quantum-Safe coins, whether it pays a
  transparent address, another wallet's Quantum-Safe address or an external
  Ironwood receiver;
- a transparent-funded move-in, where each Quantum-Safe output without a claim
  on this account is a recipient;
- a version 7 [shielded payment to a Quantum-Safe address](#shielded-payment-to-a-quantum-safe-address),
  counting external Ironwood and Quantum-Safe outputs together.

Count outputs even when addresses repeat. Verified returns, dummy padding and
own-key claims do not use this allowance; signing still proves every claim. A
second external output refuses review with `MultipleExternalRecipients` (`34`).
The round fails before approval. Ordinary version 5 and 6 payments keep
their multi-recipient policy.

#### Shielded payment to a Quantum-Safe address

An ordinary [`vv-round-request`](../crates/vault-protocol/PROTOCOL.md#quantum-safe-outputs-version-7)
member may be a version 7 transaction that spends the selected account's
Ironwood notes and pays Quantum-Safe outputs. It keeps the ordinary credential,
lease, fresh protected read, revalidation and response rules, and the ordinary
review schema.

Review verifies every Ironwood spend, output and dummy as for an ordinary
member and shows each Quantum-Safe output with its full address and amount. An
output whose key origin names this account's receiving key (key 0) is the
host's claim and is labeled as such. It counts as leaving in the total, like an
own-address post-quantum payment, and the review notes that signing checks it.
Review refuses a claim whose origin lists a key other than the one the
output pays. A claim that lists the paid key is shown as claimed: after
authorization and before any member of the round signs, Vault derives each
claimed key from the seed, and one false claim refuses the whole round with
`PqTransparentNotOwned` (`33`). A member pays at most
[one external recipient](#one-external-recipient-per-quantum-safe-payment).

### Receive-address verification

Reserve a separate one-use owner before capture. Use the bounded recognizer and
512-byte candidate cap in [QR transport](QR_TRANSPORT.md#plain-receive-address-scan);
guide larger valid input without truncation. Release source frames and
acknowledge camera shutdown before checking against the current Orchard,
Sapling and transparent viewing account, without a protected read.
For a Quantum-Safe-only UA, confirm ownership only on an exact same-network
match to the [prepared key-0 address](#quantum-safe-receive-address) of that
same selected base or hidden identity. No lookup, key generation or derivation
is needed. Missing or different addresses, mixed receivers and metadata retain
their existing verdicts. Apply the same cancellation and publication checks.
Dart cannot select purpose or replace the frozen candidate. Recheck owner
and viewing generation after verification. Rust alone derives the verdict and
component states, keeps the only copy of the frozen candidate and binds the
result to it and to the network the check started on. Native checks the packet
framing and receiver kind before Flutter displays the result. Only a fully supported owned address is verified;
a bounded transparent miss is inconclusive. Address verification neither
authorizes spending nor authenticates Vizor or the QR source. Revoke, hide and
ACK the exact presentation on every terminal path; unknown cancellation faults
custody.

### Scoped Sapling signing responses

After approval and fresh account validation, emit only the required Sapling
entries and reject missing, extra or mismatched entries as specified in the
[wire contract](../crates/vault-protocol/PROTOCOL.md#scoped-sapling-proof-key-responses).
Treat disclosure of even one entry to a holder of the paired account's full
Sapling DFVK as a durable release of **both scopes' proving capability**.
The scope check enforces request integrity. It cannot confine the recipient
to the approved scope or transaction. Spend authorization still requires
a separate signature.

Anyone who scans a response carrying Sapling proof keys receives durable
proving and viewing authority for the included scopes, even without pairing.
Use the bound review's required Sapling signatures to show the viewing
warning once in the response caption, including on redisplay. Signing review
and details omit it. The account QR keeps its own viewing warning.
Retire these responses on actual background even during grace. Cleanup protects
local copies only. It cannot revoke a recipient's retained capability.

Keep expanded keys and response fields in fixed-size zeroizing owners. Response
models cannot clone raw key bytes or bulk-encode them. CBOR/UR buffers use
bounded zeroizing owners and returned fragments immediately enter the caller's
zeroizing transient owner. Only approved QR matrices cross Dart; raw keys,
response bytes and UR text never enter logs, exceptions, clipboard or durable
storage. Vizor removes proof-generation keys before persisting working/proven
PCZTs or checkpoints. These are owned-buffer guarantees only.
The [core inline slot](../crates/vault-core/src/inline_key_slot.rs) erases
both the Sapling proof-generation key and the transparent `AccountPrivKey`
used for PQ move-ins and account QR binding. The Bonsai module forbids unsafe
code and borrows the key directly from the in-place write. It never reads
uninitialized storage. The [store slot](../crates/vault-store/src/inline_key_slot.rs)
erases its Orchard, Sapling and transparent signing keys separately so core
remains independent of custody. Both slots zeroize on drop and reject nested
destructors at compile time. Re-audit both slots together when the shared
`AccountPrivKey` layout changes. Copies inside upstream derivation and signing
code (including ZIP-32/BIP-32 intermediates, FVK derivation and the randomized
`rsk`) remain under the dependency-copy exception. App-owned byte encodings
still require zeroizing owners.

## Recovery, phrase access and hidden passphrases

Creation uses 256 OS-CSPRNG bits, English BIP-39 with 24 words and an empty
BIP-39 passphrase, deriving a 64-byte seed and ZIP32 account 0. Words are native
bounded dictionary indices; never assemble or pass a phrase string through
Flutter. Individual words reach Dart only as the
[Flutter recovery-word display and backup quiz](#flutter-recovery-word-display)
exception allows.
Validate every word and checksum. The canonical operation-local plaintext
record is exactly 80 bytes: 8-byte domain, 2-byte version, 1-byte
network, 4-byte account, 1-byte backup flag, 32-byte entropy and 32-byte account
commitment. Validate length, version, profile, backup and rederived commitment
on every load; never persist it plaintext.

Creation, restoration and backup confirmation keep one opaque native draft with
no input countdown. Final Protect/restore creates an authoritative platform
ticket capped at 300 seconds; Rust's confirming clock is also at most 300
seconds and cannot extend the platform ticket. Follow the
[backup quiz rules](#flutter-recovery-word-display) for choice display,
wrong picks and the shared mistake budget. The third mistake ends only this
quiz attempt. The draft and its 24 recovery words remain valid.
**Show my words** displays those same words, after which the user can
restart the quiz from word 1 with a fresh three-mistake budget. A verified
creation draft may transfer once; stale,
changed or unchecked answers cannot publish custody. Background, lock/capture,
reset and exact cancellation erase the draft; late results cannot replace a
newer one.

The native quiz choose call reports retry and exhaustion in a successful
22-byte snapshot. The outcome at byte offset 1 is `2` for retry or `3` for
exhaustion. Top-level statuses 24 and 25 are reserved. For both outcomes
Flutter receives an `answered` reply with `feedback:wrong`. A positive
`triesLeft` means retry and zero means exhaustion. Neither means cancellation.

[Recovery-word entry](#flutter-recovery-word-entry) and its completed form may
keep the device awake only while active and must release that request on every
terminal path.
Repeated matched answers are idempotent and never replenish attempts; different
complete answers invalidate prior proof and use the remaining budget. Showing
words again clears UI success and rechecks the current challenge. No protected
work clock starts during checking. Clear a known exhausted token before close
so cleanup cannot reset a replacement.

Recovery-word display retains its native one-use protected intent; Flutter
may render only under the display exception above. Recovery-word entry, its
suggestions and active prefix are Flutter under the
[entry exception](#flutter-recovery-word-entry); Dart submits only dictionary
indices through `recoveryInput.submit`. iOS still blocks third-party keyboards
app-wide. Entry blocks clipboard export and conceals on lifecycle/capture.
Keyboard private options and iOS one-time-code content type are hints, not
guarantees; OS keyboards, voice services, accessibility and compromised OS
remain residual exposure.
Code suggestions may still appear on iOS; choosing one changes passphrase
derivation, while recovery entry rejects non-dictionary words. Modal ownership
survives immediate concealment until asynchronous cleanup completes.

Android app-owned accessibility nodes/events never publish recovery words,
prefixes, contextual suggestions or passphrase content. PIN keypad keys
suppress app-generated click, input-focus and selection events while retaining
static labels, exploration focus and value-free count feedback. API 34 sensitive
marking is additional filtering only. Do not silently restore key-source events;
verify TalkBack keyboard/D-pad behavior separately. Blind users may be unable
to complete recovery independently under this privacy policy.
An enabled service may still query/invoke exposed nodes. API 34 filtering admits
services declared as accessibility tools; screen observation and spoken output
remain residual risks.

iOS shows an opaque shield in the current theme until safe, active
presentation. It rechecks scene/window capture before disclosure, hides
words and accessibility content before dismissal and terminates on
unknown/captured state, screenshot notification without a
confirmed [screenshot shield](#ios-screenshot-shield), inactivity or
disappearance. Screenshot notification is post-capture. Trusted VoiceOver
services may read individual words.

A hidden passphrase vault is memory-only and retains the base recovery profile.
Native code owns one bounded NFKD-normalized passphrase and viewing identity.
Opening performs one protected read under the passphrase-context token without
a vault credential or OS prompt, discards the base seed and caches no spending
key. Each signing uses its own fresh selected-vault authorization and protected
read. Ordinary account disclosure uses only the hidden viewing identity.
Hidden open prepares only its matching Quantum-Safe receive address; it grants
no account disclosure. A Quantum-Safe keys account reveal uses the active hidden
passphrase with its fresh purpose-6 authorized read. Persist no verifier,
registry, passphrase, derived key or last-selected marker. Actual background
begins retirement of the hidden session immediately; the base session and its
selected slot key follow the configured auto-lock grace. Lock begins retirement
of both sessions. Cancellation and close retain the exact native token until
all pending workers and claims drain; an expired open
status alone is not cleanup proof.

A full wallet Lock may absorb a hidden close. Rust retains one zeroizing
acknowledgement bound to the exact retired hidden token and viewing generation.
The close remains pending until that Lock's full drain succeeds; only that
completed Lock can confirm a concurrent or later close. A successor generation,
generic viewing invalidation or unknown token cannot use the acknowledgement.
Unexpected close failures still fail closed. Native reads hidden selection from
Rust rather than maintaining another selected-hidden identity.

Wallet-data channel reads bind the displayed base/hidden kind to the native
process-local viewing generation. Native checks that identity before admission
and again before returning data, and retains it across an operation's follow-up
reads. Flutter accepts the reply only for the same currently displayed identity.
This observation is not an authorization token and is never persisted or added
to QR wire data. Retention across a temporary pause follows
[transient inactivity](#transient-inactivity).
An identity refusal before scan admission does not create a session to cancel.
A publication-time identity change is `vault_context_changed`, which is not
proof that native never admitted work; retain exact cleanup in that case.
Transport or malformed-start uncertainty still blocks admission. Flutter
re-reads native context after a refused viewing read, and real storage failures
retain their storage code even when context observation is unavailable.

Recovery is paper backup only. Exclude seed QR, clipboard, share sheet, cloud
backup, device transfer and automatic digital backup. Recover invalid or missing
custody on a newly prepared offline signer; never suggest deletion or reinstall
as automatic repair.

### Accepted hidden-vault presentation differences

The current design uses shared resting screen treatment and accepts the
following differences after interaction or comparison with an earlier session.
It does not promise that an open hidden vault is indistinguishable in those
conditions.

- The return confirmation can show the base vault's actual name. Opening a
  hidden vault retains that name in memory for the `Return to ...?` title,
  including a base-empty persona; it never captures the hidden persona and
  clears this return destination when the hidden context ends
  ([WalletDisplayOwner](../app/lib/features/wallet/state/wallet_display_owner.dart),
  [Settings return confirmation](../app/lib/features/settings/screens/settings_screen.dart)).
- Six Settings entries remain visible but open the same `Not available in
  this vault` sheet: profile, Show secret passphrase, Unlock method, Ask before
  signing, Remove this vault and Testnet. Their selector, sheet and row guards remain in the
  [Settings screen](../app/lib/features/settings/screens/settings_screen.dart).
- A hidden vault uses its device-private derived `<Adjective> <Archetype>`
  persona and an account-derived avatar, rather than the base vault's saved
  name or picture. The same native persona labels its account QR and all live
  context titles; a base slot with an empty stored name follows this rule too.
  While a hidden projection is unavailable, name-bearing UI and reveal are
  unavailable. Manual opening retries that exact projection once, with each
  read bounded to five seconds inside its existing 15-second presentation
  deadline. Foreground reloading uses the same two bounded reads. Both close
  or refuse the hidden context if the reads still fail; no alternate title
  admits it. An empty base name also requires its current native persona:
  Home and the account/receive QR actions stay unavailable until it is confirmed.
  Its required read retries once with the same bounds, then exposes a retry
  instead of an indefinite loading profile. Hidden and base-empty Settings use
  the same title-free pending card. A confirmed saved base alias remains usable
  if its optional ID/avatar read fails; that lookup retries once with the same
  five-second bounds and live-context fences, without becoming a name
  dependency. Privacy-cover release does not confirm a persona.
  Only the resulting string reaches Dart, in the exact live display context:
  no profile write, preference, cache file, retained-presentation store or log
  is added. The name retires with the context. Someone who remembers a
  customized base presentation can notice the difference
  (see [`accountDisplayName`](../app/lib/features/wallet/state/wallet_display_owner.dart)
  and [`homeAvatar`](../app/lib/features/wallet/state/wallet_display_owner.dart)).
- App-wide settings changed in a hidden vault, such as Auto-lock, remain in
  effect for the base vault after return. Their security-log rows belong to
  the hidden vault and disappear when it closes, so the persistent setting can
  have no corresponding row in the base log. Auto-lock is available in that
  context through [`VaultSemanticIds.settingsAutoLock`](../app/lib/features/settings/screens/settings_screen.dart).
  Rust persists the setting in [`policy_setting`](../crates/vault-mobile/src/storage/policy.rs);
  native relays it through [`AndroidAutoLockSettings`](../app/android/app/src/main/kotlin/com/keplr/vizor/vault/AutoLock.kt)
  and [`NativeBridge+Purpose.swift`](../app/ios/Runner/NativeBridge+Purpose.swift).
  Rust keeps hidden log rows and queued work in the active hidden context's
  memory; [`close_begin_for_request`](../crates/vault-mobile/src/viewing_api/passphrase_context.rs)
  takes the active hidden context out of the owner and retires its queued log work.

## Wallet-data privacy

Treat UFVKs, addresses, memos, PCZT/QR payloads, signatures, birthdays and
correlatable request/review hashes as private. Exclude them from production
logs, exceptions, diagnostics, analytics, remote crash reports, state
restoration and unneeded persistence. Fixtures use synthetic data only.
Production failure text is fixed and value-free; debug output does not justify
release leakage. Request-account mismatch refusals say only that this vault
cannot sign, nothing was signed, and the account should be checked in the wallet
app. They must not imply another vault exists or offer credential switching or
Lock; normal dismissal stays available.
Voting contexts, padding and blinding follow the same rule:
clear directly owned fields, partial decoders, parser scratch, canonical
encoding/digest buffers and retained payloads on rejection and cancellation.
Explicit ownership transfer makes the receiver responsible for cleanup.

### Display identity projection

The selected public viewing account has one display-only projection for every
selection kind. Rust hashes `vizor-vault/display-identity/v1 || 0x00 ||
account_commitment` with SHA-256 and returns only the first four digest bytes
formatted as uppercase `XXXX XXXX`, plus `digest[0] % 15 + 1` as the picture
index. The ABI never returns the commitment, complete digest or UFVK. Native
adapters strictly decode the ten-byte projection and expose only the short ID
and picture index. This does not grant disclosure, profile mutation or signing
authority. Treat the correlatable short ID as private display metadata: no
logs, exceptions, restoration or persistence. Bind UI publication to the
selection session, viewing context and presentation epoch. Command 27 requires
the eight-byte selection session and the eight-byte little-endian viewing
generation observed with that context. Rust checks both under the viewing-owner
mutex, including during hidden open/close; an old projection request cannot
read a successor context even when its selected slot is unchanged. Native
adapters require the canonical positive uint64 generation string from Flutter.
Lock and context retirement also prevent stale results from painting another vault.

Flutter's [WalletDisplayOwner](../app/lib/features/wallet/state/wallet_display_owner.dart)
owns transient lookup retries and Home/Settings display state. Its inputs observe
the [session projection's](#bootstrap-inventory-and-custody-faults) native context
and publication epoch; it does not close
native contexts or grant disclosure, editing or signing admission.

### Local security activity

The Security log is for spotting tampering and air-gap breaks. Each vault keeps
at most 20 rows, newest first. A row is a fixed kind, the device's local
calendar day (days since 1970-01-01) and a count from 1 to 255. Kinds are vault
created, vault restored, signed request, network detected, online warning
ignored, security settings changed (unlock method, biometrics, signing policy,
auto-lock or one-time address signing), recovery phrase
viewed, and wrong PIN or password entered. Name and picture changes do not
count as security settings changes. No time of day, amounts, addresses,
request/review IDs, payloads, vault names, output counts, network interface
types or credential values are allowed. This is best-effort local activity, not
a complete, append-only, rollback-resistant or tamper-proof audit log.

Rust owns the row policy in one function for every platform. An event of the
same kind on the same day as the newest row raises that row's count (saturating
at 255); anything else adds a new row, so rows stay in order and separated
same-day rows never merge. When a new row would exceed 20, the oldest row whose
kind still has a newer row is removed, so the newest row of every kind stays.
Rows older than 90 days expire on write and are hidden on read, including
protected rows, unless the device date is earlier than the newest stored day.
There is no clear action. The sealed attempt checkpoint also counts wrong PIN
or password entries since the last successful check; new-PIN uniqueness checks
during setup or a PIN change are not counted, and the count never changes
delays. A successful check reports and clears it; three or more are recorded
once, in the open standard vault's log, as wrong PIN or password entered with
that count. Extra-word entry does not use the budget and is not counted. Until
the standard log is reachable, the count waits in process memory only (never on
disk, never in an extra-word log) and is written by the next Security log
request or foreground return. A write that fails before the file is replaced
puts the count back; once replaced, it counts as written even if the following
sync or protection check fails, so it is never recorded twice. Like the budget it is store-wide, so after Lock it
can land in the log of the next standard vault opened; process exit drops it.

Use one sidecar per 16-byte vault ID, named by a domain-separated SHA-256. Rust
seals the whole padded log with ChaCha20-Poly1305, fresh 96-bit OS nonce and
authenticated store/vault identity. The fixed 211-byte envelope contains a
format byte, nonce and ciphertext/tag; its 182-byte plaintext hides count,
kinds and days. Derive its 256-bit key from authenticated slot entropy, a
purpose-separated OS-root context and fixed store/vault IDs. Neither phrase nor
OS root alone opens it. Keep only the derived key in the selected native owner;
no key crosses ABI or Dart, and log work never reads root/seed or consumes a
grant. Rust owns the security-log directory, queue, ticket selection, waiting
cleared-failure count, delete fence and sealed file I/O. Native relays events
and signals through one serial log worker and runs the iOS file-protection
callbacks on that worker; it does not build or edit rows. Secret-bearing hash and MAC
implementations must erase owned internal state; public QR digest algorithms
remain unchanged.

An extra-word vault never writes a log to storage. While it is open, Rust keeps
its rows in memory inside the active hidden context, with the same rules and
the same screen as a standard vault. The Lock fence immediately blocks new
access. Rust erases the rows when the context retires, before Lock can
report success. If Lock fails, the fence stays in place and cleanup can
wait for previously admitted work to drain. Cleanup alone cannot complete
a failed Lock. The in-memory log does not survive process exit.

The standard vault's log can be neither read nor written while an extra-word
vault is open, and the in-memory log cannot be reached without one. Each
in-memory command carries the open context's viewing generation, so work
queued for one extra-word context cannot reach a later one.

Android stores logs under `noBackupFilesDir/security-log` with 0700/0600
permissions. iOS uses Application Support with complete file protection,
0700/0600 and verified backup exclusion. Filesystem metadata, replay and OS
compromise while unlocked remain outside this best-effort protection.
Native admission and delivery recheck exact selection, context and foreground.
Flutter may submit only the network-detected and ignored kinds with its
session; native code originates critical-action events. Unknown observations
are never inferred. While the app is active on Home with an open viewing
session, the log evaluates the latest available connection observation. That
observation may have been collected on another screen. While an extra-word
vault is open, one or more new detections for the standard vault trigger
one deferred log request at the next eligible observation on the standard
vault's Home in the same session. Lock, a new session or process exit
discards the pending request. Connections between observations can go
unseen. An empty log cannot establish that the device stayed offline.

Recovery-phrase viewing is recorded only after the protected word read succeeds
and its word packet is published through the native display channel. A read
grant, cancelled read or failed word delivery does not record a view. The event
retains the vault/context captured before authorization.

Logging uses a bounded serial queue and never blocks signing/setup/settings.
Corrupt or unreadable logs are unavailable, not empty. Removal fences queued
writes and deletes final/temporary log files before changing custody; cleanup
failure blocks successful removal. Only exact proof of unchanged-document
cancellation releases the transient cleanup fence; commit or uncertain cleanup
retains it. Queue work uses a bounded Rust selection check and never
synchronously dispatches to the main UI queue. No export, transport or
diagnostics path is allowed. No forensic-erasure claim follows deletion.

### Connection warning

Observed offline risks block new Scan, Connect/account QR, My address,
address-verification and recovery-phrase entry until the person explicitly
chooses **Ignore until Vizor Vault closes**. Blocking causes are Airplane Mode
off and enabled Wi-Fi, Bluetooth or Location Services on Android, and a detected
network path or enabled Location Services on iOS. iOS cannot read Airplane Mode.
Its detected path covers cellular. USB-debugging advice is not a Home blocking
cause.

Ignore covers only the blocking causes observed at confirmation. Keep that set
in process memory across Lock, Auto-lock and wallet changes. An offline or
unknown reading hides the status when no blocking cause is observed, but the
same causes can return without another prompt. A cause outside the set revokes
the entire choice and blocks new operations again. Process exit clears the
choice. Never persist or restore it from the security log.

Keep connection status visible on Home and scans while a blocking cause is
present. A connection change does not retire an admitted review or change
native authorization. Observations cannot guarantee an air gap. Unknown
checks remain incomplete rather than observed unsafe states.

Connection advice checks network path, Airplane Mode, Wi-Fi, Bluetooth,
Location Services and USB debugging separately. Observations are memory-only. Android
reads settings and Location Services but reports network path unknown because
release has no network-state permission. iOS uses a foreground `NWPathMonitor`
without opening a connection and reads Location Services without creating a
manager or requesting coordinates; timeout is unknown. Airplane, Wi-Fi and
Bluetooth remain manual on iOS.
For iOS path advice, satisfied/requires-connection or any non-loopback interface
means detected; only unsatisfied with no such interface means not detected.
No first update within one second means unknown. Inactivity or rebind retires
the monitor and discards late results.

## Offline app and offline device

The Android release APK omits `INTERNET`, network-state, Wi-Fi, Bluetooth, NFC
and location permissions/integrations. The remaining permissions are `CAMERA`,
`USE_BIOMETRIC` and `HIDE_OVERLAY_WINDOWS`. Verify the final merged manifest,
APK, dependencies and runtime. Source manifests alone are insufficient.
iOS has no equivalent general INTERNET switch; inspect
effective signed entitlements, provisioning, linked frameworks, URL/file/share
handlers, background modes, ATS changes, dependencies and runtime behavior.
Expose no WebView, deep-link import, browser, share, file-import, Bluetooth, NFC
or runtime USB product channel.

The release app performs no wallet sync, RPC, proof generation, finalization,
broadcast, telemetry or remote crash upload. `scripts/inspect-ios-artifact.py`
checks the unsigned release/AOT bundle: production executable/identity,
nonempty camera and Face ID purposes are required; microphone/photo purposes, file sharing/document
opening, URL handlers, background modes, ATS overrides, document declarations,
test custody/fixtures and duplicate Rust definitions are rejected. Its reviewed
Runner/App/Flutter linkage inventory and collected hashes must be fresh; an
unsigned/AOT pass is not evidence of signing, entitlements, provisioning,
runtime isolation or reproducibility.

Runtime network evidence identifies exact artifact, process/app UID, boot,
scenario, collector and time window. Android cumulative-counter comparisons use
the same artifact, boot, UID and source with ordered nonoverlapping windows and
monotonic counters. Zero observed delta does not prove no attempted/blocked
calls, radio isolation or OS integrity.

The device is patched before seed generation and then used with cellular,
Wi-Fi, Bluetooth and NFC disabled as applicable. Airplane Mode and app
permissions do not prove an air gap. Record and physically verify model, OS,
patch floor, verified boot, bootloader, retirement/advisory policy, relock and
Before First Unlock behavior. Application lock, screen lock and reboot/BFU are
distinct. A blocked hardening profile is unsupported; never weaken it silently
or substitute debug/JIT artifacts.

## Platform installation and updates

Vault distribution uses the App Store on iOS and Google Play on Android. Google
Play is the default Android build. The direct APK lane is not selected: do not
distribute a direct APK until its trust anchor, signing identity, downgrade
behavior and recovery procedure are recorded here. All four are undecided. A
direct APK build passes `--dart-define=VIZOR_DEGOOGLED=true`, which Dart and
Gradle both read. The update refusal and the update guide name the same source
within one build.
First trust anchor, publisher
identity, artifact verification, signing/provisioning identity, dependency
verification, reproducibility and signing-key operations are separate controls.
Store installation and updates may briefly require connectivity, including on
a phone with an existing vault. Before updating, check the 24-word backup.
Afterward turn Airplane Mode on and Wi-Fi, Bluetooth and Location Services off
before signing. Do not enable ADB, add an in-app network updater or transfer
packages over QR. QR-only applies to product data; store distribution is a
separate input. The direct APK guide keeps the signing phone offline: download
the APK from the official release on another device, copy it to removable media
and install it on the phone.

For every selected lane, record eligibility, trust anchor, verifier/tool
identity, required connectivity/media, signing/provisioning expiry, update and
downgrade behavior, vault preservation, replacement recovery and unsupported
conditions. Store updates retain the application identity and advance the
platform version. Document Google Play and App Store eligibility, publisher
verification, required connectivity, relaunch and update/recovery behavior.
Development or Ad Hoc provisioning is development evidence, not the selected
product distribution lane. Do not claim Android/iOS
distribution parity before physical evidence.

A compromised publisher/build/signing identity may deliver code that exfiltrates
secrets through approved QR. Maintain release review, pinned dependencies,
offline/HSM-backed signing where applicable, independent build comparison and a
distribution-stop procedure. Trust in a replacement identity cannot come only
from the compromised app. Ordinary device failure permits same-phrase recovery;
possible seed exposure requires a new seed and verified asset transfer. App and
OS update lifecycles remain separate.
