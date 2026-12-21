# Vizor Vault Wire Protocol

Normative QR wire contract implemented by `crates/vault-protocol` and verified by `cargo test --locked -p vault-protocol` and `scripts/check-hash-domains.py`.

## Encoding and limits

- Messages use deterministic CBOR maps wrapped in typed UR frames (`vv-account`, `vv-round-request`, `vv-round-response`).
- Fragment data defaults to 800 bytes in the SDK; the protocol limit is 1536 bytes.
- A signing round request body is at most 128 KiB. An ordinary response is at most 57,570 canonical bytes and 96 primary frames. The response budget rises to 131,072 bytes and 219 primary frames only when a verified member requires a Bonsai signature.
- Post-quantum account export enforces `ACCOUNT_QR_PQ_KEYS = 1`; decoder upper bound is `MAX_PQ_KEYS = 10`.
- Unknown `vv-*` message families fail closed with no numeric wire-version fallback.

## Message schemas

### `vv-account`

Deterministic CBOR map exporting public viewing material for the selected account/network. Exact field codecs live in `crates/vault-protocol/src/map_codec.rs`.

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

Quantum-safe outputs are bound to verified account ownership or disclosed as external recipients within the bounded review, including multiple external payments.

#### Linked TEX payment

Linked TEX rounds bind the transparent/shielded intermediate member and final TEX destination under a single signing-round approval.

### `vv-round-response`

Signed round response carrying per-member signatures, request binding hash, and any approved scoped Sapling proof keys.

#### Scoped Sapling proof-key responses

Sapling proof-generation keys are emitted only when an approved signing round requires Sapling proving (`crates/vault-protocol/src/sapling_proof_key.rs`).

### Refused message types

Retired, unknown, or malformed `vv-*` types and non-canonical CBOR encodings are refused before review.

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
