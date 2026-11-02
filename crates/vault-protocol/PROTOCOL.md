# Vault protocol v1

This document is the SDK contract for protocol namespace `zos`. The namespace
comes only from `vault_protocol::PROTOCOL_NAMESPACE`; applications and fixture
producers must not duplicate it. The v1 UR types are:

- `zos-account`
- `zos-sign-request` / `zos-sign-response`
- `zos-round-request` / `zos-round-response`
- `zos-batch-request` / `zos-batch-response`

`ur:bytes`, numeric message kinds, account pairing envelopes, linked-TEX
messages, transparent-operation messages, and independent-spend-bundle wire
messages are not v1 compatibility formats.

## Encoding and limits

Every body is a deterministic CBOR map with unsigned integer keys in strictly
increasing order. Maps and arrays have definite lengths. Integers and lengths
use their shortest representation. Duplicate keys, non-canonical ordering,
indefinite containers, trailing bytes, and non-minimal encodings are invalid.

Key `1` is the message-local version (`1` for every v1 message). Keys `2..=19`
are defined fields. Keys `20..=63` are optional non-authority information.
After original canonicality and global resource checks, read key `1` before
applying the supported version's field rules. An unknown message-local version
is `UnsupportedVersion` (`23`), including when it introduces new defined keys
or changes child schemas. For supported version `1`, key `0`, keys `64..=255`,
and unknown keys in `2..=19` are invalid. An unknown information value may be
skipped only after the complete original message has
passed canonical and resource checks. Information keys never affect admission,
review, policy, binding, signatures, or hashes.

The decoded body limit is 70 KiB and each PCZT is at most 64 KiB. A parser
accepts at most 64 top-level keys and nesting depth 8, counting the top-level
map as depth 1. Each container inside an unknown information value has at most
64 elements and each string or byte string is at most 1024 bytes. A UFVK is at
most 1024 bytes.

An account body is at most 2 KiB and must be emitted as one QR after checking
the actual QR capacity. UR fragments are at most 4096 bytes of text. Fragment
payload is normally 800 bytes and never more than 1536 bytes. General messages
allow 128 source fragments, sequence number 1024, 256 unique fragments, 512
receive attempts, and 512 KiB cumulative UR text. Round requests allow 180,
1024, 512, 2048, and 2 MiB respectively. One receive session admits exactly
one UR type and one message.

Vault response emission uses 400-byte fragment payloads. Sign and batch
responses are at most 12 fragments; round responses are at most 32. Projection
must succeed before review.

## Message schemas

Notation: `b32` and `b64` are byte strings of exactly 32 and 64 bytes. Network
is `1` for Mainnet and `2` for Testnet. Pool is `1` transparent, `2` Sapling,
`3` Orchard, or `4` Ironwood. v1 never emits Sapling spend signatures.
Signature arrays contain 1 to 64 `[pool:u8, action:u32, signature:b64]` tuples,
sorted by `(pool, action)` with no duplicates. Transparent signatures use the
64-byte compact low-S form, not DER.

### `zos-account`

| Key | Value | Requirement |
| --- | --- | --- |
| 1 | `1` | required |
| 2 | network `u8` | required |
| 3 | account index `u32` | required and equal to 0 |
| 4 | ZIP 32 seed fingerprint `b32` | required, non-authority |
| 5 | canonical Orchard + P2PKH UFVK text | required, at most 1024 bytes |
| 6 | account ID `b32` | required and recomputed by the receiver |
| 20 | `[major:u16, minor:u16, patch:u16]` | optional diagnostic software version |
| 21 | text | optional import display name, at most 64 bytes |

The account QR has no capability word, TEX extension, transparent public key,
pairing envelope, or QR-byte commitment. Transparent and TEX public context is
derived from the UFVK.

### `zos-sign-request`

`{1:1, 2:request_id b32, 3:network u8, 4:account_id b32,
5:pczt bstr, 6:request_hash b32}`.

### `zos-sign-response`

`{1:1, 2:request_id b32, 3:account_id b32, 4:request_hash b32,
5:review_hash b32, 6:signatures, 20?:software_version}`.

### `zos-round-request`

`{1:1, 2:operation_id b32, 3:network u8, 4:account_id b32,
5:manifest_hash b32, 6?:manifest bstr, 7:round_index u32,
8?:expected_prefix_hash b32, 9:children, 10:round_hash b32}`.

Round zero requires key 6 and forbids key 8. Later rounds forbid key 6 and
require key 8. There are 1 to 40 children, sorted by global ordinal:

`{1:ordinal u32, 2:request_id b32, 3:pczt bstr, 4:request_hash b32}`.

The embedded logical manifest has its own version 1 codec. A later request is
checked against the native-owned manifest and exact preceding accepted prefix;
neither field recreates that native state.

### `zos-round-response`

`{1:1, 2:operation_id b32, 3:network u8, 4:account_id b32,
5:manifest_hash b32, 6:round_index u32, 7:round_hash b32,
8:aggregate_review_hash b32, 9:accepted_prefix_hash b32,
10:children, 20?:software_version}`.

Response children match the request order and count:

`{1:ordinal u32, 2:request_id b32, 3:request_hash b32,
4:review_hash b32, 5:signatures}`.

Each child has 1 to 64 signatures and a round has at most 96 signatures total.

### `zos-batch-request`

`{1:1, 2:batch_id b32, 3:network u8, 4:account_id b32, 5:items,
6:recipient_total u64, 7:fee_total u64, 8:debit_total u64,
9:batch_hash b32}`.

There are 2 to 4 items sorted by index:

`{1:index u32, 2:request_id b32, 3:pczt bstr, 4:request_hash b32,
5:review_hash b32, 6:effect_hash b32, 7:recipient_zat u64,
8:fee_zat u64, 9:debit_zat u64}`.

Request IDs and transaction inputs are unique across the batch. Totals use
checked arithmetic and `debit_total = recipient_total + fee_total`.

### `zos-batch-response`

`{1:1, 2:batch_id b32, 3:account_id b32, 4:batch_hash b32,
5:items, 20?:software_version}`.

Items match the request order and count:

`{1:index u32, 2:effect_hash b32, 3:request_id b32,
4:request_hash b32, 5:review_hash b32, 6:signatures}`.

## PCZT proprietary metadata

The protocol-reserved prefix is `zos:`. Only these entries are defined:

| Key | Location | Exact value |
| --- | --- | --- |
| `zos:one_time_ivk` | Ironwood spend | 10 bytes: version `1`, purpose `0` refund or `1` receive, then index as little-endian `u64` |
| `zos:governance` | global | canonical governance context CBOR, internal version 1 |

An unknown `zos:` key, a defined key at the wrong location, or a duplicate is
invalid. Wallet-private metadata uses a different prefix and is stripped before
export. Non-`zos:` metadata is bounded and non-authoritative. Metadata is not
part of a final transaction.

## Hash definitions

`SHA256` below returns the 32 digest bytes in normal SHA-256 byte order. A
domain shown with `NUL` includes one `0x00` byte after its ASCII text. Message
information keys are never hash inputs.

- **Account ID**: `SHA256("zcash-offline-signer/account/v1" || NUL ||
  dcbor([network:u8, account_index:u32, canonical_ufvk:text]))`.
- **Request hash**: `SHA256("zcash-offline-signer/request/v1" || NUL ||
  dcbor([1, request_id, network, account_id, exact_pczt]))`.
- **Batch hash**: `SHA256("zcash-offline-signer/independent-batch/request/v1"
  || NUL || dcbor([1, batch_id, network, account_id, items,
  recipient_total, fee_total, debit_total]))`, where each item is the array
  `[index, request_id, exact_pczt, request_hash, review_hash, effect_hash,
  recipient_zat, fee_zat, debit_zat]`, not the wire item map.
- **Round hash**: `SHA256("zcash-offline-signer/unified-spend-round/request/v2"
  || NUL || dcbor([1, operation_id, network, account_id, manifest_hash,
  manifest_or_null, round_index, prefix_or_null,
  [[ordinal, request_id, request_hash], ...]]))`. PCZT bytes are bound through
  each child request hash.
- **Spend review**: `SHA256("zcash-offline-signer/spend-review/v2" || NUL ||
  encode_review_cbor(review))` for schema 2 and the `/v3` domain for schema 3.
  The encoder in `vault-core/src/spend_v2.rs::encode_review_cbor` emits a
  fixed 22- or 23-element canonical CBOR array including the review schema,
  request and account binding, transaction policy, scope, effects, sighash,
  verified inputs/outputs, fees, totals, required signatures, and resource
  usage. Its frozen enum discriminants are part of the preimage.
- **Ordinary/batch item review**: `SHA256("zcash-offline-signer/review/v1" ||
  NUL || canonical_review_cbor)`. The enforcing encoder is
  `vault-core/src/lib.rs::compute_review_hash`; it encodes the reviewed
  transaction fields and required signature coordinates directly.
- **Voting child review**: `SHA256("zcash-offline-signer/voting-delegation-review/v1"
  || NUL || review_cbor)`. `governance/validation.rs::encode_review_into`
  emits the exact 21-element array `[2, "voting_delegation", request_id,
  request_hash, network, account_id, branch, round_id, round_name,
  snapshot_height, raw_zat, delegated_zat, ballots, hotkey_address,
  hotkey_receiver, effect_hash, shielded_sighash, context_digest,
  "all_proposals", Ironwood_pool_id, 0]`.
- **Independent-batch review**: serialize `IndependentBatchReview` with the
  pinned `postcard` codec to `encoded`, then
  `SHA256("zcash-offline-signer/independent-batch/review/v1" ||
  u64_be(encoded.len) || encoded)`. There is no NUL separator here.
- **Ordinary round aggregate review**:
  `SHA256("zcash-offline-signer/native-signing-round-review/v1" || NUL ||
  operation_id || network_u8 || account_id || manifest_hash ||
  round_index_u32_be || round_hash || accepted_prefix_hash || fee_u64_be ||
  total_leaving_u64_be || pools || intermediates || members)`. Each pool is
  `pool_u8 || input_u64_be || owned_output_u64_be || external_output_u64_be ||
  net_i128_be` (signed two's-complement, 16 bytes). Each intermediate is `parent_ordinal_u32_be || pool_u8 ||
  action_u32_be || value_u64_be`. Each member is `ordinal_u32_be || request_id
  || request_hash || review_hash || effect_hash || shielded_sighash`, followed
  by each required `pool_u8 || action_u32_be`, followed by each reviewed output
  address as raw UTF-8 and its optional memo bytes. Counts are not inserted;
  validated vectors define each sequence boundary.
- **Voting round aggregate review**:
  `SHA256("zcash-offline-signer/native-voting-round-review/v1" || NUL ||
  operation_id || round_hash || accepted_voting_prefix_hash || raw_zat_u64_be
  || delegated_zat_u64_be || ballots_u64_be)`.
- **Accepted ordinary prefix**: encode the canonical 13-element CBOR array in
  `vault-core/src/verified_graph/prefix.rs::encode_prefix`, then
  `SHA256("zcash-offline-signer/unified-spend-prefix/v1" || NUL || cbor)`.
  The array contains version 1, operation ID, canonical manifest, network,
  account ID, accepted round, next ordinal, and sorted member, shielded-input,
  transparent-input, shielded-output, transparent-output, and consumed-output
  collections. The nested array layouts and sorting in that function are part
  of the preimage.
- **Logical manifest**: `SHA256("zcash-offline-signer/logical-spend-manifest/v1"
  || NUL || exact canonical manifest bytes)`. The manifest's own version is 1.
- **Accepted voting prefix**: encode the canonical 10-element array in
  `vault-core/src/governance/prefix.rs::encode`, then
  `SHA256("zcash-offline-signer/voting-delegation-prefix/v1" || NUL || cbor)`.
  It binds version 1, purpose, manifest, accepted round, next ordinal, voting
  identity, and all retained members with their exact 14-element facts.
- **TEX context**: `SHA256("zcash-offline-signer/tex-account/v1" || NUL ||
  dcbor([network, account_index, account_id, transparent_pubkey65]))`. The
  public key is derived from the UFVK, not copied from the account QR.
- **Effect hash**: parse the exact PCZT, call `into_effects`, digest with the
  pinned Zcash `TxIdDigester`, then call `to_txid(version, branch, parts)`.
  This is the consensus transaction ID digest, not an SDK-domain hash.

Public hex vectors are generated by the shared fixture pass and referenced by
its manifest. Do not hand-author or update digest hex in this document.

## Admission, refusal, and response handling

The Vault accepts only the three request UR types above. After selecting the
expected UR family it validates the entire original CBOR for canonicality and
global resource bounds, then reads the message-local version. Unknown versions
are refused with `UnsupportedVersion` (`23`) before applying v1 defined-key or
child-schema rules; only supported versions proceed to those checks and field
decoding. This applies to round intake as well as single and batch requests.
Network and account binding, ownership, proprietary metadata and policy must all
pass before review
or authentication. A refusal signs zero times, emits no response QR, and changes
no account or history state.

Local refusal statuses are: `UnsupportedRequest` (`22`) for an unknown request UR
type, `UnsupportedVersion` (`23`) for an unknown version of a known type,
`InvalidInput` for malformed/non-canonical input, `ResourceLimit` for a bound,
`BindingMismatch` for account or ownership mismatch, `NetworkMismatch`,
`OneTimeAddressVerificationDisabled` (`21`), `UnsupportedSapling`, and
`ConsensusBranchExpiry`. These are local UI statuses, not wire messages.

Account and request admission supports account index 0 only. Shielded and
transparent ownership is re-derived from the selected account. Transparent
paths are `m/44'/coin'/0'/scope/child`, with coin 133 Mainnet or 1 Testnet,
scope 0 external, 1 internal, or 2 ephemeral, and non-hardened child below
`2^31`. Change claims, dummy classification, TEX linkage, round economics,
network, and post-authentication seed/passphrase identity are independently
verified. Fingerprints and path strings alone grant no authority.

Response-version pairs are fixed: sign v1 to sign v1, round v1 to round v1,
and batch v1 to batch v1. A round retains the round-zero request version for
all later rounds. Unknown versions are never retried under another decoder.
After first release, released decoders remain available, while local policy
may parse but refuse a retired version before review. Development formats from
before this v1 contract have no compatibility reader.

The wallet claims exactly one pending request using the matching type and full
identity tuple, validates every binding and signature against its stored exact
request and original PCZT, rechecks owner/generation/pending state immediately
before commit, then atomically stores the result and accepted marker. Partial,
missing, duplicate, ambiguous, cancelled, completed, or late responses are not
adopted. There is no response ACK QR.

## Release maintenance

Wire versions and local database schema versions are independent. After first
release, defined-field, semantic, validation, or hash-preimage changes require
the corresponding message or hash-domain version. Information-only keys may
be added without a message version. Account ID changes constitute a new
protocol. The namespace is immutable after first release.

Persist account UUID, canonical UFVK, fingerprint, account index and ID,
signer kind, birthday, settings, history, notes, addresses, and durable
post-signing work as semantic values, not the source account QR. Database
changes use versioned transactional migrations that preserve the old state on
failure. Live pre-approval sessions are discarded on restart; durably committed
post-signing work is recovered idempotently. Stored old-version requests are
never rewritten by a newer encoder and are decoded only by their paired
released response version.

## Public fixture publication

All public protocol fixtures are published by one coordinated host pass:

```text
cargo run --locked --offline -p vault-test-host \
  --bin generate_protocol_v1_fixtures -- \
  <workspace-source> <fresh-destination>
```

The destination must not exist. `protocol-v1-manifest.json` records schema
`vizor.vault-protocol-fixtures.v1`, the SDK namespace, all seven typed UR
names, every emitted family, and the byte length and SHA-256 digest of every
file created before the root manifest. Producers use only public synthetic
keys and never overwrite an existing fixture tree. Linked-TEX,
transparent-operation, and independent-spend-bundle wire families are
explicitly absent; TEX economics and transparent ownership remain covered by
the signing-round family. Hex vectors referenced above come only from this
coordinated pass after the final SDK codec pin.

The same pass publishes the existing Android/iOS app-E2E producer outputs
under `runtime-inputs/`: `compiled-account`, `request-qr`, `app-faults`,
`intake-budgets`, `byte-boundaries`, `source-part-boundary`,
`native-producer-qr/<profile>`, `native-corpus-qr/<case>`,
`native-immediate-qr/<case>`, and `signing-round-v1`. Platform packaging must
consume these paths from the root manifest instead of invoking a second wire
producer with independently selected fixtures.
