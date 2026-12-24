# Review, sign and send

Use a test account. Have the intended address and amount available from a source you trust independently of Wallet.

## Prepare the request

1. **Wallet** · Choose the paired account, enter the recipient and amount, and review the fee. Start the send and show the signing request QR. Leave the request open.
2. **Vault** · Unlock the corresponding vault and choose **Scan request**. Keep the entire QR in view while its frames change.

## Review on the offline screen

1. **Vault** · Check the action, network, full recipient, amount and fee. Review memos, public outputs and warnings. For a transfer to yourself, verify the destination and any change in privacy.
2. **Vault** · Cancel on any discrepancy. Otherwise follow the approval control and authentication prompts. Wait for **Signed response QR**.

![Payment review showing a Sapling to Ironwood transfer on Testnet](../../public/screenshots/gallery-payment-light.png "The test payment sends 0.0198 TAZ. With the fee, 0.02 TAZ leaves the vault.")

## Return the signature

1. **Wallet** · Scan the response from Vault in the original payment flow. Keep both phones steady until Wallet finishes reading.
2. **Wallet** · Let Wallet verify the response, complete the transaction and submit it. Check the transaction history for its status before retrying.

**Signed** on Vault means a signature was created. Only Wallet can tell you whether the payment was sent. If interrupted, see [QR troubleshooting](help.md).
