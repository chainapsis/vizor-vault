# vizor-vault-test-host

Host-only crate for public synthetic fixtures (`generate_protocol_v1_fixtures`, `publish_protocol_v1_fixtures`, `package_signing_round_app_e2e`) and the stdio QR test peer (`vault_qr_peer`). Use the [Vault simulator](../vizor-vault-simulator/README.md) for current cross-repository E2E tests. All peer and fixture frames use JSON arrays of integers from 0 to 255. The host is excluded from production app builds. See [SAPLING_PAIRING.md](SAPLING_PAIRING.md) and [fixtures/README.md](../../fixtures/README.md).
