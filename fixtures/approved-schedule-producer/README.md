# Approved-schedule producer fixtures

Public synthetic SDK seed inputs for the test-only whole-operation contract.
The raw all-zero 32-byte seed controls no funds. It is not the BIP39-zero-entropy
64-byte seed used by native-vault app fixtures. Never use these keys for custody.

Source: PRIVATE `chainapsis/vizor-wallet-offline-companion`, committed source
`633ef3ff95afba720c87651ae0614a4f763ab016`.
Original `INDEX.json` SHA-256:
`bdb3609e08f2f53e197eae289f5c56f0b61da7341c7c262b4420f41b11363ebb`.
The immutable capture contains 329 indexed files / 1,847,327 bytes, excluding this
explanatory README. Root independently checked source blobs at that commit and
all captured lengths/hashes, exact child mappings, checked heights and values.

The four graphs have 1/3/15/61 nodes and 1/1/14/56 migration children. The existing
production plan preview returns the ordered schedule once; its exact part index,
value and block offset feed the existing child builder under one explicit origin.
The exporter neither sorts nor redraws that schedule. Array order is execution
order, independent of part identity. The bounded local child PCZT index is a
lookup only. Protected Core must validate those exact PCZTs and derive/remap its
own immutable node identities before computing an approval digest. Raw hashes,
filenames, producer diagnostics and manifest summaries are not signer authority.

Original, compact, resolved PCZTs, Single request envelopes and the exact public
kind-9 pairing envelope are retained. Per-node validator/signature checks do not
establish dependent approval, chain membership, native custody, whole-operation
signing, a production wire profile or physical acceptance. No capability is
advertised by importing this evidence. The older 98-case producer-contract
snapshot remains byte-identical.
