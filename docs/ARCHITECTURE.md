# Offline Signer Architecture and QR Contract

Naming: the product name is undecided. Seal was a tentative working title; `vizor-offline` is a proposed development label. Current `vault-*` identifiers name the technical components.

Status: Rust reference plus storage-aware Flutter/native vault setup, viewing-only account QR, real-vault request review, deliberate approval, fresh protected retrieval, one-use signing and transient response QR. Both platform owners retain the exact immutable binding and phase-specific deadlines; raw response CBOR stays inside native custody and is cleared before matrix publication. Native recovery controls, receive-address verification and exact hidden-frame cleanup are connected on both platforms; protected phrase viewing is connected on both platforms. Isolated Android/iOS app lanes restore a public account, review and discard one request, then approve/sign a distinct request and independently decode actual response pixels against its fresh canonical response and original PCZT. Custody/authentication and decoded request-frame input are test-only substitutes. The complete private Vizor companion implements native account admission/storage, Flutter scanning/import/bootstrap recovery, dedicated account-zero transaction routes, lifecycle drains, durable submission and result adoption. Recorded software evidence includes ordinary two-app execution on Android/iOS compositions and two iOS apps, plus self and true-Max execution at their own revisions. Android-companion composition and birthday-policy checks also have revision-bounded software evidence. Fresh current-source paired acceptance remains unaccepted and open. Remaining core-shape acceptance, real OS authentication, physical camera exchange, release/custody acceptance and named-chain confirmation remain open. The pinned software profile is in [G1_REFERENCE.md](G1_REFERENCE.md); the mobile boundary is in [G2_MOBILE.md](G2_MOBILE.md), and the QR contract is in [QR_TRANSPORT.md](QR_TRANSPORT.md).

Scope labels used in this specification: G1 is the core/protocol reference implementation, G2 is the shared mobile app and platform custody lifecycle, and G3 is Vizor integration with physical QR transport. These labels distinguish conformance evidence; local execution plans and review reports are not part of this specification.

## Technology Decision

The user has confirmed **Flutter for a shared Android and iOS app**. The architecture combines Dart/Flutter UI with a shared Rust validation/signing core and small Kotlin/Swift platform adapters. The current attended physical plan uses a same-team signed in-place update of the existing Mainnet iPhone signer and a separate Companion in a non-destructive session. It exercises ordinary, self, actual Max and Immediate without a plan-imposed amount or budget limit. Destructive iPhone cases and Android physical acceptance remain open; Android and iOS remain product targets.

The user also requires platform-specific security and privacy optimization. Keystone informs PCZT interoperability, transaction review, and QR reliability. Android and iOS custody, authentication, input/display protection, backup, and distribution derive from their own native security models. The prioritized choices and their protection limits are in [SECURITY.md](SECURITY.md); uniform Flutter screens must not conceal different platform guarantees.

| Layer | Language/framework | Responsibility |
| --- | --- | --- |
| Shared app | Dart / Flutter | Navigation, account/QR screens, verified transaction review, and visible session state |
| Shared core | Rust / pinned Zcash-PCZT crates | Transaction/address validation, review model, immutable request ownership, bounded QR protocol, and signing |
| Android adapter | Kotlin / Android native APIs | Keystore custody candidate, operation-bound authentication, recovery-word UI, and lifecycle cleanup |
| iOS adapter | Swift / Security and LocalAuthentication | Keychain/access-control custody candidate, authentication, recovery-word UI, and lifecycle cleanup |
| Bridges | Typed Flutter platform API and native JNI/C ABI | Non-secret commands/results and opaque handles; direct native secret access for the approved request |

Use an explicit single-request state machine rather than allowing widgets or providers to own spending secrets. G2.1 uses a small Flutter controller with `ChangeNotifier`; the Rust core remains the authority for validation and the immutable request. No UI state-management choice grants permission to export a seed into Dart.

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
    vault-mobile/        # G2.1: single review owner, C ABI and Android JNI
  app/                   # G2.1: product Flutter routes and native platform probes
  docs/
```

G1 provides the core/protocol/host reference; G2.1 adds `vault-mobile` and `app/`. The host harness's proving dependencies must not flow into either mobile app. Neither stage modifies Vizor or connects the two repositories with path dependencies. They use upstream APIs directly and record the license, source, and revision of reused code.

The current canonical dependency family is `zakura-pczt 0.1.0-rc8` with Common4, including `zakura-orchard 4.0.0`, pinned by the workspace manifests and Cargo.lock. Frozen producer vectors retain their original provenance. Signing admission supports the closed NU6.3 and NU7 branch set. Native intake selects one exact branch from bounded PCZT data, and every member is checked against that policy. Unknown branches and mixed-branch rounds fail closed. Governance additionally binds the selected network’s snapshot-height branch to both PCZT and policy. A nonzero NU7 expiry before that network’s NU7 activation is rejected; zero retains its consensus no-expiry meaning. No current-tip oracle or broadcast-validity guarantee is implied, and NU6.3 remains supported for earlier snapshots and boundary requests. The pinned upstream voting producer still requires a separate NU7 update; signer-side support does not establish production NU7 voting acceptance.

Building an entire Cargo workspace together can unify features of shared dependencies. Check the signer-only build and the host/prover build separately. Separating crates or assigning feature names does not by itself prove that the signer excludes prover and network functionality.

The Android Kotlin/native custody adapter accesses or decrypts the seed through the selected authenticated Keystore operation and passes it to Rust through JNI/direct native ABI. The iOS Swift/native adapter uses the separately validated Keychain/access-control design and passes secrets through a direct C ABI. Dart receives only opaque operations/results and a non-secret review model. Never route the seed or recovery words through a `MethodChannel`, a Dart `String` or `Uint8List`, or Flutter Rust Bridge's Dart serialization path. Design recovery-phrase UI inside the native secret boundary as well. Any unavoidable native/JNI/Swift copies require a separate lifetime and zeroization review.

Custody is a current-only, unreleased contract: one device-protected root authenticates a five-slot document, while an independent six-digit wallet passcode opens exactly one slot. A public zero-versus-nonzero occupancy hint chooses Welcome or native passcode entry; it never authorizes Home. Only native entry success with a live selected key and viewing context does. Native background/lock retires selection and wallet-specific presentation. The selected wallet supplies both explicitly chosen transaction networks; QR data cannot choose a custody identity. Earlier single-record items have no lookup, migration or fallback. Recovery keeps words, dictionary/checksum validation and passcodes native-only. See [the exact storage, retry and lifetime contract](MULTI_WALLET_STORAGE.md).

Flutter platform channels may launch native recovery/authentication UI and exchange opaque handles or non-secret results. FRB may serve non-secret Rust APIs, but native custody and Flutter must reference the same Rust request/session owner; separately linked copies of a handle registry must not be mistaken for shared state. Authentication authorizes the existing immutable review-bound request rather than accepting a new PCZT supplied by Dart.

StrongBox originated as an agent-proposed Android Keystore option. It is not a confirmed product requirement. The custody policy must be selected from measured platform capabilities and the threat model before G2 implementation claims. Android StrongBox/TEE and iOS Keychain/Secure Enclave APIs do not have interchangeable algorithms or assurances; neither is assumed to perform Zcash signing.

## Scope of Verification Guarantees

| Category | What the offline signer verifies | What the offline signer cannot verify |
| --- | --- | --- |
| Independent computation with local keys | Key derivation, ownership of inputs/change/receiving addresses, spend signatures | Whether the recipient the user intended is the same person represented by the scanned address |
| Internal PCZT consistency | Note/value commitments, nullifier/rk binding, output receiver/amount/fee, allowed network/branch/version policy, sighash | Whether an input note currently exists on-chain and remains unspent |
| Online host and chain | The offline signer can review the request's expiry and anchor values | Latest height, anchor validity, mined/confirmed state, latest release, and revocation state |

G1 fixture proof generation and finalization verify internal consistency and signature integration for supported transactions. Actual chain acceptance requires G3 test-chain submission evidence. Even that success does not generally establish the safety of real funds or production readiness.

## QR Messages

G1 classifies the wire contract into reusable public standards, compatible Zcash profiles, and necessary extensions. Reuse PCZT, CBOR, UR framing, and existing message schemas where their semantics fit. If an extension is needed, define a versioned Zcash signer profile and concrete type registration; do not invent a new UR type solely for product branding. Record this project's distinct implementation/vendor identifier without impersonating Keystone. Vendor metadata is not authentication, and cryptographic account/request binding is independent of the UR type.

| Type | Required data | Purpose |
| --- | --- | --- |
| Account export | network, account index, fingerprint, UFVK, protocol version and account commitment | Create a watch-only account in Vizor |
| Signing request | version, random request ID, account commitment, network, exact signer-PCZT byte string | Review and sign one supported transaction |
| Signing response | version, request ID, account commitment, request digest, review hash, signature for each pool/action index | Return only the signatures to apply to the original request |
| Receiving-address verification | Text QR containing a canonical supported Zcash address | Verify supported address options against the paired public account while preserving whole-address uncertainty |

This table describes the frozen initial G1 profile. Account 0, one external recipient and Orchard-only receive verification bound that first conformance implementation. The current shared single-transaction contract expands the admitted transaction shapes only through explicit local policy and schema-2 validation; host-controlled expansion remains forbidden. Any further profile still requires its own policy and version evidence.

Neither a fingerprint nor a request ID is an authentication mechanism. The request digest needs domain separation and canonical serialization rules. Do not confuse a transport digest with the actual consensus sighash. Verify, against the selected upstream version, how the host's proof/anchor processing relates to signable economic fields.

G1 evaluates the following proposed Zcash offline-signer profile commitments; this is not a claim of an existing registered standard. Reuse an existing compatible binding contract if the wire-contract review identifies one; otherwise freeze this extension and its vectors. `H` is SHA-256, and `C` is the deterministic CBOR encoding defined by the schema. Fix the canonical network ID and UFVK, integer and byte-string types and lengths, and invalid/duplicate-field handling. Vendor metadata does not affect these account/request identities.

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

`review_snapshot_v1` contains the schema version, account/network, branch and transaction version, expiry, ordered verified inputs and outputs with pool/action indices and exact receiver bytes, integer amounts, exact memo bytes and display classification, fee, and the required signing-action set. Change occupies a separate output slot. Dummy spends are verified before snapshot construction and omitted from the real-input list; there is no explicit dummy-classification field. The snapshot excludes host summary labels, UI formatting, timestamps, proofs, signatures, and request IDs. [G1_REFERENCE.md](G1_REFERENCE.md) freezes the ordered CBOR field schema and hash contract.

`effect_hash` uses the selected upstream consensus algorithm and its domain separation, not a new project-specific hash or the hash of serialized PCZT metadata. The current baseline exposes `TxIdDigester` and transaction-ID construction in the primitives crate; G1 records the exact helper/revision and digest byte order for its supported version. Proof and authorization-signature insertion must preserve this value and the review snapshot. Modifying a committed recipient, value commitment, ciphertext, branch, or expiry must change the appropriate effects digest or fail validation. Freeze before/after-proof vectors and compare the final transaction ID with the digest under that same version. Neither `review_hash` nor `effect_hash` substitutes for validating the actual consensus sighash and returned signatures.

Pool/action indices in a response are untrusted selectors. The host compares them exactly against the actions required by its original PCZT and verifies every signature against that action's `rk` and actual sighash. Adding an arbitrary commitment or hash to the response does not prove this binding. Display receiving-address verification as a local result bound to the exact canonical UA, network, and `account_id`; never accept a host-provided `verified` claim or metadata as approval.

Account QR codes and paired-context hashes contain no feature words. Vizor
makes its Vault features available without capability negotiation; only the
Vault's local request validation grants signing authority. Unsupported wire or
review-schema versions and host-requested policy expansion fail closed before
review. The current-only account and TEX layouts are specified in
[the core transaction contract](CORE_TRANSACTION_CONTRACT.md). A same-account
reconnect replaces invalid pairing data while preserving account history and
funds. No legacy account decoder, feature default or migration is provided.

The UFVK in an account QR is not a spending key, but it grants transaction viewing capability. Pairing exchanges account data; it is not a mutually authenticated network connection. Scanning a QR code does not authenticate the official Vizor or the offline signer application.

## Review and Signing

```text
Cold launch
  -> Credential-protected read and process-only viewing identity
  -> Clear seed material before Home
  -> Scan bounded request
  -> Parse and verify policy/ownership/commitments
  -> Freeze request and derive review model
  -> User review
  -> Deliberate approval and fresh credential-protected read
  -> Recheck full viewing identity, generation and request/account binding
  -> Sign the approved immutable request
  -> Clear secrets and show response QR
  -> Discard request; viewing identity remains process-only
```

Review data must be derived from the PCZT's actual receiver and pool. If the original UA is supplied as auxiliary data, display it only after verifying that its receiver matches the actual output. Never infer ownership or change from a host summary, an `is_change` flag, or derivation metadata alone. Classify padding and dummy actions according to upstream rules as well.

The native core creates an immutable `ValidatedRequest` that owns the exact request bytes and digest, plus a review snapshot derived from that object. G1 consumes it into a single-use `AuthorizedRequest` through an explicitly test-only authorization capability; it cannot prove that a person reviewed or authenticated anything. The default core exposes no production authorization constructor. G2 must add a native adapter that binds authorization to the same session's OS-enforced key-access result. The sign API consumes the one-use state and provides no escape hatch accepting a raw or mutable PCZT again. After retrieving/decrypting the seed, the core rechecks the account, policy, digest, review, effects, and required signature set. Cancellation, backgrounding, process death, or a new scan session must invalidate prior approval in the mobile session owner. G2 and G3 verify the real callback, screen, custody, and camera composition.

The current `zakura-pczt 0.1.0-rc8` signing API leaves semantic validation to the caller. Its `sign_orchard` and `sign_ironwood` paths also skip their internal nullifier check when note fields are absent, so signing API success is not a validity decision. The core performs each check below explicitly and links it to a fixture with one field missing or modified and to the exact rejection stage.

| Verification boundary | Required checks |
| --- | --- |
| Structure and policy | Reject unsupported pools; allow only the specified bundle, branch, version, flags, and action set; retain and ignore bounded opaque proprietary metadata under the specified metadata policy |
| Real spends | Require recipient, value, rho, rseed, alpha, and all other required fields; invoke `verify_nullifier` and `verify_rk` with the local FVK as the expected key; verify ownership of the note |
| Values and outputs | Run action `verify_cv_net`, output `verify_note_commitment`, and bundle `verify_cross_address_restriction`; reconcile inputs, outputs, fees, and bundle value balance with checked arithmetic |
| Review data | Use actual output receivers and amounts; recompute change ownership from the local key; bind the displayed memo for an ordinary output to the ciphertext being signed |
| Dummy and padding actions | Verify the zero value and version-specific dummy rules first; never use an arbitrary host flag to classify a real spend as dummy |

Verify the upstream contract for a dummy spend's FVK and signing principal, and for zero-value output ciphertext exceptions, separately. Do not reject valid padding by applying the ownership rule for a local real spend to every action. Conversely, do not skip validation of a real spend under a dummy exception. Reject any format whose memo cannot be verified and displayed reliably under an explicit rule in the support table.

Each frozen G1 reference request covers exactly one transaction, one real spend, one external recipient and one internal change output across two Ironwood actions. That is the reference-vector shape, not the current shared validator limit. The admitted shared single-transaction path validates multiple inputs, self payments, true Max, and zero or multiple owned outputs under `CORE_TRANSACTION_CONTRACT.md`; Immediate migration has its own admitted profile. Change and protocol padding remain separately verified. The reference specification fixes memo policy, version-specific sighashes, required fields and unsupported pools. Complete memo rendering remains a mobile UI requirement.

Also verify the upstream rule that a valid dummy output must not be rejected solely because its ciphertext cannot be decrypted. Current PCZT signer documentation allows random ciphertext for some zero-value Orchard outputs. Follow the note-commitment verification and dummy classification rules of the selected fork and version, and keep these distinct from verification failure for an ordinary output.

The network is not a value that the offline signer can rediscover by observing the current chain through the PCZT. Compare the fixed network and allowed branch/version policy of the local account with the envelope, address, and fields representable by the PCZT. Do not promise that an offline signer can determine whether a transaction shaped like an ordinary transfer will be used externally as part of a swap. Excluding swap and voting means that the product flows and additional protocols for those operations are not implemented.

Discard an in-progress request on cancellation, lock, timeout, or background transition. Merely seeing a request ID once does not provide permanent replay prevention. A stale response must not apply to the current pending request, and signing again requires a new review and authentication. Consensus and the host remain responsible for chain replay and duplicate submission handling.

## Receiving-Address Verification

Decode the bounded canonical address and preserve its actual network, kind and complete receiver coverage. Use the paired Orchard FVK and transparent account public key from the process-only viewing identity. Orchard ownership uses scoped IVK membership; transparent ownership searches the fixed external and internal public-child windows with cooperative cancellation. Sapling, P2SH, Sprout and unknown UA receivers remain explicit unsupported coverage, so a supported match cannot silently certify the whole address. An API that only compares host-supplied receivers does not prove ownership.

This operation does not require the Vizor wallet database or its current address state. Default and rotating Orchard addresses use the same membership verification; paired P2PKH/TEX addresses use the bounded public derivation search. Other-network, Regtest and unsupported receiver coverage are closed domain outcomes rather than storage faults or fabricated foreign ownership.

The native mobile primitive reserves a one-use address owner before camera access. A separate 4,096-byte classifier gives finite inline malformed/size/network guidance; only a valid candidate of at most 512 bytes can be frozen and verified against the current process viewing identity. Both platform owners wait for stopped capture before viewing-only verification; no protected read or authentication prompt occurs. Flutter commands contain only version and operation id; the complete exact address crosses into Dart only in the deliberate result presentation. The closed result preserves aggregate receiver coverage and distinguishes full ownership from partial, inconclusive, mixed, unsupported and network outcomes under the original 120-second deadline. Exact Rust retirement and worker drain precede result delivery; the private presentation shell remains until revoke, a rendered hidden frame and matching ACK. Current-source software evidence and physical acceptance remain separate; historical protected-address app receipts do not establish this viewing-only path. Physical cameras/custody and private companion composition remain unverified. See [G2_MOBILE.md](G2_MOBILE.md#native-receive-address-verification-primitive).

## Resource and Parser Boundaries

Define separate limits for QR fragment count, cumulative bytes, decoded PCZT size, action count, nesting/allocation, parsing work, and session timeout. G1 creates measurable provisional software limits and adversarial fixtures. G3 revalidates the limits with real cameras and supported devices. Classify unknown and proprietary fields as required, safely ignorable, or dangerous based on the actual PCZT specification.

Apply limits before every allocation, not only after reassembly or parsing completes. Store per-frame characters/bytes, claimed total length, accepted/unique/duplicate frame counts, fountain sequence, cumulative ingested bytes, envelope/PCZT/action/output/memo/metadata sizes, parser work, and the single session identity tuple as machine-readable limits. Timeout, error, and cancellation discard the accumulator. The initial contract excludes compression. Required fixtures cover max/max+1, unbounded duplicates, high sequence values, and mixed fragments with different lengths, checksums, or requests. Define a display policy for control characters, bidirectional text, and non-text memo bytes so rendering cannot make one address or amount look like another.

## Vizor Integration Point

Vizor currently has Keystone and Ledger signer kinds as well as a Keystone PCZT/UR flow. The reference reads those boundaries and establishes a compatible baseline. Future integration adds a distinct offline signer key source and signer kind, account import, and QR review/response integration in a local-only Vizor checkout. Its source delta and tests are preserved only in the private PoC, following [COMPANION_INTEGRATION.md](COMPANION_INTEGRATION.md). Integration is complete only after verification that existing software, Keystone, and Ledger paths continue to work. [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md) defines the remaining per-platform product gates.
