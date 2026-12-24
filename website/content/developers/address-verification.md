# Address Verification

Malware on the computer can replace the receiving address your wallet shows. Because Vault holds the keys, the user can check on the phone that an address is really theirs. Offer this whenever you show a receiving address, and ask for it after pairing.

## Show the address

Draw a normal QR code that contains the plain address:

```text
u1...
```

Send the address alone. Vault does not accept payment links, so leave out the `zcash:` prefix, amounts and memos. This is not a signing request and does not use frames.

On the phone, the user opens **My address**, chooses **Check an address**, and scans your code. The result stays on the phone. Nothing comes back to your wallet, so do not show a "verified" state on its behalf. Ask the user what the phone says.

## What the phone can tell

| Verdict | Meaning |
| --- | --- |
| `OwnedReceive` | A receiving address of this account |
| `OwnedChange` | Belongs to this account, but is a change address |
| `OwnedMixed` | Every part belongs to this account, with receiving and change parts mixed |
| `Foreign` | Not from this account |
| `MixedMismatch` | At least one shielded part is not from this account |
| `Partial` | Some parts are owned, others cannot be checked |
| `Inconclusive` | A transparent address was not found in the range that was searched |
| `Unsupported` | A type of address Vault cannot check |
| `WrongNetwork` | For the other network |
| `UnavailableNetwork` | For regtest |

Only `OwnedReceive` confirms a receiving address.

Two limits matter when you choose which addresses to show:

- **Transparent addresses** are searched up to index 255. A later one gives `Inconclusive` even when it belongs to the user.
- **Post-quantum addresses** are recognized only for key index 0. See [Post-quantum](quantum-safe.md#receive).

## Check it in your wallet first

The same code is in `vault-core`, so you can catch mistakes in your own address derivation:

```rust,ignore
{{#include ../../examples/companion-wallet/tests/behavior.rs:own_address}}
```

This is a test for your code, not protection for the user. A compromised wallet can fake its own result, and that is why the phone check exists.
