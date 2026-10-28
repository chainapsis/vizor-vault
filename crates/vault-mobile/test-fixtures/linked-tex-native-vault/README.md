# Public synthetic linked-TEX native-vault fixture

This Testnet-only pair uses the published BIP39 entropy-zero vector.
It contains no production wallet material and must never receive funds.

The fixture originates at commit `6a9b768`,
`crates/haze-mobile/test-fixtures/linked-tex-native-vault/`. All original,
signer and proven PCZTs, reference final transactions, request IDs, review,
effect hashes and detached signatures are preserved byte-for-byte.
`generate_linked_tex_native_vault` derives the capability-free ordinary account
export and TEX extension from the same public native-vault material through the
current typed SDK. The unchanged current kind-7 codecs recover the original
request and response; only their outer TEX-context-dependent bindings and QR
frames are rebuilt. The historical manifest schema identifier is preserved.

The request, response, core review and QR frames are reconciled to the current
`LinkedTexReview` contract: the full address is a native presentation field,
validated against the actual payment script and bound by the linked digest;
it is not an additional field inside the frozen core review hash. No validator
fallback or alternate hash contract is introduced. The manifest records this
reconciliation and hashes every artifact. Both detached signatures are verified
against the original PCZTs and both extracted transaction IDs equal the
original effects. Reference final authorization bytes need not equal a new
finalization's randomized authorization data.

Native tests derive the matching context locally from the public native vault,
validate the complete pair, produce fresh signatures, and admit only the exact
bound response. Proofs and final transactions are online host verification
inputs, never signer dependencies or product exports. This fixture does not
establish platform authentication, camera acquisition, physical-device support
or product-route acceptance.
