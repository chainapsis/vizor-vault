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

## Product boundary

Vizor owns note selection, transaction proposals, proof generation, submission,
history and recovery. The offline app independently validates and reviews the
transaction, authenticates protected key access, signs once, and returns only
the bound response by QR. Integrate at the signer transport boundary and reuse
Vizor's existing producers and operation lifecycle.

Core delivery includes ordinary payments with multiple owned inputs, true
ZIP-317 MaxSpendable, self payments, zero or multiple change outputs,
Orchard-to-Orchard denomination splits, and Orchard-to-Ironwood migration.
Independent payment batches and linked TEX remain separate, lower-priority
extensions. Migration's dependent stages are part of the migration contract;
they must not be mistaken for independent payment batches.

The existing native MaxSpendable producer selects the amount and fee. Retain
its actual proposal through Review and PCZT preparation. Never replace it with
balance minus a guessed fee, a dust remainder, or a second selection after
approval. The offline app cannot independently know the online balance; a
verified transaction without change is described as having no change returned.
The current Max estimation API discards its proposal and returns only a
summary. The Companion implementation must add exact proposal storage and
reservation at quote/review time; that retention is required new state plumbing,
not a property already provided by the estimate API.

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

## Migration and deferred anchors

Reuse the existing denomination planner, preparation DAG, schedules,
reservations, part indices, stored signatures and migration run/outbox state.
Immediate migration and split stages with `stage.deferred == false` can use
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
not establish input ownership or authorize signing. Ownership validation still
uses authenticated native account context; final signing retains fresh
operation-bound key-access authentication. Do not remove an existing protected
read merely to reduce prompt count without replacing its integrity boundary.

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

Acceptance requires real-producer round trips for ordinary multi-input,
no-change Max, self payments, multiple change, denomination splits and both
migration modes. Each runs producer → PCZT → shared validator → native signer
→ original-PCZT verification → proofs/extraction → effect/txid check. Add
mutation and interrupted-recovery cases at these boundaries, then paired-app
simulator and named-device evidence. Physical transaction confirmation,
custody/privacy, backup/recovery and update/distribution remain separate
requirements in [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md).
