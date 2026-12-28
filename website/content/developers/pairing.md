# Pair an account

Pairing imports one account from the phone. Your wallet receives viewing keys, so it can track the balance and build transactions. It cannot spend.

## Scan the account

The user opens **Connect Vizor Wallet** on the phone and taps **Show QR**. Create one scanner per attempt and pass it the raw **bytes** of each Vault QR code. Many camera libraries return text by default, which damages the data.

Skip codes whose `vizor_vault_protocol::frame_kind` is not the kind you expect, because one of them ends the scan. Skip a frame that is identical to the previous one, because every frame counts toward a limit.

```rust,ignore
{{#include ../../examples/companion-wallet/src/pairing.rs:account_scanner}}
```

## Check it before you save anything

```rust,ignore
{{#include ../../examples/companion-wallet/src/pairing.rs:paired_account}}
```

`verified_quantum_safe_key` checks that this account signed the optional post-quantum key. Importing the account does not run this check. Reject the whole scan if it fails. Otherwise a changed QR code could send deposits to someone else’s key.

Then store the network, viewing key, `account_commitment`, `seed_fingerprint` and the verified post-quantum key. Recognize an account by its commitment, because the name and post-quantum key can change in a later scan. The QR has no wallet birthday, so ask the user for one.

Anyone with the viewing key can read the balance and history. Keep it out of logs, analytics and crash reports.

## Check the first address on the phone

The account QR does not prove which device made it. Someone could show your camera their own account and receive the user’s deposits. After pairing, show your first receiving address as a plain QR code:

```text
u1...
```

Leave out the `zcash:` prefix, amount and memo. The user opens **My address** on the phone, taps the scan icon (**Check an address**) and scans it. The result stays on the phone, so ask the user what it says and do not show a “verified” state in your wallet.

Vault finds transparent addresses up to index 255 and the post-quantum address at index 0. It cannot confirm later ones.

Next, [sign a transaction](signing.md).
