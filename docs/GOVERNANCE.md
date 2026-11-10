# Voting delegation context

Status: bounded context, closed transaction verification and homogeneous voting
rounds use the existing native signing owner. The typed round review is schema
2 with a closed payment/voting purpose union; member payloads use `SRVW` version
2 with an explicit purpose byte. A codec or custody-free verification result
alone grants no approval authority or payment-fee exception. Product admission
and physical acceptance require their separately completed boundaries.

## Shared context

`vault_core::governance::GovernanceContext` is the single Rust codec for the
global proprietary key `vv:governance`. Its canonical CBOR value is
limited to 1,024 bytes and has exactly six elements:

```text
[round_id, round_name, snapshot_height, real_notes, padding, van_blinding]
real_note = [scope, diversifier, value_zat, rho, rseed]
padding_note = [rho, rseed]
```

The round ID and VAN blinding are canonical 32-byte Pallas base elements.
The title contains 1–384 UTF-8 bytes. NUL, line breaks and directional controls
are rejected; the original string is neither normalized nor truncated. Snapshot
height is a uint32. There are 1–5 real V3 notes with scope 0 (external) or 1
(internal), an 11-byte diversifier, a positive value and a canonical rho with
rho-scoped valid rseed. Individual values and their checked sum cannot exceed
21 million ZEC. Padding has exactly `5 - real_notes.len()` original persisted
rho/rseed pairs, assigning absolute slots from the real-note count through 4.
There is no caller-selected slot field and no slot-zero padding.

Decode checks input length and collection counts before allocation, rejects
wrong types/lengths, indefinite and nonminimal encodings, trailing bytes, and requires equality with canonical re-encoding. Encode
validates public fields as well. Witness objects deliberately have no Debug
implementation that would expose openings.

The codec operates on the context value, not a previously parsed PCZT map.
The existing bounded raw-PCZT structural pass recognizes reserved
`vv:` keys before map deserialization loses duplicate-key identity.
It rejects duplicate reserved keys, wrong-map placement, unknown reserved keys
and malformed context values in both supported PCZT encodings. Unrelated
bounded metadata retains its existing interpretation. The structural result
classifies the purpose only; it does not establish ownership or permission to
sign. Existing payment-only admission rejects a recognized governance context.
The shared ordered-round path dispatches by verified purpose and binds the exact
context bytes to the retained request and typed review. Mixed purposes and
voting dependency edges are rejected.

## Closed transaction predicate

`validate_delegation` accepts only the evidenced governance action: V6 on the
snapshot's NU6.3 branch, one Ironwood V3 action, nominal owned input of one
zatoshi, zero-valued hotkey output and positive bundle balance of one. Lock time
and expiry are zero; modification, other pools, preauthorization, dummy signing
keys and extra actions are rejected. The request digest, selected network,
account-zero commitment, seed fingerprint and exact hardened account path must
match. The input uses the account's external address at index zero.

Local witness reconstruction constrains rho, nullifier, randomized verification
key, value commitment and output commitment. The complete 43-byte output
receiver must match its canonical Orchard-only unified address; matching only
a point's x-coordinate is insufficient. Exposed memo plaintext must match the
exact declared title and raw bundle amount. Encrypted memo bytes do not
authenticate the host-provided election title.

The frozen review records raw amount, per-bundle quantized delegated amount,
snapshot, full hotkey receiver, exact context digest, request/effect/sighash and
review bindings. Its canonical encoding is measured against the caller's review
budget before reserving a buffer. Titles and changes of snapshot height within
the same branch can leave the Zcash sighash and effect unchanged; the exact
request digest and review hash change. Those metadata checks are distinct from
signature verification and from the chain-eligibility limits below.

The predicate has no approval or signing method. Existing payment validation
continues to reject governance-marked requests. Its common single/member
validator also reserves the context-free delegation effect envelope: V6,
zero expiry, no transparent or Orchard effects, and exactly one verified
Ironwood action with a one-zatoshi owned input and a zero-valued output.
Removing or re-encoding display metadata cannot bypass that predicate. It is
not a fee floor: ordinary low-fee and zero-expiry payments remain supported.
The independent ordinary-batch validator already excludes the one-action shape.

Zero-valued shielded outputs with known non-empty memo plaintext must have a
complete recipient/memo review or be rejected. Removing the user address from
a foreign output with such a memo causes rejection, rather than silently
omitting the known content. Empty text and empty-memo padding keep their
existing behavior. The validator does not infer a memo from ciphertext.
Encrypted-only zero outputs retain the explicit opaque-output count: the
checked-in producer signer corpus contains such padding (for example
`fixtures/producer-contract/preparation-fanout-0/signer.pczt` and
`fixtures/native-producer-roundtrip/testnet-ordinary/compact.pczt`). The count
is not a claim that the output's memo is empty or that the ciphertext is
trusted. Known non-empty plaintext cannot be downgraded to that count by removing
address metadata.

## Deterministic local calculations

`derive_bindings` reconstructs V3 real notes through the pinned Orchard APIs
using the supplied viewing FVK, declared scope/diversifier/value and openings.
It calculates each commitment/nullifier, then the original zero-valued padding
slots. The private adapter hashes the absolute little-endian slot index under
`shielded-vote/padding-v1` and multiplies that point by the external IVK. These
are synthetic points, not ordinary diversified addresses. Orchard's public
raw IVK format (`dk || ivk`) supplies the already-derived external IVK; the
adapter does not reimplement CommitIvk or wallet seed/key derivation. It reads
nk from the validated public raw FVK encoding, uses public `zcash_spec` PSI
expansion, and represents the exact V3 note-randomness BLAKE2 preimage locally. Padding commitments retain the exact compressed-point bit order,
64 zero value bits and 255-bit rho/psi fields of the pinned producer.


The Common4 adapter reuses existing Pallas/hash-to-curve, Blake2, Sinsemilla and
Poseidon implementations; it is not another signing or proof engine. Standard
address diversification uses `z.cash:Orchard-gd` with the identity replacement
specified by Orchard. This is distinct from the synthetic padding domain.
Canonical address/FVK/Rho decoding remains strict; only wide PRF outputs use
uniform field reduction. V3 rcm is BLAKE2b-512 personalized with
`Zcash_ExpandSeed` over `rseed || 0x0b || compressed_gd || compressed_pkd ||
value_u64_le || rho || psi`, then uniform Scalar reduction. The value is zero
for padding. No ordinary Address/Note constructor substitutes for its synthetic
base point.

The mapping provenance is published `zakura-orchard 4.0.0`, archive SHA256
`ded68d0841754e5cd9c6a976e3c1bf64275fbfa4cfca0e5b4ee5ee44d5bb7e74`:
`src/backend/halo2/spec.rs:174-189,219-227` (uniform maps/diversification),
`src/keys.rs:431-448` (FVK), and `src/note.rs:128-132,163-213`
(PSI/[ZIP 2005](https://zips.z.cash/zip-2005) V3 randomness).
The note source SHA256 is
`14c36691d06e67fbd7f29bfeb43c27fb69dca80502b9298f18313e43fa5347d7`.
Public PSI ownership is `zcash_spec 0.2.1`, with its exact registry checksum in
Cargo.lock. These narrow protocol mappings are local adapter responsibility.

`vault-test-host` can compare intermediate point/PSI/rcm outputs with the
published composition witness APIs using deterministic public component
vectors. Composition remains host-only. Its owner call path shares the
arithmetic implementation; it is not an independent primitive implementation.
The separate frozen producer bindings and original reference signatures cover
the final relation. Never regenerate those expected results to fit a port.
Independently selected production core/mobile graphs must remain free of
prover/circuit features and proof/gadget packages.

Per bundle, `ballots = raw_value_zat / 12_500_000`, rounded down; at least one
ballot is required. Delegated value is the checked product of that count and
12,500,000. Rounding separate bundles together can create authority and is not
this calculation. The fresh delegation hashes are:

```text
VAN_core = Poseidon6(0, gd_x, pkd_x, ballots, round_id, 2^51 - 1)
VAN = Poseidon2(VAN_core, van_blinding)
rho = Poseidon7(cmx[0], cmx[1], cmx[2], cmx[3], cmx[4], VAN, round_id)
```

Field, nonidentity-point, undefined commitment/nullifier and arithmetic failures
return typed errors. No new randomness or replacement padding is generated.
The full hotkey address, synthetic action shape, account/network/path, required
signature set, PCZT commitments and duplicates across accepted rounds still
require the closed transaction validator. A successful helper call is not a
validated signing request.

These calculations establish local opening/account/arithmetic consistency.
They do not prove chain membership, snapshot unspentness, live eligibility, an
authenticated snapshot root or an authenticated election name. The title and
snapshot metadata are request-bound only after the transaction validator binds
them; they are not added to the Zcash sighash by this codec.

## Round approval and private data

A voting operation pins the round ID, original title, snapshot, full hotkey
receiver, selected network and account across accepted rounds. It rejects
repeated local commitments/nullifiers and synthetic spends, and charges the
existing member, fact, review and prefix byte budgets before retained growth.
Raw and per-bundle quantized values are summed separately. The voting review
has no payment fee or fictional movement of the nominal one-zatoshi action.

After approval, the existing native owner consumes one exact lease, reads
fresh protected material, checks its complete viewing identity and revalidates
every immutable original before any signature. The original positional
signature mapping is retained; failure publishes no partial response. No seed
or signing key is kept through review, and no new signer or transport is added.

Real-note/padding openings, blinding and context bytes are private wallet data,
not spending-key material. Owned context fields, partial decoder owners,
bounded-parser scratch and protocol request buffers clear on success, failure
and drop. Encoding and digest scratch use scoped clearing buffers. The explicit
`SigningRequest::into_pczt` operation transfers byte ownership to its caller,
which must provide the appropriate lifetime and cleanup. Clones have separate
owned buffers and cleanup. The normal signer graph uses the already locked
zeroization crate without enabling native custody in Companion.

Pinned upstream PCZT, role and SDK objects may allocate or clone private fields
without a complete zeroization API. Dropping those objects or guarding their
outer serialization does not prove overwrite of nested or earlier allocations.
This residual native-memory privacy limitation remains; no complete heap/stack
or compromised-OS deletion guarantee is made. Openings and raw context never
enter the typed Dart review, production logs, diagnostics or a new persistent
record.

## Source and license provenance

The private adapter follows crates.io `voting-circuits 0.12.2`:

- `src/delegation/builder.rs:246-413`: padding commitment, nullifier and persisted
  opening construction; `PADDING_PERSONALIZATION` at lines 48–53.
- `src/delegation/circuit.rs:122-136`: V3 rcm selection; lines 205–253: VAN/rho.
- `src/gadgets/van_integrity.rs:61-80`: fresh full-authority VAN preimage.

Registry archive SHA-256:
`4fd0c565243e5bb9210041da82a2747596aa97f16b2b13626c99eda710e7bc23`.
The upstream is MIT OR Apache-2.0; this adaptation uses its MIT grant reproduced
in `crates/vault-core/src/governance/VOTING-CIRCUITS-LICENSE-MIT`.

The frozen producer vectors originally used `zakura-orchard 2.0.0`, registry
archive SHA-256
`5eab764ffab91190fc0e90fb6f5973819b0ed66c577684e2d60d92295ddad93c`:
`src/keys.rs:648-653` (raw IVK), `src/note.rs:145-147,203-231` (psi/V3 rcm),
`src/note/commitment.rs:61-80` (commitment bit ordering) and
`src/note/nullifier.rs:72-80` (nullifier). Those are historical vector sources,
not the current production imports or features. The current adapter and real
notes use the pinned Common4 packages and public mappings documented above;
Orchard uses `backend-halo2` and `zip32-addresses` with defaults disabled.
`unstable-voting-circuits` is not enabled. The signer still excludes the full
voting SDK/circuit facade, proving and chain work.

The checked-in differential vectors are reduced projections of genuine SDK
producer manifests at Companion commit
`3b01596e0907846c4e014fbc51bd10c455da6cbf`, source
`rust/src/wallet/voting/governance_fixtures.rs`, SHA-256
`4d8217058e4a1a29c62c9d463479b387b11cc5a2653992b0a6cdbddfdee930db`.
The original 52-file padding-complete index SHA-256 is
`d7c911cb8cb95b5f7832288261b78a6044d4b614841f49f32c4ecb719acf25f7`.
Every reduced fixture retains its source manifest hash. Mainnet and Testnet
1/5/6/10-note shapes cover 12 bundles, 44 real notes and 16 padding notes. The
closed-predicate tests additionally retain the original account pairing, PCZT
and reference signature files, and each projection includes its explicitly
public synthetic seed and expected randomized key/sighash. They contain no real
funds or user data. Hotkey spending secrets are omitted. Decorating the original
PCZT with the shared context preserves all twelve original reference signatures.
