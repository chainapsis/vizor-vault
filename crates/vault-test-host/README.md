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
