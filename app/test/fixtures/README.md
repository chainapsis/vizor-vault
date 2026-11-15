# Public account QR fixture

`account-display.json` is the bounded native presentation DTO generated from
`fixtures/native-vault/account-export.cbor` through the Rust mobile account renderer.
The public test producer uses the normal native network activation path.
It belongs to the checked-in public synthetic BIP39 account and must never hold
a personal viewing key. It is test input only; it is not a production app asset.

Rust compares its current output with this frozen DTO. Flutter renders its one
109-module frame at integer and fractional display scales. The host raster
decoder and `vault-test-host verify-account-frames` separately verify the pixels
and reassembled bytes against the original account CBOR. These checks establish
software rendering and decoding, not physical camera usability or paired Vizor
interoperability.

Regenerate the related presentation fixtures after the coordinated wire pass with
`scripts/publish-wire-presentation-fixtures.py --generated-root <generated-root>
--output <fresh-output>`. `wire-compaction-provenance.json` records source-file
hashes, exact producer selectors and the historical schema-1 publication. The
current schema-2 account display receipt adds nullable `walletStartHeight` and
changes only the local `protocolVersion`; its QR frame bytes are unchanged.
`wallet_start_provenance_test.dart` reconstructs the published schema-1 receipt
and checks its exact length and SHA-256 separately from the active receipt hash.
No previous-wire decoder is linked into the app; historical pure-UI output-role
snapshots retain their own provenance.
