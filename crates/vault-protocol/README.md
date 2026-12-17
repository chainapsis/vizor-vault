# Vault protocol SDK

The [QR contract](PROTOCOL.md) defines five typed UR messages using
deterministic CBOR maps. They cover `vv-account`, `vv-round-request`,
`vv-round-response`, `vv-pq-request` and `vv-pq-response`. The experimental
[PQ request](PROTOCOL.md#vv-pq-request-and-vv-pq-response) is accepted on
either selected network. See also [refused message types](PROTOCOL.md#refused-message-types).

For independent signing requests, follow the [round response verification rules](PROTOCOL.md#vv-round-response).
The core SDK supplies the cryptographic verification path.

The protocol crate provides bounded canonical codecs, typed UR reassembly and
semantic binding primitives. Type-header classification alone is not message
validation or signing authority. Unknown `vv-*` families are distinguished by a
bounded vendor-header helper; they have no numeric wire-version fallback.

Production builds exclude host fixture constructors and test authorization.
See [fixtures](../../fixtures/README.md) for regeneration and retained inputs.
Native bridge/MethodChannel versions and
consensus transaction versions are separate from this QR contract.
