# Security

Your keys stay on the offline phone, so a compromised everyday phone cannot spend your funds. It can still ask you to sign the wrong payment. Check every request on Vault.

## What the QR codes carry

| Direction | Contents |
| --- | --- |
| Vault → Wallet, when you connect | Account name and viewing keys, plus a post-quantum public key if you include it |
| Wallet → Vault | An address to check, or a payment or vote to sign |
| Vault → Wallet, after you approve | Signatures. When you spend Sapling funds, also keys that reveal your Sapling activity. |

The 24 words and spending keys never leave Vault. QR codes are its only channel. It does not sync, broadcast, send analytics or use Bluetooth, NFC, USB or the clipboard to exchange wallet data.

## What Vault does

- Reads the amount, recipient and fee from the transaction itself and refuses a payment it cannot verify.
- Signs only the exact request you approved.
- Encrypts each vault with your PIN or password and the phone’s secure key storage, and slows down repeated wrong attempts.
- Covers private screens in the background and blocks screenshots where the system allows it.

## What you need to do

| Risk | How to protect yourself |
| --- | --- |
| A wrong address or amount | Compare both on Vault with a source you trust. |
| Someone scans your account QR or a response | Connect and sign in private. The account QR shows your balance and activity. |
| Someone finds your backup | Hide the paper. The 24 words restore the base vault without your PIN. |
| Someone takes the offline phone | Use a strong PIN or password and keep the phone somewhere safe. |
| The offline phone is compromised | Install only a build you can trust. Vault cannot protect you if the phone itself lies. |

**Offline check** looks for active connections. It cannot prove that the phone is isolated.
