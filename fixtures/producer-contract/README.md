# Existing-producer contract fixtures

Public synthetic inputs for the revised core transaction contract. The account
uses the SDK all-zero 32-byte test seed, testnet and account zero. Every UFVK,
address, note, signature and transaction in this directory is public test data.
Never send funds to these addresses or use this seed for custody.

Source: PRIVATE `chainapsis/vizor-wallet-offline-companion`, branch
`rowan/core-producer-vectors`, commit
`f91210c288b7e591a1abfd7f8ed6015f7363f03e`.
Pinned wallet-libraries SDK revision:
`ad963341be56f5e72ad98d3d042067ab03c08153`.
`INDEX.json` SHA-256:
`12dafa3e3a387a9b4ba05fdf3b6e67da483592f6c163e5af689c2fd19c81d79a`.

The index binds 532 payload files, their sizes/hashes, four source files and
the Companion Cargo lockfile. It describes 98 actual native-producer PCZT
fixtures; 19 include proof/extraction and original/final transaction-ID checks.
Root independently checked every exported payload and source/lock hash before
importing this exact snapshot. Native OsRng means a fresh generation produces
different bytes; freeze this export for shared-core regressions.

The producer tests use a new synthetic SQLite wallet and existing production
ordinary, MaxSpendable, immediate-migration, denomination-preparation and
scheduled-child builders. Signing uses the SDK compact signer and native
verification against the original unsigned signature set. This evidence does
not establish acceptance by the new shared validator, offline capability
admission, native vault authentication, chain membership or app/device E2E.

Important counterexamples include no-change Max, self payment, multiple inputs
and change, V5/V6 output types, both input pools, 16/17-input immediate migration,
owned zero-valued spends, dependent preparation layers and scheduled children
from already mined notes. Every manifest distinguishes wire, resolved signer,
original and proven bytes. Operation graphs include all scheduled child sizes
rather than extrapolating a single example.

Sapling-output fixtures lack proof/extraction because external proving
parameters were unavailable. Deferred fixtures remain deferred even after a
separate synthetic anchor/witness update; those derived fixtures prove only
the recorded signature/sighash/txid invariant and synthetic membership.

The legacy request envelopes are producer measurements, not a supported
migration-operation wire contract. The 17-signature fixture exceeds the old
response cap, and several proven PCZTs exceed the old 64 KiB local limit. Do
not truncate or silently repartition them to pass the old validator. Historical
reference vectors elsewhere in this repository remain unchanged.

Run the source generator tests in the private companion repository:

```sh
cargo test --locked --manifest-path rust/Cargo.toml --lib send::producer_vectors
```

For a new export, set `VIZOR_PUBLIC_PRODUCER_VECTOR_DIR` to a separate directory
and `VIZOR_PROVE_PUBLIC_PRODUCER_VECTORS=1` for optional native proof runs. Recheck
the complete source/lock/payload provenance before replacing a frozen snapshot.
The target acceptance requirements live in
[CORE_TRANSACTION_CONTRACT.md](../../docs/CORE_TRANSACTION_CONTRACT.md).
