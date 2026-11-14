# Native multi-wallet storage contract

This is the Rust and native storage contract. Swift/Kotlin adapters use the
separate protected root and slot document. Flutter startup, explicit wallet Lock,
addition and selected-slot removal use the strict native entry contract below.
Passcode-change presentation is held pending approval of its uncertain-result
copy. This is not a deployed format or a physical-device acceptance claim. Production
native custody no longer reads the old single-record seed. There is no old-record
import, migration, or fallback. QR messages, PCZTs, protocol hashes and BIP-39
passphrase derivation are unchanged.

## Authorities and lifetime

Native device-bound key access supplies a `RootRecord` for one action. It is a
distinct type and encoding, never a seed payload or an input to the old 80-byte
seed validator. No wallet flow requests OS credential authentication. Signing
and phrase viewing require a fresh six-digit passcode for the exact selected
wallet; opening a wallet alone never authorizes a later signing action. Rust
verifies the passcode and one-use read grant. The native adapter owns hardware
policy validation, PIN presentation and filesystem durability.

`RootRecord`, `Passcode`, `WalletPlaintext`, selected keys and temporary derived
keys own stable boxed zeroizing allocations. They have no Debug, Clone, serde,
or raw-secret getter. Argon2 uses an explicitly owned zeroizing block workspace;
the dependency's zeroize feature and ChaCha20-Poly1305 zeroize feature are enabled.
This covers owned memory, not every compiler register or upstream temporary.

The root, unsealed document, PIN candidates and plaintext entropy are
operation-local. Only the chosen slot key and non-spending viewing identity may
survive in an unlocked session. Retire the key at Lock, phone lock and selection
change. A fresh root read is still necessary to recover the inner ciphertext.
Do not cache both an unsealed slot and its selected key between actions.

All integers below are unsigned big-endian. Length, reserved-byte and closed-tag
checks are mandatory. Unknown encodings and authentication failures are storage
errors, never empty storage or a passcode mismatch.

## Protected root record: 64 bytes

| Offset | Bytes | Meaning |
| --- | --- | --- |
| 0 | 8 | ASCII `VVMROOT1` |
| 8 | 2 | Format 1 |
| 10 | 6 | Zero reserved bytes |
| 16 | 16 | Random nonzero store id |
| 32 | 32 | Random nonzero root key |

Generation fills the secret allocation directly with the platform RNG. The
record relies on authenticated native protected storage, and its root must
authenticate the separate document. A valid-looking root with a wrong key does
not open that document. No mnemonic, seed fingerprint, account commitment or
transaction network is encoded here. Native storage identities for this record
must be separate from the old single-seed identities.

## Storage document: 1,652 bytes

Public header: 276 bytes. Encrypted body: 1,360 bytes. Final AEAD tag: 16 bytes.
The public header is the exact outer AAD. The outer cipher is
ChaCha20-Poly1305 with the root key and a fresh 12-byte CSPRNG nonce. RNG failure
is terminal for preparation; there is no deterministic or constant-nonce fallback.

| Header offset | Bytes | Meaning |
| --- | --- | --- |
| 0 | 8 | ASCII `VVMSTORE` |
| 8 | 2 | Format 1 |
| 10 | 2 | Zero reserved bytes |
| 12 | 16 | Store id, equal to the authenticated root |
| 28 | 8 | Document generation |
| 36 | 16 | Random store-specific Argon2 salt |
| 52 | 4 | Argon2 memory KiB |
| 56 | 4 | Argon2 iterations |
| 60 | 4 | Argon2 lanes |
| 64 | 200 | Five slot metadata records, 40 bytes each |
| 264 | 12 | Outer nonce |

There is **no last-action field**. Zero occupied slots choose Welcome; one or
more choose the passcode screen. `startup_hint` exposes an explicitly
unauthenticated public occupancy hint for pre-authentication rendering. It is
not AEAD authentication or proof that a store is empty. Normal initialization,
overwrite and wallet mutation require authenticated state; a zero-occupancy
header must never authorize replacing a usable store.

Native retirement of an unusable root is a separate, narrowly admitted cleanup:
a missing document or a structurally accepted zero-occupancy hint is one guard,
not the deletion authority by itself. The native adapter must separately establish
that the root is unusable or absent, hold the storage writer fence, recheck the
exact on-disk snapshot, and preserve occupied or unclassifiable documents.
An exception while querying key policy is not evidence of an unusable root.
Android uses the wrapping-key lookup for presence, load and post-removal checks:
provider exceptions remain unavailable and may not become a missing key through
`containsAlias(false)`. A returned key still passes the unchanged hardware and
policy admission; occupied documents keep their existing non-destructive gate.
Read-only inspection failures may be retried on the next foreground or explicit
inspection. Uncertain wallet commits remain blocked. An interrupted empty-root
retirement may be retried only after a fresh snapshot passes the same separate
admission; no occupied or unclassifiable document may be discarded. No signing,
normal initialization or overwrite can use this unauthenticated retirement exception.

The five inner ciphertexts occupy the body in slot order, 272 bytes each.

### Slot metadata: 40 bytes

| Relative offset | Bytes | Meaning |
| --- | --- | --- |
| 0 | 1 | Occupied: 0 or 1 |
| 1 | 3 | Zero reserved bytes |
| 4 | 16 | Random nonzero wallet id when occupied |
| 20 | 8 | Slot generation |
| 28 | 12 | Inner nonce |

An empty slot has zero wallet id, nonce and ciphertext. Its generation is retained
and incremented on deletion/reuse. An occupied slot has a positive generation;
wallet ids are unique among occupied slots. Generation increments are checked;
overflow fails rather than wrapping. Document generation increases on add,
delete, PIN change and presentation rewrite, but not on an ordinary unlock.

### Inner plaintext: 256 bytes

| Relative offset | Bytes | Meaning |
| --- | --- | --- |
| 0 | 32 | BIP-39 entropy |
| 32 | 2 | UTF-8 name length, 0 through 128 |
| 34 | 128 | Name followed by zero padding; no control characters |
| 162 | 1 | Avatar: 0 default, 1 through 15 catalog entries |
| 163 | 1 | Confirmed/restored material marker, exactly 1 |
| 164 | 1 | Setup origin: 0 unknown, 1 created, 2 restored |
| 165 | 1 | Month present: 0 or 1 |
| 166 | 7 | Optional ASCII `YYYY-MM`; zero when absent |
| 173 | 1 | Wallet start kind: 0 none, 1 month, 2 block height |
| 174 | 4 | Big-endian u32: 0 for none, YYYYMM for month, exact height otherwise |
| 178 | 78 | Zero reserved bytes |

Plaintext is constructed only from already confirmed/restored `VaultMaterial`.
It is not serialized through Dart. Its conversion back to material is explicit
and uses the native-selected transaction network, not an encoded QR or store
network. BIP-39 passphrase derivation continues to use the existing implementation.

### PIN key derivation and inner AEAD

PIN input is exactly six ASCII digits; leading zeroes are significant. No Unicode
or keyboard normalization is performed.

One Argon2id v0x13 invocation produces 160 bytes. Its associated data is the
16-byte `VVSlotKeys-v1` label padded with three NUL bytes, followed by the 16-byte
store id. Salt is the document's 16-byte random salt. Disjoint output ranges
`[32*i, 32*(i+1))` define the five slot subkey domains. This uses Argon2's standard
variable-length output; it adds no handwritten hash, curve primitive, or HKDF.

The inner AAD is ASCII `vault.multi-wallet.slot.v1` plus NUL, store id, one-byte
slot index, and the exact 40-byte slot metadata. ChaCha20-Poly1305 encrypts the
256-byte payload with that slot subkey and fresh 12-byte CSPRNG nonce, producing
256 bytes plus its complete 16-byte tag. Rewrites always obtain a new nonce.

All occupied slots are checked, without selecting the first match. Zero
authenticating slots means mismatch; exactly one valid payload is success;
multiple matches mean a storage invariant error. An authenticated but malformed
payload is also a storage error. Occupancy itself is intentionally public.
Fixed traversal is not a claim of measured constant-time UI behavior.

Provisional constants are centralized in `multi_wallet`:

- Memory 65,536 KiB, iterations 3, lanes 1, output 160 bytes.
- Only this exact parameter tuple is admitted. Files cannot request arbitrary
  memory/work factors before being authenticated.
- Memory/pass choices use RFC9106's constrained-memory recommendation as a
  starting point, with one lane to bound mobile CPU parallelism. This is **not**
  the RFC's exact recommended tuple and is **not** calibrated on either phone.
  The user/Claude measurement must choose the final constants before delivery.

Reference: [RFC9106](https://www.rfc-editor.org/rfc/rfc9106.html). Direct new pins
are Argon2 0.5.3 and the already-resolved ChaCha20-Poly1305 0.11.0. They are optional
under `native-vault`; the independent default signer graph does not gain them.

## Mutations and durable publication

Add checks every occupied slot for duplicate PINs, then uses only an empty slot.
Duplicate recovery entropy with another PIN is allowed. Capacity is five.
Remove must verify the target wallet id and slot generation and that exact
wallet's PIN; it zeroes only that slot, preserving other slot records byte for
byte. It never removes the root or calls the old whole-wallet removal path.

PIN change verifies the old target credential and the new duplicate candidate
as separate budgeted probes. Its action-local `PasscodeChange` holds only identity,
generation and consumption state, never entropy or a key while input is awaited.
After the new PIN is confirmed, a fresh authenticated snapshot is reopened with
the still-current session slot key for that action. Lock/switch invalidates its
mobile action epoch; an already-running worker drains its selected-key reference.
A changed document generation invalidates this preparation. Presentation
rewrite also authenticates a fresh root and advances the target slot generation.

These are detached in-memory candidates. The native single writer must verify
the expected store/document generation and selection action under its commit
gate, then write temp -> fsync -> replace -> directory fsync -> readback.
`PendingWrite::acknowledge` requires exact readback and yields a
`CommittedDocument`. Its content commitment binds all header metadata (with a
zero placeholder outer nonce) and inner ciphertexts, not just a generation number.
This prevents two divergent same-generation candidates sharing an ACK.
`open_committed` may be used for an unchanged authenticated on-disk snapshot;
unlock no longer requires rewriting a last-action preference.

No new live selected key may be published before its exact content commitment
has been confirmed. Rust verifies bytes/ownership; native must actually execute
the durability protocol and fence Lock/late callbacks around the commit point.
Unknown commit results block further mutation until verified. Native adapters implement initial root/file journals and classify missing root/document state without overwriting valid data.

## Global attempt policy

`AttemptBudget` is shared by unlock, duplicate, change, delete, signing and phrase
passcode checks. Native calls `begin` only after a complete six-digit submission.
Opening or dismissing the keypad before submission changes nothing. `begin`
conservatively reserves one guess and returns an `AttemptReservation`, which
cannot probe. Native durably publishes its encrypted checkpoint and supplies
exact readback to `acknowledge_reserved` to obtain the single-use `Attempt`.
No passcode comparison runs before that durable reservation.

A successful existing credential refunds only its own reservation, never old
failures. An available duplicate candidate is a no-match probe and remains
charged even if adding/changing the wallet succeeds. Refunding those probes
would create an unlimited duplicate-check oracle. Historical failures decrease
only with elapsed time. An interrupted reservation remains charged on restart.

Provisional delay table: failures 1-5 add no wait, 6 adds 60 seconds, 7 adds five
minutes, 8 adds fifteen minutes, and 9+ add one hour. One historical failure
decays per elapsed hour. Delay is reserved before the probe. These values are
central constants, not device measurements or a six-digit PIN strength claim.

The native clock supplies milliseconds including sleep and a boot identity
stable across process restarts. A new boot restarts the last checkpoint's
remaining wait and discards unpersisted decay credit. A same-boot clock regression
uses the same conservative restart; arithmetic overflow fails closed. A delayed
ABI result carries the advanced encrypted checkpoint: native must publish it
durably before showing the wait. In particular reboot/clock-regression
rebasing cannot remain an in-memory-only change that restarts on every retry.
After authenticating the custody document, a missing or unusable attempt record
with occupied wallets starts at the maximum delay, never a fresh zero budget.
This includes invalid length, authentication, internal fields and native file
properties. Native repairs only the auxiliary record under its single writer,
and durably publishes the replacement before showing the delay. Root/custody
corruption remains a storage error; it never becomes empty storage. A stale setup
journal cannot block an authenticated valid document. Only genuinely empty
custody storage may start fresh.

Permit states distinguish reserved, claimed, finishing and revoked. A reserved cancellation
may be conservatively abandoned and persisted; a claimed worker cannot be
abandoned to release another probe. It must drain and settle. After KDF, result
publication/mutation atomically transitions claimed to finishing, competing with
budget-drop revocation. If revocation wins, no result or mutation is published.
If finishing wins, cancellation must drain/settle that operation; it cannot revoke
an already granted publication boundary. The native selection epoch still fences
late UI/file publication. Settlement must be persisted before reporting results.

### Attempt checkpoint: 128 bytes

Twelve random nonce bytes precede 100 encrypted bytes and a 16-byte tag. The root
key authenticates it with AAD `vault.multi-wallet.attempts.v1` (no trailing NUL).

| Plaintext offset | Bytes | Meaning |
| --- | --- | --- |
| 0 | 8 | ASCII `VVMTRY01` |
| 8 | 16 | Store id |
| 24 | 16 | Boot identity |
| 40 | 8 | Last observed milliseconds |
| 48 | 4 | Historical/reserved failure count |
| 52 | 8 | Last decay checkpoint |
| 60 | 8 | Blocked-until milliseconds |
| 68 | 8 | Reservation revision |
| 76 | 1 | Pending reservation: 0 or 1 |
| 77 | 23 | Zero reserved bytes |

After authenticated restart a pending reservation stays charged, but no old
permit can be reissued. This does not prevent malicious filesystem rollback by
a compromised OS; that adversary is excluded. Native excludes counters, store,
temp files and journals from backup/transfer in phase two.

## Native Rust selection boundary

The `wallet_selection` boundary is connected through the native-only `vault_wallet_call` C/JNI ABI.
`begin_switch` drops the old selected key, advances a selection epoch, blocks
publication, and discards the recovery draft. `poll_switch` reuses full existing
viewing/session/round/scan/export retirement and waits for fresh-root read claims.
The new wallet can publish only after exact document ACK and full drain.

Action tickets bind the selected wallet/slot generation, selection epoch, network
and activation epoch. A late result after Lock/switch/network change is stale.
`prepare_remove` returns a pending write with that ticket; `commit_remove` consumes
the exact ACK and retires the live owner, returning Pending until all claims drain.
Native must not report removal success while Pending. Reusing a completed removal
receipt is rejected. The removed UI itself is a phase-three concern and does not
depend on the number of other wallets.

Native ABI probe, ACK and exact cancellation claims register a worker before
moving a secret owner out of the gate. A full Lock waits for every such worker.
During an exact owned selection switch, the current thread's new-selection ACK
material does not wait for itself; other workers still block publication. These
markers are thread-bound and live until the detached secret owner has dropped.

Fresh-root read claims retain operation-local entropy until worker completion;
their payload drops before the drain marker. Cancellation immediately revokes
publication and blocks a new wallet until these workers erase their owners.
Swift/Kotlin additionally retire camera UI, native modals, OS prompts and platform request owners. Rust tests alone do not establish those platform facts.


## Native adapter transaction

The C/JNI request is bounded to 4096 bytes and contains eight u32-big-endian
length-prefixed fields: root, document, attempt checkpoint, PIN, operation
material, monotonic clock, exact owner token, and action metadata. This ABI is
native-only; no PIN, root or transient seed payload is accepted by or returned
through a Flutter channel. Outcome 7 means pending, never success. The C header
defines the closed command and outcome values.

Selected-payload read (command 5) and selected-identity binding (command 13)
accept the exact network-switch token in field 6 only for the existing pending
network activation. Ordinary calls leave it empty and remain blocked by that
activation. A wrong, expired, cancelled or post-commit token is stale; a malformed
token is invalid. The scoped claim still checks selected slot, full document,
selection epoch, source network and activation epoch before and after deriving
its transient payload. No mutation or presentation read gains this exception.
Command 5 also accepts the exact native passphrase-context token after matching
passphrase submission. This scope permits only the selected payload read needed
to prepare that hidden context; command 13 and all mutations remain blocked.
The token is not authority before submission, after cancel/commit, or after Lock.
Other selection/network transitions still block it. A retained read loses its
payload authority immediately on token retirement or Lock, before worker drain.

A native device-bound root read follows a complete PIN submission and precedes reserving a guess. The reservation is
fsynced and read back before probing. The settlement and candidate document are
then written and read back before ACK can publish a selection or changed key.
New-wallet duplicate checks retain the recovery draft and only a derived slot
key until the candidate is accepted. Production creation stages an approved
current draft through native command 14, without consuming it. One bounded
zeroizing material copy exists for that storage operation only, and account
material derivation runs outside the draft mutex. An exact authenticated
post-fsync document ACK consumes the original draft; cancellation, staging
failure and wrong readback before that ACK leave it retryable.
Command 9 is reserved and returns invalid input in production libraries; its
raw-material addition branch exists only in Rust unit-test builds.
Actual background/reset still discards the draft. Full capacity is terminal and
discards the unused draft. The native add operation uses one fresh-root read for
the duplicate check and staged addition, with no root kept during PIN input.

A failed PIN does not start a selection transition. A successful open/add starts
its transition at durable ACK, drains old owners and then publishes. Exact-token
cancellation drains any unfinished transition; it cannot clear another token
or leave a failed unlock blocking the next attempt. Lock revokes all action
and add/change authorizations. The selected-key session retains only bounded
presentation metadata in addition to the key; both are cleared on Lock/switch.
PIN changes retain only an identity-bound, time-bounded authorization while
waiting for new input, never recovery entropy.

For an unacknowledged document mutation, command 10 may carry exact original
document readback in its document field. Native supplies this evidence only
while the same action owner and single writer prove that the custody document
is unchanged. Rust binds it to that prepared candidate. This permits an
unwritten abort without invalidating the selected key; settled attempt charges
are not refunded. Missing or mismatched evidence retains full Lock and storage
uncertainty. A failed publication before candidate bytes reach native is also
unwritten. A keyless cancelled drain is polled on subsequent ABI access and
remains an admission fence until its actual old workers release.

Native storage writes use a single writer, exact ciphertext snapshot comparison,
private temporary file, file fsync, atomic replacement, directory fsync and exact
readback. Uncertainty is shared across store instances. Once a document may have
changed, cancellation or lost ACK is a storage uncertainty, not proof that nothing
was saved/removed. A fresh authenticated root and exact snapshot reread are
required before another mutation. The root and other slots are never deleted by
selected-wallet removal.

Before native inventory inspection, the same ciphertext-writer lock removes
abandoned `.wallet-<UUID>.tmp` files. Only no-follow, current-UID, private,
single-link regular files within the existing maximum record size are eligible;
the named inode is rechecked before unlink and the directory is synced after
removal. iOS attempts to verify an eligible temporary's existing file-protection
attributes, but missing or incomplete per-file protection does not block its
safe removal: a crash can precede protection assignment. Committed
document/root/counter/journal names are never cleanup
candidates. Inspection or deletion failure preserves committed records, reports
unavailability and can be retried; it does not authorize a root reset. Unlinking
an orphan does not claim secure erasure of flash blocks, filesystem snapshots or
OS caches containing an earlier ciphertext.

Android stores the distinct 64-byte root in a distinct AES-GCM envelope under a
new hardware Keystore alias with `setUserAuthenticationRequired(false)`. Its
actual StrongBox/TEE level, AES-256/GCM policy and nonexportability are still
checked; software or unverifiable keys remain unsupported. Root/document/counter/journal
files are under the no-backup directory and existing backup/transfer exclusions.
iOS uses a distinct nonsynchronizing `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
Keychain identity whose addition requests accessibility only, without an
authentication ACL, and excludes its private document directory from backup.
Every fixed-root Keychain operation (including attribute-only inventory, data
reads, add and delete) supplies `kSecUseAuthenticationContext` with a fresh
`LAContext` whose `interactionNotAllowed` is true. The context is never evaluated,
previously authenticated, cached or shared between operations. It only suppresses
interactive authentication; it does not grant access or change the Keychain ACL.
An authentication requirement returns an error, never a credential prompt.
This follows Apple's replacement for deprecated
[`kSecUseAuthenticationUIFail`](https://developer.apple.com/documentation/security/ksecuseauthenticationuifail)
and its documented
[`kSecUseAuthenticationContext`](https://developer.apple.com/documentation/security/ksecuseauthenticationcontext)
reuse semantics.
Security.framework may return an opaque accessibility-only `SecAccessControl`
and `synchronizable=false` as CFNumber zero: validation accepts those measured
representations, while requiring the exact WhenUnlockedThisDeviceOnly class,
identity, policy marker, nonsynchronizing value and Root64 length. Opaque ACL
presence or CFEqual is not evidence of its authentication flags. This class prevents access while the
phone is locked without requiring a configured phone passcode. The choice follows
[Apple Keychain data protection](https://support.apple.com/guide/security/keychain-data-protection-secb0694df1a/web).
Android's [key-generation policy](https://developer.android.com/reference/android/security/keystore/KeyGenParameterSpec.Builder#setUserAuthenticationRequired(boolean))
separately controls user authentication; disabling it does not establish hardware
backing, which remains independently verified. Old authentication-required keys
or WhenPasscodeSetThisDeviceOnly Root64 records are rejected, without conversion
or migration. At inventory/startup, an unusable root may be retired only after
a successful Keychain query establishes invalid attributes or root bytes, and
the document is absent or the Rust startup parser reports no occupied slots.
Keychain query failures, including interaction/authentication errors and Decode,
are not absence or invalid-policy evidence: they preserve files/root, report a
bounded inspection issue and can be retried. Only ItemNotFound establishes
absence. The ciphertext writer lock covers the empty-store proof, exact snapshot
recheck, fixed-key removal, removal of the empty document/counter/journal and
directory sync. Occupied, malformed or unreadable documents are preserved and
use the existing storage-problem result. Cleanup uncertainty stays blocked until
its existing exact-state reconciliation succeeds; a later query failure never
authorizes deletion or an authentication prompt. The old 80-byte seed is never
parsed as a root or adopted as compatibility data. Existing signing/phrase primitives
receive only operation-local canonical wallet material after a fresh root read.

Android uses BOOT_COUNT with elapsedRealtime; iOS uses KERN_BOOTTIME with
mach_continuous_time. Clock regression uses the conservative reboot behavior.
Hardware attributes, locked-device Keychain behavior, reinstall/Offload retention
and power-loss durability require physical acceptance; injected filesystem cuts
and simulator tests do not establish them.


### Native pending-owner expiry and failed publication

Every native wallet ABI entry expires forgotten add/change authorizations before
admission checks. Reserved and staged owners have the same 120-second action
bound; a late probe or ACK cannot publish expired material. Swift/Kotlin retain
responsibility for their action-deadline timer and immediate lifecycle cleanup.
The Rust check runs at ABI entry and publication, not a background erasure thread;
it does not promise erasure at a wall-clock instant while the process is suspended.
An exact pending switch ticket contains no entropy and may remain only to finish
its old-worker drain. Wrong-stage commands and cancellation retire that ticket.

If a document may already have been committed but selection publication fails,
the native ABI invalidates the old selected key and viewing context through full
Lock. Pending cleanup is not successful cancellation or successful removal.
Native adapters additionally latch storage uncertainty until exact authenticated
readback reconciliation. No new operation may use the former selected key.

A selected session checks the complete authenticated document commitment in Rust,
including changes to another slot. Matching only the chosen slot generation is
insufficient. Malformed native inputs and presentation fields use outcome 8;
corrupt/authentication-failed custody documents continue to use storage outcome 5.

## Flutter entry and presentation boundary

`vaultInventory` is a strict version-one public storage observation. Occupied
admissible storage is `locked`, not an authenticated session. `vaultInspect`
accepts only `{version: 2}` and returns one exact tagged result:

- `opened` plus the version-one locked inventory, only after native confirms
  both the selected slot key and its live viewing identity.
- `observed` plus a non-locked inventory. A genuinely unavailable protected key
  remains an error; the absence of a configured device screen lock is not a gate.
- `cancelled`, a drained deliberate dismissal that requires explicit retry.

No result exposes slot count, names, IDs, passcodes or secret material to Dart.
Welcome remains unchanged with no entry button when no slot is occupied.
An occupied store offers only passcode entry: the keypad has no setup action,
and the entry result cannot route to setup. Settings **Add another wallet**
opens Welcome without Lock. Back before Create/Restore returns to the opened
Settings. Welcome Create/Restore checks public capacity, then native rechecks it
under the storage owner before the exact authority transfer. Early full refusal
keeps the source open; final-add full refusal after Lock returns to numeric
entry. **Lock wallet** clears all old presentation before another native entry.

Command 17 (all eight fields empty) captures the exact open selection and drains
it into a post-lock `SetupTicket` bound to wallet epoch, network and activation.
Outcome 7 polls only its own outgoing drain; outcome 0 confirms pending setup
authority. Replaying 17 after success is stale. Command 18 (all fields empty)
claims this permission once before occupied native recovery. Rust's occupied
kind-6 reserve consumes the active ticket; empty setup retains its original
admission. A durably acknowledged duplicate PIN returns only that same ticket
for retry and preserves the charged attempt. Other cancellation/expiry does not
mint replacement authority. Command 6, replacement selection, actual lifecycle
retirement, setup flow exit and process death revoke pending/active permission.
Prepare/Protection have no new timeout; existing finite native action/drain
bounds stay unchanged. Active hidden context can initiate this same transfer.
Native recovery cancellation requires numeric entry before a fresh addition.

`beginWalletAddition` accepts exactly `{version:1}` and replies exactly
`{version:1,status:locked|full}`. It returns full before issuing or locking.
The native theme-ground cover precedes selection retirement. Distinct incoming
`walletAdditionRetired` carries the existing `{version:1,epoch}` render identity,
never setup authority. Dart retires its wallet Navigator and metadata below the
cover, then acknowledges the exact target setup/closed frame as
`{version:1,epoch,rendered:true}`. Stale frame ACKs cannot remove a newer cover.
Native cleanup and ticket admission never wait for animation or rendered ACK.
Actual lifecycle uses the ordinary retirement event and wins over setup.

An exact selected-slot removal receipt shows **Wallet removed** and **Close
Vizor Vault and open it again.** without observing remaining slots. It has no
Back or setup action. Actual background and subsequent entry restart the public
startup decision. A cancelled/absent/uncertain receipt never proves removal.

A native full-screen controller can pause Flutter without backgrounding the app.
Native `walletSelectionRetired` notifications carry only `{version: 1, epoch}`
with a positive process-local monotonic epoch. They are sent when the existing
native lifecycle authority starts selection retirement, never on mere modal
presentation. Dart rejects late publications, hides old wallet metadata and
requires an exact full Lock before re-entry. Duplicate epochs are ignored.
Unconfirmed Lock is a retryable local fence, not evidence of damaged storage.

Name, avatar and setup provenance belong to the selected encrypted slot. Theme,
Experimental one-time verification and QR auto-close remain app-wide preferences.
The retired Home image preference is no longer read, migrated or deleted.
Network choice is process-local and survives selected-wallet Lock;
only a cold process starts on Mainnet. It is neither slot metadata nor a QR-supplied value.

## Fresh selected-wallet authorization

Before showing a signing or phrase keypad, native captures command 15's selected
session and the existing immutable operation token. An intent is one purpose byte
(1 ordinary sign, 2 shared/independent finish, 3 round/vote finish, 4 phrase)
followed by that 32-byte native token. This grants no signing permission.

On six-digit submit, command 2 uses kind 7, the intent and captured session. Its
reservation checkpoint is durably written and read back before command 3 probes
the PIN. The PIN must open exactly the captured wallet id, slot and generation;
another wallet's valid PIN is a charged mismatch and never switches selection.
The settled document/counter must also be durably written/read back before
command 4 publishes a 32-byte one-use read grant. No seed is retained waiting for
input or durable acknowledgement.

Command 5 consumes the exact grant and intent once, under the unchanged selected
session, document, network/activation and viewing generation. Ordinary command 5
without a grant is stale. Lock, cancellation, expiry or a changed selection revoke
the grant. The existing exact network-entry and hidden-passphrase tokens remain
narrow PIN-free command 5 scopes; they cannot authorize signing or phrase display.
Successful setup/unlock already publishes viewing identity at durable selection
commit and does not perform an additional secret read.

The native keypad stays over the immutable review. Closing it before submission
returns to that review with the original deadline and zero signatures. Each
explicit signing action asks once: one ordinary payment, one independent batch,
or one reviewed continuation round (including voting), regardless of the number
of PCZT members in that reviewed action. No OS credential handoff exception
survives. Mere inactive presentation conceals secrets; actual background or phone
lock retires setup and selected material under the existing cleanup rules.


## Wallet-start selection and native metadata

After Rust validates a restored 24-word draft, its existing native recovery
window asks for unknown (the default), month/year, or a block height. Creation
and dice retain their existing creation month and skip this question. The
choice belongs to that exact draft until durable publication. Back shows the
same read-only words; editing aborts only that draft, preserving the already
active setup ticket. PIN Back clears PIN input and returns to the choice using
the same committer and original deadline. Cancel, background, unsafe capture
and process death discard both draft and choice through the existing drain.
The sequence remains command 17 -> 18 -> choice -> kind-6 duplicate reservation
-> command 14 -> exact durable ACK. The choice itself reserves no PIN attempt.

Command 14 field 7 is exactly 13 bytes: origin (1), ASCII setup `YYYY-MM` (7),
start kind (1), big-endian value (4). There is no old-length command fallback.
The month selected for first use is distinct from the local setup month.
Explicit choices require restored origin; a selected month must be canonical,
at least 2018-10, and no later than the native local month on Continue and the
supplied setup month at Rust's write boundary. Heights are ASCII digits up to
10 characters, normalized only by parsing leading zeroes, in 419200..=u32::MAX.
An invalid choice disables Continue without introducing unapproved error copy.
If the device month precedes 2018-10, the month option is disabled. Stored
months are not revalidated against a later device clock.

The entropy-free presentation is 146 bytes, followed by the 8-byte little-endian
selection session: 154 total. Relative offsets 141 and 142..146 hold the start
kind/value, and 146..154 is the session. Native command 19 is a read-only
preview: field 6 is exactly that 8-byte session, every other field is empty.
It returns only an optional 4-byte big-endian height in extra, with no token,
document, or checkpoint. Lock, hidden context, mutation, and a different
selection reject the preview. It neither retrieves root/seed nor spends a PIN
attempt. The native `vaultSetupMetadataRead` channel uses local version 2 and
exactly `version,network,origin,month,startKind,startValue,effectiveHeight,session`.
Hidden contexts return null base metadata and session. Unknown historical
origin/month remain distinct from a failed read.

Old zero-tail slots read as no explicit start. Rename, avatar and PIN changes
preserve the five new bytes. Old readers reject a matching slot with a new
nonzero choice; a different old-format slot under a different PIN remains
readable. That test does not claim an old app can safely rewrite a whole
mixed-format document. There is no downgrade build or migration in this unit.
