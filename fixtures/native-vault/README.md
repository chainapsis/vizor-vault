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
