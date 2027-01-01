use super::*;
use crate::{
    address_check::{AddressVerdict, OrchardKeys, verify_address},
    orchard_only_address,
};
use orchard::keys::Scope;
use sha2::{Digest, Sha256};
use zcash_protocol::consensus::NetworkConstants;

pub(super) fn fixture(network: NetworkId, label: &str, seed: &[u8]) -> AccountExport {
    let mut export = crate::public_test_contexts::export(network, label);
    let params = network_params(network);
    let sk =
        SpendingKey::from_zip32_seed(seed, params.coin_type(), zip32::AccountId::ZERO).unwrap();
    let transparent = AccountPrivKey::from_seed(&params, seed, zip32::AccountId::ZERO).unwrap();
    PreparedShieldedKeys::derive(&sk)
        .bind(seed, &transparent, &mut export)
        .unwrap();
    let keys = export.shielded_pq_keys.as_ref().unwrap();
    assert_eq!(keys.public_key.len() + keys.trapdoor_secret.len(), 68);
    assert!(
        keys.trapdoor_secret[..]
            == orchard::hardware_wallet::TrapdoorSecret::from_spending_key(&sk).to_bytes()
    );
    export
}

#[test]
fn account_export_matches_hwks_and_rejects_wrong_seed() {
    let seed = &[0x51; 64];
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let mut export = fixture(network, "address", seed);
        let hwks = Account::derive(network.into(), 0, seed).unwrap();
        assert_eq!(
            &export.shielded_pq_keys.as_ref().unwrap().public_key,
            hwks.public_key()
        );
        let params = network_params(network);
        let sk =
            SpendingKey::from_zip32_seed(seed, params.coin_type(), zip32::AccountId::ZERO).unwrap();
        let transparent = AccountPrivKey::from_seed(&params, seed, zip32::AccountId::ZERO).unwrap();
        assert!(
            PreparedShieldedKeys::derive(&sk)
                .bind(&[19; 64], &transparent, &mut export)
                .is_err()
        );
    }
}

#[test]
fn binding_rejects_foreign_sapling_even_with_a_matching_commitment() {
    use zcash_address::unified::{Container, Encoding, Fvk, Ufvk, Uitem};
    let seed = &[0x51; 64];
    let mut export = crate::public_test_contexts::export(NetworkId::Testnet, "address");
    let params = network_params(export.network);
    let foreign = crate::public_test_contexts::export(export.network, "foreign-address");
    let other = UnifiedFullViewingKey::decode(&params, &foreign.canonical_ufvk).unwrap();
    let (chain, revision, original) = Ufvk::decode(&export.canonical_ufvk).unwrap();
    let mut items = original.items_as_parsed().to_vec();
    for item in &mut items {
        if let Uitem::Data(Fvk::Sapling(bytes)) = item {
            *bytes = other.sapling().unwrap().to_bytes();
        }
    }
    let mixed = Ufvk::try_from_items(revision, items)
        .unwrap()
        .encode(&chain);
    assert_ne!(mixed, export.canonical_ufvk);
    export.canonical_ufvk = mixed;
    export.account_commitment = vizor_vault_protocol::compute_account_commitment(
        export.network,
        export.account_index,
        &export.canonical_ufvk,
    )
    .unwrap();
    let sk =
        SpendingKey::from_zip32_seed(seed, params.coin_type(), zip32::AccountId::ZERO).unwrap();
    let transparent = AccountPrivKey::from_seed(&params, seed, zip32::AccountId::ZERO).unwrap();
    assert!(matches!(
        PreparedShieldedKeys::derive(&sk).bind(seed, &transparent, &mut export),
        Err(Error::InvalidQuantumSafeKey)
    ));
    assert!(export.shielded_pq_keys.is_none());
}

#[test]
fn binding_accepts_ufvk_without_sapling() {
    use zcash_address::unified::{Container, Encoding, Fvk, Ufvk, Uitem};
    let seed = &[0x51; 64];
    let mut export = crate::public_test_contexts::export(NetworkId::Testnet, "address");
    let params = network_params(export.network);
    let (chain, revision, original) = Ufvk::decode(&export.canonical_ufvk).unwrap();
    let items: Vec<_> = original
        .items_as_parsed()
        .iter()
        .filter(|item| !matches!(item, Uitem::Data(Fvk::Sapling(_))))
        .cloned()
        .collect();
    export.canonical_ufvk = Ufvk::try_from_items(revision, items)
        .unwrap()
        .encode(&chain);
    export.account_commitment = vizor_vault_protocol::compute_account_commitment(
        export.network,
        export.account_index,
        &export.canonical_ufvk,
    )
    .unwrap();
    let sk =
        SpendingKey::from_zip32_seed(seed, params.coin_type(), zip32::AccountId::ZERO).unwrap();
    let transparent = AccountPrivKey::from_seed(&params, seed, zip32::AccountId::ZERO).unwrap();
    PreparedShieldedKeys::derive(&sk)
        .bind(seed, &transparent, &mut export)
        .unwrap();
    assert!(export.shielded_pq_keys.is_some());
}

#[test]
fn switched_addresses_check_both_scopes_and_reject_other_keys() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let export = fixture(network, "address", &[0x51; 64]);
        let account = AccountContext::from_account_export(&export).unwrap();
        let other = fixture(network, "foreign-address", &[0x72; 64]);
        let foreign = AccountContext::from_account_export(&other).unwrap();
        let switched = bonsai_viewing_key(
            &account.orchard_fvk,
            &export.shielded_pq_keys.as_ref().unwrap().public_key,
        )
        .unwrap();
        let wrong = bonsai_viewing_key(
            &account.orchard_fvk,
            &other.shielded_pq_keys.as_ref().unwrap().public_key,
        )
        .unwrap();
        for (scope, verdict) in [
            (Scope::External, AddressVerdict::OwnedReceive),
            (Scope::Internal, AddressVerdict::OwnedChange),
        ] {
            for index in [0u32, 9] {
                let check = |key: &FullViewingKey| {
                    let addr = orchard_only_address(network, &key.address_at(index, scope));
                    let checked = verify_address(&account, &addr, |_| true).unwrap();
                    (checked.verdict(), checked.evidence().orchard_keys)
                };
                assert_eq!(check(&account.orchard_fvk), (verdict, OrchardKeys::Legacy));
                assert_eq!(check(&switched), (verdict, OrchardKeys::Switched));
                assert_eq!(
                    check(&wrong),
                    (AddressVerdict::Foreign, OrchardKeys::Absent)
                );
                assert_eq!(
                    check(foreign.switched_fvk.as_ref().unwrap()),
                    (AddressVerdict::Foreign, OrchardKeys::Absent)
                );
            }
        }
    }
}

#[test]
fn receive_address_is_of_the_switched_key_on_both_networks() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let export = fixture(network, "address", &[0x51; 64]);
        let account = AccountContext::from_account_export(&export).unwrap();
        let switched = account.switched_fvk.as_ref().unwrap();
        let addresses =
            [[0x37; 11], [0xa2; 11]].map(|index| account.shielded_receive_address(index).unwrap());
        assert_ne!(addresses[0], addresses[1]);
        for (index, address) in [[0x37; 11], [0xa2; 11]].into_iter().zip(&addresses) {
            // Exactly the switched key's external address at that index.
            let expected =
                switched.address_at(zip32::DiversifierIndex::from(index), Scope::External);
            assert_eq!(address, &orchard_only_address(network, &expected));
            assert_ne!(address, &account.orchard_receive_address(index));
            assert_eq!(account.orchard_scope(&expected), Some(Scope::External));
            assert_eq!(account.orchard_spend_scope(&expected), None);
            let checked = verify_address(&account, address, |_| true).unwrap();
            assert_eq!(checked.verdict(), AddressVerdict::OwnedReceive);
            assert_eq!(checked.evidence().orchard_keys, OrchardKeys::Switched);
        }

        // A context without the verified switched key has no address to
        // show. It never falls back to one of the canonical key.
        let mut plain = export.clone();
        plain.shielded_pq_keys = None;
        let plain = AccountContext::from_account_export(&plain).unwrap();
        assert_eq!(plain.shielded_receive_address([0x37; 11]), None);
    }
}

#[test]
fn shielded_binding_rejects_substitutions_wrong_domain_and_high_s() {
    let export = fixture(NetworkId::Testnet, "address", &[0x51; 64]);
    let account = AccountContext::from_account_export(&export).unwrap();
    let public = AccountPubKey::deserialize(&account.transparent_account_pubkey()).unwrap();
    let keys = export.shielded_pq_keys.as_ref().unwrap();
    // Independent v1 transcript, including its single separator and profile.
    let digest = |domain: &[u8]| {
        Message::from_digest(
            Sha256::new()
                .chain_update(domain)
                .chain_update(export.account_commitment.as_bytes())
                .chain_update(export.seed_fingerprint.as_bytes())
                .chain_update([1, 0])
                .chain_update(keys.public_key)
                .chain_update(&keys.trapdoor_secret[..])
                .finalize()
                .into(),
        )
    };
    verify(
        keys,
        digest(concat!("vizor-vault/", "account-shielded-pq-keys/v1\0").as_bytes()),
        &public,
    )
    .unwrap();
    assert!(
        verify(
            keys,
            digest(b"vizor-vault/account-shielded-pq-keys/v1"),
            &public
        )
        .is_err()
    );
    assert!(
        verify(
            keys,
            digest(vizor_vault_protocol::hash_domains::ACCOUNT_PQ_KEYS),
            &public
        )
        .is_err()
    );
    for change in 0..5 {
        let mut altered = export.clone();
        let k = altered.shielded_pq_keys.as_mut().unwrap();
        match change {
            0 => k.public_key[0] ^= 1,
            1 => k.trapdoor_secret[31] ^= 1,
            2 => altered.account_commitment.0[0] ^= 1,
            3 => altered.seed_fingerprint.0[0] ^= 1,
            _ => {
                let s = secp256k1::SecretKey::from_secret_bytes(
                    k.binding_signature[32..].try_into().unwrap(),
                )
                .unwrap();
                k.binding_signature[32..].copy_from_slice(&s.negate().to_secret_bytes());
            }
        }
        assert!(
            switched_fvk(
                &account,
                &altered,
                altered.shielded_pq_keys.as_ref().unwrap()
            )
            .is_err()
        );
        assert!(AccountContext::from_account_export(&altered).is_err());
    }
}
