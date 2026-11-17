# Core transaction contract

Current application signing intake is `vv-round-request` only. The outer flat
`vv-sign-request` and `vv-batch-request` kinds are refused before review,
protected retrieval or signing. The transaction profiles below remain available
as round children; inner `SigningRequest` validation and frozen SDK evidence
are not retired.

Status: adopted product requirements. The shared validator and protected mobile
single-transaction path are implemented; Companion integration and physical
acceptance remain separate work. Existing reference profiles retain their
recorded evidence.

## Account identity and request authority

Account exports carry identity and viewing data, with no capability field,
feature mask or feature negotiation. Vizor supports its Vault routes based on
the signer kind and valid account binding. Vault independently accepts or
refuses each request before review; unsupported formats, operations and disabled
experimental verification never reach authentication or signatures.

`AccountExport` remains protocol version 1, message kind 1, with exactly seven
elements: `[1,1,network,account_index,fingerprint,canonical_ufvk,account_id]`.
The account commitment remains `zcash-offline-signer/account/v1` over network,
account index and canonical UFVK. It is unchanged for the same public account.
Operation and TEX context hashes bind their exact current identity inputs,
without feature words. Original-request and context comparisons remain exact.
Only the current shapes are decoded; the removed capability-bearing layouts
have no compatibility parser, default, fallback or migration.

An invalid or unavailable paired context requires an explicit same-account
reconnect. Vizor replaces the pairing data without deleting or reimporting the
account, its history, addresses or funds. Reconnecting does not grant Vault
permission to sign. Parser, allocation, action and transport limits remain
independent local policy.

## Paired account export and supported request pools

One account pairing QR uses protocol version 1, message kind 9, and the exact
canonical CBOR array `[1, 9, base_account_v1_bytes]`. The nested account export
is the canonical kind-1 shape carrying the account-zero ZIP-316 UFVK with
Orchard and 65-byte P2PKH components and the commitment over that complete
key. Standalone kind-1 exports remain Orchard-only, and kind 6 remains the
separate TEX extension. The kind-9 envelope is bounded to 2,048 bytes and
requires definite arrays, canonical CBOR, a valid capability-free nested
export, and the expected paired-account commitment. Kind 6 has exactly seven
elements: `[1,6,network,account_index,ordinary_account_id,transparent_pubkey,
tex_context_commitment]`. Its context hash binds the four identity components,
without a feature word.

Kind 9 has exactly three elements. The unshipped four-element Sapling-context
draft and five-element transparent-context draft are rejected with no
compatibility decoder or migration path. Protocol kinds 10 and 11 and their
context-specific request and response forms were never shipped and are
removed. A paired account does not export a separate Sapling DFVK, review
context, context commitment, or context-signing capability.

The Vault rejects any transaction containing a Sapling spend or Sapling output,
including zero-value and dummy outputs, before review. This applies to every
ordinary and advanced profile. The Companion must ask the recipient for a
Unified Address or transparent address and must not construct an internal
Sapling-change route. Orchard and transparent ownership, change, and signature
rules continue to use their existing verified account context.

The ordinary schema-2 bounds still apply independently: signer PCZT at most 64
KiB, full signing envelope at most 70 KiB, schema-2 review CBOR at most 64 KiB,
at most 128 review items, and at most 64 action signatures. These are parser
and allocation bounds, not measured phone or QR performance.

The ordered signing-round outer policy is separate from those per-transaction
bounds. One logical round admits at most 40 child transactions and 96 action
signatures across its response; each child retains the 64-signature ceiling,
and the independent-batch profile remains capped at four items. The native
round factory therefore budgets 5,120 review facts, 2,694,016 bytes for member
review accounting, 2,787,347 bytes for aggregate review accounting, a 70-KiB
prefix, and 40 response items. The combined signer PCZT bytes across all
children in one round remain capped at 64 KiB, which also bounds any individual
child. The bridge still encodes the actual review JSON through its independent
256-KiB cap. These are bounded software allocation limits. They do not claim
that every possible 40-member producer shape fits the combined PCZT, envelope,
bridge, or response transport limits, and they do not establish
supported-device performance.

## Product boundary

Vizor owns note selection, transaction proposals, proof generation, submission,
history and recovery. The offline app independently validates and reviews the
transaction, authenticates protected key access, signs once, and returns only
the bound response by QR. Integrate at the signer transport boundary and reuse
Vizor's existing producers and operation lifecycle.

The baseline delivery includes ordinary payments with multiple owned inputs,
true ZIP-317 MaxSpendable, self payments, zero or multiple change outputs, and
Immediate Orchard-to-Ironwood migration. The current extended software target
also includes Private migration preparation and transfer, linked TEX/plain
transparent payments, and transparent refund re-shielding. These reuse Vizor's
shared hardware-signing batch boundary as one ordered PCZT operation with
verified dependencies. Vault verifies and signs each scanned round after one
review and fresh authentication; Vizor owns scheduling, proof generation,
submission, durable progress and recovery. Do not introduce a second post-mining
signing workflow, standalone split entry, producer or message-kind family.

The current 200-byte fragments and resource caps remain in force. Round planning
must fit those limits without weakening whole-operation validation. The separate
800-byte camera/transport/capacity proposal remains deferred. Extended software
scope does not close physical QR or supported-device acceptance.

The existing native MaxSpendable producer selects the amount and fee. Retain
its actual proposal through Review and PCZT preparation. Never replace it with
balance minus a guessed fee, a dust remainder, or a second selection after
approval. The offline app cannot independently know the online balance; a
verified transaction without change is described as having no change returned.
The Companion's dedicated offline Max API retains the proposal and reserves
its exact inputs at quote/review time, then transfers that same proposal into
the signing owner. The ordinary balance-estimate API is not a substitute for
this retained proposal. Application acceptance must exercise that transfer
through the composer and review, rather than recreating a proposal in a test.

## Unified single-transaction validation

Replace the product's one-input, one-external-output, mandatory-change policy
with a versioned shared validation and review contract. Multiple recipients
are a shape of one transaction, not a second implementation of ownership and
balance checks. The supported producer matrix must identify transaction
version, consensus branch, input/output pools and resource limits explicitly.
Do not force a new transaction version merely to simplify offline code.

For every accepted transaction:

- Bind network, account, transaction version, branch, expiry and immutable
  effects. Select these from authenticated custody and the parsed PCZT.
- Verify every input's note, commitment, ownership, nullifier and randomized
  key using the pinned SDK. Reject foreign or incompletely disclosed inputs.
- Collect the exact required signature locations as `(pool, action index)`.
  Owned unsigned zero-value spends also require signatures. A genuinely
  pre-authorized padding spend must be independently verified as such.
- Verify outputs and canonical addresses against the transaction. Determine
  external and internal ownership from the viewing key. An owned external
  payment is a self payment and must not be rejected or renamed as change.
- Disclose all positive owned internal outputs and their pools. Multiple
  internal outputs are valid producer shapes; no positive change is required.
- Recompute checked per-pool totals, declared value balances and actual fee;
  preserve MAX_MONEY and overflow checks. Fee size alone never rejects a
  payment. Rust compares each transaction's fee with the ZIP-317 Rev0 reference,
  5,000 zats times max(2, logical actions), and exposes `fee_above_standard` as a
  non-blocking review warning only when the fee exceeds that reference. Lower
  fees are accepted. Apply this to every spend path and every independent-batch
  item; the batch warning is true if any item exceeds its own reference. Dart
  displays the Rust result without a second fee policy. The voting-specific
  fixed 1-zat rule is unchanged; never infer a fee from input count alone.
- Reject duplicate/nullifier conflicts, arithmetic overflow, changed effects,
  wrong signature locations, unsupported spending pools and undeclared data.
- Enforce measured PCZT, QR, action, allocation and signature limits. An
  existing wire cap is a constraint to test, not proof of adequate migration
  capacity. Ledger-specific device limits do not define smartphone limits.

The target ordinary producer matrix includes V5 Orchard spending and V6
Orchard/Ironwood spending, including both V6 bundles when selected by the
producer. V5 must contain no Ironwood and requires its committed anchor;
deferred-anchor authorization is V6-only. Validate each version's exact
version-group and consensus-branch combination. The current Vault profile
accepts independently verified transparent, Orchard and Ironwood outputs from
the ordinary producer path. Any Sapling spend or output is rejected before
review. Transparent spending and linked TEX remain separate explicit profiles.
Each admitted output type still requires independent commitment/address/value
validation; a permissive parser is insufficient.

Review schema 2 has a separate canonical hash domain. It presents network,
account, version/branch, expiry, required inputs and pool totals, every payment
and memo, all owned internal outputs, fee, external debit and movement between
pools. Use a neutral verified description where intent cannot be inferred
unambiguously from effects. Host labels never grant an operation capability.
The rendered review and signed transaction must share the same immutable
native binding.

SDK/review versioning and QR-envelope versioning are separate decisions. The
current envelope already represents Orchard/Ironwood signature locations.
Change the envelope only where new semantics or measured bounds require it.
Historical vectors remain immutable reference evidence. They do not justify
an automatic compatibility fallback in the new product path.

## Companion verification and recovery

Retain the original wallet-owned PCZT and proposal reservation. The device
view may be redacted, but its effects and required signatures must bind that
original. Verify an exact signature set across all accepted pools: reject
missing, additional, duplicate, foreign or wrong-index signatures. Apply the
signatures to the original, prove and extract there, and verify the resulting
effects and transaction ID. Reuse the existing Keystone implementation's
verified primitives without impersonating its vendor identity or weakening
the offline response binding.

Persist a versioned operation/profile and its complete binding for recovery;
do not choose a validator from action count. Preserve proposal locks, durable
signed checkpoints, submission ownership, history adoption and result ACK.
Post-submission cancellation must not start a replacement broadcast. Done,
Cancel, Back, background and route replacement terminally retire the exact
request and round through the hidden-frame cleanup barrier before leaving the
flow. Retry and next-round retention are allowed only while that request flow
still owns the screen.

## Immediate migration

Reuse Vizor's Immediate producer and reservation/outbox lifecycle. It spends
every spendable Orchard note in one transaction; never truncate the selected
set to fit the signer. Immediate uses fixed-anchor validation. Bind the
approved account, network, amount moving to
Ironwood, actual fee, complete input set and original PCZT. Check the actual
signature count, serialized PCZT and complete QR request against the accepted
limits before showing a request QR. The 64-signature ceiling is not a claim
that every 64-input PCZT fits the independent 64 KiB byte bound.

The offline signer independently verifies owned effects and returns only the
original-bound signatures. Vizor verifies, proves, extracts, checkpoints and
submits through its existing durable owner. Acceptance includes real-producer
Mainnet/Testnet captures and preserves rejection/lock cleanup for requests
that exceed a limit. A response is not proof of migration completion.

The Vault may describe an exact verified single Orchard-to-owned-Ironwood
effect as a migration transaction. Its QR review does not authenticate the
online producer's operation name or prove that every currently spendable
wallet note was included; those selection facts remain with Vizor's native
owner. Primary and response Amount use the positive owned Ironwood output,
not the zero external-payment total. Preserve exact monetary precision and
the actual fee, verified ownership and fee-only external debit. The offline
Vault shows no completion-time estimate or broadcast/confirmation guidance;
Vizor owns broadcast and confirmation status.

The excluded Android and iOS native app lanes cover the real-producer
Mainnet/Testnet Immediate fixtures with 3 and 17 required Orchard signatures.
The recorded pre-credential-boundary lanes executed account reveal, request
accumulation, protected review, explicit approval, fresh signing and response
cleanup. They are historical software evidence; the process-viewing boundary
requires fresh current-source application execution. Those lanes compared the complete 23-field
native review and verified each captured app response against its retained
original PCZT. The online host then regenerates proofs and extracts the final
transaction; the offline app does neither. Fixture custody and authentication
are synthetic, and decoded camera input is injected. Android verifies native
QR matrices; iOS additionally captures and independently decodes every account
and response QR screenshot. These are software composition checks, not real
camera, hardware custody, OS authentication or chain acceptance.

Immediate request fixtures use the companion's 200-byte fragment and 200 ms
primary-cycle configuration: 22 frames for 3 inputs and 104 for 17. These
encoder counts are not a measured phone scanning rate or a supported-device
limit. Current paired-companion lifecycle, physical QR exchange, custody,
installation/update/recovery and final security/privacy acceptance remain
separate gates. Those historical fixture counts do not establish acceptance
for the extended ordered-batch and Private migration target.

## Ordered Private migration and anchors

Private migration uses Vizor's existing ordered preparation/transfer batch.
Dependencies must be independently verified; no partial signature result is
published. A later request proves prior-response receipt through its accepted
prefix binding, without an ACK QR, extra confirmation page or extra action.
These rules describe the current extended implementation target. Product
admission requires its completed source, software and platform acceptance.

Reuse the existing denomination planner, preparation DAG, schedules,
reservations, part indices, stored signatures and migration run/outbox state.
Private migration split stages with `stage.deferred == false` can use
fixed-anchor validation. Every scheduled private-migration child uses the
deferred-anchor profile, including children consuming already mined canonical
notes: the existing child producer still prepares them with a dummy anchor.
Split stages use that profile exactly when the producer sets `stage.deferred`
because they consume a prior-stage output. Bind the approved parent/schedule
for both cases.

For the pinned V6 SDK, Orchard/Ironwood anchors are excluded from the txid
digest and shielded sighash and included in the authorizing digest. Therefore
the allowed later anchor/witness/proof work need not change the txid or spend
authorization signatures. This fact does not authorize other mutations.

The deferred profile binds each original's effects, sighash, ordered signature
locations, owned notes/nullifiers, recipients, amounts, pools, fee, expiry,
flags, schedule and parent/part identity. Allow only the established
nullifier-selected Orchard anchor/witness replacement and corresponding proof
and binding authorization. Verify note commitments against the final witness
and anchor, reverify original signatures, and retain the original effect/txid
check. Do not expose generic modifiable-PCZT or blind-sign permission.

## Custody and application acceptance

Protected records, AAD, platform storage identity/policy and expectation
metadata bind the network. Normal export, review, address checks and signing
reject a custody/build mismatch. No automatic `into_network` conversion.

Current version-3 custody is bound to its encoded network. A current record for
another network remains blocked by the network-mismatch guard; it is never
converted, reset or silently rewritten for the build. Earlier protected-item
formats have no lookup, compatibility or migration path. Verify the selected
network and account commitment inside native custody using public synthetic
regressions; never log or extract a real UFVK to prove it.

Use one scan entry, determine message kind after bounded parsing, validate,
review, obtain deliberate approval and fresh native signing authentication,
then export a one-use response. Keep unsupported requests ahead of secret
access where possible. Secret material remains native-only.

### Native-to-app handoff

One scan entry means signing requests only. Receiving-address verification and
explicit viewing-key export retain their separate intent and ownership routes.
A keyless native preflight may bound/decode QR and check envelope kind,
version, build network and resource policy before protected access. It does
not establish input ownership or authorize signing. Ownership validation uses the complete process viewing identity derived by the
actual cold-entry protected read. Review and receiving-address checks perform no
protected access. Final signing retains one fresh operation-bound protected read
after approval. Before signing, compare every fresh identity component and the
reviewed viewing generation, then revalidate all original PCZTs and immutable
bindings. An ordered bundle binds membership and order to its digest and produces
no partial response. Missing or stale viewing context fails closed without a
lazy protected-read fallback. See [the viewing boundary](SECURITY.md#process-viewing-identity-and-fresh-signing).

Freeze the native/channel contract before the Flutter model is changed. The
handoff must include verified output pool and ownership role, every internal
output, input/output pool totals, actual fee, external debit excluding owned
self outputs, and movement between owned pools. Clearly distinguish a
single-transaction approval from an approved dependent migration scope; the
latter also binds the parent, part, schedule and fee scope. An independent
batch model cannot supply that authority.

Native session lifetime, transaction expiry height and migration schedule are
distinct. UI shows a countdown only for a captured timed QR lifetime, without extending it on retry; Untimed has no wall-clock QR expiry;
the offline signer must not invent a chain-height countdown. Leaving the
request flow before signing ends the exact owner. After response creation,
Back, timeout or background must disclose that the response might already have
been received. Done also retires the exact owner but makes no receipt claim.
Response acknowledgement means handoff completion, not broadcast, confirmation
or whole-migration completion.

Transient app inactivity retains the exact signing request behind its privacy
cover, including a non-final response. Actual background, lock, explicit exit
or replacement still terminates it. Account QR, scan, review and response compose
native idle leases. After 120 seconds without deliberate user interaction, release
only their keep-awake grant and let the OS apply its automatic-lock policy; do not
close the QR or end its logical owner. New deliberate input may reacquire the grant
while an owner remains live. Frames, progress, duplicate acquisition and owner
handoff never renew the monotonic activity deadline. Expiry and last-owner cleanup
restore the prior idle setting. Brightness elevation remains response-only.

An explicit OS signing-authentication cancellation may restore the same frozen
review only after native confirmation that signing never began, the old
authorization lease was consumed, and its worker/credential cleanup drained.
The next slide is a new approval intent with a fresh lease and authentication;
it does not renew the original review deadline. Background, expiry, uncertain
cleanup and already-started signing never become retryable cancellation.

Define bounded non-secret error categories for malformed input, network or
account mismatch, unsupported kind/version/pool, resource limit, session or
transaction expiry, OS authorization cancellation/unavailability, custody
fault and cleanup uncertainty. Their allowed next actions must match the
native terminal state. Keep app/native build mismatch distinct from a current
protected-record network mismatch and from uncertain current storage. Never
show raw request/native exception text or turn those states into an empty
wallet, automatic reset, or automatic signing retry.

MVP acceptance requires real-producer round trips for ordinary multi-input,
no-change Max, self payments, multiple change and Immediate migration. Each
runs producer → PCZT → shared validator → native signer → original-PCZT
verification → proofs/extraction → effect/txid check. The extended software
target separately requires ordered Private migration and linked TEX/transparent
round trips, dependency validation and durable interrupted recovery. Historical
MVP acceptance does not establish that extension. Add mutation and interrupted
recovery cases at these boundaries, then paired-app
simulator and named-device evidence. Physical transaction confirmation,
custody/privacy, backup/recovery and update/distribution remain separate
requirements in [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md).
