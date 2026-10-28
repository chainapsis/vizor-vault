# Public synthetic linked-TEX native-vault fixture

This Testnet-only pair uses the published BIP39 entropy-zero vector.
It contains no production wallet material and must never receive funds.

The complete fixture is regenerated from the repository's public synthetic
linked-TEX host builder by `generate_linked_tex_native_vault`. It derives the
current account export and TEX extension, builds both original PCZTs, signs the
exact current request, proves the funding PCZT, and extracts both final
transactions.

The request, response, core review and QR frames use the current
`LinkedTexReview` contract. The full address is a native presentation field,
validated against the actual payment script and bound by the linked digest.
No validator fallback or alternate hash contract is introduced. The manifest
hashes every generated artifact, and both extracted transaction IDs equal the
original effects.

Native tests derive the matching context locally from the public native vault,
validate the complete pair, produce fresh signatures, and admit only the exact
bound response. Proofs and final transactions are online host verification
inputs, never signer dependencies or product exports. This fixture does not
establish platform authentication, camera acquisition, physical-device support
or product-route acceptance.
