# Security Considerations

Vault protects the user even if your wallet is compromised: it will not sign without showing what it signs. Your wallet still has duties that Vault cannot take over.

## What each side can rely on

**Vault does not trust your wallet.** It reads every amount and recipient from the transaction and refuses what it cannot explain to the user.

**Your wallet should not trust a QR code.** Anyone can make one that decodes correctly. Accept an account only after the checks in [Account Pairing](account-pairing.md#check-the-account), and a response only after `verify_response` succeeds.

**The user should trust the phone.** If your wallet and the phone disagree, the phone is right. Never tell users to approve something that looks different there.

## Your checklist

Pairing:

- Refuse an account from another network.
- Verify the signature on a post-quantum key, and accept only one key.
- Ask the user to check the first receiving address on the phone.

Signing:

- Create all identifiers with a secure random source, and never reuse them.
- Run `prepare_request` and compare its totals with what you showed the user.
- Verify the response against the same prepared request.
- Add signatures only to the original transaction you saved, after comparing the sighash.
- Compare the final transaction ID with the reviewed one before broadcasting.

Data:

- Treat viewing keys, addresses, memos, PCZTs, requests and responses as private. Keep them out of logs, crash reports, analytics and the clipboard.
- Erase Sapling proof keys as soon as the proof is done.
- Turn off debug logging of camera results in release builds. It would record whole messages.

## Limits of the design

- **Pairing is not authenticated.** The account QR code carries no proof of which device made it. That is why the address check matters.
- **The seed fingerprint is not covered by the account commitment.** Use it for key paths, not to identify an account or prove who owns it.
- **Verification does not replace consensus.** The SDK checks that a transaction matches the account and Vault's rules. Your node decides whether it is valid on chain.
- **Viewing keys expose history.** Pairing gives your wallet, and anyone who compromises it, a full view of the account.

## Keep the phone offline

Do not add a second channel. Vault has no network, Bluetooth, NFC, USB or deep-link interface by design, and an integration must not ask users to connect the phone in order to sign.

## Report a problem

Report suspected vulnerabilities privately, as described in `SECURITY.md` at the root of the repository. Include the commit and steps that use synthetic data. Never send a real recovery phrase or key.
