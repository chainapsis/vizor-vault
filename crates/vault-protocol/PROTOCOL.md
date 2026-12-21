# Vizor Vault Wire Protocol

Normative QR wire contract implemented by `crates/vault-protocol` and verified by `cargo test --locked -p vault-protocol` and `scripts/check-hash-domains.py`.

## Encoding and limits

- Each QR contains one binary [Protobuf Frame](src/frame.proto) in QR Byte Mode. Its payload carries shards of a [Protobuf message](src/protobuf/body.proto).
- The default request target is 800 bytes per QR. Response sizing uses 882 canonical bytes per primary QR. The hard frame payload cap is 1536 bytes.
- A signing round request body is at most 128 KiB. An ordinary response is at most 57,570 canonical bytes and 66 primary frames. The response budget rises to 131,072 bytes and 149 primary frames only when a verified member requires a Bonsai signature.
- Post-quantum account export enforces `ACCOUNT_QR_PQ_KEYS = 1`; decoder upper bound is `MAX_PQ_KEYS = 10`.
- Version 1 admits exactly three kinds. The SDK labels `vv-account`, `vv-round-request` and `vv-round-response` correspond to numeric kinds 1, 4 and 5. Reject unknown versions and kinds.

### Canonical Protobuf and QR framing

Fields occur in numeric order with shortest varints. Unknown fields, duplicate singular fields, wrong wire types and trailing bytes fail closed. Frame fields 1 through 8 must each occur once, even for a zero start index or CRC. Body scalars use proto3 default omission. A response member carries one packed pool list, one packed action-index list and one signature per action in matching order. All three lists must have the same nonzero length.

Every frame repeats version, kind, unpadded message length, message CRC and source shard count K. The remaining fields identify the first shard index, carry consecutive equal-length shards and end with the frame CRC. Both CRCs use CRC-32/ISO-HDLC as little-endian fixed32. The message CRC covers the entire original Protobuf body before padding. The frame CRC covers the exact encoding of fields 1 through 7. These checks detect corruption. Authenticity and authorization depend on the independent binding and review checks below.

Split a body of L bytes into K shards of `2 * ceil(L / (2 * K))` bytes with zero padding at the end. Send systematic shards 0 through K−1 followed by parity shards K through 2K−1. A single original shard needs no parity. Each parity row r combines original rows c with Cauchy coefficients `inverse(r XOR c)` over GF(2¹⁶), using little-endian words and polynomial x¹⁶ + x¹² + x³ + x + 1. A frame cannot cross the boundary between original and parity rows.

A sender can change how many consecutive shards it packs into each QR while preserving K. For example, an account with eight shards can display two, four or eight primary frames. A receiver counts distinct shard indices toward K, ignores identical repeats, and rejects conflicting repeats or mismatched session metadata. Any K consistent distinct shards recover the original message. The receiver verifies zero padding, message CRC, message structure and semantic constraints before review.

The native text bridge represents binary frames as `VQ:` followed by hexadecimal bytes. QR renderers remove this representation and encode the original bytes in one byte segment. The SDK still uses deterministic CBOR for local APIs, stored objects and existing hash inputs. The QR codec translates each structured field and never transmits a CBOR envelope.

## Message schemas

### `vv-account`

The Account message exports public viewing material for the selected account/network. The SDK validates the reconstructed account via `src/map_codec.rs`.

| Key | Type | Meaning |
| --- | --- | --- |
| 21 | text | account name, at most 64 bytes; the Vault always sends it, an importer accepts its absence |

#### Quantum-safe keys

Account export includes only index 0 (single-key restriction); decoder accepts up to the protocol upper bound for forward-bounded parsing.

### `vv-round-request`

Signing round request carrying bounded PCZT member payloads, network, account binding, and optional linked-member metadata. Exact field keys and byte budgets are enforced in `crates/vault-protocol/src/signing_round.rs` and `crates/vault-protocol/src/resource_policy.rs`.

#### Coin-funded version 7 members

Version 7 coin-funded (Quantum-Safe / Bonsai) members carry explicit input/output ownership claims verified by `vault-core` before review or signing.

#### Quantum-safe outputs (version 7)

Quantum-safe outputs are bound to verified account ownership or disclosed as external recipients (at most one external recipient per Quantum-Safe payment).

#### Linked TEX payment

Linked TEX rounds bind the transparent/shielded intermediate member and final TEX destination under a single signing-round approval.

### `vv-round-response`

Signed round response carrying per-member signatures, request binding hash, and any approved scoped Sapling proof keys.

#### Scoped Sapling proof-key responses

Sapling proof-generation keys are emitted only when an approved signing round requires Sapling proving (`crates/vault-protocol/src/sapling_proof_key.rs`).

### Refused message types

Retired, unknown or malformed message types and non-canonical encodings are refused before review.

## Hash definitions

Every semantic binding hash uses a distinct domain separation tag checked by `scripts/check-hash-domains.py` (`crates/vault-protocol/src/hash_domains.rs`).

## Admission, refusal, and response handling

### Pool policy

Vault enforces pool-flow policy before review and signing (`crates/vault-core/src/spend.rs`):

| Condition | Core error | Round error | Native status |
| --- | --- | --- | --- |
| External Sapling recipient | `SpendError::ExternalSaplingRecipient` | `SigningRoundPrepareError::ExternalSaplingRecipient` | `ExternalSaplingRecipient` (`27`) |
| Orchard net inflow | `SpendError::OrchardInflow` | `SigningRoundPrepareError::OrchardInflow` | `OrchardInflow` (`28`) |
| New Sapling funding | `SpendError::SaplingNewFunds` | `SigningRoundPrepareError::SaplingNewFunds` | `SaplingNewFunds` (`29`) |
