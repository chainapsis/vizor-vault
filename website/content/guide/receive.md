# Receive and verify an address

A compromised online phone could substitute an address. Check the destination on the offline phone before sharing it.

## Verify the receiving QR

1. **Wallet** · Select the paired account and open Receive. Display a QR containing only the receiving address. Leave out the amount, memo and payment link.
2. **Vault** · Unlock the matching vault. Open **My address** and tap the scan icon (**Check an address**) at the top right. Scan Wallet’s address QR.
3. **Vault** · Read the result on this phone. Confirm that Vault says the address belongs to the intended account. A different network, a partial check, a change address or an unknown receiving option is a reason to stop. Try a supported shielded receiving address instead.
4. **Wallet** · Share only the exact address you checked. Wait for sync to see the deposit. Vault does not report the check back to Wallet or track the balance.

![Successful shielded address check for Moonlit Envoy](../../public/screenshots/gallery-verified-light.png "Check the vault name as well as the address. This example uses a test account.")

## Show an address offline

On **Vault**, open **My address** to see your receiving address. Check the network and choose **Shielded** or **Post-quantum**. [Post-quantum addresses](bonsai.md) make payment amounts public.

Receiving requires no signing request. Cancel if a supposed deposit asks you to approve a payment.
