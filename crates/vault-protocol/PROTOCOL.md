# Vault protocol v1

This document is the SDK contract for protocol namespace `vv`. The namespace
comes only from `vault_protocol::PROTOCOL_NAMESPACE`; applications and fixture
producers must not duplicate it. The namespace grammar is 2 to 8 lowercase
ASCII letters, digits or hyphens,
starting and ending with a letter or digit. The current UR types are:

- `vv-account`
- `vv-round-request` / `vv-round-response`
- `vv-pq-request` / `vv-pq-response`, experimental; see
  [post-quantum transparent messages](#vv-pq-request-and-vv-pq-response)

The families above are the SDK codecs. The Vault accepts `vv-round-request` for
signing intake, and `vv-pq-request` on either network without a signing setting. The retired flat
`vv-sign-*` and `vv-batch-*` types have no codec and are refused; see
[Refused message types](#refused-message-types).

`ur:bytes`, numeric message kinds, account pairing envelopes, the retired
standalone linked-TEX wire family, transparent-operation messages and
independent-spend-bundle wire messages are outside v1. A [linked TEX payment](#linked-tex-payment)
travels inside `vv-pq-request`.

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
and invalid on account and round-response bodies. Round children and
post-quantum messages reject all information keys.

Ordinary and post-quantum signing share a 128 KiB body limit in both
directions. Each ordinary PCZT is at most 64 KiB. A post-quantum request
allows 8 KiB across both PCZTs when linked, or 8 KiB for a single PCZT. A parser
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
is at most 57,570 canonical bytes and 96 primary frames; a
[post-quantum response](#vv-pq-request-and-vv-pq-response) is at most
131,072 bytes and 219 primary frames. A round uses that larger budget only
when a verified member requires a Bonsai signature. Wallet selects the
receiver limit from the pending request before the first fragment. A response
cannot raise its own receiver limit. Enforce the content limit again on the
decoded response and require exact coordinate equality.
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
network when the user chooses Quantum-Safe keys, and then sends keys 0 and 1
under fresh purpose-6 authorization. The plain choice remains available on
Testnet and Mainnet with verification-only account authorization (kind 8).
The separate key-0 receive address is prepared during viewing
installation and disclosed by viewing export kind 3 without a seed read or
fresh authentication; no account keys are cached for either export.

A wallet must give out only key 0's Quantum-Safe receive address. It watches
one key beyond the last paid index, so the two exported keys cover payments
to key 0. Funding key 1 would require the wallet to watch key 2.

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

### `vv-pq-request` and `vv-pq-response`

One approval for an experimental post-quantum transparent transaction, available on
[Mainnet and Testnet](../../docs/SECURITY.md#experimental-post-quantum-transparent-signing).
[`vault_core::bonsai`](../vault-core/src/bonsai/mod.rs) reviews and signs the request.
A *payment* spends 1 to 16 post-quantum coins. It may shield value to the account
itself and pays at most
[one external recipient](../../docs/SECURITY.md#one-external-recipient-per-quantum-safe-payment)
in any pool: a transparent, Quantum-Safe or Ironwood address (status `34`).
A *move-in* spends 1 to 20 ordinary transparent coins of the account. Its transparent
outputs return only to the account; its post-quantum outputs pay the account's key 0,
another wallet's post-quantum address, or both. One that pays another wallet is
reviewed as a send; it is still a move-in on the wire.
These families are separate from signing rounds and change none of their types
or limits. A scanned header is classified for native code as the round message
in the same role, so a request takes the round's native route and a response is
refused as a round response is.

Request: `{2:request_id b32, 3:network u8, 4:account_id b32, 5:pczt bstr,
6:funding [bstr], 7?:tex_child bstr}`. `pczt` is an unsigned ZIP 374 version 3 PCZT of at most 8 KiB.
For a payment, `funding` holds the consensus-encoded transactions that created the spent coins, of
at most 56 KiB each: every one once, in the order in which the inputs first spend
from them. For a move-in it is empty. Keys 2–6 are required. Key 7 appears only
in a [linked TEX payment](#linked-tex-payment).

A wallet may empty the `scriptSig` of every input of a funding transaction. Its
transaction ID still proves what it created, because a version 7 ID covers no
`scriptSig`. Each post-quantum `scriptSig` is about 7.9 KB, and a request that has them
may exceed the selected QR profile even with fewer than 16 inputs.

Response: `{2:request_id b32, 3:request_hash b32,
4?:[[input_index u32, signature b7812]],
5?:[[pool u8, input_index u32, signature b64]]}`. It has key 4 for a payment or
key 5 for a move-in, and both only for a linked TEX payment. It never carries a PCZT.

- Key 4 has one entry per input, in input order. The canonical body is 7,890 bytes for
  one input, 15,707 for two and 23,524 for three. At the round response's 600 and
  200-byte pieces they take 14 and 40, 27 and 79, and 40 and 118 frames; one input also
  has a 100-byte cycle of 79 frames. Sixteen inputs produce 125,145 bytes and 209
  primary frames. This response has no coarser cycle.
- Key 5 has one entry per input, in input order, as a round response would: pool 1
  and a compact low-S ECDSA signature with `SIGHASH_ALL`. The canonical body is 142
  bytes for one input and 1,453 bytes for 20. The 20-input response generates
  3, 8 and 15 frames at the round response's 600, 200 and 100-byte pieces;
  Flutter selects 3 then 8. The one-input response generates 1 then 2 frames:
  the duplicate 1-frame 200-byte cycle is omitted, so its coarser cycle uses
  100-byte pieces.

#### Linked TEX payment

A payment A from post-quantum coins to a TEX address goes through an
intermediate output that a transparent payment B then spends. Wallet sends
both as one request, and Vault returns both transactions' signatures after
one review and one approval, like the members of an ordinary linked-TEX
round.

- Keep keys 2–6 of the payment A unchanged. Key 7 is the exact unsigned
  PCZT of B. Both PCZTs are ZIP 374 version 3 for NU8, with the same nonzero
  expiry, and together at most 8 KiB. Wallet must explicitly select
  `TxVersion::V7` for B, which has only transparent value. Both transactions
  together have at most 16 outputs, the intermediate included.
- A spends post-quantum coins to one owned ephemeral P2PKH (scope 2) at
  output 0. Any other output of A must be a post-quantum payment claiming
  this account's keys. B has exactly one ordinary `SIGHASH_ALL` input that
  spends A's v7 effects ID at index 0, with the same derivation, script and
  value. Its sole output pays a positive amount to the P2PKH script of its
  canonical TEX `user_address`. Anything else is refused before review.
- The response has key 4 for A's inputs and key 5 with exactly one entry,
  B's input 0. B's signature adds 71 bytes: 7,961 bytes for one Bonsai input
  and 125,216 for sixteen. One input takes 14, 40 and 80 frames at 600,
  200 and 100-byte pieces. Sixteen inputs take 209 primary frames with
  no coarser cycle.
- A linked response binds only its linked request, and a request with key 7
  is answered only by a response with both keys. Wallet verifies each
  signature against its retained PCZTs, completes both transactions, and
  submits A before B. On interruption Wallet resends the same request, which
  requires a new review and approval.

Both families use the post-quantum transport limits. A request keeps one
fragment geometry for the entire scan.

Review refuses, without the seed, and signing refuses again:

- a mismatch with the selected network or account in the envelope or key origins.
  Version 3 has no network byte and Regtest shares Testnet's coin type, so a Regtest
  PCZT is the same bytes as a Testnet one and is reviewed as Testnet; its coins are
  not Testnet coins;
- any other input count or funding, inputs of both kinds, any bundle but a payment's
  Ironwood bundle, a proprietary or unknown field, a transparent or post-quantum
  signature, a lock time, a ZIP 233 amount, a modifiable flag, a post-quantum
  output's user address or more than four key origins on one, a post-quantum input
  with an input script, a post-quantum coin whose script body is not one Bonsai key
  (42 bytes) or an output whose body, when present, is not 42 bytes long, a non-final sequence,
  a nonstandard script, more than 16
  outputs counting two for an Ironwood bundle, or a zero transparent or post-quantum
  output;
- an encoding that differs from upstream's own encoding of the parsed PCZT;
- a null or repeated outpoint, or a post-quantum coin that its funding transaction
  does not contain;
- a post-quantum input without exactly one key origin, or whose origin names another
  seed, a ZIP other than 333, a coin type other than the selected network's (133 Mainnet, 1 Testnet), an account or scope
  other than 0, or a scheme or mode other than regular Bonsai;
- an output origin for this account's seed under ZIP 333 that fails the same checks,
  names a key the output does not pay, or has a key index above every spent key's.
  ZIP 374 has a signer ignore origins of other seeds or ZIPs, so review does, but a
  post-quantum origin of any seed whose coin type is not the PCZT's is refused, as
  upstream's parser refuses it;
- a transparent output with BIP 32 derivations, unless the request is a payment and
  the output has exactly one, which proves the address the account's own as a
  move-in's input is proven below;
- expiry 0, above 499,999,999, or below the selected network's NU8 height.

A post-quantum output's body, when present, establishes less than a key. Vault checks
only that it is 42 bytes long. Upstream's parser checks that it matches the output's
commitment and that the key of every origin on the output is in it. Review shows
each post-quantum output by the address of its commitment. Only an output
that claims one of this account's keys must be the single-key output of that
key, which signing re-derives. Vault checks any other output's body for size
and commitment without interpreting it as a key.

An Ironwood bundle may pay external receivers or return value to the account. Vault requires
the upstream form after IO finalization and before proving.

- The bundle has two actions, flags `7`, note version 3, an anchor and a
  binding key. It carries no proof, address text or derivation.
- Each action includes a 64-byte dummy spend signature and no dummy key.
  Vault verifies each dummy's identity and authorization under the
  [shielding policy](../../docs/SECURITY.md#experimental-post-quantum-transparent-signing).
- Every spent note has zero value. The commitments must match the stated values.
- At least one output has value. For each funded output verify the note
  commitment from the receiver, value, rseed and spend nullifier. Authenticate
  its version 3 ciphertext and require the canonical empty memo.
- The account's external or internal Orchard incoming viewing key must open
  every funded note to its own addresses. Only these returns count as kept.
  Require the canonical empty memo even for zero-value notes those keys open.
- Show each other funded note as a recipient with the full single-receiver UA
  and amount. Include it in the send headline and total leaving. A payment
  to an external Ironwood receiver permits no other external output in any
  pool, even to the same address (status `34`).

A move-in is also refused for:

- an input that is not a nonzero P2PKH coin with `SIGHASH_ALL` and exactly one BIP 32
  derivation, or whose derivation does not name the account's seed fingerprint and
  one of its [transparent paths](#admission-refusal-and-response-handling);
- an input whose script, or whose listed key, is not that of the key which the
  account's public key gives at that path;
- a post-quantum output whose origin names this seed's ZIP 333 tree with a key
  index other than 0, the only key that a restored wallet is sure to watch (an
  output without such an origin is an external payment);
- more than one post-quantum output without a claim on this account
  (status `34`), including repeated recipients;
- a transparent output to any address that is not an input's.

A key origin claims that the account owns the coin or output it is on. Signing
also re-derives each claimed key and refuses if one does not own what it is on.
Review omits only verified zero-value Ironwood padding. It shows every other
output with its address and amount. An output claiming this account's external
(scope 0) post-quantum key is a payment to your own address, not change or a
verified return. It counts as a recipient and in total leaving; proven transparent
and shielded returns count as kept. Total leaving is spent value less those proven
returns, including own-address post-quantum payments and the fee. The fee itself
is spent value less outputs on each leg. A linked TEX review shows
B's output as the headline, adds both fees, and excludes the intermediate
from recipients, kept and terminal outputs. Its review content carries
`linked_tex: {intermediate_zat, transfer_fee_zat, payment_fee_zat}`, which is
null for every other action, so no reader derives a fee from the outputs. The output list is A then B. Move-in remains its own action and shows
the own-address payment in its headline, unless a post-quantum output pays another
wallet: then the action is send and the headline counts every recipient and
own-address payment.

Vault currently admits only account 0 / scope 0 origins and re-derives only
external post-quantum keys. A request can encode a scope-1 origin, but Vault
refuses it for this account under ZIP 333; no scope-1 return is proven or
supported. See [why](../../docs/SECURITY.md#experimental-post-quantum-transparent-signing).
A post-quantum or shielded output is shown as the unified address of its one receiver.
The version 1 review hash binds these derived roles, action and totals as well as
the request, so an approval under the previous own-key accounting cannot be reused.

### Refused message types

The flat `vv-sign-request`, `vv-sign-response`, `vv-batch-request` and
`vv-batch-response` types are retired and the SDK has no codec for them. The
Vault recognizes their UR headers without decoding the body, refuses them with
`UnsupportedRequest` (`22`) before review or protected retrieval, and never
emits them. Batch signing is a multi-member `vv-round-request`. Vizor builds
each member in its own process (request ID, network, account ID, PCZT and
request hash) and exports only the round.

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
- **Post-quantum request hash**:
  `SHA256("vizor-vault/pq-transparent-request/v1" || NUL ||
  dcbor([request_id, network, account_id, exact_pczt, [funding, ...]]))`.
  For a linked TEX payment append B's exact PCZT bytes to this array.
- **Post-quantum review**:
  `SHA256("vizor-vault/pq-transparent-review/v1" || NUL ||
  request_hash || spend_kind_u8 || digest_count_u32_be || signature_digests ||
  input_value_u64_be || fee_u64_be ||
  expiry_u32_be || action_u8 || headline_value_u64_be || recipient_count_u32_be ||
  kept_value_u64_be || total_leaving_u64_be || output_count_u32_be || outputs)`.
  Spend kind is `1` for post-quantum inputs, `2` for a move-in (transparent inputs,
  whether its action is move-in or send) or `3` for a linked TEX payment,
  with one 32-byte signature digest per input, in input order; kind `3` lists A's
  inputs, then B's one input. Action is `0` send,
  `1` move-in, `2` move-out, `3` shielding or `4` TEX payment. Each output is
  `kind_u8 || role_u8 || value_u64_be || address_length_u32_be || address_utf8`,
  with kind `1` transparent, `2` post-quantum, `3` a transparent address proven
  the account's own, `4` shielded to the account, `5` ephemeral or
  `6` external Ironwood payment. Role is `0` recipient,
  `1` own-address payment, `2` verified return or `3` intermediate. The address length counts UTF-8
  bytes. This hash stays on the device.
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

For signing, the Vault accepts `vv-round-request` and, under its
[own conditions](#vv-pq-request-and-vv-pq-response), `vv-pq-request`. It refuses the
[retired flat request types](#refused-message-types). The UR type selects the decoder.
After selecting the expected family it validates the entire CBOR for
canonicality, resource bounds, defined keys and child shapes. Unknown
`vv-*` types, and round PCZT encodings other than 1, 2 and 3, are refused before review
with local `UnsupportedVersion` (`23`) and the existing
`unsupportedRequestVersion` update guidance. A `vv-pq-request` whose PCZT is not
ZIP 374 version 3 is refused before review with `UnsupportedRequest` (`22`). Other unsupported
UR types retain local `UnsupportedRequest` (`22`) and their existing guidance.
There is no fallback to an older namespace or decoder.

Network and account binding, ownership, proprietary metadata and policy must all
pass before review or authentication, except that post-quantum ownership is
[proven at signing](#vv-pq-request-and-vv-pq-response). If preparation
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

Account and request admission supports account index 0 only. Shielded and
transparent ownership is re-derived from the selected account. Transparent
paths are `m/44'/coin'/0'/scope/child`, with coin 133 Mainnet or 1 Testnet,
scope 0 external, 1 internal, or 2 ephemeral, and non-hardened child below
`2^31`. Change claims, dummy classification, TEX linkage, round economics,
network, and post-authentication seed/passphrase identity are independently
verified. Fingerprints and path strings alone grant no authority.

Response families are paired by kind name. Vault answers `vv-round-request` with
`vv-round-response`, and `vv-pq-request` with `vv-pq-response`. A round retains its
selected family for every member. There is no v1 reader for the old `zos` format.

The wallet claims exactly one pending request using the matching type and full
identity tuple, validates every binding and signature against its stored exact
request and original PCZT, rechecks owner/generation/pending state immediately
before commit, then atomically stores the result and accepted marker. Partial,
missing, duplicate, ambiguous, cancelled, completed, or late responses are not
adopted. There is no response ACK QR.

Persist the pending family, request identity, original inputs and local owner
generation before accepting a response. A round response matches operation
ID, network, account ID, Hreq and child count. Recompute Hreview locally.
A PQ response matches request ID and recomputed request hash, which binds
network, account, PCZT and ordered funding. Require the input family and
exact count from that original. Hold an exclusive claim through validation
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
  network's coin type, lock time 0, no ZIP 233 amount, no modifiable flag and
  no proprietary field. The NU8 expiry rules apply.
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
  [post-quantum payments](#vv-pq-request-and-vv-pq-response), with no funding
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
