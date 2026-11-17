# Vault protocol SDK

The current, unreleased QR contract is specified in [PROTOCOL.md](PROTOCOL.md).
Its seven typed UR families use the `vv` namespace and deterministic CBOR maps.
Message bodies, logical manifests and semantic hash preimages carry no format
version element. Software versions are not transmitted in QR data.

The current Vault application admits `vv-round-request` only. It refuses the
outer `vv-sign-request` and `vv-batch-request` kinds before review or protected
retrieval. Their SDK codecs remain for frozen vectors and historical verifiers;
codec availability is not application admission.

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
flat mobile DTO outputs; frozen historical fixture bytes remain unchanged.
Native bridge/MethodChannel versions and
consensus transaction versions are separate from this QR contract.
