# Vizor Vault

Turn your spare phone into an offline Zcash signer. Keep your spending keys in Vizor Vault. Use Vizor Wallet on your everyday phone to check your balance and send ZEC. The two phones communicate only through QR codes.

[Get Started](start.md) [For Developers](../developers/introduction.md)

> **Pre-release** · Use test accounts and test funds only. A future build may change the data format without a migration path.

## How QR signing works

1. **Pair once** · Vault shows the account QR. Wallet scans it and can then track your balance and activity.
2. **Review offline** · Wallet shows a payment request. Vault scans it and shows the full address, amount and fee.
3. **Sign and send** · You approve on Vault. Wallet scans the signed response, verifies it and broadcasts the payment.
