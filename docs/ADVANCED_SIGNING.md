# Advanced offline signing contract

This specification defines the boundary for advanced Haze PCZT profiles. It
does not advertise unfinished profiles as supported. Physical acceptance and
the basic MVP retain their requirements in [Product acceptance](PRODUCT_ACCEPTANCE.md).

## Responsibilities

| Online wallet | Haze |
| --- | --- |
| Interpret payment requests, including ZIP 321 | Connect a local account through deliberate QR account export |
| Select coins, receivers and supported transaction construction | Check account/network and the locally admitted PCZT profile |
| Supply the exact bounded signer PCZT and required context | Verify input/change ownership, commitments and transaction effects |
| Generate proofs, finalize and broadcast | Derive and display the immutable transaction review |
| Observe chain state and recover submissions | Bind deliberate approval and native protected access to the same request |
| Verify signatures against the original PCZT | Return the complete required signature set through QR |

Haze does not accept payment URIs or reinterpret a host payment intent. Auxiliary
address/derivation metadata is checked against the actual transaction, never
trusted as evidence of ownership or user approval. Signed is distinct from
submitted and confirmed.

## Current admission

| Profile | Current software scope |
| --- | --- |
| Ordinary | Testnet, ZIP 32 account zero, V6/NU6.3, Ironwood only; one real input, one external recipient and owned change |
| Multiple recipients | Same testnet/account/version baseline; one real Ironwood input, two to four external recipients and one owned internal change output |
| Independent batch | Explicit separate profile; two to four ordinary transactions and one complete response |
| Mixed pool | Dedicated Rust/native owner and Android/iOS one-app software lanes pass; dynamic private-companion application acceptance remains pending |
| Linked TEX | Protocol/core implementation exists; full native/app/companion admission is unfinished |

The account export's current UFVK is Orchard-only. A protocol `PoolId` variant
or upstream builder feature does not prove that Haze derives that pool's keys,
verifies its real inputs, supports its signatures or admits its transactions.
Receiver composition in a Unified Address is distinct from input/output pool
composition in a transaction.

The first closed mixed-pool implementation target is one real Orchard input
and one real Ironwood input, with two actions per pool, zero-valued Orchard
outputs, and one external recipient plus internal change in Ironwood. The same
local Orchard FVK verifies both pools; this target does not require an expanded
UFVK. Sapling and general transparent input combinations remain unsupported.
The ordinary path rejects this target;
the dedicated mixed-pool native owner retains its separate profile. The manual
request chooser exposes this explicit profile and native account export declares
its capability. These development paths do not establish paired application
availability or physical acceptance.

## Mixed-pool capability agreement

The fixed mixed profile uses bit `1 << 2` (`SIGN_MIXED_POOL_V1`) in the existing
account export capability field. Protocol version one and its eight-element
CBOR account envelope remain unchanged. This bit names only the closed profile
above; it does not admit arbitrary pool combinations or PCZT shapes.

Pairing requires the existing receive-verification and Ironwood-signing bits
(`3`). A peer may additionally declare the mixed-profile bit (`7`). Known but
incomplete subsets and unknown bits are rejected at account admission. Mixed
preparation requires the explicit mixed bit from the same authoritative native
account/binding snapshot; it never infers support from ordinary signing or
falls back to that profile. Store and revalidate the actual declared bits.

Capabilities are routing and admission metadata, not secrets, authentication
or signing authority. Local native/core validators and deliberate protected
authorization remain mandatory. Account commitment is derived from network,
account index and canonical UFVK, independently of capabilities. Adding the bit
changes account-export bytes and QR frames, but not the same account commitment
or transaction PCZT, effects, signatures or proofs.

The native vault now exports capability bits `7`. Its separate advanced account
golden preserves the baseline account's network, index, fingerprint, UFVK and
commitment; only its declared bits and encoded bytes change. The immutable
capability-`3` fixtures and private baseline pairing remain unchanged. An explicit
advanced account-QR verifier checks the new golden without rewriting historical
ordinary vectors. A capability declaration does not establish paired application
acceptance.

## Mobile mixed-profile ownership

Both platform bridges admit `startVaultMixedPoolReviewScan` with exactly
`{version:1,id}` and return the same id, a native viewing handle and
`profile:"mixed_pool_v1"`. Camera permission, active private presentation and
exclusive custody admission precede protected retrieval. The dedicated
`haze_vault_begin_mixed_pool_review_scan` primitive derives the account from the
protected vault and retains the mixed profile in the shared immutable owner.

`approveVaultMixedPoolReview` requires exactly `version`, `id`, `handle`,
`profile`, `requestDigest`, `reviewHash` and `effectHash`, with the exact mixed
profile name. Generic ordinary approval rejects this profile. Native approval
must match the stored profile and every original binding before fresh protected
access. It uses the fixed ordinary-shaped 128-byte C binding; the retained
validated request selects the signing implementation. The caller cannot replace
its transaction or widen its pool policy.

The original 120-second deadline, one-use completion, native-only protected
material, response conversion and exact-owner hidden acknowledgement apply
unchanged. The Flutter review derives both input pools, recipient, change, fee,
total debit and public cross-pool balances from that native result.

At code checkpoint `ead2b87`, both one-app lanes pass using the public synthetic
vault and injected decoded camera input. Each captures both actual response QR
frames, decodes their pixels and independently verifies the complete signature
set against the pinned proven original PCZT before final extraction. These app
lanes reuse the fixture's existing proofs; fresh proof generation from a dynamic
private-companion request remains a separate acceptance step.
The Android lane also passes its common basic application regressions; the
separate iOS native lane passes 227 cases. These results do not establish sensor
acquisition, operating-system authentication, physical custody, distribution or
dynamic private-companion application acceptance.

## Companion mixed request verification

The private companion's typed mixed request adapter reads account source, UFVK,
account commitment and declared capability bits in the same native database
snapshot. Only an admitted testnet account-zero Offline binding with the mixed
bit can prepare this profile. Persisted Flutter account flags do not supply this
authority, and a capability-`3` account cannot enter mixed preparation.

Preparation retains the wallet's original PCZT privately and derives the compact
signer request from it. The core validates the closed mixed shape. The companion
then checks the exact unsigned Orchard and Ironwood locations and randomized
keys against the reviewed real inputs. Restoring the original anchors to the
compact view must reproduce both the original transaction effects and shielded
sighash. Missing anchors, extra inputs or outputs, unsupported pools and a
different required signature set fail closed.

Response verification consumes the retained request on success or failure. It
revalidates the original digest, immutable review and request binding, requires
the complete canonical signature set, applies every signature against the
original PCZT and checks the resulting effects again. Only this verified value
can enter the existing one-use proof and finalization pipeline. Request IDs and
QR equality alone cannot authorize a response.

This adapter supplies no proposal selection, online QR session, application
availability, durable mixed operation or broadcast route. The existing ordinary
proposal owner rejects mixed requests explicitly. Native adapter tests and
canonical fixtures do not establish full companion application acceptance.

The excluded mixed-pool software lane connects an actual Android or iOS signer
app to the private companion's native request owner. After synthetic vault
restoration, the worker imports the capability-7 public account, prepares a fresh
request and retains its original PCZT. The app displays the validated pool
amounts, signs natively and presents response QR frames. Independently decoded
app screenshots must reconstruct that exact response before the worker verifies
its signatures, generates a fresh proof and extracts the final transaction.

Completion requires a hash-bound acknowledgement of the worker's finalized
receipt, worker exit, retirement of the exact native response file, explicit
app handoff and return to locked Home. Both app artifacts and source snapshots
are pinned. The iOS test pins the target data container only after readiness in
the fresh namespace because XCTest may reinstall the target before launch.
Replacing that pinned container fails closed. This test channel is excluded
from production and does not add a product transport.

These lanes use injected decoded request frames and synthetic custody. They
exercise actual response pixels and fresh native-worker finalization, while full
companion Flutter UI, durable mixed execution, camera sensors, OS key-access
authentication and physical acceptance remain separate requirements. The worker
does not sync, contact an RPC endpoint or broadcast a transaction.

## Linked-TEX account authority

The closed linked-TEX profile uses its own `TexAccountExtension` message and
`TexCapabilities::SIGN_LINKED_TEX`. It does not add an ordinary account capability
bit or infer transparent authority from the Orchard-only UFVK. The ordinary
account export remains unchanged at capability bits `7`.

Native vault derivation must construct the ordinary account commitment and the
testnet BIP44 transparent account-zero public key from the same protected seed. A consuming review-context helper keeps these two identities together.
Host-provided extension fields cannot replace that local derivation. The extension
contains viewing and routing data and grants no signing permission by itself.

The native source defines a separate `linked_tex_v1` owner. Its review envelope
contains only `ok`, `handle`, `profile`, `review`, `linkedDigest` and `reviewHash`.
Approval uses the distinct 96-byte `HazeNativeLinkedTexBinding`: the handle,
linked digest and complete-pair review hash. It does not invent a parent ordinary
request digest or transaction effect hash. Existing ordinary, mixed and independent
batch entry points cannot adopt this review.

The native protected-payload ABI supplies separate extension export and linked
scan entry points. One-use completion revalidates both transactions after fresh
protected retrieval and returns the complete response. Rendering requires the
exact validated funding signature location, both child review hashes, payment
input zero and `SIGHASH_ALL`, canonical encoding and the committed response hash.
The original 120-second owner deadline and exact cancellation still apply.

Host tests exercise same-seed extension derivation, distinct linked scan and
approval, complete-pair signing and one-use response rendering. The actual host
C ABI also creates a fresh response from the public native-vault fixture. The
online verifier independently checks signatures against both original PCZTs,
generates a fresh funding proof and extracts both complete transactions. Fixture
integrity checks require the exact artifact set, file hashes, fixed request IDs
and complete bindings; a pre-generated fixture response cannot stand in for a
captured response. These checks establish software behavior with synthetic keys.

Platform protected-store integration, deliberate extension reveal, application
review and companion admission remain unfinished. C/JNI definitions and host
execution do not establish OS key-access authentication, application availability
or physical acceptance.

## Default limits and background privacy

The current fixed software bounds are also the initial product defaults. They
are not user settings and are not physical-device throughput measurements.

| Request shape | Fixed software limit |
| --- | --- |
| Independent transaction batch | Two to four ordinary transactions; aggregate PCZT bytes at most 64 KiB |
| Multiple recipients | Two to four recipients in one transaction |
| Linked TEX | Exactly one payment intent comprising its funding and payment transactions |
| First mixed-pool profile | One Orchard and one Ironwood real input; two actions per pool |

The envelope, QR reassembly, signature and time limits also apply. A count below
four cannot bypass the byte or parsing limits. Independent batches do not admit
nested batches, mixed-pool children or arbitrary dependency graphs. An excessive
request is rejected whole, never truncated, silently split, or partially signed.
An online wallet may construct smaller separately approved requests.

Retain the original 120-second operation deadline from native review-scan
creation through protected access, scanning, review and response. Camera
permission precedes this operation and does not have signing authority.
Scrolling, retrying, foregrounding and replacing callbacks cannot extend the
same approval. Maximum-size review/QR usability must be measured before
increasing a limit or advertising device support.

Haze requires fresh protected native access for each sensitive operation. It
does not retain a long-lived unlocked spending-key session. True backgrounding
immediately covers sensitive content and starts exact-owner retirement of the
current review, approval or response presentation. Replacement custody remains
blocked until native cleanup and rendered-hidden acknowledgement are confirmed;
cleanup failure retains the fault. There is no minutes-long authorization grace
period or auto-lock setting. Camera-permission inactivity can wait under a cover
before a signing operation exists; true backgrounding discards that intent.
iOS permits only the exact in-flight protected Keychain read to survive temporary
inactivity under the same original operation deadline. Android Activity pause
interrupts the native request; it has no equivalent authorization exception.
Returning to the foreground cannot revive a retired approval. The non-sensitive
shell may remain available without exposing keys, addresses, account exports
or a previous review.

Closing a signed response hides and starts retirement of the local presentation;
it cannot revoke signatures already read by the online wallet or cancel a
transaction already submitted there. Online submission and recovery retain
their own durable ownership. Haze must not describe backgrounding as cancelling
an on-chain transaction.

After process termination or a cold start, no pending signing authority is
resumed. Acceptance requires explicit kill/relaunch checks on Android and iOS:
stale request handles and native leases must fail, private review/QR content
must be absent, and a new operation must require new scanning and protected
access. In-memory ownership alone is insufficient evidence for that acceptance.

## Required advanced invariants

- Define account key material and local capability admission for every enabled
  pool. Host capability bits cannot grant new signing authority.
- Bind the immutable review to exact PCZT bytes, network/account, allowed
  transaction/branch version, verified real inputs, recipients/change, exact
  memo bytes, fee, expiry and the complete required signature locations.
- Recompute total value and each pool's contribution. Display publicly visible
  pool-crossing amounts and transparent effects without inventing privacy claims.
  The fee is the positive actual input/output difference bound to review and
  authorization. A conventional fee in a host fixture is not a hidden signer
  cap; the online wallet selects its fee policy.
- Verify padding/dummy rules separately from real-input ownership. Unknown or
  unsupported pools, combinations and versions fail closed.
- Revalidate after fresh native protected access. One-use authorization must
  not survive cancellation, expiry, backgrounding or replacement.
- A linked TEX plan binds the funding output to the payment input and verifies
  ownership of the ephemeral transparent key. Review both transactions and
  fees before signing; no partial response is a successful plan.
- The online side verifies signatures against every original PCZT. Complete
  signature publication does not imply atomic multi-transaction broadcast.
- Keep QR, decoded bytes, actions, signatures, memory and lifetime bounded.
  Protect UFVKs, addresses, memos and payloads as private wallet data.

## Standards and evidence

[ZIP 374](https://zips.z.cash/zip-0374) describes PCZT roles and encoding;
the pinned `zakura-pczt 0.1.0-rc4` implementation is the executable compatibility
baseline. Its support must be checked per transaction version and pool.
The PCZT Combiner merges compatible copies of one transaction. Multi-transaction
batch/dependency envelopes remain a separate application contract.

[ZIP 316](https://zips.z.cash/zip-0316) informs receiver validation,
[ZIP 317](https://zips.z.cash/zip-0317) informs action-based conventional fees,
and [ZIP 320](https://zips.z.cash/zip-0320) informs TEX construction. Pool routing
and active network revisions must match the pinned stack. Payment-URI parsing
belongs to the online wallet even when it uses ZIP 321. Existing memo decoding
is checked against [ZIP 302](https://zips.z.cash/zip-0302); supporting a byte field
does not establish support for every memo application format.

Software tests use synthetic accounts and declared camera/custody substitutes.
They cannot establish physical camera reliability, OS-enforced key access,
hardware-backed protection, network isolation or release/update acceptance.
