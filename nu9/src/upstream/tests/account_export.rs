use super::{Account, Error, Network};
use crate::AccountBinding;
use secp256k1::{Message, ecdsa};
use sha2::{Digest, Sha256};
use zcash_protocol::consensus::TEST_NETWORK;
use zcash_transparent::keys::{AccountPrivKey, NonHardenedChildIndex, TransparentKeyScope};
use zip32::{AccountId, fingerprint::SeedFingerprint};

const SEED: [u8; 64] = [17; 64];

fn pair() -> (Account, AccountBinding) {
    let account = Account::derive(Network::Testnet, 4, &SEED).unwrap();
    let key = AccountPrivKey::from_seed(&TEST_NETWORK, &SEED, AccountId::try_from(4).unwrap())
        .unwrap()
        .to_account_pubkey()
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
        .unwrap();
    (
        account,
        AccountBinding {
            account_commitment: [23; 32],
            seed_fingerprint: SeedFingerprint::from_seed(&SEED).unwrap().to_bytes(),
            transparent_external_zero: key.serialize(),
        },
    )
}

#[test]
fn signed_extension_reconstructs_both_switched_scopes() {
    let (a, b) = pair();
    let export = a.export_shielded(&SEED, &b).unwrap();
    assert_eq!(
        export.bonsai_lite_pk.len() + export.trapdoor_secret.len(),
        68
    );
    assert_eq!(export.bonsai_lite_pk, *a.public_key());
    assert_eq!(export.trapdoor_secret, a.secret.to_bytes());
    let view = export.companion_view(&b, &a.legacy.to_bytes()).unwrap();
    assert_eq!(view.as_bytes(), &a.switched.to_bytes());
    assert_ne!(view.as_bytes(), &a.legacy.to_bytes());
    for i in [0, 9] {
        let mut addresses = view.addresses(i);
        a.address_check(i, &addresses).unwrap();
        addresses.external[0] ^= 1;
        assert_eq!(a.address_check(i, &addresses), Err(Error::AddressMismatch));
        addresses.external[0] ^= 1;
        addresses.internal[42] ^= 1;
        assert_eq!(a.address_check(i, &addresses), Err(Error::AddressMismatch));
    }
    // Independent verifier, fixed transcript and explicit NUL terminator.
    let key = secp256k1::PublicKey::from_slice(&b.transparent_external_zero).unwrap();
    let sig = ecdsa::Signature::from_compact(&export.binding_signature).unwrap();
    let verify = |domain: &[u8]| {
        let digest = Sha256::new()
            .chain_update(domain)
            .chain_update(b.account_commitment)
            .chain_update(b.seed_fingerprint)
            .chain_update([1, 0])
            .chain_update(export.bonsai_lite_pk)
            .chain_update(&export.trapdoor_secret[..])
            .finalize();
        ecdsa::verify(&sig, Message::from_digest(digest.into()), &key).is_ok()
    };
    assert!(verify(b"vizor-vault/account-shielded-pq-keys/v1\0"));
    assert!(!verify(b"vizor-vault/account-shielded-pq-keys/v1"));
}

#[test]
fn binding_refuses_substitutions_and_high_s() {
    let (a, mut b) = pair();
    let mut export = a.export_shielded(&SEED, &b).unwrap();
    export.bonsai_lite_pk[0] ^= 1;
    assert_eq!(export.verify_binding(&b), Err(Error::InvalidBinding));
    export.bonsai_lite_pk[0] ^= 1;
    export.trapdoor_secret[31] ^= 1;
    assert_eq!(export.verify_binding(&b), Err(Error::InvalidBinding));
    assert!(export.companion_view(&b, &a.legacy.to_bytes()).is_err());
    export.trapdoor_secret[31] ^= 1;
    b.account_commitment[0] ^= 1;
    assert_eq!(export.verify_binding(&b), Err(Error::InvalidBinding));
    b.account_commitment[0] ^= 1;
    b.seed_fingerprint[0] ^= 1;
    assert_eq!(export.verify_binding(&b), Err(Error::InvalidBinding));
    b.seed_fingerprint[0] ^= 1;
    assert!(a.export_shielded(&[19; 64], &b).is_err());
    export.verify_binding(&b).unwrap();
    let s =
        secp256k1::SecretKey::from_secret_bytes(export.binding_signature[32..].try_into().unwrap())
            .unwrap();
    export.binding_signature[32..].copy_from_slice(&s.negate().to_secret_bytes());
    assert_eq!(export.verify_binding(&b), Err(Error::InvalidBinding));
}
