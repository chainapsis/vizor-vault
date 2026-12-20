# Architecture guidance

The [current-contract](SECURITY.md#current-contract) and
[evidence policies](SECURITY.md#threat-model-and-evidence) are owned by Security.
Working rules are in [AGENTS.md](../AGENTS.md);
Rust navigation and tests are in [crates/AGENTS.md](../crates/AGENTS.md).

## Responsibility boundaries

| Layer | Responsibility |
| --- | --- |
| Vizor / online test host | Sync, note selection, proposal/PCZT, proofs, original-PCZT signature verification, finalization and broadcast |
| Flutter | Screen selection, transitions, copy, layout, errors, completion screens and verified review |
| `vault-core` | Ownership/policy validation, immutable requests/reviews and response verification; no custody dependency |
| [`vault_core::bonsai`](../crates/vault-core/src/bonsai/mod.rs) | Experimental post-quantum transparent review, signing, public keys for the account QR and the key-0 receive address over the shared Zakura 7.x dependency family; no custody or storage |
| `vault-store` | Custody, protected storage, key material and secret signing; depends on core |
| `vault-mobile` | Shared Rust session policy, Auto-lock, Lock/hidden-close executors, privacy permission and context admission; native C/JNI boundary |
| `vault-protocol` | Bounded QR framing, schemas and request/response binding |
| Android / iOS native | Only the six native responsibilities below |
| JNI / C ABI | Direct native secret access and shared Rust owners; Flutter receives opaque handles, non-secret results and only the bounded secret exceptions in Security |

### File size and ownership

Give each new subsystem its own file at the boundary that owns its state,
lifetime or contract. Keep entry points focused on wiring. Split existing
large files incrementally by extracting coherent responsibilities with their
tests. Preserve behavior, cleanup order and test coverage across each move.

### Flutter app coordination

[AppController](../app/lib/app/app_controller.dart) coordinates navigation,
session changes and the shared private operation lease. Its public calls delegate
to library-private owners that read live app state across asynchronous work.

- [Wallet entry](../app/lib/app/wallet_entry.dart) handles explicit locking,
  failure retry and network changes through re-entry.
- [Wallet addition](../app/lib/app/wallet_addition.dart) owns the capacity read,
  transfer from an open vault and cancellation before setup takes over.
- [Context changes](../app/lib/app/wallet_context_change.dart) own extra-word
  transitions, their presentation deadline and verified display refresh.
- [Phrase view](../app/lib/app/phrase_view.dart) and
  [account reveal](../app/lib/app/account_reveal.dart) each track their own
  presentation receipt, cancellation and cleanup across route exits.
- [Scan routes](../app/lib/app/scan_routes.dart) coordinate selection, review
  and dismissal through the existing scan handoff owner.
- [Recovery guidance](../app/lib/app/recovery_guide.dart) retains the return
  path. [Home notices](../app/lib/app/wallet_notices.dart) match each dismissal
  to the occurrence shown, even when a later notice has the same text.

The [wallet retirement owner](../app/lib/app/wallet_retirement.dart) tracks the
selected wallet’s removal attempt through launch, cancellation, receipt
reconciliation and disposal. An unresolved attempt keeps its original ID
even when the Dart lease has been released.

### Native entry points

Under [iOS Runner](../app/ios/Runner), file names below omit `.swift`.

- `NativeBridge` wires channels and owns live state. `NativeBridge+Purpose` checks
  session context, routes requests and coordinates cancellation and account
  disclosure. `NativeBridge+Camera` handles camera admission
  and capture. `NativeBridge+ScanSession` wires scan owners and handoffs.
  `NativeBridge+Setup` handles setup, recovery input, word display and wallet addition.
  `NativeBridge+Session` coordinates wallet credential attempts, lock scheduling,
  background retirement and foreground resumption. The bridge retains the live
  state and Rust owns the session transitions.
  `NativeBridge+Responses` maps replies and errors. `QRCameraRegistration`
  registers the platform view, `QRFrameCoordinator` handles frames and
  `UnifiedScanInput` defines commands and strict channel parsing.
- `SigningRoundChannel` parses channel requests. `SigningRoundPackets` owns
  native leases, review buffers and response frames.
  `IOSSigningRoundCoordinator` in `SharedSpendCoordinator` keeps the aliases,
  decoded review and display of the one round, and `SigningRoundHandoff` runs
  its steps from scan to response.
- `VaultStore` owns the protected queue, custody admission and network activation
  in `IOSVaultCoordinator`. Its `VaultProtectedRequests` extension admits and
  dispatches signing, export, passphrase, phrase and address requests.
  `VaultOperationLifecycle` tracks OS work and interruption. `VaultSelectedRead`
  borrows the selected authorization and `VaultOperationDelivery` drains the
  worker before delivering a result or returning the storage root.
  `VaultViewingReads` handles review
  and address reads. `AddressVerificationData` holds verification
  inputs and results. `VaultReadStatus` maps read statuses and `VaultFailure`
  defines failures.
- `ViewingInstallOwner` commits or cancels prepared installs.
  `AccountReveal` handles reveal IDs, intents and cleanup. `LifecycleGate`
  validates active-state tickets.
- `SelectedWalletAuthorizationRequests` defines authorization inputs and
  `WalletAuthorizationDeadline` tracks their budget. `SelectedWalletPresentation`
  handles presentation reads. `SettingsGuidance` and `AppVersionMetadata`
  isolate OS settings and bundle queries.

### Shared operation ownership

`packet_schema.rs` generates the fixed-byte packet layouts and field sentinels.
Lifecycle results carry `dirty_owners` independently of effects. Schedule the
wake first, read each dirty snapshot and acknowledge its exact ticket and
revision. RETIRE releases the adapter after cleanup. A stale acknowledgement
cannot retire a successor.

One VIEWING mutex protects `CustodySelection`, `SessionLifecycle`, `FlowOwners`,
`WalletSettingsOwners` and `ScanOwners`. The lock order is Gate → Viewing →
Session → Draft. `PostLockActions` runs deferred work outside the viewing lock.
The activity flags (`vault_activity_flags`) project busy operation and private
presentation together. Adapters add OS facts such as pending UI and worker drain.
Rust checks admission again for each action.

S4c–S8d share this boundary across credentials, setup, protected operations,
settings, scanning and camera delivery. Rust publishes setup phase, revision and
permitted actions. The adapters perform biometric prompts, protected storage
and bounded display transfers. The specialized switch and reveal flows use
`ProtectedFlowCore` for ticket ownership. On Android, switch reservation
precedes the OS root borrow; on iOS, `VaultStore.swift` reserves
`storageGate.reserveOwner()` and binds the base cache before starting
`protectedRelay.beginSwitch`. A selected generation must be bound before proof
and the adapter waits for settlement before reporting success.

### Android adapters

Under the [Android vault package](../app/android/app/src/main/kotlin/com/keplr/vizor/vault),
file names below omit `.kt`.

- `MainActivity` wires `AndroidScanSession`, `AndroidSetupSession` and
  `VaultObservationChannel`. Setup uses `SetupFlowRelay` to forward
  Rust snapshots and perform device work.
- `AndroidWalletSession` coordinates scopes, network changes and lock settlement.
  `AndroidWalletActions` extends it with wallet entry, authenticated actions,
  disclosure and wallet command handling. The private adapter in `MainActivity`
  reads live Activity state for both layers on one instance. Rust owns session
  transitions.
- `AndroidVaultCoordinator` in `VaultCoordinator` extends `VaultOperationExecution`
  for authentication, retries and result delivery. Its base `VaultOperationLifecycle`
  owns reservations, retirement and cleanup. `VaultNativeSessions` wraps native
  session calls and `SessionTransitions` drives Rust session commands.
- `AndroidMultiWalletStore` in `MultiWalletStore` owns creation and restore.
  Its sealed base `MultiWalletOperations` handles existing-wallet reads and
  credential actions on the same store instance. `MultiWalletInventory` reads
  inventory and capacity with a fresh observation or the current owner's use
  lease. Addition recovery renewal always uses the current owner.
  `WalletRootEnvelope` defines the root record shared by inspection and creation.
- `WalletAuthorizationPresenters` adapts passcode and biometric prompts.
  `BiometricConfigurationFlow` coordinates enrollment changes and
  `BiometricConfigurationAttempt` tracks each attempt.
- `AndroidSharedSpendCoordinator` in `SharedSpendCoordinator` owns approval and
  response display of the one round. Its sealed bases `SigningRoundLifecycle`
  and `SigningRoundPackets` handle the scan, review and closes, and read native
  packets through `SigningRoundNative`. `SigningRoundReview` reads the review
  identifiers and the response geometry it bounds.
- `AndroidVaultStore` in `VaultFailureMapping` classifies platform failures.
  `VaultKeys` handles Android Keystore access and `VaultBlobFiles` keeps shared
  wallet ciphertext temporary helpers. `MultiWalletOperations` scopes direct
  buffers to calls through `VaultNativeAccess`.

Both platforms separate wallet presentation and settings calls into
`WalletPresentationChannel` and `WalletSettingsChannel`. `WalletFiles` owns
wallet file I/O on each platform.

### Native responsibilities

Native production code is limited to these six responsibilities:

1. **Secret verification and storage.** Accept each submitted credential once,
   bind its operation to a one-use, purpose-bound token, and use Rust for
   verification and storage, attempt limits, key derivation and zeroization.
   Never return keys or secrets outside the bounded Security exceptions to Dart.
2. **OS-only features.** Camera frames, biometric system prompts,
   Keychain/Keystore and file protection, observed connectivity state and
   iOS keyboard frame notifications belong in native code when they require an
   OS API.
3. **One app-wide privacy cover.** Synchronously cover the app on inactivity,
   backgrounding, app switching and capture, and enforce Android `FLAG_SECURE`.
   Use one cover for the whole app, not a cover per screen. iOS adds the
   undocumented app-wide [screenshot shield](SECURITY.md#ios-screenshot-shield)
   and routes screenshot notifications by its live state.
4. **Lifecycle authority.** Observe actual background, device-lock and capture
   state, report them to the shared Rust lifecycle owner, and run the effects
   it returns.
5. **Flutter secret presentation.** Recovery input and indexed review,
   extra-word input, word display and backup quiz use their separate
   bounded Flutter exceptions in Security. Native owns their authority.
6. **Minimal glue** required for the five responsibilities above.

Native code must not own screen selection, transitions, copy, layout, error
presentation or completion screens. Ordinary screen transitions must not use
per-screen presentation tickets or conceal/show acknowledgement round trips.
Native UI is limited to the app-wide privacy cover and OS system prompts.

Before adding native code, ask: **Does this need an OS API or handle a secret?
If neither, implement it in Flutter.**

Every PR that changes native code must report iOS and Android production-code
additions, deletions and net change in its description, excluding tests. Each
stage must actually reduce native production LOC from its preceding stage.

Flutter targets Android and iOS (iPhone only).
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
  Response --> Retained[Retained signed response]
  Retained -->|redisplay: same response, no new approval| Response
  Retained -->|next scan| Scan
  Retained -->|Done or terminal exit| Retire[Revoke, hide, acknowledge and drain]
  Lifecycle[Lock, grace expiry, capture or replacement] --> Retire
  Review -->|eligible background return| Review
  Retained -->|eligible background return| Response
  Auth -->|approval timeout and exact rollback| Review
```

- Flutter's presentation lease follows opening, native ownership, closing and
  exact child cleanup. Unknown cleanup blocks replacement. A retained response
  settles presentation while its native session remains owned.
- Each scanned request is independent: it has its own review and approval, and
  the app carries no accepted prefix or approval from one request to the next.
  Redisplaying a retained response reopens the already signed response from its
  native owner without approval or signing; the Flutter retention state keeps
  the review it was published with and accepts no caller-supplied response
  kind. Scanning the exact same request again also replays that response. Any
  other scan is a new request that needs a new approval.
- Rust owns the phase of the one round and orders every cancel, end, hide and
  approval settlement. Native reports them through
  [`vault_lifecycle_event`](#auto-lock-lifecycle), keeps the caller until the
  answer arrives and reads the phase from `vault_round_phase`. Rust waits for
  its running workers, then rolls back to the same review, keeps an earlier
  response or ends the round. A stronger close joins a running one, and both
  callers get its answer. Native keeps only app aliases, decoded values and the
  display, and names no Rust token to close a round.
- Native camera and response owners require actual capture stop, publication
  fences and rendered-hidden acknowledgements; see [QR transport](QR_TRANSPORT.md).
- `ViewingOwner` owns selected identity and continuation authority;
  process-wide `SessionOwner` excludes concurrent signing, phrase, address,
  export and scan operations. Rust lock/drain rules are in `crates/AGENTS.md`.
- The native authorization owner registers and admits credential operations
  and owns revoked pending-grant cleanup. Flutter renders only the bounded
  PIN/app-password input under the protocol below. Custody retrieval and
  read-grant consumption remain separate operations under
  [security authorization](SECURITY.md#wallet-custody-and-authorization).
- Rust owns security-log decisions, queue, delete fence and sealed storage.
  Native relays bounded events and signals through one serial log worker and runs
  the iOS protection callbacks on that worker. Logging cannot authorize or delay
  signing; see [local security activity](SECURITY.md#local-security-activity).

Storage observation is triggered by cold entry, protected-storage return,
actual foreground return or explicit retry. Cold entry retains the launch
surface until a verified public route or opaque credential entry frame is
available. Credential completion settles its exact native result and Dart retires
the local form without a rendered Home/failure reply. Only the one global
privacyCover/privacyReady handshake releases an OS privacy cover; it never grants
native open or inventory authority or delays operation completion. Later checks retain
the last verified surface while pending and block on real faults.
Busy/inactive checks wait for owner-settled or lifecycle events, without
polling or replaying protected actions. Keyless scan cancellation and unused
consent exit schedule no observation; authentication-only inactivity is not a
foreground return.

### Operation-scoped credential boundary

Flutter owns credential routes, method choice, copy, input, retries and
completion. Native keeps the security phase machine, candidate/confirmation
comparison, durable attempts,
biometrics, storage, original deadlines and actual worker drain. The security
exception in [SECURITY.md](SECURITY.md#flutter-credential-entry) remains bounded to
whole PIN/app-password input. Individual recovery display words have the separate
W exception below. Recovery input has a separate one-way index submission;
extra-word input has its bounded transient exception. Roots, seed bytes
and Rust read grants never cross this boundary.

The [PIN shuffle preference](../DESIGN.md#unlock-method-and-optional-vault-keyboard)
is independent of native admission and attempt accounting. Shuffle defaults
to on. The independent setup completion marker defaults to false. Keep keys
empty during a read (up to 1.5 seconds). A failed refresh retains a confirmed
choice. Without one, a failed or timed-out read gives one prompt a shuffled
keypad that accepts input. Never save that choice. The next active prompt
silently reads again. If a write and its readback both fail, discard the previous
choice and read afresh on the next prompt without replaying the write.
A prompt keeps its layout through edits and rebuilds.

Use the existing `com.keplr.vizor.vault/secret` channel and StandardMethodCodec.
Cap every request, reply and incoming event at 4 KiB **before decoding**. Reject
unknown fields/types/enums. Do not decode native error-envelope details or echo
input. Encode owned input once, erase source buffers synchronously, retain the
encoder allocation until its messenger borrow ends and wipe it in finally.
Tokens are owned 32-byte Uint8Lists with at least one nonzero byte; they are
single-submission capabilities issued internally by native, never read grants.
Do not log tokens or credential bytes. `operation` is the existing 64-lowercase-hex
request ID. No credential route ticket, screen revision, activation or rendered
ACK exists in this protocol.

#### Extra-word input wire

The [extra-word exception](SECURITY.md#flutter-extra-word-entry) uses the same
4 KiB secret channel. All four methods carry integer `version:1` and a
64-lowercase-hex `id`. `extraWord.begin`, `extraWord.await` and `extraWord.cancel`
carry no other fields. `extraWord.submit` carries exactly `token` (32 bytes),
`primary` and `confirmation` (each at most 256 raw UTF-8 bytes) in addition.
Only this method's two input byte fields get the 256-byte decoder allowance;
other credential scalar limits remain unchanged.

Begin and retry return exactly `{version,id,status:"input",token,feedback}`;
feedback is `none`, `mismatch`, `invalid` or `limit`. Submit may instead return
`{version,id,status:"accepted"}`. Native registers and retains terminal truth
before publishing input. Await returns `{version,id,status:"opened"|"cancelled"}`;
it does not wait for rendering. Cancel confirms `{version,id,status:"closed"|"absent"}`.
Closed failures use exactly `{version,id,status:"failed",code}`, with code in
`vault_busy`, `vault_inactive`, `vault_cancelled`, `vault_expired`, `vault_denied`,
`vault_unavailable`, `vault_storage`. Unknown shape/type/identity fails closed.
Capabilities never expose a Rust token or authorize a different operation.

Flutter keeps the empty checking form until context, inventory and name adoption
finish, bounded by the existing 15-second presentation deadline. Native custody
and attempt deadlines remain authoritative. There is no per-route frame ACK,
display ticket, native modal or extra channel.

#### Exact operation wire

Credential step envelopes use integer `version:1`. The purpose request has its
own version, listed below. Register the terminal observer when admitting the
operation. A presentation push cannot start authentication.
The Dart parser and synthetic interoperability fixtures are
`app/lib/core/native/credential_operation_contract.dart` and
`fixtures/app/credential_operation_v1.json`.

Every credential-capable start/advance includes a fresh child `operation`
alongside the purpose arguments. Native validates and removes `operation`
before checking those arguments. Parent IDs and immutable intent bindings
retain their existing lifetime. Read/cancel/await APIs retain their typed replies.

| Start/advance | Purpose arguments in addition to `operation` |
| --- | --- |
| `vaultInspect` | `version:2` |
| `networkSwitch` | `version:2,session,target` |
| `configureVaultBiometrics` | `version:1` |
| `configureVaultSigningSettings` | `version:1,policy` |
| `launchVaultPasscodeChange`, `launchPhraseView`, `revealAccount`, `revealReceiveAddress`, `revealQuantumSafeAccount`, `launchVaultRetirement` | `version:1,id` |
| `finishSharedSpend` | `version:1,id,reviewId,binding`; a fresh child for every round |
| credential-capable `continueSetupFlow` | `version:1,id,generation,revision` and `method,useBiometrics` or `action` |

Before admission, general-purpose start calls retain their existing typed errors.
The bounded reader matches only `credentialAdmissionCodes` in
`credential_admission_failure.dart`, skips the provider message as bytes, and
accepts only a flat map of fixed diagnostic fields. Existing purpose decoders
validate those fields and normalize the error; unknown codes/details confer no
authority. The secret channel continues to reject every error envelope.

| Pre-admission code group | Allowed codes |
| --- | --- |
| Shared admission/storage | `vault_native_status`, `vault_busy`, `vault_inactive`, `vault_cancelled`, `vault_denied`, `vault_expired`, `vault_unavailable`, `vault_storage`, `vault_custody_missing`, `vault_custody_corrupt`, `vault_network_mismatch`, `invalid_argument`, `invalid_vault_inventory`, `vault_native`, `vault_already_exists`, `vault_missing`, `vault_corrupt`, `vault_not_empty`, `vault_wallet_full` |
| Presentation | `vault_phrase_interrupted`, `vault_screen_capture_active`, `vault_screenshot_taken`, `vault_recovery_screenshot_exposure`, `vault_recovery_interrupted` |
| Biometric policy | All exact entries of `biometricPolicyChangeCodes` in `biometric_policy_change.dart` |
| Signing | `vault_invalid_input`, `vault_binding_mismatch`, `vault_signing_failed`, `vault_camera_permission`, `vault_resource_limit`, `vault_unsupported_request`, `vault_unsupported_version`, `vault_retired_request`, `vault_round_continuation_unavailable`, `vault_unsupported_address`, `vault_external_sapling_recipient`, `vault_orchard_inflow`, `vault_sapling_new_funds`, `vault_one_time_address_verification_disabled`, `vault_consensus_branch_expiry`, `vault_expiry_out_of_range`, `vault_multiple_external_recipients`, `unsupported_request`, `unsupported_version`, `retired_request`, `one_time_address_verification_disabled` |

`finishSharedSpend` also retains its exact pre-admission sharedSpend error map
in a success envelope; its existing closed purpose error decoder runs before
the operation-step decoder. Neither form of pre-admission error admits an owner.

| next | Additional fields beside version/operation/next |
| --- | --- |
| `needCredential` | `purpose`, `method`, `remainingDelayMs`, `token`, `feedback` |
| `done` | `result` |
| `failed` | `code` |

`purpose`: `unlock|current|set|confirm|delete|authorize`. `method`: `pin|password`;
password confirmation is combined in `set`, never a separate `confirm` step.
`remainingDelayMs` is integer 0..3,600,000. `feedback` is exactly
`none|mismatch|confirmationMismatch|duplicate|biometricCancelled|faceIDUnavailable|
touchIDUnavailable|biometricsUnavailable|biometricsLockedOut`; Face ID and Touch ID
feedback is iOS-specific; unavailable and locked-out guidance applies to both
platforms without retiring enrollment. Delay text
is derived locally from the remaining delay. Native still enforces its clock.
The failure codes are `invalidRequest|staleOperation|denied|unavailable|cleanupUncertain|
busy|inactive|expired|custodyMissing|custodyCorrupt`. Only the exact protected
storage errors `vault_custody_missing` and `vault_custody_corrupt` produce
`custodyMissing` and `custodyCorrupt`. Dart restores the corresponding typed
custody fault without provider details. A `failed` step ends the operation.
A retryable rejection returns a fresh `needCredential` step and token.
Ambiguous transport never automatically resubmits.

`result` has exactly four fields: `outcome:completed|cancelled|absent`,
`selectionSession:null|<16-lowercase-hex>`, `biometricEnrollmentRetired:bool`,
`value:map|null`. Enrollment retirement is valid only on completed. The purpose
client decodes value with its existing closed decoder; no generic payload decoder
is introduced. A successful unlock/credential mutation includes its new Rust
selection session, which Dart adopts atomically with that exact operation result.
Payloads exceeding the secret reply cap, including QR data, remain in their
existing purpose API final observation; the credential child done.value is null.
For account reveal, `readAccountReveal({version:1,id})` returns the original full
account/receive-address reply only after that same engine and reveal owner has
settled successfully. It performs no new authentication, replay or restart and
cannot outlive concealment/expiry. Dart calls it only after completed/null and
uses the existing `AccountDisplay.fromReply` decoder. Signing QR matrices stay
in `sharedSpendResponseFrame`; bounded response metadata remains in done.value.

After a confirmed Setup/Phrase parent terminal receipt, its purpose client
joins the captured exact credential child through local runner revoke before
returning. Idle Set/Confirm/Authorize input cannot survive parent cancellation.
The parent settles first so Setup revoke reads its retained terminal result
instead of requesting a Back rewind. Concurrent terminal observers join one
revoke; late parent receipts never revoke a successor child. This adds no wire
method or operationRevoked reason.

Secret calls `verify` and `commit` have exactly
`{version,operation,token,method,primary,confirmation}`. Primary is six ASCII PIN
digit bytes or 8..64 visible-ASCII password bytes; confirmation is null except
combined password set, where it has the same password bounds. The local flow uses
verify for unlock/current/authorize/delete and commit for native set/confirm.
Native validates the operation's legal phase, immutable intent, method/purpose,
token consumption and original deadline. Replies are the same closed step union.
`revoke` has exactly `{version,operation}` and returns that operation's observable
terminal step after real settlement. Revocation cannot undo an already durable
commit and never starts a replacement operation or restores old input.
Android serializes explicit Back with entry into the final Rust signing call.
Back before entry cancels the attempt. Once admitted, both observers wait for
the same finish receipt. Native privacy and lifetime interruption still apply.
On iOS a capture or terminating screenshot sends one operation-scoped
`sharedSpendEvent` with phase `revoked` before the signing owner can be retired
by its parent. Its result contains only `cause`, either `capture` for recording
or mirroring, or `other` for a terminating screenshot. Android sends an empty
revocation result.
Explicit Setup Back cancels only the credential child: native uses its existing
`returnToSetupChoice` security cleanup, erases the candidate, retains the valid
setup/restoration parent and returns cancelled with the exact lockChoice snapshot
as value. Background/capture/selection retirement still cancels the parent;
explicit whole-parent cancellation remains `cancelSetupFlow`. No phase-back
wire action or native navigation command is introduced.
Confirm-phase revoke is candidate-only rewind: the parent grant/Use, original
deadline and attempts remain unchanged. PIN-change returns cancelled with exact
`{version:1,id,status:rewound}`; Setup Confirm returns cancelled with exact
`{version:1,id,generation,revision,status:rewound}` and increasing parent revision.
Dart validates the purpose receipt and advances the same parent through its
existing launch/continue API with a fresh child operation. It never replays old
input or tokens. Native permits this only at the retained credential-Set
checkpoint. Change Current/Set use Cancel for whole-change cancellation;
Change Confirm uses Back. Setup Set Back returns lockChoice as above.

#### Signing cleanup notice

Native sends `sharedSpendEvent` with phase `cleanupDelayed` and an empty
result when Rust reports that a signing cleanup is still draining at its notice
deadline. On both platforms a response hide waits behind a running frame worker
and has the same notice.
It is non-terminal: the pending close reply still carries the only cleanup
result. Dart records it only while a close or hide is waiting and clears it
when that wait settles. It is delivered even while a unified scan holds the
request as a passive selection, whose scan screen shows the same notice. The [security rule](SECURITY.md#native-ownership-lifecycle-and-secret-memory)
owns the deadline and blocking behavior.

#### One global privacy host

`privacyAttach({version:1})` promptly returns exactly `{version:1,attached:true}`;
native asynchronously publishes its current session snapshot and privacy tuple
afterward. The shared credential-channel incoming handler accepts `sessionState`
and `privacyCover`. `privacyCover` retains exactly
`{version:1,coverEpoch,selectionEpoch,state}`. Both epochs are positive int64.
State is `open|locked|empty|lockUnconfirmed|unavailable`, a Rust fact rather than
a screen identifier. SelectionEpoch is a lock/selection privacy generation,
not the Rust selection session. Lock/replacement/removal/custody-state transitions
advance the privacy generation; a same-vault PIN change does not.
Each managed Lock, explicit or background, advances selectionEpoch exactly once.
Rust projects the existing Lock retirement epoch across pending, completion,
executor retry and late frame acknowledgements; native reports do not recount it.
An already-painted public Lock retains this accounting without installing a plate.

`sessionState` is exactly `{version:1,revision,selection,hidden,context,fault,
lockFailed,addition}`. Revision is a positive int64 encoded as a canonical decimal
string. Selection is `locked|open|switching|locking`; hidden is
`none|opening|open|closing`; fault is `none|storage`. `lockFailed` and `addition`
are booleans for the current Rust executor outcome and wallet-addition owner.
Context is exactly `{kind,generation}`: `unavailable` with `"0"`, or
`base|passphrase` with a positive uint64 decimal generation. No wallet identity,
secret, authority handle or presentation instruction is included. Rust observes
all these facts under the existing viewing mutex and advances revision on a
changed projection; exhaustion fails closed. A storage-fault report latches the
existing Rust cleanup fault, while an unavailable OS inventory suppresses the
viewing echo until a verified observation recovers it without clearing a fault.
Native publishes this snapshot first in the same main-thread turn before a
privacy tuple, secret-channel event/reply or main-channel settlement. Publication
never waits for rendering. Unknown snapshot delivery uses the existing native
transport-failure retirement, bounded against callback reentry.

Dart adopts only newer revisions, renders their context/Lock facts, and echoes
that context with wallet-data calls. It does not classify actual background,
poll hidden status or derive Lock/context replacement from privacy epochs.
The metadata-only `vault_wallet_context_check` is the sole method classifier and
data-owner binding check. It validates the exact echoed kind/generation before
admission and again on successful completion, including scan-owner transfer.
Native forwards only bounded method, context, id and reply-routing scalars;
whole requests, credentials or private payloads never enter this JSON parser.
The fixed snapshot/context results are 40/24 bytes on C and JNI. `selection`
alone is not viewing admission: an opening/closing/faulted selection can have
an unavailable context. The privacy tuple still has its separate exact-frame
release handshake below; neither snapshot grants custody.

The existing Rust viewing owner stores the privacy tuple, window context,
attachment and removal permission. Native supplies storage-inventory and OS
safety observations through `vault_privacy_transition`; it does not supply an
opened-wallet decision or maintain another epoch counter. Its fixed 40-byte
result carries only status, reply, context, tuple and effect flags. JNI allocates
the result buffer before admitting a transition. Android supplies a verified
passive inventory observation before returning that observation to Dart, so a
completed cold read cannot retain the initial unknown privacy state. Native
installs protection
before calling Rust on an OS transition and retains the actual window binding.
Removal is two-phase: Rust first permits the exact frame, native removes only
while that binding and OS safety still match, then Rust confirms removal against
fresh facts. A failed or unknown completion reinstalls protection and fences the
same context before native can report success. Old-context callbacks cannot
alter a successor window; only explicit attachment can replace a retired native
binding. Tuple changes retire any pending permission for the earlier tuple.
The shared privacy transition fixture binds Rust
decisions to both native result decoders and the unchanged Dart tuple.

The app host clears input and renders its matching opaque frame, then sends
`privacyReady` with that exact tuple. Reply is `{version:1,status:released|unsafe}`
or `{version:1,status:stale,coverEpoch,selectionEpoch,state}`. Native binds engine/
window, checks exact tuple equality and OS/capture safety before release. Stale
updates schedule a fresh matching app frame, without polling, timers or replaying
an old ready. Unsafe remains covered until native republishes on safe resume,
capture stop, a superseding lock result or word-borrow settlement. The latter
advances coverEpoch and republishes the tuple. Attachment loss keeps protection closed.
Neither operation completion nor a Flutter success flag releases this cover or
custody admission. Successful unlock and same-vault credential commits create no
new cover/ready dependency. Matching fault guidance can release only the visual
cover; the custody fault stays latched.

`operationRevoked` has exactly `{version:1,operation,reason}` with reason
`background|capture|screenshot|lock|expired|selectionReplaced|detached`. Native covers/revokes
first; Dart clears that operation's input immediately and rejects its late UI
result. Unused tokens and in-flight verify/commit count as private presentation.
Temporary inactive clears input but preserves the admitted operation/token;
actual background revokes them even during Auto-lock grace. Capture stop never
restores an old token or input. The controller retains only nonsecret local form
state. Method switch replaces empty local input without native navigation/token
renewal. Public waiting/Home/failure/Welcome derive from operation/inventory facts;
selection-retirement events retain native authority but return no rendered ACK.
Only the global privacyReady handshake can acknowledge the app privacy frame.

### Recovery-word input boundary

Flutter owns the restore editor and indexed editing sheet under the existing
app-wide privacy cover. Its public BIP39 English dictionary contains 2,048 words;
the route owns 24 mutable indices and a current lowercase ASCII prefix of at
most eight letters. It never joins a phrase. The value-free input button retains
one system input connection as its public ordinal changes. Word 24 closes and
seals that input; a separate Continue submits without another confirmation page.
Closing the sheet preserves an unfinished prefix. Selecting an entered position
erases that prefix and the selected word and tail, without prefilling old input.
Suggestion and entered-word accessibility labels contain only public ordinals.

`recoveryInput.begin|submit|cancel` reuse the existing 4 KiB secret channel.
Every command has the exact setup `id/generation/revision` plus a fresh random
64-hex `operation`; submit adds the one-use 32-byte token and exactly 48 bytes
of big-endian indices below 2,048. Native checks the current restore parent,
engine, foreground/global-cover safety and token before synchronously adopting
the borrowed indices. Decoded fields, reply tokens and encoder allocations have
the same wipe ownership as credential transport. Replies contain identities and
closed statuses only, never words or indices.

The native recovery owner retains credential authorization, Rust checksum,
storage, OS biometrics, wake ownership and actual terminal cleanup. A checksum
failure consumes the token and erases both drafts; Start over opens fresh empty
input with a new operation/token. Accepted submission retires Dart buffers before
awaiting native and keeps constant public paint until the existing setup terminal
reaches Home or failure. A transient OS cover conceals the same local input and
keeps its exact parent/capability, including a capability whose original begin
reply arrives while covered. It does not mint another token or reset a deadline.
Actual background, screen-off, Lock, capture or detach retires local input
immediately and cancels the exact parent. A screenshot interrupts with
`vault_screenshot_taken`, which does not claim words were captured; there is no
secret-progress RPC, route presentation ticket or render ACK.
See [Security](SECURITY.md#flutter-recovery-word-entry) for accepted framework
residue and the independent Android accessibility/keyboard runtime checks.

### Recovery-word display boundary

Flutter renders recovery words under the [display-word exception](SECURITY.md#flutter-recovery-word-display).
The W purpose terminal observation is separate from the credential child.

Settings authentication completes with word-free
`{version:1,id,status:readAuthorized}` in the child purpose value. Create
`continueSetupFlow` actions `revealWords|showWordsAgain` return public
`wordsReady` at an increased revision of the same parent/generation. Only an
exact create wordsReady snapshot accepts W release and then `beginQuiz` through
the joined handoff below. It promptly returns `quizReady`, never mounts native
Q and never waits for quiz completion. Quiz choices never enter `CredentialResult.value`.

All W messages use StandardMethodCodec on the existing bounded `/secret`
transport, with one incoming credential/privacy handler:

| Method | Exact fields |
| --- | --- |
| `wordDisplay.phrase.awaitTerminal` | `version:1,id` |
| `wordDisplay.phrase.consume` | `version:1,id` |
| `wordDisplay.setup.awaitTerminal` | `version:1,id,generation,revision` |
| `wordDisplay.setup.consume` | `version:1,id,generation,revision` |

IDs are existing 64-lowercase-hex purpose IDs. Setup uses the exact positive
int64 generation/revision of wordsReady. Every reply echoes those fields and
exactly one closed alternative:

- `status:words,words:[24 individual strings]` on consume only, each 1–8
  lowercase ASCII bytes; never a joined phrase or indices.
- `status:failed,code:invalidRequest|denied|staleRead|busy|inactive|capture|
  exposure|expired|unavailable|cleanupUncertain`.
- `status:ended,reason:closed|cancelled|continued|interrupted|capture|exposure|
  expired|suspended,cleanup:settled|uncertain`; continued and suspended are setup-only. Preserve a
  specific exposure cause together with uncertain cleanup.

Register one pending observation before consume, without awaiting it. FIFO
admission must not serialize behind the parked reply or count it as busy
channel/credential work. Native admits the read only with the original intent,
selection or prepared draft, grant, deadline, safe foreground and cleanup
state; consumes authority once and owns actual drain. Close uses the existing
exact-purpose cancel commands; the setup advance W branch closes that borrow.
Never retry
an ambiguous consume automatically.

Cap every request/reply at 4 KiB before decoding. Native writes individual
prevalidated dictionary ASCII bytes directly into one mutable success-envelope
packet, without an ordered native word list or generic word encoder. Keep it
valid through the messenger borrow, establish the pinned engine's independent
copy at the reply boundary, and wipe the full app-owned allocation on every
exit. iOS must not hand off then wipe an aliased mutable NSData; Android must
pin/test its synchronous JNI copy. Platform acceptance verifies the actual
shipping embedder; callback return alone is not universal copy proof.

Dart decodes directly into one route-local disposable OwnedWordDisplay,
clears decoded container references and mutable packets, and retains no words
in CredentialResult, app state/history, persistence, restoration or diagnostics.
Disposal invalidates adoption, empties the owner and removes word render and
semantics references before native cleanup/navigation. Late replies recheck
local generation/current selection/privacy and empty rejected owners.
Position-only semantics and nonselectable text expose no input/copy path.
Disable route snapshots and outgoing secret transitions. Dropping immutable
Dart/text-layout or engine copies is not zeroization; the W exception accepts
that weaker memory assurance.

N1: installing the one native global cover directly interrupts W even with
Flutter stalled, preferring a specific capture/exposure/expiry cause over
generic interruption. An already queued packet can arrive under that native
cover before Dart receives invalidation; dispose on invalidation and uncover
no surviving W frame.
N2: an open borrow makes privacyReady unsafe. For an outstanding cover, native
borrow settlement increments coverEpoch and republishes the global tuple;
Dart retires W and paints the matching safe public frame before Ready. No
polling, per-W ACK, cover cycle for normal navigation or separate revoke event.
N3: uncertain cleanup keeps the native fence and opaque unavailable cover;
only public fault guidance is allowed until native confirms cleanup. Resume
never restores words. Create need not have an open selected-vault privacy state.

Physical iOS VoiceOver/recording, paired protection observations and integrated
native/signing gates require separate verification.

### Backup quiz boundary

Q uses W's accepted display-word and residual-memory exception.
Native/Rust owns the exact create draft, RNG, stable per-position choice sets, challenge generation,
slot verification, three shared mistakes across 24 rounds, completion proof
and erase. Flutter owns presentation, feedback and reference retirement.
The shared closed contracts are fixtures/app/quiz_display_v1.json and
fixtures/app/setup_display_advance_v1.json. word_display_v1.json also defines
the setup-only suspended terminal.

Retire W synchronously and call wordDisplay.setup.advance with its exact
wordsReady tuple. Native transfers the existing setup parent's idle/wake hold
to the quiz scope before closing the delivered W borrow as continued. It
retains the wordsReady revision and one-use continued/settled fact, starting
no quiz. Await both this actual exchange and the original awaitTerminal
exchange, whose Futures finish after owned packet wiping in finally. A
synthetic controller terminal is not this barrier. Bound the join to five
seconds; any error, timeout or uncertain cleanup cancels the exact parent
and starts no Q. Pending packets still wipe when cancellation/replies drain.
Only one coordinator may then invoke continueSetupFlow(action:beginQuiz)
with the existing fresh credential child. Native consumes that settled fact
and rechecks the same parent and safe state before returning quizReady.
Remove beginQuiz from the general public continueBackup entry. Failed
beginQuiz cancels the parent except a definitive `vault_inactive` transient
refusal, which keeps the same parent for `resumeDisplay`. Never replay a lost
or ambiguous answer/action. W close's first accepted continued versus suspended
cause linearizes their race. A settled continued receipt remains continued;
suspension before acceptance makes old advance stale. A suspended handoff gap
that has not begun Q resumes at a fresh wordsReady revision.

All new messages use the same /secret StandardMethodCodec and 4096-byte
pre-decode request/reply cap, including failures. B is exactly
{version:1,id,generation,revision}: existing 64-lowercase-hex id, positive
int64 generation/revision. P is B plus round:1..24, a public word position,
not another challenge ID. Overflow fails closed. Use only two new names:

| Method and parent phase | Exact request | Exact success |
| --- | --- | --- |
| wordDisplay.setup.advance at wordsReady | B | B + status:retired,cleanup:settled\|uncertain |
| wordDisplay.setup.advance at quizReady | P | S + status:choices,choices:[five strings]; or terminal public S + status:advanced,cleanup:settled |
| quizDisplay.setup.choose at quizReady | P + slot:1..5 | P + status:answered,feedback:correct\|wrong,triesLeft:0..3 |

Native selects advance's branch from the current parent phase, never from
an untrusted request shape. A shape mismatching that branch is invalidRequest;
both fixtures include this case. Every failure echoes the request tuple
(B or P, excluding choose's slot) plus status:failed,code, with exactly
invalidRequest|denied|staleRead|busy|inactive|capture|exposure|expired|
unavailable|cleanupUncertain. No error-envelope text or extra fields is accepted.

S is the exact public SetupFlowSnapshot. quizReady adds round:1..24 and
triesLeft:1..3 to B + phase:quizReady, with no feedback, slot or choices.
Existing backupConfirmed/backupExhausted keep their fields. A choices reply
has precisely these seven quizReady fields plus status and choices. Exactly
five distinct lowercase ASCII choices of 1..8 bytes are sent individually;
no phrase, dictionary indices, seed/root, native token/read grant or correct
slot before answering crosses. Reuse the direct native writer and packet
copy/wipe ownership, never an ordered native String list or generic word encoder.

Register/retain the existing setup-wide awaitSetupTermination(id,generation)
before Q admission. No Q/per-round terminal exchange is added. Native internally
observes each existing WordDisplayOwner/IOSWordDisplayBorrow before consume.
The first Q advance keeps the admitted revision. choose requires exact P,
delivered read and unanswered state, reserves its one use before session.chooseQuiz
and maps slot minus one to Rust. It changes neither public revision nor current
read during feedback. Wrong replies have triesLeft:0..2; correct preserves
the prior tries. Native may prepare the next challenge, but installs no successor
borrow until advance closes and actually cleans the old one. Never erase the
newly prepared challenge. A later advance increments revision exactly once,
returns the verified next round or retry, and lazily installs/consumes one new
borrow; normal terminal advance publishes backupConfirmed/backupExhausted.

Retire local choices/slot before advance. Bound every Q advance exchange to
the same five seconds; timeout/error/uncertainty cancels the exact parent.
Await its actual finally/wipe before adopting choices or terminal public frames,
Save or showWordsAgain. Only the terminal advance reply may supply a post-Q
backupConfirmed/backupExhausted frame to Dart; readSetupFlow cannot adopt it
earlier. Native refuses Save/showWordsAgain and unsolicited reads while a Q
read is open. busy/staleRead spend no attempt and cancel no different parent;
the route cancels its own parent on unexpected rejection. No concurrent
advance or automatic replay of an ambiguous answer/advance is permitted.

Q-caused failed/cancelled receipts alone add paired quizEnd and cleanup.
quizEnd is cancelled|interrupted|capture|exposure|expired|unavailable; cleanup
is settled|uncertain; failed retains its existing setup code. Preserve capture/
exposure as vault_screen_capture_active/vault_recovery_screenshot_exposure,
not vault_recovery_interrupted. Derive cleanup from the actual native erase
result, known before ending the parent; settle the read before emitting parent
termination. Do not derive cleanup from a parent receipt callback, which would
create a cycle. Uncertain cleanup keeps the fence without losing quizEnd.
Normal terminal advance ends the Q scope, not the still-pending setup observer.

The same parent's exposed Q scope answers privacyReady unsafe and owns the
idle/wake hold throughout W release, open reads, feedback and between rounds.
Transient OS cover suspends this presentation, erases native/Dart display
payloads and selections and releases idle/wake holds, retaining the exact parent.
Once old read/answer/advance exchanges drain, public
`continueSetupFlow {version:1,id,generation,revision,action:resumeDisplay}` accepts
the last known revision from that suspension through the current revision.
It issues one fresh wordsReady/quizReady/backupConfirmed/backupExhausted snapshot
without waiting for the later visual readiness acknowledgement. Only the same
live parent may resume; an earlier suspension's tuple cannot refresh again.
The new quiz read is not exposed until the ordinary cover release and safe
foreground (including Android window focus), then obtains a fresh one-use
borrow. A native accepted answer already changed Rust exactly once; resume
refreshes that result and never replays choose. Rust's native-only quiz-resume
packet uses outcome 5 and increments the exact challenge generation without
changing position, tries or original draft deadline. Retry and resume reshuffle
the same five distinct options, including distinct initials, for each position.
Exhausted/complete state cannot become an active challenge through resume.
Actual background/stop, screen-off, Lock, capture and detach still retire setup
even if Dart is stalled; those cases restart with new words.
iOS screenshot classification uses Q scope active and global cover not
concealing it, including gaps, with its exposure latch retained until the
existing global public-return privacyReady epoch. No per-screen ACK is added.
Native cleanup/cover cannot depend on Dart. Resume restores no choices.
Q has no independent TTL: preserve existing expiry errors and Auto-lock;
the Rust five-minute confirming-draft timer starts only at completion transfer.

One route-local disposable choice owner holds five references and selected
ordinal. Retire it synchronously/idempotently on hide/advance/cancel/replace,
fence taps/adoption, remove render/semantics/focus references and dispose late
owners. No history/provider cache, restoration, word-derived key or diagnostics.
Android options expose only ordinal semantics; iOS preserves one word-title
label, no extra word value/hint/announcement. Feedback adds no option checked,
selected, result, enabled/disabled, value/hint/tooltip semantics; announce public
tries only after wrong answers. Use ordinal widget/test identifiers and no
editable/selectable/copy/autofill path. No outgoing secret animation/snapshot.
Immutable String, layout, semantics and engine copies cannot be reliably wiped;
reference retirement is not zeroization. Follow the [paired exposure checks](SECURITY.md#flutter-recovery-word-display).

## Validation and signing

Validate the same immutable request that is reviewed and signed. Fresh native
authorization and an intent-bound one-use grant precede protected retrieval;
store derives a fresh context from that material and compares it with the
current authorization identity. Plain completion APIs are fixture-only.
Cancellation, Lock, background, expiry and replacement invalidate approval.
Before signing, the protected worker drains credential work and Rust consumes
the exact expired lease by restoring its immutable prepared request. A new
slide starts a separate authorization with a new deadline and credential.

| Boundary | Required checks |
| --- | --- |
| Structure/policy | Bounded parsing; supported pool, branch, version, flags and action set; opaque metadata only under the protocol policy |
| Real spends | Required note fields, nullifier/rk verification with the local FVK and actual ownership |
| Values/outputs | Value and note commitments, cross-address restrictions, checked totals/fee/value balance |
| Review | Actual receiver and amount, verified change ownership, ordinary memo bound to signed ciphertext, auxiliary UA only after receiver match. Follow the [post-quantum own-address payment and key verification rules](SECURITY.md#experimental-post-quantum-transparent-signing). |
| Dummy/padding | Verify zero value and version-specific dummy rules before excluding actions; no host dummy flag or ordinary-output verification bypass |

Follow the pinned upstream rules for dummy signing principals and zero-value
random ciphertext; do not reject valid padding solely because it cannot be
decrypted. Refuse formats whose ordinary memo cannot be verified/displayed.
Signing API success alone is not semantic validation.

Admission selects exactly NU6.3, NU7 or NU8 from bounded PCZT data. Unknown or
mixed round branches fail closed. Both TX1 profiles use V6/NU6.3 and require a
snapshot at or after the selected network's NU6.3 activation. The sole Ironwood
action spends one zatoshi and sends zero (effects v1, balance +1) or one
(effects v2, balance 0) to a hotkey outside the funds account. These synthetic
values do not determine voting weight. Payment review reserves either pair
per Ironwood action even in a larger transaction, since governance metadata
can be removed. This also refuses ordinary payments with identical pairs.
The snapshot remains bound to the request and review, not the TX1 signature domain.
Nonzero NU7 expiry before that network's activation is
invalid; zero keeps its consensus no-expiry meaning. NU8 expiry must be at least
the selected network's NU8 activation height from `zakura-protocol` 7.0.0:
4,726,000 on Testnet and 3,685,000 on Mainnet.
Zero or a height above 499,999,999 is refused as out of range. The same floors apply to
[PQ signing](SECURITY.md#experimental-post-quantum-transparent-signing).
Signer-side NU7 and NU8 support does not establish support in the pinned online
voting producer.

NU8 v7 transactions (ZIP 374 PCZT v3) enforce an explicit `(bundleType, bundleVariant)`
whitelist of `(0, 0)`, `(2, 0)`, `(3, 0)`, `(4, 0)`, `(5, 0)`, and `(6, 0)` — rejecting
`(1, 0)` (Coinbase) and any unknown pair — together with `sighash variant 0`. The
explicit fee bundle `(5, 0)` is bound into `Hreview` and `total leaving`. Vault fails
closed on ZIP 233 NSM (`zip233_amount != 0` → `PqError::Unsupported` /
`vault_unsupported_request`), v4 (Sprout) transactions, `dummy_sk`, and unsupported
OrchardZSA asset fields. Connect QR PQ export follows the ZIP 333 initial `[0, 1)`
single-key restriction (`ACCOUNT_QR_PQ_KEYS = 1`, index 0 only); `MAX_PQ_KEYS = 10`
remains for decoder extensibility, and enabling scope 1 or additional indices requires
a future `vv-account` version bump.

Reference-vector shape does not limit the current validator to one input,
recipient or change output. Ordinary self/Max and multiple-owned-output cases,
Immediate migration and ordered rounds have explicit local policies. Preserve
the baseline ordinary flow and the [protocol pool policy](../crates/vault-protocol/PROTOCOL.md#pool-policy).

Each vault derives only account 0. The five vault slots hold different seeds.
Vault includes the [account name (key 21)](../crates/vault-protocol/PROTOCOL.md#vv-account)
in every account QR as a display label. Importers accept an absent name.
The label does not select an account or change its ID.

Do not add dormant account selection. A future account policy must change
derivation, identity/generation, authorization, continuation and disclosure
together, retiring old grants/requests/responses before replacement.

## QR messages

Use the canonical [message schemas](../crates/vault-protocol/PROTOCOL.md#message-schemas)
and [Vault-owned v1 hash domains](../crates/vault-protocol/PROTOCOL.md#hash-definitions).
Do not redeclare preimages or invent compatibility formats here. Mobile signing
intake admits `vv-round-request` on
[both networks](SECURITY.md#experimental-post-quantum-transparent-signing).
Ordinary TEX and [linked Bonsai payments](SECURITY.md#linked-bonsai-payment-to-tex)
use the same two-member round, transparent edge check and approval.
Account export uses `vv-account`. Plain address verification has its own camera
purpose and preserves complete receiver coverage.

`revealReceiveAddress` returns both receive addresses in one display. Follow the
[Quantum-Safe receive address policy](SECURITY.md#quantum-safe-receive-address).

[Rust native statuses](../crates/vault-mobile/src/native_api.rs) define request
refusal membership and the one cause key per refusal through `refusal_name`.
[`status_table.rs`](../crates/vault-mobile/src/native_api/status_table.rs)
and [its site policies](../crates/vault-mobile/src/native_api/status_table/sites.rs)
generate the status enum in `vault_mobile.h`, `VaultNativeStatusTable.kt`,
`VaultNativeStatusTable.swift` and `vault_native_status.dart`. Every failure
policy matches each Rust status explicitly. Unknown values cannot become typed
refusals. A malformed begin faults custody. A binding mismatch at round finish
refuses the request and invalidates viewing, as does a network mismatch.
The same generator writes address labels and review enum decoders using Rust's
projection names. Regenerate with `VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test
--locked -p vault-mobile --lib native_api::status_table::`. The host lane runs
`python3 scripts/check-native-status-table.py --check` without write mode.
`scripts/check-native-refusal-names.py` keeps the Dart refusal-name sets derived
from the generated table, and copy stays in Dart. Stage-specific rollback,
viewing invalidation, local errors and display remain with their callers.
Status 33 is a signing refusal and stays outside the unified scan failure
vocabulary. Status 34, a second external recipient, is a review refusal: the
unified scan and round review sites keep it as its own typed failure.

On both networks, Connect preserves both Quantum-Safe keys and Shielded-only choices
for base and hidden accounts. `revealQuantumSafeAccount` freshly authorizes
purpose 6 on every reveal and emits keys 0/1 with their [binding](../crates/vault-protocol/PROTOCOL.md#quantum-safe-keys). Ordinary
`revealAccount` preserves verification-only kind 8 and omits both fields.
Neither account disclosure is authorized by
having the prepared receive address. The one-time setting remains independent.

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

One Rust owner in the viewing owner holds the background epoch, the deadline
and the expiry decision for both platforms. Rust persists and reads back the
app-wide Auto-lock preference (0, 30 fresh-install default, or 60 seconds) and
feeds the stored value to that owner after Rust policy persistence/readback; native
reports `BACKGROUND` with no preference argument and each lifecycle event with
its sleep-inclusive monotonic clock: iOS `CLOCK_MONOTONIC_RAW`, Android
`SystemClock.elapsedRealtime`. Rust rechecks expiry on foreground return, native
protected admission (including queued worker currentness on iOS) and each timer. Duplicate background callbacks
share one epoch. Temporary inactivity does not start a grace period. Rust
fences in the same step that decides to lock, and admits nothing until that Lock
drains and a safe foreground check follows.

The same owner runs every user Lock, lifecycle Lock and hidden close through one
entry, `vault_lifecycle_event`. Native reports the event with the facts it sees
and runs what comes back: effects from the lowest bit up, one timer, one step on
its worker, and the answer for a ticket it holds. Rust decides the order, what a
user Lock may join, when to wait and look again, the deadline, each retry and
each answer. A wake only asks Rust to look again, so an early, late or repeated
timer changes nothing. The worker step may erase secrets, so it never runs on the
main thread; it reads no native fact. Android keeps this driver for the whole
process, so a Lock finishes after the last Activity is gone.

The same result orders what leaving the foreground does. Inactivity, background,
a device that became unsafe and a replaced or destroyed screen each return their
effects: retire registered work, end the flows of that screen, stop the protected
operation and release the camera. Inactivity also resets a session that nothing
owns; background admits no reset, so it waits for the return or a Lock. Native
covers the screen and records the OS fact first, then runs them. Registered work
that stays live keeps its operation, and Rust keeps an OS permission prompt's
own request until its OS callback ends. Background also closes the extra-word
vault by itself, even during
grace, and asks native to hold the process while a Lock, that close or a native
cleanup is owed. A kept signing display and the grace period owe nothing. A
foreground return resets a session that nothing owns on both platforms.
A finished network switch asks the same entry before it replies. Rust answers
once no Lock or hidden close is still draining, so the caller's next request is
not refused as busy. It does not wait for a Lock's own answer, which may be
waiting for the switch's cleanup. Switch reservation order differs by platform:
Android (`AndroidWalletSession.kt`) begins the credential work ticket and calls
`relay.begin` before reserving `ScopeKind.NETWORK`, whereas iOS
(`VaultStore.swift`) reserves `storageGate.reserveOwner()` first, binds the
current base cache via `vault_network_bind_current` on its worker queue, and
then begins the credential work ticket and calls `protectedRelay.beginSwitch`.

A receive-address check uses the same entry, from its scan to the hidden
acknowledgement.
[`address_flow`](../crates/vault-mobile/src/viewing_api/address_flow.rs) keeps
its one phase, its accepted candidate, its 120-second verification deadline and
what its close still waits for. The work ticket names the check; an address from
a unified scan takes that scan's ticket. Native registers and closes the camera,
runs the verify worker, covers and revokes the screen, and reports each as done.
A lifecycle event that retires the ticket closes the check in the same step and
erases the candidate before native runs an effect. The check closes fully only
after the worker returned, the close effects ran and Flutter acknowledged the
hidden screen, whichever comes last. Native then releases the storage root, and
only native ends the ticket. An event with a stale ticket changes nothing.

A unified scan also uses that entry, from `UNIFIED_SCAN_START` to
`UNIFIED_EFFECTS_DONE` on its own live work ticket.
[`unified_flow`](../crates/vault-mobile/src/viewing_api/unified_flow.rs) owns its
phase, purpose, bounded candidate bytes, QR classification and guidance,
selected mailbox, selection handoff and retirement. Native registers and
fences/closes the camera, binds the selected capture, alias and selected owner,
runs cover and keep-awake effects, and relays progress, failure and hidden
facts; it keeps no candidate copy after `vault_flow_fragment`. The selected
request mailbox is Rust state read through `vault_unified_flow_snapshot`,
returned for channel reads through `vault_flow_selected_read`, updated from
selected-owner events through `vault_flow_selected_event`, and consumed through
`vault_flow_consume`; native copies those replies into the unchanged channel
shapes and relays progress, ready, failure, revocation and retirement facts
through `vault_unified_report`. One Rust notice (`vault_flow_notice` on Android,
`vault_flow_notice_ios` on iOS) carries each flow event to publish and the
selected-mailbox hint revision; a repeated read returns no notice. Handoff to an address check or
signing round transfers the neutral owner inside Rust without native candidate
bytes. Capture records, consumers and OS callbacks remain native.

One Rust decision admits protected work on both platforms. Native names what it
is about to do (start, read, close, resume, camera or owned) and reports only
the facts it alone can see: foreground safety, a native cleanup fault, a
reserved storage root, unregistered native work, a camera owner, an outstanding
preview or hidden acknowledgement, and whether the read being answered was
interrupted after it began. That read is inactive, not busy. Rust adds its session, Auto-lock
and registered work, and answers in one order: storage fault, then inactive,
then busy. A wallet switch, addition or user close is busy while a signing
round or unified scan is registered. Background retirement closes the hidden
context without asking. A credential operation registers before its own start
asks, so its registration never refuses; the storage root it then holds does.
Admission is not a grant: work registration and the storage root still refuse
atomically. `fixtures/app/admission_v1.json` pins the decision for all three
languages.

Native relays the refusal code unchanged. Dart treats busy and inactive as work
that never began: it defers the observation, and it releases a refused removal
only after an exact absent query. An inactive unlock that did reach its PIN
surface carries a diagnostic, which is how Dart tells the two apart.

Rust also decides whether a signing round or scan may keep its display. Native
finds the exact operation and reports two facts, that its own cleanup began and
that its storage root is gone. Rust answers from the work registration, its
retirement and the cleanup fault.

The global cover, private-input retirement and hidden passphrase closure
remain immediate during grace. The selected base vault and its
[eligible signing display](SECURITY.md#auto-lock-and-background-privacy)
may survive. Expiry, protected-data unavailability and preference
failure fence admission before invoking the existing native selection lock and
worker drain. Public cleanup/guidance uses OS foreground truth independently
of protected admission, so a lock fence cannot hold its own cleanup hostage.
Device unlock alone grants no vault access. No deadline or unlocked state is
persisted; actual device-lock notification/quick-return behavior needs physical
verification under the [security contract](SECURITY.md).

The shared native channel accepts `autoLockRead` with exactly `{version:1}` and
`autoLockSet` with exactly `{version:1,delaySeconds:0|30|60}`. A successful reply
is exactly `{version:1,delaySeconds:0|30|60}` after Rust policy persistence/readback.
Booleans, floats, extra keys and unsupported values return `invalid_argument`.
Unreadable/corrupt preferences or failed writes force immediate lock and return
`auto_lock_unavailable`; Dart must not substitute a grace default. The nonsecret
preference uses the existing protected, backup-excluded app directory. A new
setting applies to the next background epoch, never extends an existing one.

## Password keyboard preference

The public `app_appearance` channel accepts `passwordKeyboardRead {version:1}`
and `passwordKeyboardWrite {version:1,enabled:bool}`. Both return
`{version:1,enabled:bool}`. An absent value defaults to on. Flutter shares the
startup read with the first password prompt and waits for an outstanding
request. A failed read leaves the stored value unknown. The form uses the Vault
keyboard for that prompt and the next prompt requests a fresh read. The Vault
keyboard's system-keyboard switch applies to the current prompt only, after a
successful or failed read alike: it clears both fields, attaches the system
editor and writes nothing. Only an explicit Settings change writes the
preference.

## App appearance

The public `com.keplr.vizor.vault/app_appearance` MethodChannel is separate
from vault-context and credential authority. For theme selection it accepts
`appAppearanceRead {version:1}` or
`appAppearanceWrite {version:1,theme:"system"|"light"|"dark"}` and replies with
exactly `{version:1,theme:"system"|"light"|"dark"}` after native readback.
Reject booleans, floats, extra keys and unsupported values. Native failures
use `invalid_argument` or `app_appearance_unavailable`.

This nonsecret installation preference is shared by every vault, including
extra-word contexts, and records no Security log event. Android uses private
`vizor_app_appearance` SharedPreferences (`theme`), excluded from backup and
transfer with all shared preferences. Only an absent key defaults to System.
A malformed value is unavailable until an explicit save replaces it. A failed
commit restores the previous in-memory value and type before readback. iOS uses
`app-theme.v1` in the same protected, backup-excluded presentation directory as
Auto-lock: exactly version byte 1 followed by System 0, Light 1 or Dark 2,
with the existing atomic-write/readback and file-protection checks. It does
not use UserDefaults or migrate development data.

Native launch and painting use an in-memory palette, initially System. Each
platform serializes theme storage off the main thread. Only a current request
within its 1500 ms budget can publish an observed palette on the main thread
to the active Android owner or registered iOS windows.

[`_releaseInitialFrameWhenReady`](../app/lib/app/app.dart) waits for both
appearance and PIN shuffle initialization. It also requires a ready initial
presentation, an opaque credential screen or the privacy cover. The initial
appearance read has a 1500 ms budget. Initial failure starts
with local System selection without overwriting native storage; later read
failure keeps a confirmed selection. Late replies are ignored. Writes and
their one readback attempt use the same bound; Dart never repeats a write
after a lost reply. If that readback fails, the last usable palette stays
visible and the Settings row shows Check setting until confirmed. Pending
saves retain keyboard focus with activation disabled.

API 31+ applies the application-local UiModeManager night-mode override;
AUTO removes it for System. API 30 resolves app-owned native colors directly.
iOS applies light/dark/unspecified to registered app-owned windows. Existing
native privacy covers follow those palettes without changing their authority.
API 30's pre-code starting window and iOS's static launch screen may follow
the OS before the first app-owned frame. See the
[appearance security boundary](SECURITY.md#app-appearance).

## Private work cleanup registry

Native private work registers a nonsecret, exact operation ticket in
`ViewingOwner`. Registration is bounded to 16 concurrent tickets. A failed
registration refuses the operation and retires any already-acquired lease.

The registry records address scans, secret reveals, signing rounds, unified
scans, captured credential operations and setup. Native reports an actual
private or retained phase. Address/reveal work cannot claim retention. Rust
marks private work retired on transient inactivity and every kind at the
Lock fence. At actual background, Android and iOS mark only the settled
review or visible response on its signing or transferred unified-scan ticket.
Rust checks the current base selection and session phase under Viewing then
Session, including the actual response proof-key set. During grace only a
matching display survives. Active return resets that ticket to transient
retention. Flutter erases matrices and blocks frame loads while covered.
Foreground never revives retired tickets. An inactive process or a pending
session fence refuses new registrations. Registration does not grant custody
or wallet-context admission.

Retirement is an instruction for the exact native owner, not cleanup proof.
`vault_work_retirement` returns its reason; native must destroy/retire its
actual resources outside the viewing mutex, then call `vault_work_end` with
the exact ticket. Retired tickets still count in `vault_work_pending` until
that acknowledgement. Phase updates cannot revive a retired ticket.
An owner entering a private phase while inactive is retired immediately and
receives a stale result, rather than publishing private content behind an old
retained phase.

Unknown end tickets and uncertain cleanup share the session's process-sticky Rust fault;
new registrations are refused even after the old native owner is replaced.
Lock, viewing invalidation and terminal poisoned-secret cleanup preserve these
receipts and faults. The registry's pending mask does not attest camera or
callback drain. Both bridges bind address, reveal, signing, unified scan,
credential and setup work to their actual native owner. Captured credentials
and their retained parent capabilities have separate exact registrations.
Setup and its restore-input capability use retained setup registrations across
transient cover; actual display borrows retain separate non-retainable reveal
registrations. Actual background/Lock retire both. Empty-store bootstrap cleanup runs while the physical root
remains exclusive, before the new setup registration is admitted. Pending
account/phrase authorization uses a retained credential parent, which enters
a private phase before publishing the authorized disclosure; actual word
borrows have their own reveal registrations. Native applies retirement outside Rust
locks; foreground UI and OS-resource gates still constrain publication.

Capture records, nested storage-root uses and hidden acknowledgements retain
their asynchronous cleanup debt. A storage-root registration ends only after
its exact root requested closure and every accepted child use drained.
A user Lock waits for its drain and for the end of every ticket registered when
it was asked. Repeated callers share one answer; newly admitted live work
requires a fresh Rust fence. The storage step itself never waits on the
registry, which would cycle against the last native worker's own cleanup. Rust
checks the tickets between steps.
That wait shares the 120-second Lock budget. Expiry reports failure and
faults undrained captured work without ending its registration or claiming that
the resource drained. A newer Lock or selection interrupts only the older
answer, and a later user request claims a fresh Rust executor.
Credential-less completions retain a terminal transport receipt without
requesting new private-work admission after the native purpose has settled.
