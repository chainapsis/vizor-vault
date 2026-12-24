# Vizor Vault

Keep your Zcash spending keys on a spare smartphone. Use Vizor Wallet on your everyday phone to follow your balance and prepare payments. Even if that phone is compromised, it has no spending key. You check each request on the offline screen before signing.

[Get Started](prepare.md) [For Developers](../developers/introduction.md)

> **Pre-release** · This build is for testing. Use synthetic accounts and test funds. A future build may change the data format without a migration path.

## Two phones, one wallet

![Vizor Wallet showing the balance and recent activity](../../public/screenshots/gallery-wallet-home-light.png "Vizor Wallet · Online")
![Vizor Vault showing a payment for approval](../../public/screenshots/gallery-vault-review-light.png "Vizor Vault · Offline")

## How QR signing works

Pair once per account. For every payment, pass a request in one direction and a signed response in the other. Neither phone needs a cable or a shared network.

1. **Vault → Wallet** · Show the account QR. Wallet scans it to see activity.
2. **Wallet → Vault** · Show the payment request. Check it on Vault and approve only if it matches.
3. **Vault → Wallet** · Scan the signed response with Wallet. Wallet verifies, completes and broadcasts the transaction.

## What you can do

| Feature | Availability in this build |
| --- | --- |
| [Receive](receive.md) and [send ZEC](send.md) | Unified and transparent addresses, shielded spending, shielding and shielded memos. Sapling funds can be spent, but an external Sapling recipient is unsupported. |
| [Post-quantum funds](bonsai.md) | Experimental. Requires a compatible network upgrade and shared public key. Payments are public. |
| [Voting](voting.md) | Sign a delegation for a supported round. |
| Wallet services | Donations, swap deposits and gift cards use Wallet. Private swaps need one-time address signing to spend from those addresses. |
| Migration | Immediate Ironwood migration is supported. Private migration is unavailable. |
| [Account management](vaults.md) | Up to five vaults. One account index per vault. Viewing key export excludes the full Sapling viewing key. Wallet link export is on hold. |

Mainnet and Testnet are recognized. Regtest and batches of unrelated payments are unsupported. These capabilities describe the pre-release implementation, not a device certification.

Read [what Vault protects](../security/security.md) before setting up either phone.
