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
| Multiple recipients | Explicit separate profile; two to four recipients in one Ironwood transaction |
| Independent batch | Explicit separate profile; two to four ordinary transactions and one complete response |
| Mixed pool | Closed; native/app admission and paired software acceptance are required |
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
UFVK or advertise a new account capability. Sapling and general transparent
input combinations remain unsupported. This target is not admitted by the
ordinary native/app path until its separate acceptance is complete.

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
