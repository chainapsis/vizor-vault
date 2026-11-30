# Public self-only Sapling migration inputs

These are synthetic public-test notes and witnesses from the published
entropy-zero BIP39 vector, not chain funds or user material. Each case spends
one positive Sapling note, explicitly fills both Sapling padding outputs with
owned zero notes, and sends the remaining value to owned Ironwood outputs.
External and internal inputs are captured on both networks. Real Sapling spends
have neither a proof-generation key nor a signature. Ironwood padding spends
are independently preauthorized by the producer's I/O finalizer.

`manifest.json` records the producer source and exact captured hashes. The
producer is `crates/vault-test-host/tests/sapling_owned_padding.rs`; its
`actual_producer_retains_owned_padding_and_unsigned_sapling_spends` test can
export a fresh capture with `VAULT_SAPLING_PADDING_OUTPUT` set to a nonexistent
directory. The I/O finalizer uses system randomness, so later captures have
different padding signatures; they must satisfy the same verified facts rather
than replace these hashes. `original.pczt` is the actual builder output;
`signer.pczt` uses the existing compact signer-view redactor.

These fixtures establish producer shape and validation/signature checks, not
chain acceptance or proof/extraction. No historical fixture is replaced.
