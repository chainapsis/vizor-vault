# Core transaction contract

Status: adopted product requirements. The shared validator and protected mobile
single-transaction path are implemented; Companion integration and physical
acceptance remain separate work. Existing reference profiles retain their
recorded evidence.

## Capability advertisement

`AccountExport` remains protocol version 1, message kind 1. Capability bit 0 is
Orchard receive-address verification, bit 1 is the historical Ironwood signing
profile, and bit 2 (`SIGN_SHARED_SPEND_V2`) advertises the compiled review-schema
2 single-transaction validator and protected signer. A historical value of 3
remains a legacy ordinary account and must not expose expanded menus. A value of
7 admits only the shared single-transaction contract described below: V5
Orchard or V6 Orchard/Ironwood spending with independently verified supported
outputs, including self payment, multiple inputs, and zero or multiple internal
outputs. It does not advertise dependent migration authority, independent
batches, linked TEX, or a host-negotiated extension.

Capabilities are admission signals, not negotiation. The account commitment
continues to use `zcash-offline-signer/account/v1` over network, account index,
and canonical UFVK; capabilities are deliberately excluded, so a cap-3 and
cap-7 export of the same account have the same identity. Unknown capability
bits fail decoding. Current byte, allocation, and action bounds are compiled
mechanical limits pending physical QR measurement; the bit makes no physical
device maximum claim.

## Paired Sapling review context (SDK contract)

The SDK, authenticated native pairing export and atomic Companion import
implement this context contract. Existing kind-1 cap-3 pairings never gain it
automatically. Adding or replacing the context requires an explicit re-pair;
the Companion stores the complete envelope with the same local account UUID
in one transaction. Native and host fixture evidence is separate from current
paired-platform acceptance. Standalone Sapling recipient admission has the
paired software checkpoint recorded in [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md).
Preparation still requires the paired capability, matching stored context,
verified canonical parameters and a supported transaction shape; the context
alone grants no new route or physical acceptance.

One account pairing QR uses protocol version 1, message kind 9, and canonical
CBOR array `[1, 9, base_account_v1_bytes, review_context_or_null]`.
`base_account_v1_bytes` is the complete, unchanged canonical encoding of the
kind-1 `AccountExport` shape. In kind 9, that export carries the exact
account-zero ZIP-316 UFVK with Orchard and 65-byte P2PKH components, so it has
its own full-UFVK account commitment. Standalone kind-1 exports remain the
Orchard-only profile, and the kind-6 TEX extension remains a separate protocol
message. A present review context is the fixed
array `[base_account_commitment_32, canonical_sapling_dfvk_128,
context_capabilities_u32, review_context_commitment_32]`. Context capability
bit 0 means `VERIFY_SAPLING_OUTPUTS_V1`; it is the only accepted value. A
present context also requires `SIGN_SHARED_SPEND_V2` in the embedded base
export. The encoded kind-9 envelope is limited to 2,048 bytes. Definite arrays,
fixed byte lengths, canonical CBOR, known bits, a valid nested kind-1 export,
and exact commitment equality are mandatory.

Kind 9 has exactly four elements. The earlier five-element draft with a
separate transparent component is rejected and has no compatibility or
migration path. The Sapling DFVK remains separate from the base UFVK. Its
schema and commitment formula are unchanged, while its base-account input and
therefore its concrete commitment value change with the kind-9 UFVK.

The review-context commitment is
`SHA-256("zcash-offline-signer/review-context/v1" || 0x00 || cbor)`, where
`cbor` is `[1, base_account_commitment_32, canonical_sapling_dfvk_128,
context_capabilities_u32]`. This commitment prevents stored-context
substitution after pairing. It is not a public proof that independently
supplied Orchard and Sapling keys share a seed. The Vault's private authenticated
path must derive both from the protected seed, compare the Orchard account and
the complete expected Sapling context, and zeroize the ephemeral seed. The host
may only validate the canonical keys and commitments it paired.

A transaction that needs this context uses kind 10:
`[1, 10, request_id_32, network_u8, account_commitment_32,
review_context_commitment_32, exact_pczt_bytes, request_digest_32]`. Its digest
is `SHA-256("zcash-offline-signer/request-with-review-context/v1" || 0x00 ||
cbor)`, where `cbor` is `[1, request_id_32, network_u8,
account_commitment_32, review_context_commitment_32, exact_pczt_bytes]`. The
schema-2 review includes that request digest, so its existing review hash and
the seven-field native binding transitively bind the paired context without a
new channel field. Once an account uses a paired context, a transaction with
Sapling outputs cannot fall back to legacy kinds 2 and 3 while consuming that
DFVK; it must use the context-bound request and response. Existing authenticated
native review contexts that derive Sapling from the protected seed and have no
paired public context retain their historical path.

The matching kind-11 response is `[1, 11, request_id_32,
account_commitment_32, review_context_commitment_32, request_digest_32,
review_hash_32, signatures]`. Each signature is the existing canonical
`[pool_u8, action_index_u32, signature_64]`; exact ordered pool and action
locations remain mandatory. A response is accepted only against the original
kind-10 request and its independently computed review hash.

Kinds 9, 10, and 11 are reserved for this view-context contract. Dependent
operation authority must use separately assigned kinds and remains production
disabled. The existing provisional bounds still apply independently: signer
PCZT at most 64 KiB, full signing envelope at most 70 KiB, schema-2 review CBOR
at most 64 KiB, at most 128 review items, and at most 64 action signatures.
These are parser and allocation bounds, not measured phone or QR performance.

The paired Sapling DFVK enables independent Sapling output ownership review.
It does not by itself make the Companion watch Sapling receivers. Until the
Companion persists and scans this context, a producer must not advertise an
internal Sapling change path as usable; the core validator is not weakened or
silently narrowed to compensate for that product gap.

## Product boundary

Vizor owns note selection, transaction proposals, proof generation, submission,
history and recovery. The offline app independently validates and reviews the
transaction, authenticates protected key access, signs once, and returns only
the bound response by QR. Integrate at the signer transport boundary and reuse
Vizor's existing producers and operation lifecycle.

Core delivery includes ordinary payments with multiple owned inputs, true
ZIP-317 MaxSpendable, self payments, zero or multiple change outputs, and
Immediate Orchard-to-Ironwood migration. Private scheduled migration and its
Orchard denomination split are deferred pending phone-to-phone QR measurements.
Vizor has no standalone split entry in this MVP. Dependent whole-operation
work remains test-only: no production kinds 12/13 or additional implementation
is scheduled. Independent payment batches and linked TEX remain separate,
lower-priority extensions.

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
- Recompute checked per-pool totals, declared value balances and actual fee.
  Validate the fee against the pinned producer's ZIP-317 policy, including its
  padding/conservative rules; do not infer a fee from input count alone.
- Reject duplicate/nullifier conflicts, arithmetic overflow, changed effects,
  wrong signature locations, unsupported spending pools and undeclared data.
- Enforce measured PCZT, QR, action, allocation and signature limits. An
  existing wire cap is a constraint to test, not proof of adequate migration
  capacity. Ledger-specific device limits do not define smartphone limits.

The target ordinary producer matrix includes V5 Orchard spending and V6
Orchard/Ironwood spending, including both V6 bundles when selected by the
producer. V5 must contain no Ironwood and requires its committed anchor;
deferred-anchor authorization is V6-only. Validate each version's exact
version-group and consensus-branch combination. Accept independently verified
transparent, Sapling, Orchard and Ironwood outputs as produced by the existing
hardware ordinary path. Transparent or Sapling spending and linked TEX are
outside this contract. Each output type
still requires independent commitment/address/value validation before it can
be enabled; a permissive parser is insufficient.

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
Post-submission cancellation must not start a replacement broadcast. Terminal
Done returns Home; cancellation before signing retains the existing retry
semantics.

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
separate gates. Private migration and its split remain deferred.

## Deferred Private migration and anchors

The following design is retained for deferred, test-only Private migration
work. It does not enable production admission, define a required MVP split
route or authorize additional implementation before transport measurements.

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

The already installed same-identity testnet record requires a deliberate,
one-time authenticated adoption if retained for mainnet. This is a bounded
transition for the observed installed record, not a general legacy fallback.
Preserve the seed and original protected record through cancellation or
failure; interrupted commits fail closed with a recoverable state. Mainnet
keeps the installed identity; testnet uses a distinct identity. No automatic
reset or silent protected-record rewrite is permitted.
The newly persisted mainnet record must export the same canonical mainnet
UFVK and account commitment as the installed build's ephemeral mainnet export
that the Companion already paired. Verify this inside native custody using
public synthetic regressions; never log or extract the real UFVK to prove it.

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
distinct. UI shows native remaining lifetime without extending it on retry;
the offline signer must not invent a chain-height countdown. Cancellation
before signing ends the exact owner. After response creation, hide, timeout
or background must disclose that the response might already have been received.
Response acknowledgement means handoff completion, not broadcast, confirmation
or whole-migration completion.

Define bounded non-secret error categories for malformed input, network or
account mismatch, unsupported kind/version/pool, resource limit, session or
transaction expiry, OS authorization cancellation/unavailability, custody
fault and cleanup uncertainty. Their allowed next actions must match the
native terminal state. Keep app/native build mismatch distinct from protected
record mismatch/adoption-required and interrupted-adoption uncertainty. Never
show raw request/native exception text or turn those states into an empty
wallet, automatic reset, or automatic signing retry.

MVP acceptance requires real-producer round trips for ordinary multi-input,
no-change Max, self payments, multiple change and Immediate migration. Each
runs producer → PCZT → shared validator → native signer → original-PCZT
verification → proofs/extraction → effect/txid check. Private migration and its
denomination split require separate future acceptance after transport
measurements; they do not block this MVP. Add
mutation and interrupted-recovery cases at these boundaries, then paired-app
simulator and named-device evidence. Physical transaction confirmation,
custody/privacy, backup/recovery and update/distribution remain separate
requirements in [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md).
