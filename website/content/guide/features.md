# More features

## Post-quantum funds

Post-quantum funds are experimental. Their addresses and amounts are public on chain, and every deposit uses the same address.

1. **Vault** · Open **Connect Vizor Wallet**, choose **Shielded + post-quantum keys** and tap **Show QR**.
2. **Wallet** · Scan the QR, even if this account is already connected without these keys.
3. **Vault** · Open **My address**, select **Post-quantum** and check the address before you use it.

Sending works like any other payment, but without a memo. It needs the NU8 network upgrade and a Wallet that supports it.

## Voting

In Wallet, open **Settings → Coinholder voting**, choose a round, answer its questions and submit. Then scan the request with Vault. On **Sign vote**, compare the round and voting power with Wallet. No funds are sent. A signature does not mean that a ballot was cast, so check the round in Wallet.

## More than one vault

**Settings → Add another vault** adds a vault with its own 24 words and its own PIN or password. One phone holds up to five. To switch, lock Vizor Vault and enter the PIN or password of the vault you want. Connect each vault to Wallet separately.

## Passphrase accounts

**Settings → Passphrase account** opens a separate account from your 24 words and a passphrase you choose. A different passphrase opens a different account, so write yours down exactly and keep it apart from the words. The words alone recover only the base vault. Connect this account to Wallet separately.

## Locking

- **Settings → Auto-lock** sets how soon Vault locks after you leave the app. A passphrase account locks after 15 seconds at the latest.
- **Settings → Unlock method** changes the PIN or password. **Extra security** adds a fingerprint or face check after it.

## Supported in this build

| Feature | Support |
| --- | --- |
| Networks | Mainnet and Testnet. Turn on Testnet under **Settings → Experimental**. |
| Payments | Unified, transparent, TEX and post-quantum addresses. Not someone else’s Sapling address. |
| Ironwood migration | Immediate migration only. |
| Private swaps | Turn on **Enhance swap privacy** in Wallet’s **Settings**, and **One-time address signing** in Vault under **Settings → Experimental**. |
| Accounts | One account in each vault, plus its passphrase accounts. |
