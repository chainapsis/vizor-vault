# Same-account transparent operation fixtures

These files contain public synthetic data only. Every case uses 32 zero bytes
of BIP-39 entropy, account zero and the network named in its manifest. Never
send funds to these addresses. They are not device attestation or production
wallet records.

The original PCZTs come from Vizor's existing proposal and
`create_pczt_from_proposal` paths, including its shielding proposal and two-step
ephemeral-output proposal. The ordinary transparent recipient in a linked pair
is set in the proposal before PCZT creation. The full originals are retained;
the request contains the SDK's compact signer redaction of those originals.

The corpus covers ordinary transparent payments; shielding external, internal
and ephemeral transparent inputs on Mainnet and Testnet; linked transparent
parents on both networks; a linked shielded parent on Testnet; and a transparent
input paying a shielded recipient with a nonempty text memo. Regtest captures
are excluded rather than relabeled as a supported signer network.

`account.cbor` is the existing kind-9 Connect envelope for the same shielded
account zero. Its standard UFVK contains Orchard and transparent viewing components only.
The canonical Connect envelope has three items and carries no Sapling viewing
key or separate transparent context. Original producer metadata remains unchanged
and is distinct from the current account export. There is no separate transparent account or kind-14 QR.

Each manifest hashes all captured and generated files and records producer
metadata. `request.cbor`, `response.cbor` and `review.json` bind the complete
operation. Linked cases retain both parent and child, their proofs and final
transactions. Every response signature is independently checked against the
retained originals; proof verification and transaction extraction succeed for
every member before the complete result is accepted. Shielded binding
signatures can be randomized, so regression tests compare transaction identities
and verified effects rather than requiring newly extracted bytes to match.

The host-only `verify_transparent_producer` binary regenerates these files from
the bounded public producer captures. `verify_transparent_capture` independently
checks a freshly captured Android or iOS response against the same originals.
The host prover and test authorization features are excluded from the mobile
signer dependency graph. Platform fixture lanes substitute OS authentication and
camera acquisition; they do not establish physical-device protection or optical
scan reliability.
