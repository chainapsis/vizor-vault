# Same-account TEX restrictions over retained producer originals

These five public synthetic cases reuse the exact ordinary P2PKH producer
PCZTs in `fixtures/transparent-operations`. They are not captures of a fresh
Companion TEX producer or UI run. The host first validates the ordinary
operation, derives the corresponding TEX address from its verified P2PKH
recipient, and rebuilds the request through the public constructor with that
source restriction. The original recipient script and PCZTs stay unchanged.

Each case uses the current three-item kind-9 Orchard + transparent account
export, current kind-15/16 request and response, native signing, independent
original-PCZT signature verification and proof/final transaction extraction.
The manifest preserves the original producer metadata and separately records
`tex_source_restriction: true`. Ordinary single payments and linked pairs are
covered on Mainnet and Testnet, plus the supported Testnet shielded-parent
linked pair. Shielding cases have no external recipient and are not TEX cases.

The public zero-entropy account controls no real funds. Native host results do
not establish Companion app integration, physical custody, OS authentication,
optical timing, network confirmation or release acceptance.
