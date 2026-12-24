# Post-quantum

Post-quantum funds are transparent coins protected by a post-quantum signature scheme called Bonsai instead of ECDSA. They are optional. You can support shielded payments alone. The sample still checks any key included in the account QR before importing the account.

> **Experimental.** Post-quantum transactions use transaction version 7 and need NU8. The Zcash crates used by this SDK set NU8 activation at height 3,685,000 on Mainnet and 4,726,000 on Testnet. Vault refuses a transaction that expires before then.

Tell your users that these payments are public. Amounts and addresses are visible on chain, as with other transparent funds.

## Verify the key

A viewing key cannot derive post-quantum keys, so the phone sends one in the account QR code when the user chooses to share it. The account signs the key with its external transparent key at index 0. **The SDK does not verify that signature for you.** Without the check, a tampered QR code could direct the user's funds to someone else's key.

```rust,ignore
{{#include ../../examples/companion-wallet/src/quantum_safe.rs:verified_key}}
```

If the check fails, reject the whole account scan. Do not import the account without the key, because the code was damaged or changed.

## Receive

The format has room for ten keys, but Vault exports only the one at index 0. Refuse any other number. This gives the user one post-quantum address, which is reused for every deposit.

The key can be missing because the user chose **Shielded only**. They can scan again later to add it.

## Spend

The signing steps do not change. Four details do:

- **Use the version 7 PCZT.** When transparent or post-quantum coins fund an Ironwood transfer, the signing copy can omit both dummy spend witnesses or retain both. Vault rejects a single missing witness. Keep both in the original for proving.
- **Include key origins.** Every post-quantum input needs one, and so does change. Vault proves with the seed that it owns the keys before it signs, and refuses a false claim.
- **Expect a large response.** Each signature is 7,812 bytes, so a response can reach 149 QR codes in one pass. Tell the user that this scan takes longer.
- **Create the response scanner from the prepared request.** `requires_bonsai()` selects the larger size limit. A scanner made for an ordinary response rejects a post-quantum one, and the other way round.

| Limit for one transaction | Value |
| --- | --- |
| Post-quantum inputs | 16, also the most for a whole round |
| Transparent inputs when moving funds in | 20 |
| Post-quantum outputs | 16 |
| PCZT size for a coin-funded transaction | 8,192 bytes |

A payment that names the user's own post-quantum key still counts as leaving the account in `review()`. Viewing data cannot prove who owns the key, so only the phone can confirm it when it signs.
