//! End-to-end synthetic producer and pinned consumer, independent of the
//! test-only reference encoder in the parent module.
use super::{identity_input, public_export};
use sha2::{Digest, Sha256};
use vault_protocol::{AccountExport, Message, NetworkId, pq_keys::AccountPqKeys};
use vault_test_host::{
    fixture::SYNTHETIC_VAULT_SEED,
    sapling_pairing::{Admission, Error, Mode, Projection},
};

const NETWORKS: [NetworkId; 2] = [NetworkId::Mainnet, NetworkId::Testnet];

pub(super) fn issue(export: &AccountExport) -> AccountPqKeys {
    issue_for(export, export.account_commitment)
}
pub(super) fn issue_for(
    export: &AccountExport,
    commitment: vault_protocol::AccountCommitment,
) -> AccountPqKeys {
    let local = Projection::from_local(export).unwrap();
    let profile = local.profile();
    let account = vault_pq::PqAccount {
        account_index: export.checked_index().unwrap(),
        network: profile.network(),
        commitment,
        seed_fingerprint: *export.seed_fingerprint.as_bytes(),
        transparent_account: *profile.transparent(),
        orchard_viewing_key: *profile.orchard(),
    };
    vault_pq::account_keys(&SYNTHETIC_VAULT_SEED, &account).unwrap()
}

#[test]
fn restored_pin_accepts_both_modes_and_all_metadata_shapes() {
    for network in NETWORKS {
        let export = public_export(network, true);
        let pin = Projection::from_local(&public_export(network, false))
            .unwrap()
            .pin()
            .unwrap();
        let local = Projection::from_local(&export).unwrap();
        assert!(local.profile().identity_input().unwrap() == identity_input(&export));
        let old = &issue_for(&export, super::former_id(&export));
        assert!(matches!(local.encode(None, Some(old)), Err(Error::Binding)));
        let issued = issue(&export);
        assert!(issued.public_keys() == old.public_keys());
        let max_name = "é".repeat(32);
        for (mode, keys, size) in [
            (Mode::Plain, None, 446),
            (Mode::Quantum, Some(&issued), 608),
        ] {
            for name in [None, Some(""), Some(max_name.as_str())] {
                let frame = local.encode(name, keys).unwrap();
                assert_eq!(
                    frame.len(),
                    size + name.map_or(0, |s| if s.is_empty() { 2 } else { 67 })
                );
                let result = Admission::verify(&frame, &pin, mode).unwrap();
                assert!(result.display_name() == name);
                assert!(result.profile().identity_input().unwrap() == identity_input(&export));
                assert!(
                    result.pq_keys().map(AccountPqKeys::public_keys)
                        == keys.map(AccountPqKeys::public_keys)
                );
                let other = if mode == Mode::Plain {
                    Mode::Quantum
                } else {
                    Mode::Plain
                };
                assert!(matches!(
                    Admission::verify(&frame, &pin, other),
                    Err(Error::Mode)
                ));
                if name.is_none() && keys.is_none() {
                    let digest = match network {
                        NetworkId::Mainnet => {
                            "827a0eda46e01de5d0b51be2aca9cd1147153f6f97d08e75a9090ccf1433fcf1"
                        }
                        NetworkId::Testnet => {
                            "8649b6a2ab9115e1d16b5626a39ca8f3a6d2a6d813b2c67b53303db1b6137939"
                        }
                    };
                    assert!(hex::encode(Sha256::digest(&frame)) == digest);
                }
            }
        }
        assert!(matches!(
            local.encode(Some(&"é".repeat(33)), None),
            Err(Error::Limit)
        ));
    }
}

#[test]
fn product_and_db_restore_match_scoped_account_without_local_material() {
    for network in NETWORKS {
        let export = public_export(network, false);
        let local = Projection::from_local(&export).unwrap();
        let frame = local.encode(None, None).unwrap();
        let old = super::former_body(&export);
        let product = Message::AccountExport(export.clone());
        assert!(product.encode().unwrap() == frame);
        assert!(Message::decode_for_ur_type(product.ur_type(), &old).is_err());
        assert!(Admission::verify(&old, &local.pin().unwrap(), Mode::Plain).is_err());
        let Message::AccountExport(decoded) =
            Message::decode_for_ur_type(product.ur_type(), &frame).unwrap()
        else {
            panic!()
        };
        let p = decoded.profile();
        let restored = AccountExport::from_scoped(
            network,
            0,
            decoded.seed_fingerprint,
            *p.orchard(),
            *p.transparent(),
            *p.external(),
            *p.internal(),
        )
        .unwrap();
        let ctx = vault_core::AccountContext::from_account_export(&export).unwrap();
        let receive = ctx.sapling_receive_from(Default::default()).unwrap();
        let change = ctx.local_sapling_dfvk().unwrap().change_address();
        for account in [decoded, restored] {
            assert!(account.local_ufvk().is_err());
            account
                .verify_pairing(
                    network,
                    export.account_commitment,
                    export.seed_fingerprint,
                    false,
                )
                .unwrap();
            assert!(
                account
                    .verify_pairing(
                        network,
                        export.account_commitment,
                        export.seed_fingerprint,
                        true
                    )
                    .is_err()
            );
            let signing =
                vault_core::signing_account::SigningAccountContext::from_account_export(&account)
                    .unwrap();
            let remote = signing.account_context();
            assert!(remote.local_sapling_dfvk().is_none());
            for (i, a) in [receive, change] {
                let scope = remote.sapling_views().scope_for_address(&a).unwrap();
                assert!(ctx.sapling_receiver_index(&a) == Some((i, scope)));
                assert!(remote.sapling_receiver_index(&a).is_none());
            }
        }
    }
}
#[test]
fn local_source_requires_the_selected_canonical_account() {
    let mut source = public_export(NetworkId::Testnet, false);
    source.account_index = 1;
    assert!(matches!(
        Projection::from_local(&source),
        Err(Error::Source)
    ));
    source.account_index = 0;
    source.network = NetworkId::Mainnet;
    assert!(matches!(
        Projection::from_local(&source),
        Err(Error::Source)
    ));
    source.network = NetworkId::Testnet;
    assert!(
        vault_protocol::AccountExport::new(
            source.network,
            0,
            source.seed_fingerprint,
            format!("{} ", source.local_ufvk().unwrap())
        )
        .is_err()
    );
    source.clear_local();
    assert!(matches!(
        Projection::from_local(&source),
        Err(Error::Source)
    ));
}

#[test]
fn origin_is_checked_separately_from_the_identity() {
    let mut export = public_export(NetworkId::Testnet, false);
    let local = Projection::from_local(&export).unwrap();
    let pin = local.pin().unwrap();
    export.seed_fingerprint.0[0] ^= 1;
    let changed = Projection::from_local(&export).unwrap();
    assert_eq!(
        local.profile().commitment().unwrap(),
        changed.profile().commitment().unwrap()
    );
    let frame = changed.encode(None, None).unwrap();
    assert!(matches!(
        Admission::verify(&frame, &pin, Mode::Plain),
        Err(Error::Origin)
    ));
    let foreign = Projection::from_local(&public_export(NetworkId::Mainnet, false)).unwrap();
    assert!(matches!(
        Admission::verify(&foreign.encode(None, None).unwrap(), &pin, Mode::Plain),
        Err(Error::Identity)
    ));
}

#[test]
fn all_truncations_and_single_byte_mutations_of_unnamed_pq_body_fail() {
    for network in NETWORKS {
        let export = public_export(network, false);
        let local = Projection::from_local(&export).unwrap();
        let pin = local.pin().unwrap();
        let mut frame = local.encode(None, Some(&issue(&export))).unwrap();
        for i in 0..frame.len() {
            assert!(
                Admission::verify(&frame[..i], &pin, Mode::Quantum).is_err(),
                "prefix {i}"
            );
            frame[i] ^= 1;
            assert!(
                Admission::verify(&frame, &pin, Mode::Quantum).is_err(),
                "position {i}"
            );
            frame[i] ^= 1;
        }
    }
}

#[test]
fn reject_noncanonical_maps_and_lengths_even_for_the_same_identity() {
    let local = Projection::from_local(&public_export(NetworkId::Mainnet, false)).unwrap();
    let pin = local.pin().unwrap();
    let frame = local.encode(None, None).unwrap();
    // Replace only the five-byte prefix, leaving all values after index intact.
    for prefix in [
        &[0xb8, 5, 2, 1, 3, 0][..],
        &[0xa5, 2, 0x18, 1, 3, 0],
        &[0xa5, 3, 0, 2, 1],
        &[0xa5, 2, 1, 2, 0],
        &[0xa5, 2, 1, 3, 1],
        &[0xbf, 2, 1, 3, 0],
    ] {
        let changed = [prefix, &frame[5..]].concat();
        assert!(matches!(
            Admission::verify(&changed, &pin, Mode::Plain),
            Err(Error::Format)
        ));
    }
    let mut trailing = frame.clone();
    trailing.push(0);
    assert!(matches!(
        Admission::verify(&trailing, &pin, Mode::Plain),
        Err(Error::Format)
    ));
    let mut overlong = frame;
    overlong[0] = 0xa6;
    overlong.extend([21, 0x78, 65]);
    overlong.extend([b'a'; 65]);
    assert!(matches!(
        Admission::verify(&overlong, &pin, Mode::Plain),
        Err(Error::Limit)
    ));
    assert!(matches!(
        Admission::verify(&[0; 2049], &pin, Mode::Plain),
        Err(Error::Limit)
    ));
}

#[test]
fn missing_signature_or_reordered_receivers_are_rejected() {
    let export = public_export(NetworkId::Testnet, false);
    let local = Projection::from_local(&export).unwrap();
    let pin = local.pin().unwrap();
    let mut frame = local.encode(None, Some(&issue(&export))).unwrap();
    let signature = frame.len() - 68;
    assert!(frame[signature..].starts_with(&[0x18, 24, 0x58, 64]));
    let mut partial = frame[..signature].to_vec();
    partial[0] = 0xa6;
    assert!(Admission::verify(&partial, &pin, Mode::Quantum).is_err());
    let (first, second) = frame[signature - 84..signature].split_at_mut(42);
    first.swap_with_slice(second);
    assert!(matches!(
        Admission::verify(&frame, &pin, Mode::Quantum),
        Err(Error::Binding)
    ));
}

// Rebuild the unnamed body from the independent reference layout. The
// fingerprint contributes 35 bytes before tag 5. The ID is the last field.
#[test]
fn self_consistent_scope_swap_still_fails_the_pin() {
    let export = public_export(NetworkId::Testnet, false);
    let local = Projection::from_local(&export).unwrap();
    let pin = local.pin().unwrap();
    let mut frame = local.encode(None, None).unwrap();
    let mut input = identity_input(&export);
    let (left, right) = input.split_at_mut(278);
    left[179..275].swap_with_slice(&mut right[..96]);
    frame[40..411].copy_from_slice(&input[5..]);
    assert!(matches!(
        Admission::verify(&frame, &pin, Mode::Plain),
        Err(Error::Commitment)
    ));
    let id = super::commitment::candidate_id(&input);
    frame[414..].copy_from_slice(id.as_bytes());
    assert!(matches!(
        Admission::verify(&frame, &pin, Mode::Plain),
        Err(Error::Identity)
    ));
}

#[path = "recovery.rs"]
mod recovery;
