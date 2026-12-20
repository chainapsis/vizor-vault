//! Candidate account IDs and PQ reissuance for the public synthetic fixture.
//! This domain is experimental. It is not registered for product use.

use super::{identity_input, public_export};
use secp256k1::{Message, ecdsa};
use sha2::{Digest, Sha256};
use transparent::keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope};
use vault_protocol::{AccountCommitment, NetworkId, pq_keys::AccountPqKeys};
use vault_test_host::fixture::SYNTHETIC_VAULT_SEED;

const DOMAIN: &[u8] = b"vizor-vault/scope-account/v1\0";

// SHA-256 checksums of the candidate ID and the PQ binding digest, respectively.
// Cross-checked using Python hashlib and OpenSSL on public fixtures. Neither
// checksum is a wire field. The candidate ID itself uses one hash.
fn checksums(network: NetworkId) -> (&'static str, &'static str) {
    match network {
        NetworkId::Mainnet => (
            "81d2563beced50100e0728ea7421b28f43de01b179dd369587d1ce0d7e8ef819",
            "e54728163d3e47a533497deb9dfe08529cec182518df3a72a28dd6e6749fb894",
        ),
        NetworkId::Testnet => (
            "8c3d442d8eb1de403918433fd89865813b2795dffb679a15252e0a306eac446d",
            "7fc88a58008edc30ad63a88439c6b523afea974fc73e9d7e5da1d77ceaeed68e",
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
    AccountPubKey::deserialize(input[111..176].try_into().unwrap())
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
        let (left, right) = changed.split_at_mut(278);
        left[179..275].swap_with_slice(&mut right[..96]);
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
        let account = vault_core::bonsai::PqAccount {
            account_index: export.checked_index().unwrap(),
            network,
            commitment,
            seed_fingerprint: *export.seed_fingerprint.as_bytes(),
            transparent_account: input[111..176].try_into().unwrap(),
            orchard_viewing_key: input[12..108].try_into().unwrap(),
        };
        let issued = vault_core::bonsai::account_keys(&SYNTHETIC_VAULT_SEED, &account).unwrap();
        assert!(issued.public_keys() == old.public_keys());
        assert!(verifies(&issued, &commitment, &key));
        assert!(!verifies(&issued, &export.account_commitment, &key));
        let binding = issued.binding_digest(&commitment).unwrap();
        assert_eq!(
            hex::encode(Sha256::digest(binding)),
            checksums(network).1,
            "{network:?}"
        );

        // Swapping scopes leaves the transparent verifier intact. Binding to
        // the recomputed ID still rejects the unchanged signature.
        let mut changed = input.clone();
        let (left, right) = changed.split_at_mut(278);
        left[179..275].swap_with_slice(&mut right[..96]);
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
