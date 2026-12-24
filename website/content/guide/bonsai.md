# Quantum-Safe funds

Quantum-Safe is an experimental post-quantum signing option for transparent funds. Addresses and amounts are public on chain. The current account QR supplies one public key, so deposits reuse the same address.

## Enable receiving

1. **Vault** · Unlock the account and open **Connect Vizor Wallet**. Choose **Shielded + Quantum-Safe keys** and confirm **Show QR**.
2. **Wallet** · Scan the [account QR](connect.md) for that account. Repeat the scan if Wallet needs the key after a shielded-only import.
3. **Vault** · Check the Quantum-Safe receiving address on the offline phone before using it. Stop if you cannot confirm it.

## Move or spend funds

1. **Wallet** · Use a compatible build and network. These payments require the NU8 upgrade and version 7 transactions. If unavailable, wait for support.
2. **Wallet** · Select the source funds and destination. Supported routes include a deposit from transparent funds, moving back to your own shielded balance and sending to a compatible Ironwood address.
3. **Vault** · [Review and sign](send.md) after checking the public amounts and recipient. For a TEX destination, review both linked transactions in the single approval.
4. **Wallet** · Scan the response and confirm submission. A shielded destination does not erase the earlier public history.

![Review of a transfer to your own Quantum-Safe address](../../public/screenshots/gallery-quantum-light.png "Check the public payment warning even when moving funds to yourself.")
