# Native Vault producer round trips

These public synthetic captures were generated from committed PRIVATE Companion
`cee14604d3e6ef7855f44a277ce63f9303a1183e`. `INDEX.json` binds the exact clean
source and every case manifest; each manifest binds its original, compact
request, current three-item O+T pairing, signatures, proof-only enrichment and
final transaction diagnostic. The six cases are ordinary, self payment and
ZIP-317 maximum without change on each of Testnet and Mainnet. Every positive
case uses kind 2 and has no Sapling inputs or outputs.

Both signature verification against retained originals and real Orchard/Ironwood
proof creation/final extraction ran in the producer. The independent test host
revalidates account, review, exact signature set, original continuity, proof-only
enrichment, proofs and effects. Final transaction binding signatures are
randomized, so a fresh valid extraction must match txid and shape rather than
reproduce the diagnostic transaction bytes.

No Sapling proving or verification-key files are needed for this current
positive corpus. Previous Sapling-positive captures remain in their immutable
historical Git revisions; they are not current acceptance. Sapling output
rejection inputs are retained under `fixtures/producer-contract` and genuine
Sapling-spend rejection generation uses the test-host public-SDK helper.

The entropy is the public zero-entropy BIP39 vector, account zero. These fixtures
control no real funds. Software proof and QR tests do not establish physical
custody, OS authentication, optical timing, network validity or release acceptance.
