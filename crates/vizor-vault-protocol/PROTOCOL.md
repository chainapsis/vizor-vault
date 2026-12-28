# Vizor Vault Wire Protocol

Normative QR wire contract implemented by `crates/vizor-vault-protocol` and verified by `cargo test --locked -p vizor-vault-protocol` and `scripts/check-hash-domains.py`.

## Encoding and limits

- Each QR contains one binary [Protobuf Frame](src/frame.proto) in QR Byte Mode. Its payload carries shards of a [Protobuf message](src/protobuf/body.proto).
- The default request target is 800 bytes per QR. Response sizing uses 882 canonical bytes per primary QR. The hard frame payload cap is 1536 bytes.
- A signing round request body is at most 128 KiB. An ordinary response is at most 57,570 canonical bytes and 66 primary frames. The response budget rises to 131,072 bytes and 149 primary frames only when a verified member requires a Bonsai signature.
- Post-quantum account export enforces `ACCOUNT_QR_PQ_KEYS = 1`; decoder upper bound is `MAX_PQ_KEYS = 10`.
- Version 1 admits exactly three kinds. Account has kind 1, signing request has kind 4 and signing response has kind 5. Reject unknown versions and kinds.

### Canonical Protobuf and QR framing

Fields occur in numeric order with shortest varints. Unknown fields, duplicate singular fields, wrong wire types and trailing bytes fail closed. Frame fields 1 through 8 must each occur once, even for a zero start index or CRC. Body scalars use proto3 default omission. A response member carries one packed pool list, one packed action-index list and one signature per action in matching order. All three lists must have the same nonzero length.

Every frame repeats version, kind, unpadded message length, message CRC and source shard count K. The remaining fields identify the first shard index, carry consecutive equal-length shards and end with the frame CRC. Both CRCs use CRC-32/ISO-HDLC as little-endian fixed32. The message CRC covers the entire original Protobuf body before padding. The frame CRC covers the exact encoding of fields 1 through 7. These checks detect corruption. Authenticity and authorization depend on the independent binding and review checks below.

Split a body of L bytes into K shards of `2 * ceil(L / (2 * K))` bytes with zero padding at the end. Send systematic shards 0 through K−1 followed by parity shards K through 2K−1. A single original shard needs no parity. Each parity row r combines original rows c with Cauchy coefficients `inverse(r XOR c)` over GF(2¹⁶), using little-endian words and polynomial x¹⁶ + x¹² + x³ + x + 1. A frame cannot cross the boundary between original and parity rows.

A sender can change how many consecutive shards it packs into each QR while preserving K. For example, an account with eight shards can display two, four or eight primary frames. A receiver counts distinct shard indices toward K, ignores identical repeats, and rejects conflicting repeats or mismatched session metadata. Any K consistent distinct shards recover the original message. The receiver verifies zero padding, message CRC, message structure and semantic constraints before review.

Native adapters exchange the exact frame bytes. Renderers encode one byte segment per frame. The maximum input size is 1,568 bytes including the header. Cumulative admission charges two units per byte plus three per scan to preserve the measured resource budget. The exact canonical Protobuf body passes between the SDK, the QR shard encoder and the receiver. It is never compressed or wrapped in an opaque message.

## Message schemas

### Account

The Account message exports public viewing material for the selected account/network. The SDK validates the reconstructed account via [the typed decoder](src/protobuf/body.rs). The network and account commitment are required. The account index is always zero and therefore omitted.

| Key | Type | Meaning |
| --- | --- | --- |
| 21 | text | account name, at most 64 bytes; the Vault always sends it, an importer accepts its absence |

#### Quantum-safe keys

Vault exports one key at index zero. A decoder accepts up to ten keys. Fields 23 and 24 must appear together. Field 23 carries the scheme and repeated 40-byte keys. The profile and start index are zero and omitted. Field 24 carries the 64-byte binding signature. Its digest is SHA-256 over the concatenation of the ASCII bytes of `VizorVault/PQKeys/v1`, the 32-byte account commitment and the encoded `PqKeys` submessage, excluding field 23’s tag and length.

### Signing request

A request carries a 32-byte operation ID, network, 32-byte account commitment and up to 64 ordered transaction children. Each child has a zero-based ordinal, a unique 32-byte request ID, the exact PCZT and its 32-byte request digest. A single PCZT is at most 65,536 bytes. Their sum is at most 130,843 bytes. Both that limit and the encoded message limit apply independently.

The request header is 70 bytes. For a PCZT of n bytes at ordinal i, the child size is `s = 68 + 1 + varint_size(n) + n` plus two bytes when i is nonzero. Each child contributes `1 + varint_size(s) + s` bytes including its field tag and length.

#### Coin-funded version 7 members

Version 7 coin-funded (Quantum-Safe / Bonsai) members carry explicit input/output ownership claims verified by `vizor-vault-core` before review or signing.

#### Quantum-safe outputs (version 7)

Quantum-safe outputs are bound to verified account ownership or disclosed as external recipients within the bounded review, including multiple external outputs in one payment. A single payment's outputs are distinct from a batch of independent payment members in one signing request.

#### Linked TEX payment

Linked TEX rounds bind the transparent/shielded intermediate member and final TEX destination under a single signing-round approval.

### Signing response

The response echoes the operation ID, network and account commitment. It includes the round digest, the aggregate review hash, ordered per-member signatures and any approved scoped Sapling proof keys. Each signature has a fixed width determined by its pool. The encoded length includes the actual packed index widths and every nested length prefix. Response admission uses the exact projected bytes and primary frame count. A sender cannot select the larger response budget through a payload field.

#### Scoped Sapling proof-key responses

Sapling proof-generation keys are emitted only when an approved signing round requires Sapling proving (`crates/vizor-vault-protocol/src/sapling_proof_key.rs`).

### Refused message types

Retired, unknown or malformed message types and non-canonical encodings are refused before review.

## Hash definitions

The account commitment, request digest and round digest each use SHA-256 over the domain bytes in [hash_domains.rs](src/hash_domains.rs), including the single trailing NUL, followed by the canonical [Protobuf preimage](src/protobuf/body.proto). The same order, shortest-varint and scalar omission rules apply as for QR bodies.

| Binding | Domain constant | Preimage |
| --- | --- | --- |
| Account commitment | `ACCOUNT` | `AccountPreimage` with network, account index and canonical UFVK |
| Child request digest | `REQUEST` | `RequestPreimage` with request ID, network, account commitment and exact PCZT |
| Round digest | `INDEPENDENT_REQUEST` | `RoundPreimage` with operation ID, network, account commitment and each ordered `ChildPreimage` containing ordinal, request ID and request digest |

The seed fingerprint and display name do not affect the account commitment. Approval binds the aggregate review hash separately. `scripts/check-hash-domains.py` verifies the domain definitions.

## Admission, refusal, and response handling

### Pool policy

Vault enforces pool-flow policy before review and signing (`crates/vizor-vault-core/src/spend.rs`):

| Condition | Core error | Round error | Native status |
| --- | --- | --- | --- |
| External Sapling recipient | `SpendError::SaplingExternalRecipient` | `SigningRoundPrepareError::ExternalSaplingRecipient` | `ExternalSaplingRecipient` (`27`) |
| Orchard net inflow | `SpendError::OrchardInflow` | `SigningRoundPrepareError::OrchardInflow` | `OrchardInflow` (`28`) |
| New Sapling funding | `SpendError::SaplingNewFunds` | `SigningRoundPrepareError::SaplingNewFunds` | `SaplingNewFunds` (`29`) |

### Refused payments

A refusal separates another account's request from a request the wallet has to prepare again:

| Condition | Core error | Round error | Native status |
| --- | --- | --- | --- |
| Is for another account, or uses its funds or keys | `SpendError::AccountMismatch` | `SigningRoundPrepareError::Binding` | `BindingMismatch` (`3`) |
| Leaves out a recipient address, readable memo, transparent key path or spent note data | `SpendError::MissingData` | `SigningRoundPrepareError::InvalidTransaction` | `UnsupportedRequest` (`22`) |
| Commitment or transparent input checks fail | `SpendError::InvalidCommitment`, `SpendError::TransparentInput` | `SigningRoundPrepareError::InvalidTransaction` | `UnsupportedRequest` (`22`) |
| Breaks another transaction rule | Any other `SpendError` without its own status | `SigningRoundPrepareError::InvalidTransaction` | `InvalidInput` (`1`) |
