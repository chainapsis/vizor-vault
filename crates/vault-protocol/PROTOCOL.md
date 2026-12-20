# Vault protocol v1

This document is the SDK contract for protocol namespace `vv`. The namespace
comes only from `vault_protocol::PROTOCOL_NAMESPACE`; applications and fixture
producers must not duplicate it. The namespace grammar is 2 to 8 lowercase
ASCII letters, digits or hyphens,
starting and ending with a letter or digit. The current UR types are:

- `vv-account`
- `vv-round-request` / `vv-round-response`

The Vault accepts `vv-round-request` for signing on either network. The retired flat
`vv-sign-*` and `vv-batch-*` types have no codec and are refused; see
[Refused message types](#refused-message-types).

`ur:bytes`, numeric message kinds, account pairing envelopes, the retired
standalone linked-TEX wire family, transparent-operation messages and
independent-spend-bundle wire messages are outside v1. A [linked TEX payment](#linked-tex-payment)
travels as two members of one round.

## Encoding and limits

Every body is a deterministic CBOR map with unsigned integer keys in strictly
increasing order. Maps and arrays have definite lengths. Integers and lengths
use their shortest representation. Duplicate keys, non-canonical ordering,
indefinite containers, trailing bytes, and non-minimal encodings are invalid.

For nested maps in information values, compare the complete deterministic
encoding of each key by byte length first, then lexicographically by unsigned
byte for equal lengths. Require a strict increase. For example, the empty
text key (`60` hex) precedes unsigned 24 (`18 18` hex).

There is no encoded format-version field. In each top-level message body,
key `1` is reserved and invalid.
Keys `2..=19` are defined fields. Keys `20..=63` are optional non-authority
information. Key `0`, keys `64..=255`, and unknown defined keys are invalid.
Check the complete original message for canonical encoding and resource limits
before skipping unknown information. On an account body, validate the display
name (key `21`) and [Quantum-Safe keys](#quantum-safe-keys) (keys `23` and `24`)
when present. A malformed value rejects the message. After decoding,
information fields confer no transaction or account identity authority.
Account fields 23 and 24 authenticate only the PQ receiving keys as described below.

Software-version metadata is never emitted. Its former key `20` is reserved
and invalid on account and round-response bodies. Round children reject all
information keys.

A signing round request body is at most 128 KiB. A round response has its
own, lower limit unless a member requires a Bonsai signature; the signing
response limits are below. Each coin-funded
version 3 PCZT is limited to 8 KiB. Other PCZTs are limited to 64 KiB.
[`SpendPolicy::check_shape`](../vault-core/src/spend/shape.rs) applies the
action, signature and review item limits of every payment member of a round,
version 7 included, for Vault and for producers. `CompactSignerView` bounds a
member's PCZT before it is built, as the sum of its fields on the wire. The
producer states the content that sets a field's size: amounts, coin output
indices, address and memo bytes, which spends are signed and keep the SDK's
ZIP 32 key path, which outputs keep their ciphertext, and which carry no key
derivation. An amount, index, signature, key path, ciphertext or derivation it
does not state counts at its largest size, so the bound is never below the
PCZT. A key path takes 48 bytes in every signed spend, and Vault does not read
it in a payment. One send therefore holds at most 56 Orchard notes without key
paths and 54 with them. `CompactSignerView::fit_one_request` plans a
request under the same policy: it applies that check, the version 7 count and
byte limits, and the round's member, fact, signature, Quantum-Safe input, PCZT
budget and framing limits. Review byte budgets and linked intermediates depend
on content it does not see. A parser
accepts at most 64 top-level keys and nesting depth 8, counting the top-level
map as depth 1. Each container inside an unknown information value has at most
64 elements and each string or byte string is at most 1024 bytes. A UFVK is at
most 1024 bytes.

Account transport allows a 70 KiB envelope. The account body is at most 2 KiB.
The current Orchard + Sapling + P2PKH
account display generates exactly 2, 4 and 8 source frames for its primary and
two coarser cycles, with piece-size limit `ceil(body_bytes / frame_count)`.
Actual counts and capacity must pass before disclosure. The optical limit is
117 modules at EC M and the native display limit remains 96 KiB. The current
Flutter screen selects only the 2-frame cycle and then the 4-frame cycle;
the generated 8-frame cycle is not selectable.
UR fragments are at most 4096 bytes of text. A QR code may hold one in uppercase,
which takes fewer modules, and Vault draws its own that way. A scanner converts text
that starts with `UR:` to lowercase first. Fragment
data defaults to 800 bytes in the SDK; the protocol limit is 1536 bytes. The
[Wallet send profiles](../../docs/QR_TRANSPORT.md#wallet-request-send-profiles)
choose their own piece sizes and playback interval. Account transport allows
128 source fragments, sequence number 1024, 256 unique fragments, 512
receive attempts and 512 KiB cumulative UR text. All signing requests and
responses allow 256 source fragments, sequence number 1024, 512 unique
fragments, 1024 attempts and 1,572,864 bytes of cumulative UR text. A round
response is further bounded by the verified signing coordinates below.
One receive session admits exactly
one UR type and one message. For account and response families, a validated
fragment with the same message length and CRC32 and a different piece size
restarts partial reassembly with the new geometry. Progress counts only
fragments in that geometry. The elapsed-time, attempt, cumulative-byte and
session-wide unique-fragment budgets carry over. A matching single-part frame
may finish a partial multipart scan. A different message is still a mixed
session. Signing requests retain one geometry for the entire scan.

All signing responses use 600-byte primary pieces. An ordinary round's response
is at most 57,570 canonical bytes and 96 primary frames. The limit rises to
131,072 bytes and 219 primary frames only
when a verified member requires a Bonsai signature. Wallet selects the
receiver limit from the pending request before the first fragment. A response
cannot raise its own receiver limit. Enforce the content limit again on the
decoded response and require exact coordinate equality. The default typed
codec admits only ordinary responses. Pass the verified pending round's
`requires_bonsai()` to the scoped constructor, decoder and reassembler.
Signing requires a member hash selected by ordinal from the graph-checked
round and the approved Hreview. Neither value comes from a response.
Optional coarser cycles use 200 and 100 bytes, each of at most 128 frames, so
when both are present the 200-byte cycle has at most 64. A cycle with the same
frame count as the preceding cycle is omitted; generation stops at the first
cycle exceeding its frame cap. Flutter allows one density change, to the first
generated coarser cycle. Any second coarser cycle remains generated and counted
against the unique-fragment budget, but is not selectable.
Projection of the original cycle must succeed before review. The original cycle, if it
has several frames, also has repair frames: fountain parts with later sequence numbers,
up to 1024, whose mixed pieces follow from the sequence number, primary source
count K and payload CRC32. Receivers use the fountain headers without knowing
the display schedule; a repair frame does not guarantee recovery of any one
missing primary frame. The display tail contains only complete groups of a
primary repeat followed by repair frames. The coarser
cycles have none. Every unique frame of a response, repair frames included, fits the
receiver's unique fragment budget. See the
[display order](../../docs/QR_TRANSPORT.md#native-signed-response-qr-conversion).

## Message schemas

Notation: `b32` and `b64` are byte strings of exactly 32 and 64 bytes. Network
is `1` for Mainnet and `2` for Testnet. Pool is `1` transparent, `2` Sapling,
`3` Orchard, `4` Ironwood, or `5` Quantum-Safe for signature coordinates. Vault admits Sapling signatures only through
canonical rounds subject to the [pool policy](#pool-policy) enforced in
`vault-core`. A tuple's structural validity does not authorize a transaction
or establish ownership.
Signature arrays contain 1 to 64 `[pool:u8, action:u32, signature:bstr]` tuples,
sorted by `(pool, action)` with no duplicates. Pool 5 uses exactly 7,812
bytes and the original zero-based PQ input index. At most 16 such signatures
are permitted across the round. Every other pool uses 64 bytes. Transparent signatures use the
64-byte compact low-S form, not DER.

### `vv-account`

| Key | Value | Requirement |
| --- | --- | --- |
| 2 | network `u8` | required |
| 3 | account index `u32` | required and equal to 0 |
| 4 | ZIP 32 seed fingerprint `b32` | required, non-authority |
| 5 | canonical Orchard + Sapling + P2PKH UFVK text | required, at most 1024 bytes |
| 6 | account ID `b32` | required and recomputed by the receiver |
| 21 | text | account name, at most 64 bytes; the Vault always sends it, an importer accepts its absence |
| 23 | Quantum-Safe keys | optional, see [below](#quantum-safe-keys) |
| 24 | PQ key binding signature `b64` | required exactly when key 23 is present |

Key 4 is required for derivation checks but excluded from the account ID and
semantic account equality. A rescan of the same account does not authorize
replacing its stored fingerprint. Check the fingerprint separately when
matching derivation information. Verify the seed before signing.

The codec checks bounded ASCII and recomputes key 6. Before using the account,
the receiver must also decode key 5 for key 2's network and require an exact
revision-0 re-encoding with only Orchard, Sapling and P2PKH components.

The current Vault export profile includes the complete 128-byte Sapling DFVK.
Its inclusion changes the account ID because the canonical UFVK is in that
preimage. The DFVK grants viewing authority only. Ordinary receive addresses
use only Orchard. Account disclosure includes no proof-generation key.
Sapling spends follow the [pool policy](#pool-policy) and the
[current-contract policy](../../docs/SECURITY.md#current-contract).

Key 21 is the account name the Vault sends in every account QR, plain or with
Quantum-Safe keys. It is the stored name, generated or user-set, cut to at
most 64 UTF-8 bytes at a grapheme boundary. A hidden context, an empty stored
name, or a first grapheme over 64 bytes gets a derived persona name instead
(see [SECURITY.md](../../docs/SECURITY.md)). The name is a display label: it
changes neither the account ID nor key 23.

Key 22 was a wallet-start height. The Vault never sends it. An importer
treats it as unknown information, not an interpreted wallet-start height,
skipping it only after the original message passes canonical and resource
checks, so an older account QR imports as the same account. A valid name (21)
may be retained for import display, but changes neither the account ID nor
semantic account equality. This identity rule does not bypass validation of
its encoded value.

The account QR has no capability word, TEX extension, P2PKH public key,
pairing envelope, or QR-byte commitment. Transparent and TEX public context is
derived from the UFVK.

#### Quantum-Safe keys

Key 23 carries the account's experimental post-quantum public keys, so that a
wallet can receive at them; it cannot derive them from viewing data. Its value
is `{1:scheme u8, 2:profile u8, 3:start_index u32, 4:[public_key b40]}`. Scheme
is `1`, Bonsai, and profile `0`, regular, as in the key derivation; the start
index is `0`. The decoder checks the exact map shape, these constants and
a list of 1 to 10 keys of 40 bytes each. Vault derives the keys for account 0 and
exports them in index order. Decoding alone cannot establish which account
or index a key belongs to. Signing independently derives each claimed key.

Field 24 is a compact secp256k1 ECDSA signature (32-byte big-endian r
followed by 32-byte big-endian low S) by the account's transparent external
child 0/0. The digest is a single
`SHA256(ASCII("VizorVault/PQKeys/v1") || account_commitment[32] || canonical_cbor(value_23))`.
Use the raw bytes of field 6, no terminator or lengths around the concatenated
parts, and the complete canonical map including key order and array order.
Exclude the outer field number 23, display name and signature.

The codec checks pairing, width and canonical encoding. Before accepting any
PQ key, the wallet must verify the signature using the transparent child of
the canonical UFVK and the recomputed account ID. For a rescan, require the
previously trusted account. A signature alone cannot establish initial trust
in an entirely new account. A plain export supplies no PQ keys.

The keys are information, outside the account ID and account equality: an
account QR with them and the same one without import as the same account. An
account QR without key 23 keeps its exact bytes. The Vault sends keys 23 and 24 on either
network when the user chooses Quantum-Safe keys, and then sends key 0
(ZIP 333 initial `[0, 1)` single-key restriction; `ACCOUNT_QR_PQ_KEYS = 1`)
under fresh purpose-6 authorization. `MAX_PQ_KEYS = 10` remains for decoder
schema extensibility; enabling scope 1 or additional indices requires a future
`vv-account` version bump. The plain choice remains available on
Testnet and Mainnet with verification-only account authorization (kind 8).
The separate key-0 receive address is prepared during viewing
installation and disclosed with the shielded receive address by viewing
export kind 2, without a seed read or fresh authentication; no account keys are cached for either export.

A wallet must give out only key 0's Quantum-Safe receive address. The exported
key covers index 0 strictly under the ZIP 333 `[0, 1)` initial restriction.

Every post-quantum output of a move-in that carries this seed's origin must pay
key 0. A signed payment to an
own PQ address can use a key index no higher than the highest one spent.
Review treats a post-quantum output without an origin for this account as
a recipient.

Each key adds 42 bytes and the map adds 10. The current
Testnet account body is 593 bytes, 687 with two keys and 813 with five. Its
primary two-frame cycle is 81 modules a side, 89 with two keys and 93 with five;
the 2/4/8 frame counts and every bound above are unchanged.

### `vv-round-request`

`{2:operation_id b32, 3:network u8, 4:account_id b32, 9:children}`.

Each request is independently reviewed and approved. The Wallet generates a fresh
operation ID for each request and retains its own operation/step mapping. The Vault
has no manifest, continuation index, request count, final marker or prefix state.
Keys 5/6/7/8/10 are invalid, including null values.

Children number 1 to 64, with exact local ordinals `0..n-1` in array order:

`{1:ordinal u32, 2:request_id b32, 3:pczt bstr, 4:request_hash b32}`.

Child IDs and digests are unique. Recompute each child hash from its exact PCZT,
ID, network and selected account. A child PCZT is encoding 1 or 2, or ZIP 374
version 3 for a [version 7 Quantum-Safe payment](#quantum-safe-outputs-version-7).
Each coin-funded version 3 PCZT is at most 8 KiB. Other PCZTs are at most 64 KiB. Together they
may occupy at most 130,843 bytes, subject to the 128 KiB envelope including
all headers and metadata. Children are closed maps.
Admitted bounded top-level information is checked before skipping and never
enters canonical authority identity, Hreq or Hreview. An information-only variant
has the same request identity; malformed/noncanonical information still refuses.

Derive dependencies only from verified facts in this request, sorted by
`(parent_ordinal,parent_pool,parent_output_index,child_ordinal,child_pool,child_input_index)`.
Require parent before child, exact value/receiver/script associations, unique
inputs and no duplicate consumption. Host-declared edges grant no exemption.
Outside-request parents are independently validated inputs. No earlier approval
is asserted and future requests cannot suppress a current change warning.

Within one request, reject repeated real shielded inputs by (pool, nullifier)
and repeated transparent inputs by (previous transaction ID, output index)
across both ordinary and Quantum-Safe inputs. Refuse a spend of any
Quantum-Safe output of this same round, in either direction. An independent
Quantum-Safe input cannot name any member transaction as its source.
Preauthorized dummy inputs do not participate. Join each shielded input to
outputs by pool and note commitment. Require equal positive value, identical
recipient bytes and a verified owned role (external self-payment or internal).
Join each transparent input by previous transaction ID and output index to
the parent effect hash and output index. Require equal positive value and
the script of the verified spending key. A matched transparent output marked
external counts as owned in the aggregate only. For either join, no match
means independent input. A second match, same or later parent, mismatched
facts or reuse of a parent output coordinate invalidates the request.

While a response owner is live, replay requires equality of request family,
operation ID, network, account ID, request digest and member count. Replay
redisplays the retained response without a new approval, review or signature.
Every distinct request needs a fresh operation ID. Replacement retains the
same network and account and requires its own approval. Retirement ends this
comparison window. The signer provides no durable replay history.

### `vv-round-response`

`{2:operation_id b32, 3:network u8, 4:account_id b32, 7:request_hash b32,
8:aggregate_review_hash b32, 10:children, 11?:sapling_proof_keys}`.

Keys 5/6/9 are invalid, including null values. Response children are signature
arrays in exact request order, without repeated IDs or ordinals:

`[signatures_for_child_0, signatures_for_child_1, ...]`.

Child count equals request count. Recompute Hreq and Hreview from the exact
retained originals and verified current-request reviews, then verify every
signature at its exact member and coordinate. Each child has 1 to 64 signatures;
the request has at most 817 total. Missing, extra, swapped, duplicate or foreign
members cannot pass. There is no cross-request response authority.

For each member, derive required coordinates from verified ownership in the
original PCZT. Use the zero-based transparent input, Sapling spend, Orchard
action or Ironwood action index within its own pool, without renumbering
around dummy inputs. Exclude preauthorized dummies. Voting requires exactly
(Ironwood, 0). Require exact set equality in canonical order. Use
`vault_core::signing_round_verification::prepare_request` and the prepared
round's `verify_response` before applying signatures.

#### Scoped Sapling proof-key responses

Selected-account Sapling proof-generation keys go only into a successfully
approved signing response, never `vv-account`. The bounded codec implements
the field below. Cryptographic key relations and exact scope coverage require
the core verifier and retained original requests; structural decoding alone
does not certify canonical curve/scalar encodings or grant proving or signing
authority.

The round-response map gains one defined, authoritative field:

| Key | Name and value | Presence |
| --- | --- | --- |
| 11 | `sapling_proof_keys`: array of 1 or 2 `[scope:u8, key:b64]` entries | Required when there is a real selected-account Sapling spend signature; otherwise forbidden |

Scope is exactly `0` external or `1` internal
([ZIP 32](https://zips.z.cash/zip-0032)). Entries are strictly increasing by
scope, without duplicates. Each is an exact two-element array.
The 64 bytes are `ak[32] || nsk[32]`: canonical compressed Sapling spend-validating
key followed by the canonical little-endian Jubjub scalar encoding. Unknown
scopes, empty or over-two lists, wrong lengths, noncanonical points/scalars,
`null`, maps and extra tuple elements are invalid. Do not impose a separate
nonzero-`nsk` rule if the canonical scalar satisfies the selected-FVK relation.

Key 11 is defined only on `vv-round-response`. It is not information metadata,
a PCZT proprietary field, an account extension, a new family or a version.
It is invalid on every other body.
Responses without Sapling signatures omit it. There is no fallback or alternate account profile.

**Exact coverage and key relation.** Independently validate every original
request child and retain the selected-account scope for each real Sapling spend
that Vault must sign. The list must equal the union of those scopes across the
round's one account. Missing and unused scopes are invalid. Dummy/preauthorized
padding spends neither request nor receive a selected-account proof key.
Any prover-required dummy key must already be producer-owned and independently
validated in the original PCZT; a returned selected-account key cannot replace it.
The wire decoder checks structural presence/counts; the semantic verifier
checks exact coverage against the retained original PCZTs, never UI labels.

For scope 0 use the selected full DFVK's external FVK; for scope 1 use its
ZIP 32 internal FVK. Canonically decode the entry, compute
`ProofGenerationKey(ak, nsk).to_viewing_key()`, and require both `ak` and `nk`
to equal that expected scoped viewing key. External/internal `ak` is shared,
but `nsk`/`nk` differs. Matching only `ak` or reusing one unscoped key is invalid.
The SDK setter is not an ownership validator: it currently only stores a key.

All operation, network, account, independent-request and aggregate-review bindings remain mandatory. Recompute them from the retained
request and original PCZTs, not a modified working copy. Sapling signatures
use pool 2 and the original Sapling **spend** index. Child order, exact required
coordinate set, 64 signatures per child, 817 per round, and original-PCZT
signature verification remain unchanged. No hash definition below changes.
Sapling signatures do not authenticate the serialized proof-key field itself;
its semantic binding is the exact required scope set and scoped-FVK relation,
under the fully checked response bindings. A stable matching key cannot waive
a mismatched request, review or signature check.

**Validate, apply, then prove.** The online consumer must perform this order:

1. Retain exact original request/PCZT bytes and digests. Decode the bounded
   closed response. Check every header, child count, required signature
   coordinate and signature by non-mutating verification with the original
   randomized key and shielded sighash. Independently derive
   required scopes and verify the whole proof-key list and every FVK relation.
2. After the entire round passes, create operation-local working copies. Attach
   each checked key only to the real Sapling spends with that proven scope,
   then apply the Sapling signatures. The pinned `apply_sapling_signature`
   needs the proof key **before** application and checks note/nullifier and
   signature consistency. Never redact note fields to bypass this check or
   overwrite/re-hash the retained request as if it were the original.
3. Apply all other signatures at their exact original coordinates and check
   unchanged transaction effects/sighash. Prove online with the existing
   prover and verified public parameters, then finalize/extract. Vault does
   not prove. Sign-then-prove latency is expected.
4. Remove every Sapling `proof_generation_key` field before persisting any
   signed/proven PCZT, checkpoint, outbox or result. The decoded list and raw
   response are transient too: do not save key-bearing response bytes as an
   ordinary receipt. Adopt atomically; a failure cannot persist/submit a
   partially applied round. If proof work is interrupted before a redacted
   durable checkpoint, obtain the transient response context again rather
   than treating the incomplete operation as proved.

The pinned redactor's `clear_proof_generation_key` removes fields, not all
previous heap/circuit/scalar copies. The checked key-application boundary must
validate the FVK relation before using the current unchecked updater setter.
Vault signing needs an FVK-aware API that preserves full note validation
without inserting `nsk` into a Vault-local signing PCZT as an API workaround.

**Authorization and memory owners.** Keyless review and capacity projection use
verified scopes and fixed-width nonsecret placeholders, never a seed read or
derived `nsk`. After approval, revalidate every member and the fresh full O/S/T
identity before deriving exactly the required keys once from the authorized
slot seed. Failure, refusal, cancellation, expiry or identity change releases
neither signatures nor proof keys for that round. Never export `ask`, seeds,
expanded or extended spending keys or unused scopes. No spending-key cache
spans operations.

Owned serialized keys have fixed-size zeroizing allocations. Moving/growing
their container must not strand scalar bytes in superseded allocations.
The response model cannot derive secret-copying `Clone`, secret `Debug` or
unrestricted serialization. Equality includes the complete field without
printing it. Decode temporaries are cleared even on a later entry/error,
duplicate, rejected binding or late reply. Encoding uses exact-size counting
then the existing fixed-capacity sensitive writer. Round-response encoding,
including generic message dispatch, preserves a zeroizing output owner;
plain-`Vec` escape APIs must not export key-bearing responses. UR payload,
returned fragment text, renderer inputs and matrices each have their own
cleanup owner under the response owner-retirement and hidden-ACK rules.

Only the existing approved QR matrix may cross into Dart as display data. It
intentionally encodes recoverable proving and viewing authority; raw proof keys, CBOR or
UR text cannot cross Dart, logs, errors, clipboard or durable storage. Claimed
erasure is limited to owned buffers: dependency key/prover/renderer objects and UR-decoder internal copies,
compiler/register and OS copies have no implied zeroization guarantee.

**Authority after disclosure.** Exact coverage constrains the entries on
the wire and their application to the approved spends. It does not provide
cryptographic isolation between scopes. Under [ZIP 32](https://zips.z.cash/zip-0032),
a recipient with the account's full Sapling DFVK from pairing and **either**
scope's proof-generation key can derive proof-generation keys for **both**
external and internal spends of that account. The DFVK alone provides viewing
authority. The first such response adds durable proving capability even when
key 11 carries a single entry. This capability is neither revocable nor
single-use. It does not disclose `ask` or authorize new spend signatures.

This is also **viewing disclosure**, not only proving authority. From `(ak, nsk)`
the recipient derives `nk = [nsk]G` and `ivk = CRH_ivk(ak, nk)`, and can
trial-decrypt that scope's incoming Sapling notes and detect their spends.
Pairing discloses the full DFVK to the paired host. Each approved Sapling
response independently discloses the included scopes to anyone who scans it.
See [scoped Sapling signing responses](../../docs/SECURITY.md#scoped-sapling-signing-responses)
and [QR presentation lifetime](../../docs/QR_TRANSPORT.md#qr-presentation-lifetime).
The usual concealment, hidden acknowledgement and cleanup rules apply. Protected reads,
authentication and signing keep their separate 120-second action cap.

**Capacity.** With six required response fields, adding key 11 with one entry costs
exactly 70 canonical bytes; two add 138 (key 11, list and entry headers, scope
and 64-byte strings included). Vault projects that cost and the actual
signature coordinates before approval, without deriving keys. The 64-member
and 817-signature caps equal the largest counts measured on devices. The
complete response must fit in 57,570 bytes and 96 primary frames: the widest
response those caps admit, with action indices below 64, 32 two-byte
signature counts and both scopes. A wider action index can put a structurally
valid response over the byte limit. Changing density never increases that limit. Unknown information
metadata is not emitted as native response padding. An over-cap response is
refused before protected key access, never truncated or split into an
unreviewed extra operation.

### Coin-funded version 7 members

A [version 7 member](#quantum-safe-outputs-version-7) with coin inputs
carries an unsigned ZIP 374 version 3 PCZT of at most 8 KiB. Require
distinct, non-null outpoints, positive values and unmodified input scripts.
A Quantum-Safe input names one regular Bonsai key, with an origin under
the selected account. Reconstruct its signing digest from the exact PCZT.
Derive every spent key and claimed output key before signing any member.
A false claim refuses the entire round with status 33.

An ordinary P2PKH move-in spends only proven account inputs and returns
ordinary change to an input address. Sign each input with v7 SIGHASH_ALL.
Use the ordinary member review and round approval for both input classes.
The Wallet verifies spent coins locally. Vault receives no parent transactions.

#### Linked TEX payment

A Quantum-Safe transfer A pays a scope-2 ephemeral P2PKH address at
ordinary output zero. Its remaining Quantum-Safe outputs must claim our
keys. Require the payment B in the same round, spending A's v7 transaction
ID and output zero with a single ordinary input and paying one TEX output.
Each leg has its own PCZT, fee and signature coordinates. The verified edge
makes only A's ordinary output intermediate. Hreview binds that edge and
both members. Release both sets of signatures together or neither.

### Refused message types

The flat `vv-sign-request`, `vv-sign-response`, `vv-batch-request` and
`vv-batch-response` types are retired and the SDK has no codec for them. The
Vault recognizes their UR headers in either ASCII case without decoding the
body, refuses them with `RetiredRequest` (`35`) before review or protected
retrieval, and never emits them. Only a Vizor Wallet older than the Vault still
shows these types, so the refusal tells the person to update Vizor Wallet. Batch signing is a multi-member `vv-round-request`. Vizor builds
each member in its own process (request ID, network, account ID, PCZT and
request hash) and exports only the round.

The removed `vv-pq-request` and `vv-pq-response` headers follow the ordinary
unknown `vv-*` rule. Vault refuses them with `UnsupportedVersion` (`23`)
without reading the body.

## PCZT proprietary metadata

The protocol-reserved prefix is `vv:`. Only these entries are defined:

| Key | Location | Exact value |
| --- | --- | --- |
| `vv:one_time_ivk` | Ironwood spend | 9 bytes: purpose `0` refund or `1` receive, then index as little-endian `u64` |
| `vv:governance` | global | canonical governance context CBOR, without a version prefix |

An unknown `vv:` key, a defined key at the wrong location, or a duplicate is
invalid. Wallet-private metadata uses a different prefix and is stripped before
export. Non-`vv:` metadata is bounded and non-authoritative. Metadata is not
part of a final transaction.

## Hash definitions

`SHA256` below returns the 32 digest bytes in normal SHA-256 byte order. A
domain shown with `NUL` includes one `0x00` byte after its ASCII text. Message
information keys are never hash inputs.
`vault-protocol/src/hash_domains.rs` defines each Vault-owned domain once;
domain version 1 is independent of the message and review schema versions.

- **Account ID**: `SHA256("vizor-vault/account/v1" || NUL ||
  dcbor([network:u8, account_index:u32, canonical_ufvk:text]))`.
- **Request hash**: `SHA256("vizor-vault/request/v1" || NUL ||
  dcbor([request_id, network, account_id, exact_pczt]))`.
- **Independent request hash (Hreq)**:
  `SHA256("vizor-vault/independent-request/v1" || NUL ||
  dcbor([operation_id,network,account_id,[[ordinal,child_id,child_hash],...]]))`.
  PCZT bytes are bound through the unchanged child request hash above.
- **Spend review**: `SHA256("vizor-vault/spend-review/v1" || NUL ||
  encode_review_cbor(review))`. The spend review schema is 1. The hash domain is independent of the schema number.
  The encoder in `vault-core/src/spend.rs::encode_review_cbor` emits a
  fixed 22-element canonical CBOR array without the review-schema
  version. It binds the request and account, transaction policy, scope, effects, sighash,
  verified inputs/outputs, fees, totals, required signatures, and resource
  usage. Its frozen enum discriminants are part of the preimage.
  The review output array includes every transparent output and only nonzero
  shielded outputs. Opaque zero-output counts are also absent from this
  encoding. The request hash in the array still commits to every byte of
  the PCZT, including zero-value outputs and their memo data. The native
  review checks the displayed opaque counts separately.

  Only inside this schema-1 array, assign consecutive integers starting at
  zero to each list below. These are local codes, independent of wire
  NetworkId and PoolId, including in nested coordinates.

  | Field | Values in order from zero |
  | --- | --- |
  | Network | Testnet, Mainnet |
  | Pool | Transparent, Sapling, Orchard, Ironwood, Quantum-Safe (signatures only) |
  | Input authorization | Required, preauthorized dummy |
  | Output role | External payment, owned external payment, owned internal, claimed own payment |
  | Address | Unified, Sapling, transparent, TEX, Quantum-Safe |
  | Receiver | Transparent, Sapling, Orchard, Quantum-Safe |
  | Memo | None, empty, text, arbitrary |

  Single scope is the one-element array `[0]`. The 22nd element is the
  transparent input array, in input order. Ordinary rows are
  `[input_index, prevout_txid, prevout_index, value_zat, pubkey_b33, scope, child_index, sighash_type, sighash_b32]`.
  A Quantum-Safe row is
  `[3, input_index, prevout_txid, prevout_index, value_zat, commitment_b32, key_index, bonsai_digest_b32]`.
  The first field is the local Quantum-Safe receiver code. The last field is
  the exact per-input v7 message from the Bonsai signer. Recompute every row
  from the retained child and require equality before signing. The child hash
  binds the remaining key origin data. Both kinds count as Transparent value.
  The tenth element of a v7 review is the Ironwood binding digest when
  present. Refuse a failed computation or a zero digest. Only members without
  an Ironwood bundle use 32 zero bytes.
- **Voting child review**: `SHA256("vizor-vault/voting-delegation-review/v1"
  || NUL || review_cbor)`. `governance/validation.rs::encode_review_into`
  emits the exact 20-element array `["voting_delegation", request_id,
  request_hash, network, account_id, branch, round_id, round_name,
  snapshot_height, raw_zat, delegated_zat, ballots, hotkey_address,
  hotkey_receiver, effect_hash, shielded_sighash, context_digest,
  "all_proposals", Ironwood_pool_id, 0]`.
  `context_digest` is SHA-256 of the exact canonical `vv:governance` CBOR
  value, excluding its key. `shielded_sighash` is the pinned PCZT
  `Signer::shielded_sighash()` on the field-resolved, verified V6 transaction.
  Keep this digest distinct from the transaction effect hash.
- **Independent review hash (Hreview)**:
  `SHA256("vizor-vault/independent-review/v1" || NUL ||
  dcbor([Hreq,purpose,members,aggregate]))`.
  Purpose is integer 1 payment or 2 voting delegation. Members are ordered
  `[[ordinal,child_id,child_hash,verified_member_review_hash],...]`.
  Payment aggregate is `[fee_zat,fee_above_standard,terminal_change_OR,
  total_leaving_zat,pools,intermediates,member_change_flags]`.
  Pools are `[[pool_id,input_zat,owned_output_zat,external_output_zat,net_decimal],...]`
  in canonical pool order; signed decimal text has no plus, leading zero or
  negative zero. Intermediates are `[[parent_ordinal,pool_id,action_index,value_zat],...]`
  in derived edge order. Flags are `[[ordinal,terminal_change_unusual],...]` in
  local order. Compute terminal flags after verified current-request consumption;
  retain raw member `change_index_unusual` separately. That display-only raw flag
  remains excluded from the unchanged schema-1 member CBOR/hash.
  Use one member and one flag per child in request order. Always include
  Transparent, Orchard and Ironwood, inserting Sapling second exactly when
  a member has a Sapling input. Sum verified inputs, owned outputs (including
  self-payments and consumed transparent intermediates) and other external
  outputs by pool. Ignore unclassified padding. Net is input minus owned
  output. Sum fees and OR the fee warnings. Total leaving is external output
  plus fees and must equal the sum of signed nets. A Quantum-Safe output is
  external Transparent output, including a claimed own payment. OR the terminal flags for
  the aggregate change warning. Each intermediate identifies its parent
  output and value in dependency order.
  Voting aggregate is `[election_round_id,round_name,snapshot_height,
  hotkey_address,hotkey_receiver,raw_amount_zat,delegated_amount_zat,ballot_count]`.
  All members share verified election/hotkey context, network and account; reject
  mixed payment/voting requests. Checked sums and current-request fact/review
  allocation bounds apply. No previous or future request facts enter Hreview.
- **TEX context**: `SHA256("vizor-vault/tex-account/v1" || NUL ||
  dcbor([network, account_index, account_id, transparent_pubkey65]))`. The
  public key is derived from the UFVK, not copied from the account QR.
- **Effect hash**: parse the exact PCZT, call `into_effects`, digest with the
  pinned Zcash `TxIdDigester`, then call `to_txid(version, branch, parts)`.
  This is the consensus transaction ID digest, not an SDK-domain hash. For a
  version 3 PCZT, rebuild the NU8 V7 effects from the Ironwood bundle and the
  post-quantum outputs, with transparent delta minus the paid value and fee delta
  minus the fee.

Public hex vectors come from the generated protocol fixtures and their
manifest. Do not hand-author or update digest hex in this document.

## Admission, refusal, and response handling

For signing, the Vault accepts `vv-round-request`. It refuses the
[retired flat request types](#refused-message-types). The UR type selects the decoder.
After selecting the expected family it validates the entire CBOR for
canonicality, resource bounds, defined keys and child shapes. Unknown
`vv-*` types, round PCZT encodings other than 1, 2 and 3, and consensus branches
this Vault does not support are refused before review
with local `UnsupportedVersion` (`23`) and the existing
`unsupportedRequestVersion` update guidance for Vizor Vault. Members on different
supported branches are `InvalidInput` (`1`). Other unsupported
UR types retain local `UnsupportedRequest` (`22`) and their existing guidance.
There is no fallback to an older namespace or decoder.

Network and account binding, ownership, proprietary metadata and policy must all
pass before review or authentication, except that post-quantum ownership is
[proven at signing](#coin-funded-version-7-members). If preparation
refuses a round, Vault signs zero times and emits no response QR for that
round. The refusal cannot revoke signatures or responses from earlier
independently approved requests. Other existing local refusals remain `InvalidInput`,
`ResourceLimit`, `BindingMismatch`, `NetworkMismatch`,
`OneTimeAddressVerificationDisabled` (`21`), `ConsensusBranchExpiry`,
`ExpiryOutOfRange` (`31`) and the [pool policy](#pool-policy) refusals.
Rust reserves status `19` as `UnsupportedSapling`. Both platforms map it to
the unsupported-address error, which Flutter handles as `unsupported_address`.
These statuses are local only.
Status 32 is retired and rejected as unknown; other statuses keep their values.
`PqTransparentNotOwned` (`33`) is the refusal at signing when the seed
does not own a claimed post-quantum key. `MultipleExternalRecipients` (`34`)
refuses a Quantum-Safe payment with a second external recipient.
`RetiredRequest` (`35`) refuses a [retired flat type](#refused-message-types).

Account and request admission supports account index 0 only. Shielded and
transparent ownership is re-derived from the selected account. Transparent
paths are `m/44'/coin'/0'/scope/child`, with coin 133 Mainnet or 1 Testnet,
scope 0 external, 1 internal, or 2 ephemeral, and non-hardened child below
`2^31`. Change claims, dummy classification, TEX linkage, round economics,
network, and post-authentication seed/passphrase identity are independently
verified. Fingerprints and path strings alone grant no authority.

Vault answers `vv-round-request` with one `vv-round-response` for the whole round.

The wallet claims exactly one pending request using the matching type and full
identity tuple, validates every binding and signature against its stored exact
request and original PCZT, rechecks owner/generation/pending state immediately
before commit, then atomically stores the result and accepted marker. Partial,
missing, duplicate, ambiguous, cancelled, completed, or late responses are not
adopted. There is no response ACK QR.

Persist the pending family, request identity, original inputs and local owner
generation before accepting a response. A round response matches operation
ID, network, account ID, Hreq and child count. Recompute Hreview locally.
Require the exact input kinds and counts. Hold an exclusive claim through validation
and application, including any Sapling proving and redaction. Cancellation,
replacement or owner change invalidates the claim. Only a still-current
claim may commit. Discard partial results on failure.

For Bonsai, reconstruct each signing message via the original PCZT's
`sign_bonsai` callback. Check the input index, funding key commitment and
public key and require `bonsai::is_canonical` for that key, digest and
signing context, including the smallest qualifying counters. For move-in and B of a linked TEX payment,
rebuild the NU8 V7 effects with transparent delta equal to the fee and fee
delta its negative. Use `V7SignatureHashes` with each indexed transparent
signable input and verify the low-S compact SIGHASH_ALL signature against
its corresponding key. Never accept on request hash alone.

### Pool policy

Vault applies this policy to every payment member as part of the admission
policy above, alongside the exact commitment, value-balance and binding checks.
A refusal precedes approval and protected key access for the refused round,
which signs zero times. Earlier rounds may already have produced signatures.
Governance members keep their Ironwood-only validator.

| Refusal | Core cause | Preparation cause | Status |
| --- | --- | --- | --- |
| NU8 Sapling output with another pool’s input | `SpendError::UnsupportedSapling` | `SigningRoundPrepareError::UnsupportedSapling` | `UnsupportedSapling` (`19`) |
| Positive Sapling output to an external recipient | `SpendError::SaplingExternalRecipient` | `SigningRoundPrepareError::ExternalSaplingRecipient` | `ExternalSaplingRecipient` (`27`) |
| Orchard net inflow | `SpendError::OrchardInflow` | `SigningRoundPrepareError::OrchardInflow` | `OrchardInflow` (`28`) |
| New Sapling funds | `SpendError::SaplingNewFunds` | `SigningRoundPrepareError::SaplingNewFunds` | `SaplingNewFunds` (`29`) |
| Payment and voting-delegation members in one request | Purpose mismatch between current-request members | `SigningRoundPrepareError::MixedPurpose` | `MixedPurpose` (`30`) |

`MixedPurpose` is a local preparation status, with no QR wire-format change.
It prevents signing the refused round; it does not revoke signatures or
responses already produced for an earlier round of that request.

**Orchard.** Verified Orchard output value must not exceed verified Orchard
input value ([ZIP 2006](https://zips.z.cash/zip-2006#consensus-rules), in force
from NU6.3). The rule applies to every request on every supported branch,
NU6.3, NU7 and NU8, whatever pool funds it. Orchard inputs may fund their own
change, and zero padding is not net inflow. A violation is refused as
`OrchardInflow`. Proof extraction alone does not establish this consensus
condition.

**Sapling sources.** Every real Sapling spend must belong to the selected
account's Sapling DFVK at its external or internal scope and carries neither a
proof-generation key nor a signature in the request; otherwise the member is
refused as `BindingMismatch` (`3`). A zero-valued spend that carries both is a
preauthorized dummy that Vault verifies and does not sign. A nonempty Sapling
bundle whose spends total zero, or whose output value exceeds its input value,
is refused as `SaplingNewFunds`.

On NU8, Vault also enforces the [ZIP 219](https://zips.z.cash/zip-0219)
wallet creation rule at authorization. A transaction containing any Sapling
output, including zero-value padding, cannot also spend a transparent input
or a real Orchard or Ironwood input (`UnsupportedSapling`). This applies per
member, even when Sapling spends cover every Sapling output. A required
signature counts even on a zero-value note. The only outside-pool exception
is a zero-value Ironwood spend verified as `PreauthorizedDummy` (including
the dummy nullifier, randomized key and signature checks). This permits the
receiving Action in a Sapling-source [ZIP 318](https://zips.z.cash/zip-0318)
migration without requiring every withdrawal to follow that schedule.
This additional restriction does not apply before NU8 or to a transaction
without Sapling outputs. The nonnegative pool balance rule still applies.

**Sapling destinations.** With positive Sapling input, funds may reach only:

- Sapling outputs owned by the selected account, without new Sapling funds;
- owned or external Ironwood outputs;
- positive P2PKH or P2SH transparent outputs.

Sapling cannot fund Orchard outputs, even to an owned address: that is Orchard
net inflow. A positive Sapling output to another recipient is refused as
`ExternalSaplingRecipient`.

**Owned zero padding.** With positive Sapling input, every Sapling output,
every Orchard output and every zero-valued Ironwood output must be proven owned
by the selected account's viewing keys. Zero-valued Orchard and
Ironwood outputs require complete recipient and memo review, except for the
narrowly verified Orchard counterpart below. Foreign padding, other opaque
padding and any opaque Ironwood padding are refused as `BindingMismatch`
(`3`). A foreign Orchard output is refused the same way even when other
Orchard inputs keep its pool balance nonnegative. A zero-valued transparent
output is refused as `InvalidInput` (`1`).

**Unrecoverable Orchard counterpart.** With positive Sapling input, a zero
Orchard output may remain opaque only when its own Action has a positive,
unsigned Required input proven owned by the selected base account FVK at
External scope; canonical flags disable cross-address transfers; the existing
same-expanded-receiver, ownership, note, nullifier, randomized-key, cv_net and
cmx checks succeed; explicit output recipient, value and randomness are
present; and no user address is supplied. Vault attempts bounded, read-only
memo recovery from that Action's explicit fields and original ciphertext.
Recovery success never qualifies: a recovered empty memo takes the ordinary
complete-review path, while a recovered nonempty encrypted candidate is
refused. Supplied memo plaintext retains ordinary complete review and cannot
disappear into an opaque count when display facts are incomplete. Every
opaque counterpart must independently satisfy these conditions; an aggregate
count cannot establish qualification.

An admitted unrecoverable counterpart remains an opaque zero-output count;
Vault invents no memo, recipient display row or dependency-edge authority.
Verification proves zero value and the selected account's same expanded
receiver, not that the ciphertext is random, empty or benign. Deliberately
unrecoverable ciphertext can still carry arbitrary bytes within the existing
bounds. The immutable original request and transaction/signature checks bind
those exact bytes. All existing limits and the external Sapling, new Sapling
funds, Orchard net inflow and direct shielded-to-TEX refusals remain.

The pinned Sapling builder pads every nonempty bundle to at least two outputs,
and its automatic padding outputs cannot be proven owned. A producer therefore
adds explicit owned zero-valued Sapling outputs up to that minimum; omitting
them is not a safe optimization. Ironwood keeps the builder's default
two-action padding, filled with explicit owned outputs; its dummy spends are
preauthorized by the producer's I/O finalizer, not signed by Vault.
`BundlePadding::UNPADDED` exists only for the Orchard-family target minimum.
NU6.3 Orchard targets require the wallet-controlled change-output producer
rather than the ordinary output API; that producer adds owned zero-spend
authorizations.

**TEX.** Producers must retain the original canonical recipient spelling in
`user_address` on every external transparent output. Only verified owned
outputs may omit it. The signer checks canonical encoding, network and script
agreement. TEX and ordinary P2PKH spellings can describe the same script, so
the source rule applies to declared TEX addresses. The signer cannot infer an
original TEX spelling replaced by a matching ordinary address.

A TEX output is admitted only from a transparent-only source. If any
Orchard, Ironwood or Sapling input contributes value, a TEX output is refused
as `InvalidInput` (`1`); there is no direct shielded-to-TEX payment.

See [account profiles](../../docs/SECURITY.md#account-profile-and-disclosure) and
[Quantum-Safe keys](#quantum-safe-keys) for receive addresses. All note commitments, values,
nullifiers, randomized keys, required signature coordinates and the existing
resource/fee/binding checks remain mandatory.

### Quantum-Safe outputs (version 7)

An ordinary round member may be a ZIP 374 version 3 PCZT for a version 7
transaction on NU8. It spends exactly one source class, either Ironwood
notes of the selected account, 1–16 Quantum-Safe coins or 1–20 ordinary
P2PKH coins. An
allocation-free structural pass bounds every collection before the upstream
parser runs, and the parsed fields must re-encode to the exact request bytes.

- The global is version 7 with its group ID, the NU8 branch and the selected
  network's coin type, lock time 0, no ZIP 233 NSM amount (`zip233_amount != 0`
  fails closed with `PqError::Unsupported` / `vault_unsupported_request`), no
  modifiable flag and no proprietary field. The NU8 expiry rules apply.
- NU8 v7 `(bundleType, bundleVariant)` admission is whitelisted to `(0, 0)`,
  `(2, 0)`, `(3, 0)`, `(4, 0)`, `(5, 0)`, and `(6, 0)` — rejecting `(1, 0)`
  (Coinbase) and any unknown pair — and requires `sighash variant 0`. The
  explicit fee `(5, 0)` is bound into `Hreview` and `total leaving`.
- v4 (Sprout) transactions, `dummy_sk`, and unsupported OrchardZSA asset fields
  fail closed.
- Sapling and Orchard bundles are forbidden. Ironwood-funded members pay
  Quantum-Safe outputs and have no ordinary transparent output.
  The Ironwood bundle has canonical flags. Every unsigned
  spend is the selected account's note with a nonzero randomizer and is a
  required signature. A signed spend must be zero-valued padding with a valid
  dummy identity.
- Ironwood outputs follow the ordinary rules: owned by scope, or external
  with a matching `user_address`; zero padding stays an opaque count and may
  not hide a nonempty memo.
- Each Quantum-Safe output is a nonzero Transparent-pool output with the
  Quantum-Safe address and receiver kinds. Its receiver is the 32-byte key
  commitment and its address the single-receiver Quantum-Safe encoding. An
  output with a ZIP 333 key origin carrying this account's seed fingerprint
  must name the account's receiving key 0 and list the key the output pays;
  review refuses it otherwise. Origins of another seed or another ZIP are
  ignored, so such an output is an external payment. A claimed output's role is
  claimed own payment, which counts in external payment and external debit.
  Signing derives every claimed key from the seed before the round's first
  signature and refuses a false claim with `PqTransparentNotOwned` (`33`).
- At most one output, Ironwood or Quantum-Safe, has the external payment
  role; a second is refused before review with `MultipleExternalRecipients`
  (`34`), as for [Quantum-Safe funds](../../docs/SECURITY.md#one-external-recipient-per-quantum-safe-payment).
- Coin-funded members follow the same ownership and output checks as
  [post-quantum payments](#coin-funded-version-7-members), with no funding
  transactions in the round. Wallet retains local spent-coin verification.
  A false spent amount can misstate the displayed fee, but the v7 signature
  commits to all spent coins and fails against the real value. Verify each
  Bonsai signature with the original input, key commitment, message and
  canonical counters. Ordinary inputs require compact low-S v7 SIGHASH_ALL.
- Ordinary outputs come first in Transparent coordinates. Quantum-Safe
  indices start at the number of ordinary outputs. A scope-2 output of a
  Quantum-Safe spend requires the linked TEX edge to the matching v7 child.
  Verify the parent txid, index zero, exact key, script, value and expiry.
  Reject either leg alone. Other Quantum-Safe outputs of the parent must
  claim this account's keys and still count as leaving.
- The review's effect hash is the V7 transaction ID. Use the pinned NU8
  conventional fee for warnings. For a Bonsai spend, resource actions count
  Ironwood actions plus the larger of coin count and public output count.
  Fee weight for long signatures does not allocate additional actions. Each
  spend signature signs its own action digest. A response is verified by
  applying each signature to the original version 3 request.
- A version 3 member outside this shape is `InvalidInput` (`1`), not a newer
  encoding; a spend of another key's note is `BindingMismatch` (`3`).

## Release maintenance

After first release, a semantic wire-format change uses a new UR type name.
No version number is embedded in the message body, metadata or hash
preimage. Keep the [hash domains](src/hash_domains.rs) fixed, including each
`/v1` suffix and the trailing NUL.
Consensus transaction/PCZT versions and native bridge/DB schema versions are
separate contracts. Compatibility work follows the
[current-contract policy](../../docs/SECURITY.md#current-contract).
