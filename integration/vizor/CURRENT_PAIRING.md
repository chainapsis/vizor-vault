# Current released-product pairing

Recorded 2026-11-17. This is a product identity record, not a new wire format,
source-verifier receipt or blanket interoperability claim. It names the released
Companion 4016 product. Moving repository heads are not release identities.

## Exact product identities

| Item | Identity |
| --- | --- |
| Vault | Vizor Vault 0.1.0 / build 2026102108 |
| Vault source | `313891896bd263386cf5079d5587165a2986acee` |
| Vault tree | `4cb5c1b10c09cab6d9a418c8275204b07b500400` |
| Vault app identity | `com.chainapsis.seal` on iOS and Android |
| Companion | Vizor 1.0.0 / build 2026114016 |
| Companion repository | private `chainapsis/vizor-wallet-offline-companion` |
| Companion product source | `f72f263d7d833a322475056aea28d93cc42aaab5` |
| Companion product tree | `a370aaec6d423ddc6b90126a609d1183eb3c2657` |
| Companion vendored Vault SDK | `638603517b5726312e947996361e008a9fe8055b` |
| SDK tree | `5d1e491dcd13638b32bb7f5e76ce5d56b1c57455` |
| Coordinated wire-v1 corpus SHA-256 | `49e2b12b4a45cebf02d5f1de0d16043ffe25539988791f8d4aa0f2b42ab781c8` |
| Companion iOS ZIP SHA-256 | `342aef4a494b37159577879cfb9a4cefe7a913449e9f07d490d8e3050632a18a` |
| Companion Android APK SHA-256 | `87bddddc3d738347c092e4474f31c589f37b21725a903aeabe49b69a48a8c1cb` |
| Companion candidate manifest SHA-256 | `12bc6550f61718b8755aea1f47abf4bc699d7bd023ac3bfd4dfe8da51b73737d` |

The Companion product commit is distinct from test-maintenance revision
`fac51100b7ae370dd41ab4c04e526bf858246b51`. That revision was recorded as
product/SDK-identical, but it is not the source pin used to build 4016. A later
Common 4 synchronization based on upstream 8d9fcffb0, and a future Common 5.4
re-pin, are separate development work; neither is silently substituted here.

## Scope and acceptance

The pair uses the compact typed `vv-*` wire contract. The logical name “wire v1”
does not introduce a version byte or negotiate old `zos`/`ur:bytes` layouts.
Current successful request routes use signing rounds. The approved flat-intake
retirement is a separate unit and has not been applied by this document change.
Account identity and QR bytes follow the [transaction contract](../../docs/CORE_TRANSACTION_CONTRACT.md)
and [transport contract](../../docs/QR_TRANSPORT.md), not the historical manifest.

Evidence is attributed to its actual date and source:

- Companion 4016 was source/static-artifact reviewed and installed on the iPhone
  12 mini and A53 in November 2026. The 2026-11-08/09 record reports user acceptance
  and a two-phone Testnet send with Vault 2094. Claude did not directly observe
  every item. This is not a fresh send with Vault 2108.
- Vault 2108 has fresh source-bound software gates, including both native lanes,
  actual-store tests and six round-signing cases/eight executions. Its updated
  UI leaves custody, pairing identities and QR wire unchanged from 2107.
- On 2026-11-17 the user checked 2108 on the iPhone and chose to skip the A53
  hardware check for now, then authorized main `31389189`. Android Prepare→system
  Settings→Prepare and Samsung fallback routing remain **NOT RUN on hardware**.
  No fresh 2108 two-phone-send observation is claimed here.
- Companion 4016 is the last recorded installed product version used for this
  record, not a fresh device query or a claim that a development head is installed.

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
