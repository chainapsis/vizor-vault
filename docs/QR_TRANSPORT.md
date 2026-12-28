# QR Transport Contract

Normative QR scan, presentation, and resource-bound invariants. Implementation and capacity models live in `crates/vizor-vault-protocol`, `crates/vizor-vault-mobile`, `app/android`, `app/ios`, and `scripts/signing_capacity/`.

## Accepted request intake

Wallet and Vault encode the original message and each frame using the [canonical Protobuf schema](../crates/vizor-vault-protocol/PROTOCOL.md#canonical-protobuf-and-qr-framing). The QR contains a single byte segment, with no text encoding or compression. Native scan adapters submit the decoded bytes directly to Rust. The signing frame limit is 1,568 bytes including the header. Duplicate attempts and density changes consume the same cumulative budget of two units per byte plus three per scan. Plain addresses use a separate text path.

Every frame repeats the session metadata, so scanning can start anywhere. Progress counts distinct logical shards toward the source count K. Repacking the same shards at lower density preserves that progress. Identical repeats contribute nothing. Non-canonical, oversized, or cross-session fragments fail closed without leaking payload contents to Dart.

## Native scan presentation handoff

Native scan controllers hand off only verified opaque handles and structured review DTOs to Flutter; raw QR bytes never cross into retained Dart state.

## QR presentation lifetime

Presented QR codes (account export and signed responses) are bound to the active session epoch and cleared immediately on lock, background, wallet switch, or cancellation.

## Account and receive-address display packets

Native code sends the renderer a packet of at most 96 KiB. A four-byte unsigned big-endian length precedes that many bytes of UTF-8 JSON metadata (at most 1,024 bytes), followed by the QR matrices. For account export, `frameSizes` lists the two primary sides and `coarserFrameSizes` lists the four- and eight-frame cycles. The matrices follow in that order. For receive addresses, `frameSize` and `quantumSafe.frameSize` give the two sides in display order.

Each matrix starts at a byte boundary. Dark modules are one bits, ordered left to right then top to bottom, most significant bit first. Each side is a valid QR dimension from 21 through 117. Each matrix uses exactly `ceil(side² / 8)` bytes, with zero padding in the last byte. Readers reject truncation, nonzero padding and trailing bytes.

## Plain receive-address scan

Scanning a plain receive address performs read-only ownership verification against the active viewing context and never opens a signing session.

## Bounds

All shard counts, fragment sizes, PCZT payload limits, and compact-view bounds are defined in `crates/vizor-vault-protocol` and `crates/vizor-vault-core/src/spend/shape.rs`. Never raise or remove a bound without measured device evidence.

### Wallet request send profiles

Wallet targets 420 payload bytes on mobile and 882 on desktop. Requests with two shards per QR can switch to one without changing the session. Profiles and capacity envelopes are validated by `cargo test --locked -p vizor-vault-test-host --test round_capacity` and `scripts/signing_capacity/test_capacity.py`.

## Native signed-response QR conversion

Signed responses are encoded into bounded animated binary frames in native/Rust using the response schedule metadata verified by `scripts/check-mobile-abi.py` and the signing-UI gate.

A primary cycle shows all originals followed by an equal number of Reed–Solomon repairs for multipart responses. Up to 64 primary frames, the optional coarser cycle shows one shard per QR, first originals and then repairs. The primary count is projected from the canonical signing response length before approval. The QR encoder uses the actual Protobuf length for shard width. The signature, commitment, and review hash domains remain unchanged.
