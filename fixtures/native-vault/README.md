# Public synthetic native-vault fixture

This account has no funds and must never receive funds. Its public entropy is 32 zero bytes; its recovery phrase is 23 repetitions of `abandon` followed by `art`, with an empty BIP39 passphrase. The fixture derives the 64-byte BIP39 seed, testnet ZIP-32 account 0 and an explicitly Orchard-only UFVK. It is separate from the original raw-seed fixture under `ordinary-send/`.

The host generates a real proved PCZT, signatures and a finalized transaction. `manifest.json` binds the generated files, review, request, account and transaction effects. The source fixture retains the reference ordinary-send transaction policy. This is software evidence, not platform authentication, a supported chain or mobile E2E acceptance.

```bash
cargo run --locked -p seal-test-host -- vault-fixture artifacts/native-vault-regenerated
cargo build --locked -p seal-mobile
python3 scripts/check-mobile-abi.py
cargo run --locked -p seal-test-host -- verify-vault-response artifacts/mobile-response.cbor
```

Proofs and signatures can vary when regenerated. The ABI test restores and confirms the public phrase, obtains the canonical native vault record, and produces a fresh response. The independent host verifies that response against the exact checked-in request and original proved PCZT. No precomputed response substitutes for signing.

`request-frames.json` is the bounded public UR input generated from the exact request by `vault-request-qr-fixture`; only the native test bundle includes it. `response-display.cbor` and `response-display.json` capture a fresh actual native-vault signing response and its exact-lease QR matrices for deterministic Flutter layout tests. The latter pair passed independent raster decoding, exact CBOR reassembly and original-PCZT verification through `scripts/verify-response-qr.py`. Its randomized signature can differ from `response.cbor`; both bind the same original request and transaction effects. These auxiliary fixtures are not production assets, platform authentication or app signing evidence. No precomputed response is used by the production signing path.
