# Vizor Vault Wire Protocol

Normative QR wire contract implemented by `crates/vizor-vault-protocol` and verified by `cargo test --locked -p vizor-vault-protocol` and `scripts/check-hash-domains.py`.

## Encoding and limits

- Each QR contains one binary [Protobuf Frame](src/frame.proto) in QR Byte Mode. Its payload carries shards of a [Protobuf message](src/protobuf/body.proto).
- The default request target is 800 bytes per QR. The mobile response schedule targets 882 canonical bytes per primary QR. These targets exclude frame overhead and can differ from padded shard sizes. The hard frame payload cap is 1536 bytes.
- The signing request body limit is 128 KiB. The mobile response schedule admits 57,570 canonical bytes and up to 66 primary frames for ordinary responses. A locally verified PCZT requiring a Bonsai signature or an HWKS request raises those limits to 131,072 bytes and 149 primary frames. Repair slots are separate.
- Post-quantum account export enforces `ACCOUNT_QR_PQ_KEYS = 1`; decoder upper bound is `MAX_PQ_KEYS = 10`.
- Version 1 admits exactly three kinds. Account has kind 1, signing request has kind 4 and signing response has kind 5. Reject unknown versions and kinds.

### Canonical Protobuf and QR framing

Fields occur in numeric order with shortest varints. Unknown fields, duplicate singular fields, wrong wire types and trailing bytes fail closed. Frame fields 1 through 8 must each occur once, even for a zero start index or CRC. Body scalars use proto3 default omission. A PCZT response member carries one packed pool list, one packed action-index list and one signature per action in matching order. All three lists must have the same nonzero length.

Every frame repeats version, kind, unpadded message length, message CRC and source shard count K. The remaining fields identify the first shard index, carry consecutive equal-length shards and end with the frame CRC. Both CRCs use CRC-32/ISO-HDLC as little-endian fixed32. The message CRC covers the entire original Protobuf body before padding. The frame CRC covers the exact encoding of fields 1 through 7. These checks detect corruption. Authenticity and authorization depend on the independent binding and review checks below.

Split a body of L bytes into K shards of `2 * ceil(L / (2 * K))` bytes with zero padding at the end. Source indices run from 0 through K−1 and repair indices from K through 2K−1. A single primary frame needs no repair frame, even when it packs two shards. Each repair row r combines original rows c with Cauchy coefficients `inverse(r XOR c)` over GF(2¹⁶), using little-endian words and polynomial x¹⁶ + x¹² + x³ + x + 1. Pack one or two shards per frame, or four for accounts only. The packing must divide K, the first index must align to it and the frame must stay within one set of rows.

Repacking preserves K. Vault’s account display uses eight source shards in cycles of two, four or eight frames. The SDK’s `QrFrameEncoder::for_account` uses a single frame. Use `for_account_multipart` for larger bodies or multiple densities. The receiver counts distinct shard indices, ignores identical repeats for progress and rejects conflicting repeats or mismatched metadata. Any K consistent distinct shards recover the original message. Transport checks padding, CRC and message structure. Transaction validation belongs to the signer.

Native adapters exchange the exact frame bytes. Renderers encode one byte segment per frame. The maximum input size is 1,568 bytes including the header. Cumulative admission charges two units per byte plus three per scan to preserve the measured resource budget. The exact canonical Protobuf body passes between the SDK, the QR shard encoder and the receiver. It is never compressed or wrapped in an opaque message.

## Message schemas

### Account

An Account body (up to 2,048 bytes) carries private viewing information for one network. The [typed decoder](src/protobuf/body.rs) reads the network, 32-byte seed fingerprint and UFVK, checks account index zero and recomputes the account commitment. The UFVK must be nonempty ASCII of at most 1,024 bytes. `SigningAccountContext::from_account_export` in core performs the account and key parsing. Account index zero is omitted on the wire.

| Key | Type | Meaning |
| --- | --- | --- |
| 21 | text | account name, at most 64 UTF-8 bytes. Vault sends it on both export paths. The protocol decoder also accepts its absence. |

#### Quantum-safe keys

The optional post-quantum export includes one key at index zero. Fields 23 and 24 must appear together. Field 23 carries Bonsai scheme 1 and one to ten 40-byte keys. The profile and start index are zero and omitted. Field 24 carries a compact 64-byte signature. Its digest is SHA-256 over the ASCII bytes of `vizor-vault/account-pq-keys/v1\0`, the 32-byte account commitment and the encoded `PqKeys` submessage, excluding field 23’s tag and length.

The protocol decoder attaches the signature without authenticating it. Before deriving a receive address, call `SigningAccountContext::verified_quantum_safe_key` in `vizor-vault-core`. It accepts a single key when present and verifies the low-S ECDSA signature with the account’s external transparent child 0/0.

Vault always includes AccountExport field 25 (`shielded_pq_keys`) in both export modes, independently of fields 23 and 24. The codec accepts its absence, but Vault requires a verified binding for HWKS review and switched receive addresses. Its 140-byte submessage contains scheme 1, a 36-byte Bonsai Lite public key, a 32-byte trapdoor secret and a compact 64-byte low-S ECDSA signature from transparent child 0/0. Hash the concatenation of `vizor-vault/account-shielded-pq-keys/v1\0` (including the final NUL), the account commitment, the seed fingerprint, bytes 01 00 (scheme and regular profile), the public key and the trapdoor secret with SHA-256. Treat the secret as private viewing data. Core verifies the binding before using the switched FVK for address checks. Neither extension enters AccountPreimage.

### Signing request

A request carries a 32-byte operation ID, network, 32-byte account commitment and one to 64 ordered transaction children. Each child has a consecutive zero-based ordinal, a unique 32-byte request ID, the exact body (field 3), a unique 32-byte request digest and a format (field 5). All children must have the same format. The request digest commits to the body and format.

| Format | Body | Response member |
| --- | --- | --- |
| 0 (omitted) | PCZT | Packed pools and action indices with signatures (fields 1–3) |
| 1 | ASCII `HWKS` + hex `10 01`, v16 NU9 Key Switch | Hinoki device authorization proof (field 5) |
| 2 | ASCII `HWKS` + hex `10 03`, v16 NU9 shielded payment including hybrid delivery | 8,954-byte Bonsai Lite signature (field 4) |

Vault reviews one HWKS child per round, at most 16,384 bytes. It requires the wallet's expected sighash and reconstructs the effects before approval. Key Switch can upgrade the account alone or pay and upgrade. A shielded payment must have a single recipient, no spent or created coins, and authorization for the full input range. Neither HWKS format carries network or chain tip. The round and selected account supply the network.

A single PCZT is at most 65,536 bytes. Their sum is at most 130,843 bytes. Both that limit and the encoded message limit apply independently. Transaction shape can impose tighter limits.

For PCZT, the request header is 70 bytes. For a PCZT of n bytes at ordinal i, the child size is `s = 68 + 1 + varint_size(n) + n` plus two bytes when i is nonzero. Each child contributes `1 + varint_size(s) + s` bytes including its field tag and length.

#### Coin-funded version 7 members

For version 7 coin-funded members, core checks input origins and commitments and records claimed own post-quantum keys for review. After approval and seed unlock, Vault derives and checks every claimed input and own-output key before signing any member. An ownership mismatch at this stage maps to `PqTransparentNotOwned` (33).

#### Quantum-safe outputs (version 7)

Review distinguishes outputs claimed for the selected account from external recipients, including multiple external outputs in one payment. A single payment’s outputs are distinct from a batch of independent payment members in one signing request.

#### Linked TEX payment

For a linked TEX payment, Vault verifies the intermediate output and its spend, then presents both members, the final destination and total fee under one approval.

### Signing response

The response echoes the operation ID, network and account commitment. It includes the round digest, aggregate review hash and ordered members. PCZT signature width depends on the pool. Only PCZT responses may include scoped Sapling proof keys. An HWKS member contains exactly one authorization matching the request format, without action lists. A Key Switch proof must be nonempty and fit the response budget.

Use `SigningRoundResponse::decode_for_request(bytes, request, has_bonsai)` with the retained request and the locally verified PCZT Bonsai requirement. This checks format and request metadata and selects the larger budget automatically for HWKS. `decode` and `decode_for_pending` accept only PCZT responses. The wallet must still verify the review binding and each authorization against the complete transaction.

#### Scoped Sapling proof-key responses

A response must carry one or two [scoped proof-generation keys](src/sapling_proof_key.rs) in strictly increasing scope order exactly when a Sapling signature is present. Use `encode_sensitive` for these responses. The recipient must verify each key against the scoped viewing key and original request. Structural decoding alone does not establish that relationship.

### Refused message types

Retired, unknown or malformed message types and non-canonical encodings are refused before review.

## Hash definitions

The account commitment, request digest and round digest each use SHA-256 over the domain bytes in [hash_domains.rs](src/hash_domains.rs), including the single trailing NUL, followed by the canonical [Protobuf preimage](src/protobuf/body.proto). The same order, shortest-varint and scalar omission rules apply as for QR bodies.

| Binding | Domain constant | Preimage |
| --- | --- | --- |
| Account commitment | `ACCOUNT` | `AccountPreimage` with network, account index and canonical UFVK |
| Child request digest | `REQUEST` | `RequestPreimage` with request ID, network, account commitment, exact body and format (zero omitted) |
| Round digest | `INDEPENDENT_REQUEST` | `RoundPreimage` with operation ID, network, account commitment and each ordered `ChildPreimage` containing ordinal, request ID and request digest |

The seed fingerprint and display name do not affect the account commitment. Approval binds the aggregate review hash separately. `scripts/check-hash-domains.py` verifies the domain definitions.

## Admission, refusal, and response handling

### Pool policy

Vault applies the Orchard balance check in `crates/vizor-vault-core/src/spend.rs` and the Sapling bundle checks in `crates/vizor-vault-core/src/spend/sapling.rs` before review. It revalidates members at signing. The table gives preparation statuses.

| Condition | Core error | Round error | Native status |
| --- | --- | --- | --- |
| Valued external Sapling recipient | `SpendError::SaplingExternalRecipient` | `SigningRoundPrepareError::ExternalSaplingRecipient` | `ExternalSaplingRecipient` (`27`) |
| Orchard net inflow | `SpendError::OrchardInflow` | `SigningRoundPrepareError::OrchardInflow` | `OrchardInflow` (`28`) |
| Nonempty Sapling bundle without a positive input or with outputs exceeding inputs | `SpendError::SaplingNewFunds` | `SigningRoundPrepareError::SaplingNewFunds` | `SaplingNewFunds` (`29`) |

### Refused payments

These preparation mappings apply to the listed payment errors. A zero-value external Sapling output maps to `InvalidCommitment` when the recipient scope check fails. A memo that is present but cannot be reviewed has its own status.

| Condition | Core error | Round error | Native status |
| --- | --- | --- | --- |
| Account, seed or review binding mismatch | `SpendError::AccountMismatch`, `SpendError::SeedMismatch`, `SpendError::ReviewBinding` | `SigningRoundPrepareError::Binding` | `BindingMismatch` (`3`) |
| Missing recipient address, required memo data, transparent key path or spent note data | `SpendError::MissingData` | `SigningRoundPrepareError::InvalidTransaction` | `UnsupportedRequest` (`22`) |
| Unreviewable memo | `SpendError::UnreviewableMemo` | `SigningRoundPrepareError::InvalidTransaction` | `UnreviewableMemo` (`35`) |
| Commitment or transparent input checks fail | `SpendError::InvalidCommitment`, `SpendError::TransparentInput` | `SigningRoundPrepareError::InvalidTransaction` | `UnsupportedRequest` (`22`) |
| Breaks another transaction rule | Any other `SpendError` without its own status | `SigningRoundPrepareError::InvalidTransaction` | `InvalidInput` (`1`) |
