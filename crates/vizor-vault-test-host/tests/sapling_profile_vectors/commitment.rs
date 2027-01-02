//! Candidate account IDs and PQ reissuance for the public synthetic fixture.
//! This domain is experimental. It is not registered for product use.

use super::{identity_input, public_export};
use secp256k1::{Message, ecdsa};
use sha2::{Digest, Sha256};
use transparent::keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope};
use vizor_vault_protocol::{AccountCommitment, NetworkId, pq_keys::AccountPqKeys};
use vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED;

const DOMAIN: &[u8] = b"vizor-vault/scope-account/v1\0";

// SHA-256 checksums of the candidate ID and the PQ binding digest, respectively.
// Derived from the independently assembled public fixture layout. Neither
// checksum is a wire field. The candidate ID itself uses one hash.
fn checksums(network: NetworkId) -> (&'static str, &'static str) {
    match network {
        NetworkId::Mainnet => (
            "9eb33995b9f4a83507148feaf00a7d54b9e70201068fe01707b5ada06bcf48e6",
            "6378aa08c73c1192f117022ca3a4d04251d43473f5bdb26381eecea875df5b1f",
        ),
        NetworkId::Testnet => (
            "06ca8745f9803810e46dc82e2cce4009b94852c3da8626e5cba50af6fb43ac52",
            "9174347582363881b3a6857605dd6c1006651974a25f96c7d2c5a5255f174c43",
        ),
    }
}

pub(super) fn candidate_id(input: &[u8]) -> AccountCommitment {
    let hash = Sha256::new()
        .chain_update(DOMAIN)
        .chain_update(input)
        .finalize();
    AccountCommitment::new(hash.into())
}

// Fixed fixture layout checked by the parent module. Derive the verifier
// from the projected public account rather than consulting the source UFVK.
fn verifier(input: &[u8]) -> secp256k1::PublicKey {
    AccountPubKey::deserialize(input[107..172].try_into().unwrap())
        .unwrap()
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
        .unwrap()
}

fn verifies(keys: &AccountPqKeys, id: &AccountCommitment, key: &secp256k1::PublicKey) -> bool {
    let Some(compact) = keys.binding_signature() else {
        return false;
    };
    let Ok(signature) = ecdsa::Signature::from_compact(compact) else {
        return false;
    };
    let message = Message::from_digest(keys.binding_digest(id).unwrap());
    ecdsa::verify(&signature, message, key).is_ok()
}

#[test]
fn candidate_id_binds_network_index_policy_and_both_scope_slots() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let export = public_export(network, false);
        let input = identity_input(&export);
        let id = candidate_id(&input);
        assert_ne!(id, export.account_commitment);
        assert!(hex::encode(Sha256::digest(id.as_bytes())) == checksums(network).0);
        // Every byte participates, including both scope tags. This tests
        // commitment coverage only, not the admissibility of modified inputs.
        let mut changed = input.clone();
        for byte in 0..changed.len() {
            changed[byte] ^= 1;
            assert_ne!(candidate_id(&changed), id, "unbound byte {byte}");
            changed[byte] ^= 1;
        }
        let (left, right) = changed.split_at_mut(272);
        left[174..270].swap_with_slice(&mut right[..96]);
        assert_ne!(candidate_id(&changed), id);
        let restored = public_export(network, false);
        assert_eq!(candidate_id(&identity_input(&restored)), id);
    }
}

#[test]
fn pq_reissue_preserves_receivers_but_requires_the_new_account_binding() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let export = public_export(network, true);
        let input = identity_input(&export);
        let commitment = candidate_id(&input);
        let key = verifier(&input);
        let old = export.pq_keys.as_ref().unwrap();
        assert!(verifies(old, &export.account_commitment, &key));
        assert!(!verifies(old, &commitment, &key));

        // Derive the account locally from the public fixture. The PQ API
        // takes a commitment from its caller and derives the ordered key list.
        // A product caller must rederive the entire profile before this step.
        let account = vizor_vault_core::bonsai::PqAccount {
            account_index: export.checked_index().unwrap(),
            network,
            commitment,
            seed_fingerprint: *export.seed_fingerprint.as_bytes(),
            transparent_account: input[107..172].try_into().unwrap(),
            orchard_viewing_key: input[9..105].try_into().unwrap(),
            switched_viewing_key: None,
        };
        let issued =
            vizor_vault_core::bonsai::account_keys(&SYNTHETIC_VAULT_SEED, &account).unwrap();
        assert!(issued.public_keys() == old.public_keys());
        assert!(verifies(&issued, &commitment, &key));
        assert!(!verifies(&issued, &export.account_commitment, &key));
        let binding = issued.binding_digest(&commitment).unwrap();
        assert!(hex::encode(Sha256::digest(binding)) == checksums(network).1);

        // Swapping scopes leaves the transparent verifier intact. Binding to
        // the recomputed ID still rejects the unchanged signature.
        let mut changed = input.clone();
        let (left, right) = changed.split_at_mut(272);
        left[174..270].swap_with_slice(&mut right[..96]);
        assert!(verifier(&changed) == key);
        assert!(!verifies(&issued, &candidate_id(&changed), &key));

        let mut mutated = issued.public_keys().to_vec();
        mutated[0][0] ^= 1;
        let unsigned = AccountPqKeys::new(issued.public_keys().to_vec()).unwrap();
        assert!(!verifies(&unsigned, &commitment, &key));
        let swapped = AccountPqKeys::new(mutated)
            .unwrap()
            .with_binding_signature(*issued.binding_signature().unwrap());
        assert!(!verifies(&swapped, &commitment, &key));
    }
}
