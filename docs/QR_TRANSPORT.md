# QR Transport Contract

Normative QR scan, presentation, and resource-bound invariants. Implementation and capacity models live in `crates/vizor-vault-protocol`, `crates/vizor-vault-mobile`, `app/android`, `app/ios`, and `scripts/signing_capacity/`.

## Accepted request intake

The [canonical Protobuf schema](../crates/vizor-vault-protocol/PROTOCOL.md#canonical-protobuf-and-qr-framing) defines binary frames for account exports, signing requests and responses. Each QR carries one byte segment without text encoding or compression. Native adapters submit the decoded frame to Rust. Signing request intake allows 1,568 bytes per frame including the header, up to 256 source shards, 1,024 attempts and 1,572,864 cumulative cost units. Each scan costs twice the frame length in bytes plus three, including repeats and density changes. Plain addresses use a separate text path.

Every frame repeats the session metadata, so scanning can start anywhere. Progress counts distinct shard indices toward the source count K. Repacking the same shards at lower density preserves progress. Identical repeats add no progress. Conflicting repeats, oversized frames and cross-session fragments fail closed. Mobile uses `SigningRoundRequestReassembler::new_untimed()` with lifecycle and resource checks. The protocol’s 120-second timed reassembly limit does not apply to that constructor.

## Native scan presentation handoff

Flutter receives signing scan handles, progress and structured review data. The binary signing request frames and PCZTs stay outside Dart. For a plain address check, Flutter receives the scanned address bytes and verification result. `AddressVerification` clears its address buffer on close.

## QR presentation lifetime

Native hosts cover private content on loss of foreground. Backgrounding revokes account and receive-address reveals. Before auto-lock, Rust can retain a settled signing display for the current base account if admission remains open and the selection is stable. The retained display may be a review or a signed response without Sapling proof keys. Passphrase accounts do not qualify.

Cancelling a scan can preserve an earlier response. Ending the round or locking revokes access, and cleanup drains outstanding work. The five-minute approval deadline applies through the first successful Rust response metadata read. Redisplay after that handoff depends on the live session.

## Account and receive-address display packets

Native code sends Flutter a display packet of at most 96 KiB. A four-byte unsigned big-endian length precedes that many bytes of UTF-8 JSON metadata (at most 1,024 bytes), followed by QR matrices. For account export, `frameSizes` lists the two primary sides and `coarserFrameSizes` lists the four- and eight-frame cycles. The matrices follow in that order. The receive packet carries both address strings and their matrices, with sides `frameSize` and `quantumSafe.frameSize` in display order.

Each matrix starts at a byte boundary. Dark modules are one bits, ordered left to right then top to bottom, most significant bit first. Each side is a valid QR dimension from 21 through 117. Each matrix uses exactly `ceil(side² / 8)` bytes, with zero padding in the last byte. Readers reject truncation, nonzero padding and trailing bytes.

## Plain receive-address scan

Scanning a plain receive address performs read-only ownership verification against the active viewing context and never opens a signing session.

## Bounds

`vizor-vault-protocol` defines transport and signing limits. `crates/vizor-vault-core/src/spend/shape.rs` checks transaction shape. Mobile reveal limits live in `crates/vizor-vault-mobile/src/viewing_api/reveal_flow.rs`, and Flutter checks packet dimensions in `app/lib/features/account/native/account_client.dart` and `app/lib/core/qr/qr_frame.dart`. Never raise a bound without measured device evidence.

### Wallet request send profiles

The Wallet profiles modeled here target 420 payload bytes on mobile and 882 on desktop. Requests with two shards per QR can switch to one without changing the session. Check the capacity envelopes with `cargo test --locked -p vizor-vault-test-host --test round_capacity` and `python3 -B scripts/signing_capacity/test_capacity.py`.

## Native signed-response QR conversion

Rust provides response schedule metadata and renders individual QR matrices for Flutter playback. `scripts/check-mobile-abi.py` checks primary, repair and coarser counts. The signing-UI gate evaluates platform runs for the configured signing cases.

A primary cycle shows all originals followed by an equal number of Reed–Solomon repairs for multipart responses. With up to 64 primary frames, the optional coarser cycle shows one shard per QR, originals then repairs. Rust projects the primary count from the canonical response length before approval. Actual Protobuf length determines shard width. Changing density preserves the signed data and binding hashes.
