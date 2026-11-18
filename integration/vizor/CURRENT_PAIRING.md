# Current released-product pairing

Recorded 2026-11-19. This is a product identity record, not a new wire format,
source-verifier receipt or blanket interoperability claim. It names the accepted
Vault 2110 and Companion 4017 products. Moving repository heads are not release
identities.

## Exact product identities

| Item | Identity |
| --- | --- |
| Vault | Vizor Vault 0.1.0 / build 2026102110 |
| Vault source | `73e1585f2abc6837d3178b4b9adf1de90f4ffd64` |
| Vault tree | `a231b6eeefb5cc8bb3aa3d50e3eecdb152832d75` |
| Vault app identity | `com.chainapsis.seal` on iOS and Android |
| Vault iOS Runner SHA-256 | `36dff3838cbef3f2a692936c64985489fda8c9a2cc1ea0fe8e4b66dc8fa24a15` |
| Vault iOS ZIP SHA-256 | `a459c4f89575f2ca0b848fd1eac5a49533be8b7b74a70b9290545a5d31af0f83` |
| Vault Android APK SHA-256 | `a2d590515325c86a6c09e8cb2c82681620f58e0eabc482fd3315cdbb71af6208` |
| Vault candidate manifest SHA-256 | `058c9cd4fb83d6e142fd55dd72e7c3911fe3a5c7ae5efc830a98e934c5aeeadb` |
| Companion | Vizor 1.0.0 / build 2026114017 |
| Companion repository | private `chainapsis/vizor-wallet-offline-companion` |
| Companion product source | `befbf3b22c1da7e08aefccb8bd05848a2f21c9e3` |
| Companion product tree | `5e80e0feac61f53afa50dec2555d948c4d773f30` |
| Companion private default branch (reported) | `rowan/offline-companion` |
| Companion vendored Vault SDK | `08430310e615b331c07519d9d7887828f1693368` |
| SDK tree | `a1d2690e6275fc4f5f6c75a261504752c0baed8e` |
| Frozen coordinated wire-v1 corpus SHA-256 | `49e2b12b4a45cebf02d5f1de0d16043ffe25539988791f8d4aa0f2b42ab781c8` |
| Companion iOS ZIP SHA-256 | `a79af68ef144feeb2e5fae8e9d3dd7d7cbf055cf3b0d7f087d13914c67bab79d` |
| Companion Android APK SHA-256 | `58f1b839847e7ece84fcf3ee5e1b2dac3838f4b29b84f6e75cd6ab213ddf5835` |
| Companion corrected candidate manifest SHA-256 | `6bdfb9fb4a7aeec8b19e0894d994e101f802b627452a8328d00ac4746781e79a` |

The Companion default-branch name is a reported location, not a substitute for
its product commit/tree. Its Common 5.4 SDK is pinned above. The corrected 4017
manifest fixes only rollback.version (4015 to 4016); the signed binaries and
product source did not change. Superseded development candidates are not the
operative installed product.

## Scope and acceptance

The pair uses the compact typed `vv-*` wire contract. The logical name “wire v1”
does not introduce a version byte or negotiate old `zos`/`ur:bytes` layouts.
Current successful request routes use signing rounds. Main 08430310 retired
both flat `vv-sign-request` and `vv-batch-request` intake through the existing
unsupported-request outcome; this documentation change removes no route.
Account identity and QR bytes follow the [transaction contract](../../docs/CORE_TRANSACTION_CONTRACT.md)
and [transport contract](../../docs/QR_TRANSPORT.md), not the historical manifest.

Evidence is attributed to its actual date and source:

- The Common 5.4 host compatibility work at Vault 08430310 exercised three
  original-consumer pairs: released 4016 f72f263d7 / SDK63860351, accepted private
  Common 4 f3fb745e / SDK79b4afbd, and Common 5.4 ac11b0ab8 / SDK08430310.
  The base evidence is 21 scenario tests and 324 original-PCZT signatures.
  Companion 4017's later source delta is test-only; the product/SDK bytes match
  that accepted Common 5.4 consumer. These are host/source results, not optical,
  device, full-chain or blanket interoperability acceptance.
- The user checked Vault 2109 with Companion 4017 on the iPhone 12 mini and
  accepted them (reported 2026-11-18). This record does not infer which transfers
  or amounts were exercised from that acceptance.
- The user subsequently checked and accepted Vault 2110 on the same iPhone.
  Companion 4017 remains the recorded accepted installed Companion. Vault 2110
  changes Settings display and QR wallet-start reading size only; its native,
  custody, authentication, signing and wire source boundaries equal 2109.
- A53 hardware checks were skipped for Vault 2108, 2109 and 2110 and remain
  **NOT RUN** for these builds. Android Prepare→system Settings→Prepare and
  Samsung fallback routing stay on the A53 hardware checklist. No fresh
  2110 two-phone-send result or current A53 installed version is claimed here.

This documentation update performs no source checkout verification of Companion,
no device inspection, build, install, key access or network/signing operation.
It does not bless pending work, infer funds moved or transfer old native-catalog
results to a later source.

## Historical validation stays frozen

[`pairing.toml`](pairing.toml) remains the exact schema-3 historical validation
manifest for Companion 1081cbd2, its old canonical SDK, catalogs and producer
captures. Its bytes, fixture/provenance hashes and verifier inputs are unchanged.
It is authoritative only for replaying that dated validation, not the current
released-product identity above. The historical verifier continues to consume
that manifest; this Markdown record is not a new runtime or verifier input.

The full-source catalog and physical acceptance are separate. See
[the verifier guide](README.md) and [the integration contract](../../docs/COMPANION_INTEGRATION.md).
