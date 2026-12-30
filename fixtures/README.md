# Fixtures

Public synthetic fixtures for `vizor-vault-protocol`, `vizor-vault-core`, `vizor-vault-mobile`, and `app/`. Never commit real recovery phrases, seeds, or keys.

## Regeneration

Regenerate all protocol fixtures in one coordinated host pass on macOS (CoreImage/Vision needed for receive-address QR rasters):

```sh
cargo run --locked --offline -p vizor-vault-test-host --bin generate_protocol_v1_fixtures -- <workspace-source> <fresh-destination>
cargo run --locked --offline -p vizor-vault-test-host --bin publish_protocol_v1_fixtures -- <generated> <workspace>
```

The generator writes `protocol-v1-manifest.json` in the fresh destination. It records schema `vizor.vault-protocol-fixtures.v1`, emitted families, byte lengths, and SHA-256 digests.

## Adapter contracts

Review fixtures live under `fixtures/hash-domains-v1/adapter-contracts/`. The generated `fixtures/hash-domains-v1/adapter-contracts/packet-sentinels.json` checks field ordering and high bits across native packet codecs. Checked-in adapter contracts under `fixtures/mobile/` and `fixtures/app/` are verified against live Rust owners by `cargo nextest run --locked -p vizor-vault-mobile` from the repository root and `fvm flutter test` from `app/`.

## Captured facts that regeneration cannot replace

- sapling-self-only/orchard is a negative regression: Orchard output exceeds
  Orchard input by 1,980,000 zat, forbidden from NU6.3 onward. Keep its original
  bytes, hashes and consensus-status.json; do not regenerate it as admitted
  migration. The current refusal is SpendError::OrchardInflow.
  Cryptographic extraction alone did not check that pool-flow rule.
- Retained real-world migration and governance captures under `fixtures/` preserve wire bytes that synthetic generators do not recreate.
