# QR troubleshooting and FAQ

## The scan is stuck

1. **Showing phone** · Keep the original QR open. Use **Show full screen** when available. Reduce reflections and avoid covering any edge.
2. **Scanning phone** · Check camera permission. Center the entire code, adjust distance and wait for multiple frames. A screenshot captures only one frame.
3. **Both phones** · Check direction. Wallet scans account and response codes. Vault scans receiving addresses and signing requests. Use the correct scanner for each.
4. **Wallet** · For an expired or unreadable request, check the transaction status first. If nothing was sent, create a fresh request and repeat the [full review](send.md). Never combine responses from different requests.

## Why was the request refused?

**Vault** · Check the selected vault and network. **Wallet** · Confirm the paired account and supported payment type. Rebuild the request if necessary. Never approve an unexpected action just to clear a warning.

## Vault asks for an update

1. **Vault** · If Vault cannot check the request format, it leaves the request unsigned. Open **How to update** for guidance.
2. **Wallet** · Check that your builds are compatible before preparing a new request.

![Unsupported request format on Android](../../public/screenshots/gallery-update-light.png "Nothing was signed. Check compatibility before retrying.")

## Can I use Testnet?

**Vault** · Open **Settings → Experimental → Testnet** and authorize the change. **Wallet** · Connect the matching Testnet account. Testnet and Mainnet derive from the same vault backup. Regtest is unsupported.

## What if I lose a phone?

If you lose **Wallet**, protect the exposed viewing information and pair a trusted replacement. If you lose **Vault**, [restore offline](backup.md#restore-a-vault) with the 24 words and any extra word. Treat a lost backup as potentially exposed. If Vault reports a storage problem, keep the original device intact. Do not uninstall or clear app data.

## Can I share a QR with support?

No. Describe the failing step and the generic error. Keep words, credentials, addresses, account names, memos and QR images private.
