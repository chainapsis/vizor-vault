# Voting delegation context

Status: shared bounded codec and deterministic calculations only. These APIs
do not admit a voting PCZT, waive payment fees or enable an app signing route.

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
The purpose-aware validator and typed review must bind exact context bytes to
the retained request before production voting admission can be enabled.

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
1/5/6/10-note shapes cover 12 bundles, 44 real notes and 16 padding notes. Seeds,
hotkey spending secrets, signatures and PCZT files are not needed by this
calculation test and are omitted from the projections.
