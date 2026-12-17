# vault-test-host

Host-only crate for the Vault workspace. It builds public synthetic fixtures and runs end-to-end checks against `vault-core`, `vault-store` and `vault-protocol`. It is not part of the app and is not a default workspace member.

See the [scoped Sapling pairing contract](SAPLING_PAIRING.md) for the synthetic host encoder, admission and storage checks.

## Public fixture publication

Every public fixture lives under the root `fixtures/` directory, in one folder per family. The crates and the app read them from there: `fixtures/app/` holds the Flutter test inputs, and `fixtures/mobile/` holds mobile-specific inputs.

One coordinated host pass publishes all public protocol fixtures:

```text
cargo run --locked --offline -p vault-test-host \
  --bin generate_protocol_v1_fixtures -- \
  <workspace-source> <fresh-destination>
```

The destination must not exist. Producers use only public synthetic keys and never overwrite an existing fixture tree. The pass needs a macOS host: the receive-address QR producer, `scripts/receive-address-qr.swift`, draws and decodes its rasters with CoreImage and Vision.

`publish_protocol_v1_fixtures <generated> <workspace>` installs the result after it has verified every file. It replaces each family the generator fully owns as a unit, so files the current corpus no longer lists are removed, and it deletes the retired families.

`protocol-v1-manifest.json` records:

- the schema `vizor.vault-protocol-fixtures.v1`;
- the SDK namespace;
- the three typed UR names;
- every emitted family;
- the byte length and SHA-256 digest of every file created before the root manifest.

The same pass publishes the Android and iOS app end-to-end inputs under `runtime-inputs/`:

- `compiled-account`
- `request-qr`
- `app-faults`
- `intake-budgets`
- `byte-boundaries`
- `source-part-boundary`
- `native-producer-qr/<profile>`
- `native-corpus-qr/<case>`
- `native-immediate-qr/<case>`
- `signing-round-v1`

`package_signing_round_app_e2e` produces the round app fixtures in the same pass. Platform packaging reads these paths from the root manifest. It does not run a second wire producer with its own fixture selection.

## Stdio UR peer for Wallet end-to-end tests

`vault_ur_peer` is the Vault side of Vizor Wallet's external peer tests. Wallet builds it from a pinned checkout of this repository and drives it as a separate process. The two exchange only stdio control lines and the UR frames the products would show; Wallet never links this crate.

The peer restores the published zero-entropy BIP 39 vector and signs through the test-authorization path. Each process opens one case by public ID. It refuses any case it does not list, and it signs only:

- exact public vectors;
- `pq-dynamic`, a Quantum-Safe payment the peer rebuilds in full from the request ID alone;
- Wallet's parity cases, `<kind>@<test|main>`.

A parity request comes from a live Wallet proposal, and its shielded bundles carry fresh randomness, so the peer cannot rebuild it. Each parity case instead pins the facts Vault's own review derives: network, request family, QR rounds, members, linked intermediates, every output that leaves the account (role, address and amount) and the fee relation. Wallet verifies the response against the originals it holds. This is a weaker gate than a full rebuild: an output that matches every pinned fact passes even if other unpinned fields of the request differ.

The control protocol is one JSON line per command and per reply: `v`, `seq` and `op` (`open`, `export`, `next`, `end_export`, `feed`, `approve`, `done`, `cancel` or `close`). Exit status is 0 for a normal close, 10 for a transport or review refusal, 20 for a control or case violation, and 30 for an internal failure. The peer writes nothing else and never echoes its input.

```text
cargo test --locked -p vault-test-host --bin vault_ur_peer
```
