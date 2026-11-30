# Independent transaction batch vectors

These public synthetic vectors exercise the closed
`independent_transaction_batch_v1` protocol and host verification path. Each
item is a separate ordinary transaction spending a different note owned by the
same canonical test account. The seed is public and controls no deployed funds.

The positive request proves ordered all-or-nothing response binding and host
finalization. The negative vectors cover a partial response, a foreign item,
and two otherwise valid transactions that spend the same note. The last case
is detectable only after the host or native owner derives each input nullifier.

This directory does not activate signer, companion, native, broadcast, or app
admission. The item and byte caps are provisional software limits. Physical QR
camera measurement remains pending.

Regenerate from the repository root:

```sh
cargo run -p vault-test-host --bin generate_independent_batch -- fixtures/independent-batch
```
