# Voting delegation context

Status: bounded context, closed transaction verification and homogeneous voting
rounds use the existing native signing owner. The typed round review is schema
2 with a closed payment/voting purpose union; member payloads use `SRVW` version
2 with an explicit purpose byte. A codec or custody-free verification result
alone grants no approval authority or payment-fee exception. Product admission
and physical acceptance require their separately completed boundaries.

## Shared context

`seal_core::governance::GovernanceContext` is the single Rust codec for the
global proprietary key `vizor-vault:governance`. Its canonical CBOR value is
limited to 1,024 bytes and has exactly seven elements:

```text
[1, round_id, round_name, snapshot_height, real_notes, padding, van_blinding]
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
wrong types/lengths, indefinite and nonminimal encodings, unknown versions and
trailing bytes, and requires equality with canonical re-encoding. Encode
validates public fields as well. Witness objects deliberately have no Debug
implementation that would expose openings.

The codec operates on the context value, not a previously parsed PCZT map.
The existing bounded raw-PCZT structural pass recognizes reserved
`vizor-vault:` keys before map deserialization loses duplicate-key identity.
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
continues to reject governance-marked requests; the context-free nominal SDK
transaction remains underfee under the unchanged payment policy.

## Deterministic local calculations

`derive_bindings` reconstructs V3 real notes through the pinned Orchard APIs
using the supplied viewing FVK, declared scope/diversifier/value and openings.
It calculates each commitment/nullifier, then the original zero-valued padding
slots. The private adapter hashes the absolute little-endian slot index under
`shielded-vote/padding-v1` and multiplies that point by the external IVK. These
are synthetic points, not ordinary diversified addresses. Orchard's public
raw IVK format (`dk || ivk`) supplies the already-derived external IVK; the
adapter does not duplicate CommitIvk or seed PRFs. Orchard also supplies psi,
V3 rcm and nk. Padding commitments retain the exact compressed-point bit order,
64 zero value bits and 255-bit rho/psi fields of the pinned producer.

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
in `crates/seal-core/src/governance/VOTING-CIRCUITS-LICENSE-MIT`.

Seed-derived components and real notes use `zakura-orchard 2.0.0`, registry
archive SHA-256
`5eab764ffab91190fc0e90fb6f5973819b0ed66c577684e2d60d92295ddad93c`:
`src/keys.rs:648-653` (raw IVK), `src/note.rs:145-147,203-231` (psi/V3 rcm),
`src/note/commitment.rs:61-80` (commitment bit ordering) and
`src/note/nullifier.rs:72-80` (nullifier). Exact `2.0.0` primitive imports and
Orchard's `unstable-voting-circuits` visibility feature keep defaults disabled.
The signer excludes the full voting SDK/circuit facade, proving and chain work.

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
