# Synthetic TX1 effects v2

These are fresh Keystone requests from zcash_voting 5.5.1 at
`678f140c40890c89cdf5f3cea4285eba5e4c766e`. Each uses the corresponding
public synthetic one-note input in `governance-bip39-v1` and the same
account export as `governance-tx1-profile-v1`.

For each network the producer set the snapshot before preparing the bundle,
called `PreparedDelegationBundle::keystone_request` twice against the same
database, checked byte identity and validated the saved effects. It signed
the original Ironwood action at index zero and verified the signature against
the returned randomized key and sighash. Fresh preparation randomizes note
openings. The manifests capture these for the Vault witness.

The effects blob is a producer reference. Vault receives a PCZT with the
existing governance context. Neither live funding nor broadcast is exercised.
