# Transaction Signing

A signing round has one request and one response. The request carries 1 to 64 transactions that the user approves together. Most payments have one.

1. Build the transaction and make a compact copy for Vault.
2. Wrap it in a request.
3. Validate the request with Vault's own rules.
4. Show it as QR codes.
5. Scan the response and verify it.
6. Add the signatures to your original transaction and finish it.

## 1. Prepare the transaction

Vault signs a PCZT, the Zcash format for a partly built transaction. Build yours as usual and run the IO Finalizer. Then make a **compact signer view** of it. This copy leaves out proofs and other data that Vault can rebuild or does not need. Keep the original, because you will add the signatures to it.

> **Pseudocode.** This call needs the `zakura-client-backend` crate with its `pczt` feature, which the sample crate does not include.

```text
original = your IO-finalized PCZT
compact  = redact_pczt_for_signer(&original, SignerView::Compact)
save(original)
```

For the sample, send `compact.pczt` and keep `original.pczt` for proving. The demo removes Ironwood spend witnesses (Merkle paths and positions) from the signing copy to reduce the number of QR frames. Keep the witnesses in your original transaction.

For version 7, follow the [Post-quantum signing rules](quantum-safe.md#spend).

The copy must still contain what Vault needs to recognize the user's own funds:

- **Transparent inputs** need their BIP 44 key path, with the `seed_fingerprint` from pairing.
- **Transparent outputs that return to the user** need the same. Without a path, Vault treats the output as a payment to someone else.
- **Outputs to other people** need the recipient's address attached, so that Vault can check and show it. Version 7 transactions funded by transparent or post-quantum coins do not need it for their post-quantum and Ironwood outputs.
- **Post-quantum coins and change** need their key origin.

Set the lock time to zero. Vault refuses any other value.

Remove any proprietary fields your wallet added. Names starting with `vv:` are reserved for Vault.

## 2. Build the request

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:build_request}}
```

Generate `operation_id` and every `request_id` from a secure random source, and use new ones for each request. They tie the response to this request. Reusing them removes that protection.

Transactions keep the order you give them. When one spends an output of another, as a payment to a TEX address does, put the parent first.

## 3. Validate it first

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:prepare}}
```

This runs the same checks as the phone, so most problems appear in your wallet instead of after the user has scanned an animation. It also gives you:

- `review()`, with the fee and the total leaving the account. Compare them with what your wallet shows the user.
- `member_reviews()`, with the inputs, outputs and digest of each transaction. Take each `shielded_sighash` now, because verification consumes the value.
- `requires_bonsai()`, which the response scanner needs.
- `response_projection(882)`, with the size of the response the phone will show.

Passing does not guarantee that the phone will sign. The phone also checks things your wallet cannot know, such as which account and network are open, whether the seed owns the claimed post-quantum keys, and which optional features the user has turned on.

Keep `prepared` until the response arrives. If your app may restart in between, save the account, the encoded request and the original PCZT, then decode the request and call `prepare` again. The result is the same.

## 4. Show the request

Use the frame cycle from [QR Transport](qr-transport.md#show-a-request):

```rust,ignore
let mut frames = FrameCycle::for_request(&request, 420)?;
```

Ask the user to compare the amount, recipient and fee on the phone with what they meant to send. The phone's review is the one that counts.

## 5. Scan and verify the response

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:response_scanner}}
```

A completed scan only means that the data arrived intact. Verify it before you use it:

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:verify}}
```

`verify_response` confirms that the response belongs to this exact request and review, that it has every required signature and no others, and that each one is valid. Do not check the fields yourself instead: `SigningRoundResponse::verify_binding` compares identifiers but does not check signatures.

Use `encode_sensitive`, as the sample does. The plain `encode` refuses responses that carry Sapling keys.

## 6. Finish the transaction

For Orchard and Ironwood signatures:

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:apply}}
```

Comparing the sighash makes sure you are completing the transaction the user approved, not another one from storage. Other pools use different calls:

| Pool | What to do |
| --- | --- |
| Transparent | Add the public key preimage with the Updater role, then call `Signer::append_transparent_signature` |
| Sapling | Attach the returned proof keys, call `Signer::apply_sapling_signature`, create the proofs, then erase the keys |
| Post-quantum | Handle the version 7 PCZT through the `pczt::v3` types |

Then finish as you would for any signer:

> **Pseudocode.** Roles are from the `zakura-pczt` crate.

```text
proven      = add proofs, if the original has none yet
finalized   = SpendFinalizer::new(proven).finalize_spends()
transaction = TransactionExtractor::new(finalized).extract()
require transaction.txid() == effect_hash from the review
broadcast(transaction)
```

You can create Orchard and Ironwood proofs while the user is scanning. They do not depend on the signatures.

### Sapling keys

When a transaction spends Sapling notes, the response also contains a proof generation key for each scope it used. Your wallet needs it to create the proof. It cannot spend funds, but it reveals private information, so hold it only in memory, never log or store it, and erase it once the proof is done. `ScopedSaplingProofKey` erases its own copy when dropped.

## Supported transactions

| Funds | Payments to others | Moves within the account |
| --- | --- | --- |
| Orchard, Ironwood | Unified, transparent, TEX, post-quantum | Ironwood, transparent, post-quantum |
| Sapling | Unified, transparent, TEX | Ironwood, transparent, Sapling |
| Transparent | Unified, transparent, TEX, post-quantum | Ironwood, transparent, post-quantum |
| Post-quantum | Unified, transparent, TEX, post-quantum | Ironwood, transparent, post-quantum |

Vault refuses three things whatever the source: a payment to someone else's Sapling address, new funds in the Sapling pool, and any increase of the Orchard pool.

Payments to a unified address go to its Orchard receiver and land in the Ironwood pool. One transaction can pay several recipients, and one round can hold several independent payments. The tested list, with a sample for each row, is `fixtures/support-matrix/v1.json`.

### Network upgrades

Vault accepts transactions for NU6.3, NU7 and NU8. The sample reads the upgrade from the transaction, and every transaction in a round must use the same one. Expiry heights are checked too:

- **NU7:** zero, or at least the NU7 activation height.
- **NU8:** not zero, at least the NU8 activation height, and at most 499,999,999.

### Size limits

| Limit | Value |
| --- | --- |
| Transactions in a round | 64 |
| One compact PCZT | 65,536 bytes |
| All PCZTs in a round | 130,843 bytes |
| Encoded request | 131,072 bytes |
| Actions per shielded pool | 64 |
| Actions in one transaction | 128 |
| Signatures in one transaction | 64 |
| Signatures in one round | 817 |

If a payment is too large, use fewer inputs or split it into separate requests.
