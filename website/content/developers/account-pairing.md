# Account Pairing

Pairing imports one account from the phone. Your wallet receives viewing keys, so it can see the balance and history and build transactions. It never receives anything that can spend.

## On the phone

The user opens **Connect Vizor Wallet**, chooses what to include, and taps **Show QR**. They can share shielded keys only, or add a post-quantum key. The phone then plays a short loop of QR codes.

## What the account contains

| Field | Meaning | Can you trust it? |
| --- | --- | --- |
| `network` | Mainnet or Testnet | Covered by the commitment |
| `account_index` | Always 0 | Covered by the commitment |
| `canonical_ufvk` | Unified full viewing key with Orchard, Sapling and transparent parts | Covered by the commitment |
| `account_commitment` | Identifier derived from the three fields above | Recomputed when you decode |
| `seed_fingerprint` | ZIP 32 seed fingerprint, for key paths in transactions | Not covered by the commitment |
| `display_name` | Name the user gave the vault, up to 64 bytes | A label only |
| `pq_keys` | One optional post-quantum key with a signature | Only after you verify the signature |

The account does not include a wallet birthday. Ask the user for one, or scan from a height you choose.

Use `account_commitment` to recognize an account you already have. A later scan can carry the same commitment with a new name or a newly added post-quantum key, so treat it as an update.

## Scan the account

Create one scanner per attempt and give it the raw bytes of every QR code the camera decodes:

```rust,ignore
{{#include ../../examples/companion-wallet/src/pairing.rs:account_scanner}}
```

Read the QR code's **bytes**, not its text. Many camera libraries return a string by default, and converting binary data to a string damages it.

## Check the account

Decoding confirms the format and the commitment. It does not prove that the viewing key is usable, and it does not check the post-quantum signature. Do both before you save anything:

```rust,ignore
{{#include ../../examples/companion-wallet/src/pairing.rs:paired_account}}
```

`SigningAccountContext::from_account_export` rejects a viewing key that is not in canonical form or that lacks one of the three parts. Keep the context: signing needs it. The signature check is in [Post-quantum](quantum-safe.md#verify-the-key).

## Confirm the pairing with the user

An account QR code is not signed as a whole. A valid code proves that the data is consistent, not that it came from the user's phone. Someone who can put a different code in front of the camera can pair your wallet with their account, and the user would then receive funds there.

After pairing, show your first receiving address and ask the user to [check it on the phone](address-verification.md).

## Store it

Save the network, viewing key, commitment and seed fingerprint. Store the verified post-quantum key only if present. Anyone with the viewing key can read the user's balance and history, so protect it like other private wallet data and keep it out of logs, analytics and crash reports.
