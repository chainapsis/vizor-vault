# Native producer network and proof capture

This immutable public synthetic corpus was exported from PRIVATE Companion
commit `23e97e5702a9c94ee0228c20264e1ce0c0ead503`. `INDEX.json` and its 82
referenced files are preserved byte-for-byte. This README is outside that index.
INDEX SHA256: `ee49d62bea190d15bbb15210236738b61c6124daa697d896edd9a98819aad9ac`.

All eight cases use public zero256 BIP39 entropy, an empty passphrase, the
64-byte BIP39 seed and Account 0. Mainnet and Testnet use their actual native
network parameters and independently derived account keys. SDK synthetic
compact blocks provide funding; these are not transactions with real funds.

The cases are Testnet Max/external Sapling/internal Sapling and Mainnet
Max/ordinary/self payment/external Sapling/internal Sapling. Manifest facts
record the actual selected inputs, positive change notes, reviewed output roles,
ZIP-317 fees and account debit. Owned external self payments retain their
recipient display amount while only the fee leaves the account. This corpus
does not establish denomination splits, multiple change, or a complete migration.

Use `files.proven_original` for proof-only enrichment of the retained original,
before new response signatures. `signed-proven.pczt` is a separate diagnostic.
`final.tx` comes from that proven original plus the exact verified signatures.
Original/compact/request/response, owner and baseline signatures remain distinct
authorization inputs; filenames or manifests alone do not authorize a spend.

The two public VK files are canonical ceremony-prefix diagnostics. Verification
requires both fully verified Sapling parameter files and real proof extraction;
the VK prefix files are not replacement authority. Full parameters are not
included. Root checked the 13 source Git blobs, indexed sizes/hashes, canonical
parameter hashes and exact VK prefixes before import. Independent host
authorization/finalization and mobile app acceptance remain separate gates.

No physical custody, OS authentication, camera exchange, chain acceptance or
supported-device claim follows from these synthetic producer captures.
