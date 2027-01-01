# Sign a transaction

A request carries 1 to 64 transactions that the user approves together. Vault returns one response.

## 1. Prepare the transaction

Build a PCZT, the Zcash format for a partly built transaction, and run the IO Finalizer. Keep this original. Vault gets a compact copy of it:

> **Pseudocode.** The call is in the `zakura-client-backend` crate, behind its `pczt` feature.

```text
original = your IO-finalized PCZT
compact  = redact_pczt_for_signer(&original, SignerView::Compact)
clear_spend_fvk on each Orchard and Ironwood spend in compact without a signature
save(original)
```

`clear_spend_fvk`, from the `Redactor` role, removes the user’s viewing key. Vault does not need it, and anyone who films a request that contains it can follow the user’s payments. Leave spends that already have a signature alone. They are padding, and Vault checks them with their own keys.

The copy must let Vault recognize the user’s own funds:

- **Transparent inputs and change** need their BIP 44 key path with the `seed_fingerprint` from pairing. Without it, Vault treats an output as a payment to someone else.
- **Outputs to other people** need the recipient’s address. On a transparent output, attach the transparent or TEX address, not a unified one.
- **Sapling funds** need every zero-value padding output sent to the user’s own address. Vault refuses the random ones that builders add. On NU8, do not mix Sapling with other funds.

Set the lock time to zero and remove proprietary fields your wallet added. Names that start with `vv:` are reserved for Vault.

Payments to or from a post-quantum address use version 7 transactions, which have [different rules](#post-quantum-funds).

## 2. Build and check the request

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:build_request}}
```

Create `operation_id` and every `request_id` with a secure random source and never reuse them. If one transaction spends an output of another, put the parent first.

A TEX payment from shielded or post-quantum funds always takes two transactions in the same request. The first pays the user’s own one-time transparent address (BIP 44 scope 2, with its key path). The second spends only that output and pays the TEX address, without change. To build it you need the ID of the first, but `prepare_request` refuses the first alone. Call `validate_member` on `account.context()` instead and read `effect_hash()`.

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:prepare}}
```

This runs the phone’s checks except the response size, which `response_projection(882)` covers. Compare the fee and total in `review()` with what you showed the user. On NU7 and NU8, the phone warns about a fee above 1,000 zatoshis per ZIP 317 action, but the standard rule in `zakura-client-backend` still pays 5,000. `fee_above_standard()` tells you whether the user will see that warning. Save each transaction’s `shielded_sighash` and `effect_hash` from `member_reviews()` now, because verifying the response consumes this result. The phone can still refuse, for example when another vault or network is open.

## 3. Show the request

```rust,ignore
{{#include ../../examples/companion-wallet/src/transport.rs:frame_cycle}}
```

Start with 420 bytes per QR code on a phone and 882 on a desktop screen. Smaller codes are easier to scan and take longer. For a request above 107,520 bytes, use at least 512.

- Draw each frame as one **byte-mode** segment, not as text, hex or Base64.
- Use dark modules on a light background with a quiet zone, in dark mode too.
- Keep the screen on and repeat the cycle until the user moves on.
- Offer **Cancel**. Your wallet hears nothing when Vault or the user refuses.

Ask the user to compare the recipient, amount and fee on the phone. If it disagrees with your wallet, the phone is right.

## 4. Scan and verify the response

Filter the camera’s frames as you did [for pairing](pairing.md#scan-the-account).

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:response_scanner}}
```

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:verify}}
```

A complete scan only means that the data arrived. Use the signatures only after `verify_response` succeeds. `SigningRoundResponse::verify_binding` is not enough, because it does not check signatures.

## 5. Finish the transaction

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:apply}}
```

The sighash comparison makes sure that you complete the transaction the user approved. This function covers Orchard and Ironwood in version 5 and 6 transactions. Everything else needs its own calls:

| Signatures | What to do |
| --- | --- |
| Transparent | Add the public key preimage with the Updater role, then call `Signer::append_transparent_signature`. |
| Sapling | Attach the returned proof keys, call `Signer::apply_sapling_signature`, create the proofs, then erase the keys. Never log or store them. |
| Version 7 | Parse the original as `pczt::v3::Pczt`. Call `apply_ironwood_signature` for Ironwood, `sign_legacy_external` for transparent and `sign_bonsai` for post-quantum signatures. `sign_legacy_external` takes DER, and Vault returns the compact form. |

Then add any missing proofs, finalize the spends and extract the transaction. Broadcast it only if its ID matches `effect_hash` from the review.

## What Vault signs

| Funds | Payments to others | Moves within the account |
| --- | --- | --- |
| Ironwood | Unified, transparent, TEX, post-quantum | Ironwood, transparent, post-quantum |
| Orchard | Unified, transparent, TEX | Ironwood, transparent, Orchard change |
| Sapling | Unified, transparent, TEX | Ironwood, transparent, Sapling |
| Transparent | Unified, transparent, TEX, post-quantum | Ironwood, transparent, post-quantum |
| Post-quantum | Unified, transparent, TEX, post-quantum | Ironwood, transparent, post-quantum |

Vault refuses payments to someone else’s Sapling address, new funds in the Sapling pool and any increase of the Orchard pool. It supports Mainnet, Testnet and account zero of each vault. Voting needs extra governance data and is outside this guide.

All transactions in a request must use the same network upgrade: NU6.3, NU7 or NU8. For NU7, the expiry height is zero or at least the activation height. For NU8, it is at least the activation height and at most 499,999,999.

## Post-quantum funds

Payments to or from a post-quantum address are experimental, use transaction version 7 and need NU8. Post-quantum addresses and amounts are public.

- Send the IO-finalized `pczt::v3::Pczt` before you add proofs. Version 7 has no compact copy, and `redact_pczt_for_signer` does not accept it.
- Each transaction spends one kind of funds. Ironwood notes can pay only post-quantum and Ironwood outputs, and transparent coins only post-quantum ones, except in the second step of a TEX payment.
- Every post-quantum input and change output needs its key origin. When transparent coins pay, return their change to an address they came from, without a key path. When post-quantum coins move to the user’s own transparent address, that output needs its key path.
- An Ironwood output to someone else needs the recipient’s unified address, as in other versions. When post-quantum coins pay, leave Ironwood memos empty.
- When transparent or post-quantum coins pay, leave the recipient’s address off post-quantum outputs. Vault always shows those with an address that has only the post-quantum receiver, so show the one from `member_reviews()` in your wallet too.
- When Ironwood notes pay, remove the user’s viewing key here too. `Redactor` does not support this version, so edit the serialized copy: on each Ironwood spend without a signature, replace `01` and the 96-byte key with `00`.
- When post-quantum coins move to Ironwood, you can leave both dummy spend witnesses out of the signing copy, but never just one. Keep both in the original.
- In a TEX payment from post-quantum coins, both transactions need the same expiry height. The first holds only the one-time output and post-quantum change. The second is version 5 or 7, not 6.
- Apart from that, no transaction in the request can spend a transparent or post-quantum output of a version 7 transaction, and a version 7 transaction cannot spend a transparent output of another one.
- Each signature is 7,812 bytes, so a response can take 149 QR codes. Tell the user that this scan takes longer.
- `review()` counts everything sent to the user’s own post-quantum key as leaving the account, even change. Add that change to your total before you compare. Only the phone can confirm who owns the key.
