# Public self-only Sapling signing vectors

These three Testnet NU6.3 cases use only the existing public entropy-zero
BIP39 fixture, an empty passphrase and account zero. They control no real funds.
They are synthetic notes with genuine commitments and witnesses, not chain
receipts. Both external and internal Sapling scopes are spent in each case.
The current admitted destinations are self-Sapling change and self-Ironwood.
The retained `orchard/` capture is a **negative regression**, not an admitted
migration: it has `valueBalanceOrchard = -1,980,000`, forbidden from NU6.3 onward
by [ZIP 2006](https://zips.z.cash/zip-2006#consensus-rules). Proof/signature/binding
verification and extraction did not check this pool-flow consensus rule.
Its original bytes, manifest, SHA256SUMS and measurement receipts remain frozen
as pre-fix cryptographic evidence. Current preparation refuses it before
approval or response application with `SpendError::SaplingOrchardInflow`.
See `consensus-status.json`; no capture file or hash was rewritten.
Every padding output is explicitly owned; no automatic random filler is trusted.

`original.pczt` is the complete I/O-finalized online producer result.
`signer.pczt` is its SDK Compact view. Neither real spend contains a PGK.
`round-request.cbor` is the canonical round wrapper. `public-response.cbor`
contains real verified signatures and the deliberately PUBLIC scoped `(ak,nsk)`
fixture values from the approved response contract. Never capture a real wallet
response this way. `sanitized-checkpoint.pczt` contains the real proofs and
signatures after all Sapling PGKs were removed; it can be finalized/extracted
without reinserting those keys. `facts.json` records checked results; timings
remain separate measurement evidence. Manifest and SHA256SUMS bind every file.

Reproduce the admitted `sapling` and `ironwood` cases using
`measure_sapling_signing testnet <destination> 2
<verified-parameter-directory> <fresh-capture-directory>` from vault-test-host.
The pinned loader checks the real public parameter sizes/hashes. The runner
verifies the complete response against the retained request before applying
any field to the original, checks exact scoped FVK relations and original
signatures, proves, removes PGKs, and runs TransactionExtractor's proof,
signature and binding checks. Effects/txid must remain unchanged.

Proofs and authorization signatures are randomized, including the producer's
padding signatures. Reproduction compares committed effects, semantic facts
and independent verification; it does not replace the captured hashes with a
fresh random execution. Frozen historical fixtures are untouched. This is
host evidence, not Companion import/proof integration or physical acceptance.

Orchard inputs and their funded owned change are not themselves prohibited.
The self-only validator compares fully verified pool totals and rejects only
Orchard output value exceeding Orchard input value; zero/zero padding remains
allowed. Synthetic witnesses do not establish chain membership or inclusion.
