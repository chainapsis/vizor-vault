//! The independent authority never comes from the wallet's database.
use super::{NETWORKS, issue, public_export};
use vault_protocol::{Message, NetworkId};
use vault_store::{native_vault::VaultDraft, passphrase::NativePassphrase};
use vault_test_host::{
    sapling_pairing::{Admission, Mode, Projection},
    sapling_recovery::{Authority, Failure, Issue, Purpose},
};
use zip32::Scope;

fn frames(network: NetworkId) -> (Vec<u8>, Vec<u8>) {
    let account = public_export(network, false);
    let local = Projection::from_local(&account).unwrap();
    (
        local.encode(None, None).unwrap(),
        local.encode(None, Some(&issue(&account))).unwrap(),
    )
}

#[test]
fn enrollment_requires_a_separate_source_and_a_confirmed_operation() {
    for network in NETWORKS {
        let (plain, quantum) = frames(network);
        assert!(matches!(
            Authority::enroll_fixture(network, Mode::Plain, &plain, false),
            Err(Failure::Comparison)
        ));
        assert!(Authority::enroll_fixture(network, Mode::Plain, &quantum, true).is_err());
        assert!(Authority::enroll_fixture(network, Mode::Quantum, &plain, true).is_err());
        let mut source = public_export(network, false);
        source.seed_fingerprint.0[0] ^= 1;
        let altered = Projection::from_local(&source).unwrap();
        let wrong = altered.encode(None, None).unwrap();
        // The circular comparison succeeds. The independent one must fail.
        assert!(Admission::verify(&wrong, &altered.pin().unwrap(), Mode::Plain).is_ok());
        assert!(Authority::enroll_fixture(network, Mode::Plain, &wrong, true).is_err());
        let mut words = [0; 24];
        words[23] = 102;
        let phrase = NativePassphrase::from_utf8(b"public alternate".to_vec().into()).unwrap();
        let other = VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap()
            .account_export_with_passphrase(&phrase)
            .unwrap();
        let mixed = Projection::from_local(&other)
            .unwrap()
            .encode(None, None)
            .unwrap();
        assert!(Authority::enroll_fixture(network, Mode::Plain, &mixed, true).is_err());
    }
}

#[test]
fn both_sides_of_an_interrupted_write_remain_blocked_until_readback() {
    for network in NETWORKS {
        let (plain, pq) = frames(network);
        let fresh = || Authority::enroll_fixture(network, Mode::Plain, &plain, true).unwrap();
        let mut authority = fresh();
        let old = authority.confirmed().unwrap().clone();
        assert_eq!(authority.resume(None, &plain), Err(Failure::Stale));
        authority.resume(Some(&old), &plain).unwrap();
        let next = authority
            .prepare(&old, &pq, Mode::Quantum, Some(Issue::DefaultChange))
            .unwrap();
        assert!(authority.resume(Some(&old), &plain).is_err());
        assert!(authority.resume(Some(&next), &pq).is_err());
        assert!(authority.prepare(&old, &pq, Mode::Quantum, None).is_err());
        assert!(authority.confirm(&old, &plain).is_err());
        assert!(authority.confirm(&next, &plain).is_err());
        assert!(authority.confirmed().is_err());
        authority.confirm(&next, &pq).unwrap();
        authority.resume(Some(&next), &pq).unwrap();
        assert!(authority.confirm(&next, &pq).is_err());
        assert!(
            authority
                .prepare(
                    &next,
                    &plain,
                    Mode::Plain,
                    Some(Issue::Receive(0u32.into()))
                )
                .is_err()
        );
        // Restore the body, mode, generation and list together.
        assert_eq!(authority.resume(Some(&old), &plain), Err(Failure::Stale));
        assert!(authority.resume(Some(&next), &plain).is_err());
        assert!(authority.resume(Some(&old), &pq).is_err());
        // A fresh authority has no knowledge of the upgrade. This is why
        // re-enrollment from a backup is not a recovery mechanism.
        fresh().resume(Some(&old), &plain).unwrap();
    }
}

#[test]
fn issuance_authenticates_every_entry_and_change_requires_the_local_source() {
    for network in NETWORKS {
        let (plain, _) = frames(network);
        let mut authority = Authority::enroll_fixture(network, Mode::Plain, &plain, true).unwrap();
        let empty = authority.confirmed().unwrap().clone();
        let receive = || Issue::Receive(78_001u32.into());
        let first = authority
            .prepare(&empty, &plain, Mode::Plain, Some(receive()))
            .unwrap();
        authority.confirm(&first, &plain).unwrap();
        assert!(
            authority
                .prepare(&first, &plain, Mode::Plain, Some(receive()))
                .is_err()
        );
        let second = authority
            .prepare(&first, &plain, Mode::Plain, Some(Issue::DefaultChange))
            .unwrap();
        let change = second.issued[1].recipient;
        authority.confirm(&second, &plain).unwrap();
        assert!(second.id == empty.id && second.generation == 2);
        assert!(authority.resume(Some(&first), &plain).is_err());
        assert!(
            authority
                .check_change(&second, &plain, &first.issued[0].recipient)
                .is_err()
        );
        authority.check_change(&second, &plain, &change).unwrap();
        for mutation in 0..12 {
            let mut bad = second.clone();
            match mutation {
                0 => bad.issued.clear(),
                1 => bad.issued.swap(0, 1),
                2 => bad.issued.push(first.issued[0].clone()),
                3 => bad.issued[1].purpose = Purpose::Receive,
                4 => bad.issued[1].scope = Scope::External,
                5 => bad.issued[1].index = u32::MAX.into(),
                6 => bad.issued[1].recipient = first.issued[0].recipient,
                7 => bad.fingerprint[0] ^= 1,
                8 => bad.generation -= 1,
                9 => bad.id = public_export(network, false).account_commitment,
                10 => bad.minimum = Mode::Quantum,
                _ => {
                    bad.network = if network == NetworkId::Mainnet {
                        NetworkId::Testnet
                    } else {
                        NetworkId::Mainnet
                    }
                }
            }
            assert_eq!(
                authority.check_change(&bad, &plain, &change),
                Err(Failure::Stale)
            );
        }
    }
}

#[test]
fn full_viewing_containers_are_never_recovery_inputs() {
    for network in NETWORKS {
        let (plain, _) = frames(network);
        let authority = Authority::enroll_fixture(network, Mode::Plain, &plain, true).unwrap();
        let source = public_export(network, false);
        let account = vault_core::AccountContext::from_ufvk(
            network,
            &source.canonical_ufvk,
            source.account_commitment,
        )
        .unwrap();
        let sapling = account.sapling_dfvk();
        let dfvk = sapling.to_bytes();
        let incoming = sapling.to_external_ivk().to_bytes();
        assert!(dfvk[96..] == incoming[..32]);
        for payload in [
            &dfvk[..],
            &incoming[..],
            &incoming[..32],
            source.canonical_ufvk.as_bytes(),
        ] {
            assert!(
                authority
                    .resume(authority.confirmed().ok(), payload)
                    .is_err()
            );
            // Try to attach the container to an otherwise genuine body
            // under a fresh optional-looking field, preserving its ID.
            let mut augmented = plain.clone();
            assert_eq!(augmented[0], 0xa5);
            augmented[0] = 0xa6;
            let mut e = minicbor::Encoder::new(&mut augmented);
            e.u8(22).unwrap().bytes(payload).unwrap();
            assert!(
                authority
                    .resume(authority.confirmed().ok(), &augmented)
                    .is_err()
            );
        }
        let old = Message::AccountExport(source).encode().unwrap();
        assert!(authority.resume(authority.confirmed().ok(), &old).is_err());
    }
}

#[path = "witness.rs"]
mod witness;
