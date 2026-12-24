# Multiple vaults

One phone can hold up to five separate vaults. Each uses its own PIN or password and has its own backup. Each vault uses account index zero. Additional numbered accounts under one seed are unavailable.

## Add or switch vaults

1. **Vault** · From a base vault open **Settings → Add another vault**. [Create or restore](backup.md) and choose a unique credential.
2. **Vault** · Choose **Lock Vizor Vault** in Settings. Enter the credential of the vault you want to open. Check its name.
3. **Wallet** · [Pair](connect.md) each vault separately. Select the matching account before preparing a payment.

![Settings with Passphrase account and Add another vault](../../public/screenshots/gallery-vaults-light.png "Use Add another vault for a separate backup, or Passphrase account for an extra word.")

## Passphrase account

1. **Vault** · Open the base vault and choose **Settings → Passphrase account**. Enter the exact extra word (BIP39 passphrase). This is separate from the local PIN.
2. **Vault** · Keep a secure offline backup of the extra word separately from the 24 words. A different entry can open a different account. The words alone recover only the base vault.
3. **Wallet** · Pair this account separately. [Verify an address](receive.md) each time you recover it.
4. **Vault** · Lock when finished. Reopen through the base vault with the same extra word. Leaving the app can close this account sooner than your normal auto-lock delay.
