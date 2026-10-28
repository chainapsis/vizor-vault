# Integrating a wallet with Vault

Use the shared Rust types and canonical codecs, not account feature negotiation.
Account QR codes contain identity/viewing data and **no capability field**.
The online wallet chooses its features; Vault decides whether each request is
supported and locally enabled. A successful decode alone never authorizes signing.

## Requests and bindings

`ur:bytes` transports canonical, definite CBOR at `PROTOCOL_VERSION`. Use the
matching codec; unknown versions, kinds, shapes and trailing bytes are rejected.

| Request type | Native signing route |
| --- | --- |
| `signing_round::SigningRoundRequest` | Preferred ordered payment/migration/TEX and voting-delegation rounds. Kind 2, **11 fields**, its own `decode`/reassembler; not `Message::decode`. |
| `Message::SigningRequest` | Standalone payment review. Kind 2, **7 fields**; PCZT validation uses the selected native profile. |
| `Message::TransparentOperationRequest` | Kind 15; one or two transactions, exact paired context and an explicit dependency edge for two transactions. |
| `Message::LinkedTexRequest`, `Message::IndependentBatchRequest` | Kinds 7 and 4; explicit corresponding native profile, not arbitrary transaction bundles. |

Protocol/core types do not all expose mobile routes: for example,
`IndependentSpendBundleRequest` has no current mobile intake. Follow the selected
native API, rather than trying another codec after rejection.

`AccountExport` is `[1,1,network,index,fingerprint32,ufvk,account_id32]`;
`AccountPairingEnvelopeV1` is `[1,9,account_export_bytes]`. The account ID hashes
network/index/canonical UFVK. The operation context hashes the exact pairing;
the separate `TexAccountExtension` hashes network/index/account/public key.
Neither hash contains feature words. Removed capability-bearing shapes are not
decoded. If a current pairing is unavailable, offer same-account reconnect while
preserving its UUID, history and funds; do not delete or reimport the account.
Pair account zero with the canonical Orchard-plus-P2PKH UFVK from kind 9.

## Metadata

- **Ordered operations:** construct `logical_manifest::LogicalSigningManifest`
  and `SigningRoundRequest::{first,later}`. Child identities/order, the complete
  first-round manifest and each later accepted-prefix digest are exact bindings,
  not host assertions of ownership or approval.
- **One-time inputs:** the sole entry in an Ironwood **spend** proprietary map is
  `vizor:one_time_ivk` with exactly 10 bytes: `[1, purpose, index_le64]`.
  Purpose `0` is Refund, `1` is Receive; index is the full unsigned 64-bit value.
  No global/output/transparent/Orchard placement, alternate key, duplicate or
  extra entry is permitted. Vault rederives the FVK from the selected account
  using pinned `zakura-one-time-ivk` rc4 and verifies recipient/nullifier/change.
  Local Experimental OFF refuses these requests even from an existing pairing.
- **Voting:** the global proprietary key `vizor-vault:governance` uses
  `vault_core::governance::GovernanceContext::{encode,decode}`: canonical CBOR
  `[1,round_id32,round_name,snapshot_height,real_notes,padding,van_blinding32]`.
  Real notes are `[scope,diversifier11,value_zat,rho32,rseed32]`; padding notes
  are `[rho32,rseed32]`. Use `RealNoteOpening`/`PaddingOpening`; slots total five and
  encoded context is at most 1024 bytes. Snapshot branch, note openings and
  delegation effects are validated. One-time-note voting is unsupported.

See the exact [OT decoder](../vault-core/src/one_time_spend.rs),
[governance types](../vault-core/src/governance.rs) and
[PCZT policy](../vault-core/src/spend_v2.rs). Unknown/misplaced reserved metadata
does not enable a feature. Account/network/receiver, amounts/fees/change, consensus
branch, supported pools, original PCZT/digests and resource bounds remain checked.
Current transaction policy supports NU6.3/NU7 and rejects Sapling spends/outputs,
including dummy entries; a wire pool identifier does not grant pool support.

## Refusal and response

Protocol errors include `UnsupportedVersion`, `UnsupportedMessageKind` and
`CborShape`. The local C/JNI API uses `vault_mobile::VaultNativeStatus`:

| Code | Meaning |
| --- | --- |
| 1 `InvalidInput` | Malformed/unsupported standalone input or metadata. |
| 3 `BindingMismatch` | Invalid binding; also the round intake's generic malformed/unsupported-format rejection. |
| 11 `NetworkMismatch` | Request does not match the selected network. |
| 13 `ResourceLimit` | Bounded parsing, actions or transport limit exceeded. |
| 19 `UnsupportedSapling` | Unsupported Sapling spend/output. |
| 20 `ConsensusBranchExpiry` | NU7 transaction expires before activation. |
| 21 `OneTimeAddressVerificationDisabled` | Local one-time verification is OFF. |

There is no separate numeric `UnsupportedFormat` status. Preserve the actual
entry-point result; `Pending` (4) is progress/busy, not signing success. These
codes are **local API results, not error QR messages**.

Unsupported/disabled requests are refused before review/authentication with zero
signatures. A refused request produces **no signed response or response QR**;
never encode an empty success or status as a signing response. A retained earlier
response, if redisplayed, remains bound only to its original accepted request.
Only successful authenticated finish may publish a response; the wallet must
verify its complete bindings/signatures against its original PCZT before use.
