//! End-to-end synthetic producer and pinned consumer, independent of the
//! test-only reference encoder in the parent module.
use super::{identity_input, public_export};
use sha2::{Digest, Sha256};
use vizor_vault_protocol::{AccountExport, Message, NetworkId, pq_keys::AccountPqKeys};
use vizor_vault_test_host::{
    fixture::SYNTHETIC_VAULT_SEED,
    sapling_pairing::{Admission, Error, Mode, Projection},
};

const NETWORKS: [NetworkId; 2] = [NetworkId::Mainnet, NetworkId::Testnet];

pub(super) fn issue(export: &AccountExport) -> AccountPqKeys {
    let local = Projection::from_local(export).unwrap();
    let profile = local.profile();
    let account = vizor_vault_core::bonsai::PqAccount {
        account_index: export.checked_index().unwrap(),
        network: profile.network(),
        commitment: profile.commitment().unwrap(),
        seed_fingerprint: *export.seed_fingerprint.as_bytes(),
        transparent_account: *profile.transparent(),
        orchard_viewing_key: *profile.orchard(),
        switched_viewing_key: None,
    };
    vizor_vault_core::bonsai::account_keys(&SYNTHETIC_VAULT_SEED, &account).unwrap()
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
        let old = export.pq_keys.as_ref().unwrap();
        assert!(matches!(local.encode(None, Some(old)), Err(Error::Binding)));
        let issued = issue(&export);
        assert!(issued.public_keys() == old.public_keys());
        let max_name = "é".repeat(32);
        for (mode, keys, size) in [
            (Mode::Plain, None, 438),
            (Mode::Quantum, Some(&issued), 552),
        ] {
            for name in [None, Some(""), Some(max_name.as_str())] {
                let frame = local.encode(name, keys).unwrap();
                assert_eq!(
                    frame.len(),
                    size + name.map_or(0, |s| if s.is_empty() { 3 } else { 67 })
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
                            "0ec1304ca1c0c9159fbaceaca27f5fccba5c17d99a0dd0152bcb4ad5b91d600c"
                        }
                        NetworkId::Testnet => {
                            "28f9625ebe4848196c9d8228f5923b97d59fd5674e174eec494c1ed67c5d242a"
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
fn neither_protocol_accepts_the_other_body() {
    for network in NETWORKS {
        let export = public_export(network, false);
        let local = Projection::from_local(&export).unwrap();
        let frame = local.encode(None, None).unwrap();
        let product = Message::AccountExport(export);
        assert!(Message::decode_for_kind(product.message_type(), &frame).is_err());
        assert!(
            Admission::verify(
                &product.encode_zeroizing().unwrap(),
                &local.pin().unwrap(),
                Mode::Plain
            )
            .is_err()
        );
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
    source.canonical_ufvk.push(' ');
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
fn reject_noncanonical_fields_and_lengths_even_for_the_same_identity() {
    let local = Projection::from_local(&public_export(NetworkId::Mainnet, false)).unwrap();
    let pin = local.pin().unwrap();
    let frame = local.encode(None, None).unwrap();
    // Reject overlong tags and values, reordered, duplicate or explicit default fields.
    for prefix in [
        &[0x90, 0, 1][..],
        &[16, 0x81, 0],
        &[24, 1, 16, 1],
        &[16, 1, 16, 1],
        &[16, 1, 24, 1],
        &[16, 1, 24, 0],
    ] {
        let changed = [prefix, &frame[2..]].concat();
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
    overlong.extend([0xaa, 1, 65]);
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
    let signature = frame.len() - 67;
    assert!(frame[signature..].starts_with(&[0xc2, 1, 64]));
    let partial = frame[..signature].to_vec();
    assert!(Admission::verify(&partial, &pin, Mode::Quantum).is_err());
    frame[signature - 1] ^= 1;
    assert!(matches!(
        Admission::verify(&frame, &pin, Mode::Quantum),
        Err(Error::Binding)
    ));
}

// Rebuild the unnamed body from the independent reference layout. The
// fingerprint contributes 34 bytes before tag 5. The ID is the last field.
#[test]
fn self_consistent_scope_swap_still_fails_the_pin() {
    let export = public_export(NetworkId::Testnet, false);
    let local = Projection::from_local(&export).unwrap();
    let pin = local.pin().unwrap();
    let mut frame = local.encode(None, None).unwrap();
    let mut input = identity_input(&export);
    let (left, right) = input.split_at_mut(272);
    left[174..270].swap_with_slice(&mut right[..96]);
    frame[36..404].copy_from_slice(&input[2..]);
    assert!(matches!(
        Admission::verify(&frame, &pin, Mode::Plain),
        Err(Error::Commitment)
    ));
    let id = super::commitment::candidate_id(&input);
    frame[406..].copy_from_slice(id.as_bytes());
    assert!(matches!(
        Admission::verify(&frame, &pin, Mode::Plain),
        Err(Error::Identity)
    ));
}

#[path = "recovery.rs"]
mod recovery;
