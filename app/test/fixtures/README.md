# Public account QR fixture

`account-display.json` is the bounded `displayaccount` response generated from
`fixtures/native-vault/account-export.cbor` through the actual Rust mobile C ABI.
It belongs to the checked-in public synthetic BIP39 account and must never hold
a personal viewing key. It is test input only; it is not a production app asset.

Rust compares its current output with this frozen DTO. Flutter renders its one
93-module frame at integer and fractional display scales. The host raster
decoder and `vault-test-host verify-account-frames` separately verify the pixels
and reassembled bytes against the original account CBOR. These checks establish
software rendering and decoding, not physical camera usability or paired Vizor
interoperability.
