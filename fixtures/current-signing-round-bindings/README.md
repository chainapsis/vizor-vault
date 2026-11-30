# Current account round bindings

These fourteen public vectors record the Orchard + Sapling + P2PKH account
bindings for the immutable PCZTs in
`crates/vault-core/tests/fixtures/signing-round-v1/`. They contain no secret
material. The original corpus, responses and signatures remain unchanged.

Each JSON pins the round digest, aggregate review binding, projected prefix
digest and every member review hash. The core integration tests and the
historical test-host replay compare their computed values with these files
before projecting any historical account-dependent fields.

The initial vectors were exported by the real default-feature core preparation
path in `crates/vault-core/tests/signing_round_verification.rs`, using the
documented public fixture seeds. Re-export to a new scratch directory with:

```sh
VAULT_CURRENT_ROUND_BINDING_OUTPUT=/absolute/scratch/path \
  cargo test --locked --offline -p vault-core \
  --test signing_round_verification captured_rounds_verify_with_default_features
```

Normal tests leave that variable unset and compare against these fixed files.
The export path refuses to overwrite a different existing vector. Exporting new
values is not evidence that a changed binding is correct; review changes to
these vectors alongside the account contract.
