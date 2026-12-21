use super::public_export;
use vault_protocol::{
    Message, NetworkId, RequestId, SigningRequest, UrMessageType,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vault_store::native_vault::VaultDraft;
use vault_test_host::{
    pq_wallet::PqWallet,
    sapling_pairing::{Admission, Error, Mode, Projection, SyntheticExport},
};

const NETWORKS: [NetworkId; 2] = [NetworkId::Mainnet, NetworkId::Testnet];

#[test]
fn export_roundtrips_all_densities_and_keeps_product_decoder_closed() {
    for network in NETWORKS {
        let reference = public_export(network, true);
        let selected = Projection::from_local(&reference).unwrap().pin().unwrap();
        let current = reference.pq_keys.as_ref().unwrap();
        let label = "é".repeat(32);
        for (mode, size) in [(Mode::Plain, 438), (Mode::Quantum, 552)] {
            for name in [None, Some(label.as_str())] {
                let candidate = SyntheticExport::restore(network, &selected, mode, name).unwrap();
                assert_eq!(
                    candidate.body().len(),
                    size + if name.is_some() { 67 } else { 0 }
                );
                let accepted = Admission::verify(candidate.body(), &selected, mode).unwrap();
                assert!(accepted.display_name() == name);
                assert!(accepted.profile().commitment().unwrap() != reference.account_commitment);
                match mode {
                    Mode::Plain => assert!(accepted.pq_keys().is_none()),
                    Mode::Quantum => {
                        let issued = accepted.pq_keys().unwrap();
                        assert!(issued.public_keys() == current.public_keys());
                        assert!(issued.binding_signature() != current.binding_signature());
                    }
                }
                assert!(
                    Message::decode_for_ur_type(UrMessageType::Account.as_str(), candidate.body())
                        .is_err()
                );
                let measurements = candidate.measure().unwrap();
                let expected = match (mode, name.is_some()) {
                    (Mode::Plain, false) => [(2, 248, 61), (4, 135, 49), (8, 79, 37)],
                    (Mode::Plain, true) => [(2, 280, 65), (4, 152, 49), (8, 87, 41)],
                    (Mode::Quantum, false) => [(2, 304, 69), (4, 164, 53), (8, 93, 41)],
                    (Mode::Quantum, true) => [(2, 336, 73), (4, 180, 53), (8, 101, 41)],
                };
                assert_eq!(
                    measurements.map(|d| (d.frames, d.max_fragment_bytes, d.max_side)),
                    expected
                );
            }
        }
    }
}

#[test]
fn current_review_accepts_only_the_current_identity_for_the_same_payment() {
    for network in NETWORKS {
        let mut words = [0; 24];
        words[23] = 102;
        let identity = VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap()
            .into_process_viewing_identity()
            .unwrap();
        let current = identity.account_export().unwrap();
        let selected = Projection::from_local(&current).unwrap().pin().unwrap();
        let candidate = SyntheticExport::restore(network, &selected, Mode::Quantum, None).unwrap();
        let admitted = Admission::verify(candidate.body(), &selected, Mode::Quantum).unwrap();
        let wallet = PqWallet::public_on(network, "").unwrap();
        let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
        let request = |id| {
            let child = SigningRequest::new(
                RequestId::new([0x51; 32]),
                network,
                id,
                unsigned.pczt.clone(),
            )
            .unwrap();
            SigningRoundRequest::new(
                LogicalOperationId::new([0x52; 32]),
                network,
                id,
                vec![SigningRoundRequestChild::new(0, child)],
            )
            .unwrap()
        };
        let existing = request(current.account_commitment);
        let scoped = request(admitted.profile().commitment().unwrap());
        let policy = vault_core::spend::SpendPolicy::provisional_exact(
            network,
            vault_core::SupportedConsensusBranch::Nu8,
        );
        let limits =
            vault_core::signing_round_verification::SigningRoundLimits::for_signing_request()
                .unwrap();
        assert!(
            identity
                .prepare_signing_request(policy, scoped, limits)
                .is_err()
        );
        assert!(
            identity
                .prepare_signing_request(policy, existing, limits)
                .is_ok()
        );
    }
}

#[test]
fn restore_rechecks_the_selected_network_origin_and_profile_before_release() {
    use vault_store::passphrase::NativePassphrase;
    for network in NETWORKS {
        let other = match network {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        let mut source = public_export(network, false);
        let selected = Projection::from_local(&source).unwrap().pin().unwrap();
        source.seed_fingerprint.0[0] ^= 1;
        let changed_origin = Projection::from_local(&source).unwrap().pin().unwrap();

        // Same entropy and network, independent hidden account selection.
        let mut words = [0; 24];
        words[23] = 102;
        let phrase = NativePassphrase::from_utf8(b"public fixture".to_vec().into()).unwrap();
        let hidden = VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap()
            .account_export_with_passphrase(&phrase)
            .unwrap();
        let hidden_pin = Projection::from_local(&hidden).unwrap().pin().unwrap();
        for mode in [Mode::Plain, Mode::Quantum] {
            assert!(matches!(
                SyntheticExport::restore(other, &selected, mode, None),
                Err(Error::Identity)
            ));
            assert!(matches!(
                SyntheticExport::restore(network, &hidden_pin, mode, None),
                Err(Error::Identity)
            ));
            assert!(matches!(
                SyntheticExport::restore(network, &changed_origin, mode, None),
                Err(Error::Origin)
            ));
            assert!(matches!(
                SyntheticExport::restore(network, &selected, mode, Some(&"a".repeat(65))),
                Err(Error::Limit)
            ));
        }
    }
}

#[test]
fn different_account_densities_repack_the_same_eight_shards() {
    use vault_protocol::UrFragmentEncoder;
    for network in NETWORKS {
        for pq in [false, true] {
            let account = public_export(network, pq)
                .with_display_name(Some("é".repeat(32)))
                .unwrap();
            let message = Message::AccountExport(account);
            let body = message.encode().unwrap();
            for count in [2, 4, 8] {
                let piece = body.len().div_ceil(count);
                let mut product =
                    UrFragmentEncoder::for_account_multipart(&message, piece).unwrap();
                assert_eq!(product.fragment_count(), count);
                assert_eq!(product.packing(), 8 / count);
                let mut reference =
                    UrFragmentEncoder::for_account_multipart(&message, body.len().div_ceil(2))
                        .unwrap()
                        .with_packing(8 / count)
                        .unwrap();
                for _ in 0..count {
                    assert!(product.next_fragment().unwrap() == reference.next_fragment().unwrap());
                }
            }
        }
    }
}
