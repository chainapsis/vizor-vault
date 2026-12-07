# Vault protocol SDK

The QR contract is specified in [PROTOCOL.md](PROTOCOL.md).
Its three typed UR families are `vv-account`, `vv-round-request` and
`vv-round-response`, using deterministic CBOR maps.
Message bodies, logical manifests and semantic hash preimages carry no format
version element. Software versions are not transmitted in QR data.

The current Vault application admits `vv-round-request`, and the experimental
`vv-pq-request` and `vv-pq-keys-request` behind a setting. It refuses the
retired flat `vv-sign-*` and `vv-batch-*` types before review or protected
retrieval. Those types have no SDK codec; see
[refused message types](PROTOCOL.md#refused-message-types).

Signing-round responses retain their operation, network, account, manifest,
round, review and accepted-prefix bindings. Their children are ordered signature
arrays; consumers must compare the request member count and their independently
computed bindings and verify every signature against the original request.
The core SDK supplies the complete cryptographic verification path.

The protocol crate provides bounded canonical codecs, typed UR reassembly and
semantic binding primitives. Type-header classification alone is not message
validation or signing authority. Unknown `vv-*` families are distinguished by a
bounded vendor-header helper; they have no numeric wire-version fallback.

Public fixtures are generated through the host-only coordinated
`generate_protocol_v1_fixtures` entrypoint. Production builds exclude host fixture
constructors and test authorization. The current pass omits the three retired
flat mobile DTO outputs. Fixture regeneration and retained external snapshots
are described in [fixtures](../../fixtures/README.md).
Native bridge/MethodChannel versions and
consensus transaction versions are separate from this QR contract.
