# Offline Signer Architecture and QR Contract

Vizor Vault is the offline signer. Technical components use the `vault` namespace.

Status: Rust reference plus storage-aware Flutter/native vault setup, viewing-only account QR, real-vault request review, deliberate approval, fresh protected retrieval, one-use signing and transient response QR. Both platform owners retain the exact immutable binding and phase-specific deadlines; raw response CBOR stays inside native custody and is cleared before matrix publication. Native recovery controls, receive-address verification and exact hidden-frame cleanup are connected on both platforms; protected phrase viewing is connected on both platforms. Isolated Android/iOS app lanes restore a public account, review and discard one request, then approve/sign a distinct request and independently decode actual response pixels against its fresh canonical response and original PCZT. Custody/authentication and decoded request-frame input are test-only substitutes. Vizor implements native account admission/storage, Flutter scanning/import/bootstrap recovery, dedicated account-zero transaction routes, lifecycle drains, durable submission and result adoption. Fresh current-source paired acceptance remains unaccepted and open. Remaining core-shape acceptance, real OS authentication, physical camera exchange, release/custody acceptance and named-chain confirmation remain open. The QR contract is in [QR_TRANSPORT.md](QR_TRANSPORT.md).

Local execution plans and review reports are not part of this specification.

## Technology Decision

The user has confirmed **Flutter for a shared Android and iOS app**. The architecture combines Dart/Flutter UI with a shared Rust validation/signing core and small Kotlin/Swift platform adapters. The current attended physical plan uses a same-team signed in-place update of the existing Mainnet iPhone signer and a separate Vizor wallet app in a non-destructive session. It exercises ordinary, self, actual Max and Immediate without a plan-imposed amount or budget limit. Destructive iPhone cases and Android physical acceptance remain open; Android and iOS remain product targets.

The user also requires platform-specific security and privacy optimization. Keystone informs PCZT interoperability, transaction review, and QR reliability. Android and iOS custody, authentication, input/display protection, backup, and distribution derive from their own native security models. The prioritized choices and their protection limits are in [SECURITY.md](SECURITY.md); uniform Flutter screens must not conceal different platform guarantees.

| Layer | Language/framework | Responsibility |
| --- | --- | --- |
| Shared app | Dart / Flutter | Navigation, account/QR screens, verified transaction review, and visible session state |
| Shared core | Rust / pinned Zcash-PCZT crates | Transaction/address validation, review model, immutable request ownership, bounded QR protocol, and signing |
| Android adapter | Kotlin / Android native APIs | Keystore custody, native PIN and password screens, optional per-vault Class 3 biometrics, recovery-word UI, and lifecycle cleanup |
| iOS and iPadOS adapter | Swift / Security and LocalAuthentication | Noninteractive device-only custody Keychain, native PIN and password screens, separate optional enrollment-bound Keychain items, recovery-word UI, and lifecycle cleanup |
| Bridges | Typed Flutter platform API and native JNI/C ABI | Non-secret commands/results and opaque handles; direct native secret access for the approved request |

Use an explicit single-request state machine rather than allowing widgets or providers to own spending secrets. The shared mobile app uses a small Flutter controller with `ChangeNotifier`; the Rust core remains the authority for validation and the immutable request. No UI state-management choice grants permission to export a seed into Dart.

App presentation uses source- and generation-checked events rather than public
stage assignment. A single presentation lease follows opening, native ownership,
closing and the exact native cleanup barrier; it never grants native custody
authority. Native results distinguish completion, temporary non-admission,
user cancellation and scoped failures with fixed support diagnostics. Unknown
cleanup remains a blocking fault. A retained signing response settles only its
presentation; its native session still requires exact termination before a
different private action.

Storage observation is reason-bound to cold entry, a protected-storage operation
return, actual foreground return or an explicit retry. Only cold entry mounts a
loading screen. Later checks preserve the current surface and last verified
public snapshot while pending, and actual faults block. Keyless scan cancellation
and closing an unused consent page schedule no observation. Busy or inactive
observations wait for a real owner-settled or lifecycle event, without timer
polling or replaying an admitted protected action. Authentication-only inactivity
does not count as background return or authorize another secret access.

## Responsibility Boundaries

| Vizor / test host | Offline signer |
| --- | --- |
| Look up and synchronize accounts with a UFVK | Generate, restore, encrypt, and store the seed |
| Select notes and create the proposal and PCZT | Parse the PCZT and verify policy, ownership, and commitments |
| Generate witnesses and proofs | Recompute review data from the PCZT |
| Verify returned signatures against the original PCZT | Bind user review to native authentication |
| Finalize, broadcast, and persist the result | Return spend authorization signatures |
| Query chain balances, the latest height, and confirmation state | Verify ownership of receiving addresses with local keys |

While offline, the offline signer cannot independently know the latest balance, chain tip, mined state, latest release, or revocation state. It can review the expiry height as a value covered by the signature, but that is separate from proving that the transaction is currently valid on-chain. The offline signer's completion state corresponds to `Signed`; it does not claim `Sent` or `Confirmed`.

## Modules

```text
vault/
  crates/
    vault-core/          # PCZT policy, ownership, review model, signing
    vault-protocol/      # bounded envelope/framing and response binding
    vault-test-host/     # synthetic fixtures, proofs, finalization, verification
    vault-mobile/        # single review owner, C ABI and Android JNI
  app/                   # product Flutter routes and native platform probes
  docs/
```

The core, protocol and test-host crates provide the reference implementation; `vault-mobile` and `app/` add the shared mobile app. The host harness's proving dependencies must not flow into either mobile app. Neither part modifies Vizor or connects the two repositories with path dependencies. They use upstream APIs directly and record the license, source, and revision of reused code.

The current dependency family is `zakura-pczt 0.1.0-rc9.1` with `zakura-orchard 5.4.0`, pinned by the workspace manifests and Cargo.lock. Signing admission supports the closed NU6.3 and NU7 branch set. Native intake selects one exact branch from bounded PCZT data, and every member is checked against that policy. Unknown branches and mixed-branch rounds fail closed. Governance additionally binds the selected network’s snapshot-height branch to both PCZT and policy. A nonzero NU7 expiry before that network’s NU7 activation is rejected; zero retains its consensus no-expiry meaning. No current-tip oracle or broadcast-validity guarantee is implied, and NU6.3 remains supported for earlier snapshots and boundary requests. The pinned upstream voting producer still requires a separate NU7 update; signer-side support does not establish production NU7 voting acceptance.

Building an entire Cargo workspace together can unify features of shared dependencies. Check the signer-only build and the host/prover build separately. Separating crates or assigning feature names does not by itself prove that the signer excludes prover and network functionality.

The Android Kotlin/native custody adapter decrypts the device-protected root with the selected hardware Keystore key and passes it to Rust through JNI/direct native ABI. The iOS Swift/native adapter reads the root from the separately validated device-only Keychain item and passes secrets through a direct C ABI. Dart receives only opaque operations/results and a non-secret review model. Never route the seed or recovery words through a `MethodChannel`, a Dart `String` or `Uint8List`, or Flutter Rust Bridge's Dart serialization path. Design recovery-phrase UI inside the native secret boundary as well. Any unavoidable native/JNI/Swift copies require a separate lifetime and zeroization review.

Custody is a current-only, unreleased contract. One device-protected root authenticates a five-slot document. A unique six-digit PIN or password selects its vault through the same bounded Rust slot search. A public zero-versus-nonzero occupancy hint chooses Welcome or native credential entry. Entry publishes Home after native authorization and viewing-context construction. An enrolled vault requires biometric verification after a successful credential attempt and before native acknowledgment of a protected action. The enrollment uses a separate per-vault device-bound challenge and cannot release custody material. Native background and Lock retire selection and wallet-specific presentation. The selected wallet supplies both explicitly chosen transaction networks. Recovery keeps credentials, words and dictionary/checksum validation native-only. [Security and authorization](SECURITY.md#wallet-custody-and-authorization)

Flutter platform channels may launch native recovery/authentication UI and exchange opaque handles or non-secret results. FRB may serve non-secret Rust APIs, but native custody and Flutter must reference the same Rust request/session owner; separately linked copies of a handle registry must not be mistaken for shared state. Authentication authorizes the existing immutable review-bound request rather than accepting a new PCZT supplied by Dart.

StrongBox originated as an agent-proposed Android Keystore option. It is not a confirmed product requirement. The custody policy must be selected from measured platform capabilities and the threat model before mobile custody implementation claims. Android StrongBox/TEE and iOS Keychain/Secure Enclave APIs do not have interchangeable algorithms or assurances; neither is assumed to perform Zcash signing.

## Coordination Ownership

The validator and immutable prepared/approved signing objects remain the
transaction authority. The surrounding owners coordinate presentation,
selection, authorization, publication and cleanup; none can substitute a host
summary or a Flutter handle for a validated request.

```mermaid
flowchart TD
  App[AppController private presentation lease] --> Flow[Request controller]
  Flow --> Native[Native channel and lifecycle admission]
  Native --> Scan[Bounded camera scan]
  Scan --> Hidden[Capture stopped and rendered-hidden ACK]
  Hidden --> Core[Selected viewing identity and immutable core validation]
  Core --> Review[Verified review and deliberate approval]
  Review --> Auth[Native vault credential and optional biometrics]
  Auth --> Grant[One-use intent-bound read grant]
  Grant --> Sign[Fresh identity check and signing]
  Sign --> Response[Native response publication fence]
  Response --> Retained[Retained response and accepted continuation prefix]
  Retained -->|next round or verified replay| Scan
  Retained -->|Done or terminal exit| Retire[Revoke, hide, acknowledge and drain]
  Native -->|background, Lock or selection replacement| Retire
  Retire --> Release[Release exact native and presentation owners]
  Response -. successful base-vault event .-> Log[Bounded Security log observer]
```

| Concern | Owner | Required completion boundary |
| --- | --- | --- |
| Route and private presentation | Flutter `AppController` presentation lease | Exact child cleanup; a retained response settles presentation but still owns its native session |
| Timed/Untimed display projection | Native captured policy and Dart `QrPresentationBudget` | Original absolute monotonic deadline; later samples may tighten it, never renew it |
| Camera handoff | Platform scan owner | Actual capture stop and rendered-hidden acknowledgement |
| Selected vault/network/hidden context | Rust `ViewingOwner` | Full identity and generation match |
| Live request and signing phase | Rust `SessionOwner` | Exact immutable prepared request, approval and one-use completion |
| Accepted prefix, closing marker and worker drain | `RoundRuntime` within `ViewingOwner` | Exact lineage, retirement intent and all counted payloads released |
| Credential presentation | Native credential flow; iOS `IOSSelectedWalletAuthorizationPresenter` | Current selected session and mutation fence; revoked successes release their pending grant |
| Custody retrieval | Existing native store/coordinator and Rust read grant | Exact intent, fresh derivation and core revalidation |
| Response display | Native response owner | Current lease, captured lifetime and exact hidden cleanup |
| Activity history | Platform Security log observer and existing event-source policy | Base-selection eligibility at admission and completion, then current-session checks on worker and delivery |

`ViewingOwner` and `SessionOwner` remain distinct. Viewing identity and accepted
continuation authority outlive an individual request, while the process-wide
session owner excludes concurrent signing, phrase, address, export and scan
operations. Code that needs both locks takes Viewing before Session. Validation,
signing and detached payload destruction occur outside these locks.

`RoundWorkLedger` centralizes counted work and sticky accounting faults.
`RoundDrainClaim` releases its count only after the worker's payload,
authorization and identity have been dropped. A retirement captures its exact
closing marker under the owner locks, releases detached payloads after unlocking,
and uses a `RoundRetirementReceipt` for the final drain fence. Request loss may
retain an accepted prefix as `DeliveryLost`; terminal cancellation retires the
logical operation. A stale receipt cannot complete a replacement or escalated
closing marker. Poison cleanup preserves outstanding counts and faults rather
than reporting a false drain.

The channel bridges retain platform lifecycle and presentation admission. The
iOS authorization presenter owns selected-wallet credential presentation and
pending-grant cleanup; it does not read custody or consume a read grant. The
Android and iOS Security log observers own result wrapping and read/signal
routing, and reuse their existing event-source policies. Logging remains a
bounded, best-effort observation and cannot authorize or delay signing. Its
encrypted per-vault sidecar contains only fixed event kinds and times, and
excludes hidden-context activity.

`QrPresentationBudget` couples a native lifetime sample with its local absolute
deadline. Request adoption, active display and retained response each hold a
snapshot. Moving between them preserves the captured deadline, including time
spent behind a privacy cover. This value grants no native authority; existing
controller phases, native publication fences and lifecycle cleanup still apply.

### Coordination Source Map

Follow a signing round through intake, signing, response and retirement.
`SessionOwner` remains in the crate root and `ViewingOwner` remains in the
viewing API parent. The private operation modules use those same owners;
explicit re-exports preserve callers' existing entry points.

| Source | Responsibility |
| --- | --- |
| [`vault-mobile/src/lib.rs`](../crates/vault-mobile/src/lib.rs) | Process-wide `OWNER`, `SessionOwner` and `SessionState`, excluding concurrent private operations |
| [`round_api.rs`](../crates/vault-mobile/src/round_api.rs) | Round tokens, snapshots, phases, runtime, work ledger, claims and shared rollback guards |
| [`round_api/intake.rs`](../crates/vault-mobile/src/round_api/intake.rs) | Bounded scan admission/reassembly, camera stop, hidden acknowledgement and intake cancellation |
| [`round_api/signing.rs`](../crates/vault-mobile/src/round_api/signing.rs) | Preparation, immutable review, approval, authorization rollback and signing completion |
| [`round_api/response.rs`](../crates/vault-mobile/src/round_api/response.rs) | Response redisplay/frames, delivery loss, concealment and terminal cancellation |
| [`round_api/retirement.rs`](../crates/vault-mobile/src/round_api/retirement.rs) | Exact retirement transactions, detached-payload release and final worker-drain fences |
| [`viewing_api.rs`](../crates/vault-mobile/src/viewing_api.rs) | The `VIEWING` singleton, selected identity, shared claims/fences, invalidation, cleanup and C result types |
| [`viewing_api/installation.rs`](../crates/vault-mobile/src/viewing_api/installation.rs) | Prepare, commit and cancel base installation; report current selected-viewing readiness, including hidden contexts |
| [`viewing_api/passphrase_context.rs`](../crates/vault-mobile/src/viewing_api/passphrase_context.rs) | Prepare, publish, cancel and close a temporary hidden context |
| [`viewing_api/network.rs`](../crates/vault-mobile/src/viewing_api/network.rs), [`wallet_selection.rs`](../crates/vault-mobile/src/viewing_api/wallet_selection.rs) | Existing network activation and selected-wallet operations under the viewing owner |

For presentation, start at
[`AppController`](../app/lib/app/app_controller.dart) and
[`QrPresentationBudget`](../app/lib/core/qr/qr_lifetime.dart).
Selected-wallet credential presentation on iOS is in
[`IOSSelectedWalletAuthorizationPresenter`](../app/ios/Runner/IOSSelectedWalletAuthorizationPresenter.swift).
Activity observation is in
[`IOSWalletSecurityLogObserver`](../app/ios/Runner/IOSWalletSecurityLogObserver.swift)
and
[`AndroidWalletSecurityLogObserver`](../app/android/app/src/main/kotlin/com/keplr/vizor/vault/AndroidWalletSecurityLogObserver.kt).

### Rust Test Layout

Private owner and cleanup tests compile as child modules under `#[cfg(test)]`:
[`round_api/tests.rs`](../crates/vault-mobile/src/round_api/tests.rs) and
[`viewing_api/tests.rs`](../crates/vault-mobile/src/viewing_api/tests.rs).
Round fixture, NU7 and intake tests also live under `round_api/`; network and
wallet-selection tests remain inside their respective modules. These unit tests
can exercise private state, synchronization hooks and exact cleanup boundaries
without exposing them to library consumers.

Cargo integration tests live in the crate's top-level `tests/` directory and
compile as separate crates using its public interface. For example,
[`tests/release_wallet_abi.rs`](../crates/vault-mobile/tests/release_wallet_abi.rs)
checks that the normal library rejects a fixture-only raw-material command.
This distinction follows [Rust's test organization](https://doc.rust-lang.org/book/ch11-03-test-organization.html).

Plain `VaultMaterial` round-completion methods are available only to unit tests
or the explicit `test-authorization` feature. Product signing passes its current
native authorization identity to the authorized variants. They derive a fresh
signing context from the protected material and compare its identity with that
authorization claim before completion. Their implementation is in
[`native_vault.rs`](../crates/vault-core/src/native_vault.rs).

### Future Account Selection — Design Boundary

Every current vault derives ZIP-32 account 0. Five vault slots represent
different seeds, not multiple accounts under one seed. No account selector,
dormant account parameter or generalized account framework is implemented.

If another account is admitted later, selection belongs to the native/Rust
viewing identity and its generation. Flutter displays that verified selection.
Account switching must retire outstanding grants, requests, retained responses
and continuation lineage before publishing the replacement context.

| Boundary | Changes required together for another account |
| --- | --- |
| Derivation and admission | Update `ACCOUNT_INDEX`, `AccountId::ZERO` and nonzero-index refusals in `vault-core/src/lib.rs`, governance validation's account check, and `native_vault.rs` derivation/context restrictions as an explicit policy change |
| Review, signing and read grants | Bind the selected account and commitment through the immutable request, operation intent and fresh derivation; reject stale cross-account callbacks and grants |
| Retained response and continuation | Compare the full selected identity and generation; never adopt another account's prefix or response |
| Account QR and address verification | Export the acknowledged selected account and verify ownership with its derived keys |
| Settings | Separate vault credential/biometric/metadata operations from account selection and public presentation |
| Security log | Keep the current per-vault kind/time sidecar unless a product decision explicitly approves account context and any required schema change |

Account QR name metadata (key 21, proposed 1–20 characters and 64-byte cap,
omitted for hidden vaults) and created/restored birthday handling (key 22,
retained for created vaults and removed for restored vaults together with the
restore birthday screen) are deferred changes. This ownership design makes no
wire, export or setup-screen change.

## Scope of Verification Guarantees

| Category | What the offline signer verifies | What the offline signer cannot verify |
| --- | --- | --- |
| Independent computation with local keys | Key derivation, ownership of inputs/change/receiving addresses, spend signatures | Whether the recipient the user intended is the same person represented by the scanned address |
| Internal PCZT consistency | Note/value commitments, nullifier/rk binding, output receiver/amount/fee, allowed network/branch/version policy, sighash | Whether an input note currently exists on-chain and remains unspent |
| Online host and chain | The offline signer can review the request's expiry and anchor values | Latest height, anchor validity, mined/confirmed state, latest release, and revocation state |

Reference fixture proof generation and finalization verify internal consistency and signature integration for supported transactions. Actual chain acceptance requires test-chain submission evidence from the Vizor integration. Even that success does not generally establish the safety of real funds or production readiness.

## QR Messages

The reference implementation classifies the wire contract into reusable public standards, compatible Zcash profiles, and necessary extensions. Reuse PCZT, CBOR, UR framing, and existing message schemas where their semantics fit. If an extension is needed, define a versioned Zcash signer profile and concrete type registration; do not invent a new UR type solely for product branding. Record this project's distinct implementation/vendor identifier without impersonating Keystone. Vendor metadata is not authentication, and cryptographic account/request binding is independent of the UR type.

| Type | Required data | Purpose |
| --- | --- | --- |
| Account export | network, account index, fingerprint, UFVK, protocol version and account commitment | Create a watch-only account in Vizor |
| Signing request | version, random request ID, account commitment, network, exact signer-PCZT byte string | Review and sign one supported transaction |
| Signing response | version, request ID, account commitment, request digest, review hash, signature for each pool/action index | Return only the signatures to apply to the original request |
| Receiving-address verification | Text QR containing a canonical supported Zcash address | Verify supported address options against the paired public account while preserving whole-address uncertainty |

This table describes the frozen initial reference profile. Account 0, one external recipient and Orchard-only receive verification bound that first conformance implementation. The current shared single-transaction contract expands the admitted transaction shapes only through explicit local policy and schema-2 validation; host-controlled expansion remains forbidden. Any further profile still requires its own policy and version evidence.

Neither a fingerprint nor a request ID is an authentication mechanism. The request digest needs domain separation and canonical serialization rules. Do not confuse a transport digest with the actual consensus sighash. Verify, against the selected upstream version, how the host's proof/anchor processing relates to signable economic fields.

The reference implementation evaluates the following proposed Zcash offline-signer profile commitments; this is not a claim of an existing registered standard. Reuse an existing compatible binding contract if the wire-contract review identifies one; otherwise freeze this extension and its vectors. `H` is SHA-256, and `C` is the deterministic CBOR encoding defined by the schema. Fix the canonical network ID and UFVK, integer and byte-string types and lengths, and invalid/duplicate-field handling. Vendor metadata does not affect these account/request identities.

```text
account_id = H("zcash-offline-signer/account/v1" || 0x00 || C([network_id, account_index, canonical_ufvk]))
request_digest = H("zcash-offline-signer/request/v1" || 0x00 || C([version, request_id, network_id, account_id, exact_pczt_bytes]))
```

The offline signer recomputes `account_id` from the UFVK derived from its local key and uses the same account for receiving-address verification and spend/change verification. `exact_pczt_bytes` is the byte string received after QR reassembly. Do not assume that arbitrary parse-and-reserialize output is a canonical PCZT. Canonical envelope rules do not replace the PCZT's own consensus sighash rules.

The fixture oracle uses two additional, distinct values. The review hash is an internal review artifact carried by this versioned profile, rather than an existing registered standard:

```text
review_hash = H("zcash-offline-signer/review/v1" || 0x00 || C(review_snapshot_v1))
effect_hash = the pinned upstream transaction-ID digest of non-authorizing transaction effects
```

`review_snapshot_v1` contains the schema version, account/network, branch and transaction version, expiry, ordered verified inputs and outputs with pool/action indices and exact receiver bytes, integer amounts, exact memo bytes and display classification, fee, and the required signing-action set. Change occupies a separate output slot. Dummy spends are verified before snapshot construction and omitted from the real-input list; there is no explicit dummy-classification field. The snapshot excludes host summary labels, UI formatting, timestamps, proofs, signatures, and request IDs. The [protocol hash definitions](../crates/vault-protocol/PROTOCOL.md#hash-definitions) freeze the review hash contract; its encoder in `crates/vault-core/src/lib.rs` fixes the ordered CBOR field schema.

`effect_hash` uses the selected upstream consensus algorithm and its domain separation, not a new project-specific hash or the hash of serialized PCZT metadata. The current baseline exposes `TxIdDigester` and transaction-ID construction in the primitives crate; the reference implementation records the exact helper/revision and digest byte order for its supported version. Proof and authorization-signature insertion must preserve this value and the review snapshot. Modifying a committed recipient, value commitment, ciphertext, branch, or expiry must change the appropriate effects digest or fail validation. Freeze before/after-proof vectors and compare the final transaction ID with the digest under that same version. Neither `review_hash` nor `effect_hash` substitutes for validating the actual consensus sighash and returned signatures.

Pool/action indices in a response are untrusted selectors. The host compares them exactly against the actions required by its original PCZT and verifies every signature against that action's `rk` and actual sighash. Adding an arbitrary commitment or hash to the response does not prove this binding. Display receiving-address verification as a local result bound to the exact canonical UA, network, and `account_id`; never accept a host-provided `verified` claim or metadata as approval.

Account QR codes and paired-context hashes contain no feature words. Vizor
makes its Vault features available without capability negotiation; only the
Vault's local request validation grants signing authority. Unsupported wire or
review-schema versions and host-requested policy expansion fail closed before
review. A same-account reconnect replaces invalid pairing data while
preserving account history and funds. No legacy account decoder, feature
default or migration is provided.

The UFVK in an account QR is not a spending key, but it grants transaction viewing capability. Pairing exchanges account data; it is not a mutually authenticated network connection. Scanning a QR code does not authenticate the official Vizor or the offline signer application.

## Review and Signing

```text
Cold launch
  -> Credential and optional biometric check, then process-only viewing identity
  -> Clear seed material before Home
  -> Scan bounded request
  -> Parse and verify policy/ownership/commitments
  -> Freeze request and derive review model
  -> User review
  -> Deliberate approval, fresh vault authorization and protected read
  -> Recheck full viewing identity, generation and request/account binding
  -> Sign the approved immutable request
  -> Clear secrets and show response QR
  -> Discard request; viewing identity remains process-only
```

Review data must be derived from the PCZT's actual receiver and pool. If the original UA is supplied as auxiliary data, display it only after verifying that its receiver matches the actual output. Never infer ownership or change from a host summary, an `is_change` flag, or derivation metadata alone. Classify padding and dummy actions according to upstream rules as well.

The native core creates an immutable `ValidatedRequest` that owns the exact request bytes and digest, plus a review snapshot derived from that object. The reference implementation consumes it into a single-use `AuthorizedRequest` through an explicitly test-only authorization capability; it cannot prove that a person reviewed or authenticated anything. The default core exposes no production authorization constructor. The mobile app's native adapter binds authorization to the same session and request through the selected wallet's fresh credential, any configured biometric check, a durable attempt reservation and a one-use Rust read grant. The sign API consumes the one-use state and provides no escape hatch accepting a raw or mutable PCZT again. After retrieving/decrypting the seed, the core rechecks the account, policy, digest, review, effects, and required signature set. Cancellation, backgrounding, process death, or a new scan session must invalidate prior approval in the mobile session owner. Mobile app validation and Vizor integration testing with physical QR transport verify the real callback, screen, custody, and camera composition.

The current `zakura-pczt 0.1.0-rc8` signing API leaves semantic validation to the caller. Its `sign_orchard` and `sign_ironwood` paths also skip their internal nullifier check when note fields are absent, so signing API success is not a validity decision. The core performs each check below explicitly and links it to a fixture with one field missing or modified and to the exact rejection stage.

| Verification boundary | Required checks |
| --- | --- |
| Structure and policy | Reject unsupported pools; allow only the specified bundle, branch, version, flags, and action set; retain and ignore bounded opaque proprietary metadata under the specified metadata policy |
| Real spends | Require recipient, value, rho, rseed, alpha, and all other required fields; invoke `verify_nullifier` and `verify_rk` with the local FVK as the expected key; verify ownership of the note |
| Values and outputs | Run action `verify_cv_net`, output `verify_note_commitment`, and bundle `verify_cross_address_restriction`; reconcile inputs, outputs, fees, and bundle value balance with checked arithmetic |
| Review data | Use actual output receivers and amounts; recompute change ownership from the local key; bind the displayed memo for an ordinary output to the ciphertext being signed |
| Dummy and padding actions | Verify the zero value and version-specific dummy rules first; never use an arbitrary host flag to classify a real spend as dummy |

Verify the upstream contract for a dummy spend's FVK and signing principal, and for zero-value output ciphertext exceptions, separately. Do not reject valid padding by applying the ownership rule for a local real spend to every action. Conversely, do not skip validation of a real spend under a dummy exception. Reject any format whose memo cannot be verified and displayed reliably under an explicit rule in the support table.

Each frozen reference request covers exactly one transaction, one real spend, one external recipient and one internal change output across two Ironwood actions. That is the reference-vector shape, not the current shared validator limit. The admitted shared single-transaction path validates multiple inputs, self payments, true Max, and zero or multiple owned outputs; Immediate migration has its own admitted profile. Change and protocol padding remain separately verified. The reference specification fixes memo policy, version-specific sighashes, required fields and unsupported pools. Complete memo rendering remains a mobile UI requirement.

Also verify the upstream rule that a valid dummy output must not be rejected solely because its ciphertext cannot be decrypted. Current PCZT signer documentation allows random ciphertext for some zero-value Orchard outputs. Follow the note-commitment verification and dummy classification rules of the selected fork and version, and keep these distinct from verification failure for an ordinary output.

The network is not a value that the offline signer can rediscover by observing the current chain through the PCZT. Compare the fixed network and allowed branch/version policy of the local account with the envelope, address, and fields representable by the PCZT. Do not promise that an offline signer can determine whether a transaction shaped like an ordinary transfer will be used externally as part of a swap. Excluding swap and voting means that the product flows and additional protocols for those operations are not implemented.

Discard an in-progress request on cancellation, lock, timeout, or background transition. Merely seeing a request ID once does not provide permanent replay prevention. A stale response must not apply to the current pending request, and signing again requires a new review and authentication. Consensus and the host remain responsible for chain replay and duplicate submission handling.

## Receiving-Address Verification

Decode the bounded canonical address and preserve its actual network, kind and complete receiver coverage. Use the selected account's Orchard FVK, complete Sapling DFVK and transparent account public key from the process-only viewing identity. Orchard and Sapling ownership use exact scoped receiver membership for both external and internal addresses; transparent ownership searches the fixed external and internal public-child windows with cooperative cancellation. P2SH, Sprout and unknown UA receivers remain explicit unsupported coverage, so a supported match cannot silently certify the whole address. An API that only compares host-supplied receivers does not prove ownership.

This operation does not require the Vizor wallet database or its current address state. Default and rotating Orchard addresses use the same membership verification; paired P2PKH/TEX addresses use the bounded public derivation search. Other-network, Regtest and unsupported receiver coverage are closed domain outcomes rather than storage faults or fabricated foreign ownership.

The native mobile primitive reserves a one-use address owner before camera access. A separate 4,096-byte classifier gives finite inline malformed/size/network guidance; only a valid candidate of at most 512 bytes can be frozen and verified against the current process viewing identity. Both platform owners wait for stopped capture before viewing-only verification; no protected read or authentication prompt occurs. Flutter commands contain only version and operation id; the complete exact address crosses into Dart only in the deliberate result presentation. The closed result preserves aggregate receiver coverage and distinguishes full ownership from partial, inconclusive, mixed, unsupported and network outcomes under the original 120-second deadline. Exact Rust retirement and worker drain precede result delivery; the private presentation shell remains until revoke, a rendered hidden frame and matching ACK. Current-source software evidence and physical acceptance remain separate; historical protected-address app receipts do not establish this viewing-only path. Physical cameras/custody and Vizor composition remain unverified.

## Resource and Parser Boundaries

Define separate limits for QR fragment count, cumulative bytes, decoded PCZT size, action count, nesting/allocation, parsing work, and session timeout. The reference implementation creates measurable provisional software limits and adversarial fixtures. Vizor integration with physical QR transport revalidates the limits with real cameras and supported devices. Classify unknown and proprietary fields as required, safely ignorable, or dangerous based on the actual PCZT specification.

Apply limits before every allocation, not only after reassembly or parsing completes. Store per-frame characters/bytes, claimed total length, accepted/unique/duplicate frame counts, fountain sequence, cumulative ingested bytes, envelope/PCZT/action/output/memo/metadata sizes, parser work, and the single session identity tuple as machine-readable limits. Timeout, error, and cancellation discard the accumulator. The initial contract excludes compression. Required fixtures cover max/max+1, unbounded duplicates, high sequence values, and mixed fragments with different lengths, checksums, or requests. Define a display policy for control characters, bidirectional text, and non-text memo bytes so rendering cannot make one address or amount look like another.

## Vizor Integration Point

Vizor currently has Keystone and Ledger signer kinds as well as a Keystone PCZT/UR flow. The reference reads those boundaries and establishes a compatible baseline. Future integration adds a distinct offline signer key source and signer kind, account import, and QR review/response integration. Integration is complete only after verification that existing software, Keystone, and Ledger paths continue to work.
