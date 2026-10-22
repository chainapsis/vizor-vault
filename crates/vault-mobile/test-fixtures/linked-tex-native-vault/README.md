# Public synthetic linked-TEX native-vault fixture

This Testnet-only pair uses the published BIP39 entropy-zero vector.
It contains no production wallet material and must never receive funds.

The fixture originates at commit `6a9b768`,
`crates/haze-mobile/test-fixtures/linked-tex-native-vault/`. All original,
signer and proven PCZTs, reference final transactions, ordinary account export,
TEX extension and detached signatures are preserved byte-for-byte. The
historical manifest schema identifier is preserved.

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
