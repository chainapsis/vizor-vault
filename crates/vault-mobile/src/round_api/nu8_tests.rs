//! Native-owner NU8 twins using a fresh synthetic-schedule NU8 Builder fixture.

use super::fixture_tests::{final_one_child_round, install_base_selection};
use super::*;
use std::sync::OnceLock;
use vault_core::SupportedConsensusBranch;
use vault_protocol::{RequestId, SigningRequest};

fn fresh_pczt() -> &'static [u8] {
    // One fixture per network: tests below select Testnet as well as Mainnet.
    static PCZT: [OnceLock<Vec<u8>>; 2] = [OnceLock::new(), OnceLock::new()];
    let network = crate::selected_network();
    let slot = match network {
        vault_protocol::NetworkId::Mainnet => 0,
        vault_protocol::NetworkId::Testnet => 1,
    };
    PCZT[slot].get_or_init(|| {
        vault_test_host::fixture::build_vault_nu8_fixture_for_network(network)
            .unwrap()
            .signer_pczt
    })
}

fn changed_global(bytes: &[u8], field: &str, value: u32) -> Vec<u8> {
    let pczt = pczt::v2::Pczt::try_from(pczt::Pczt::parse(bytes).unwrap()).unwrap();
    let mut wire = serde_json::to_value(pczt).unwrap();
    wire["global"][field] = value.into();
    serde_json::from_value::<pczt::v2::Pczt>(wire)
        .unwrap()
        .serialize()
}

fn child(account: AccountCommitment, tag: u8, bytes: Vec<u8>) -> SigningRequest {
    SigningRequest::new(
        RequestId::new([tag ^ 0x80; 32]),
        crate::selected_network(),
        account,
        bytes,
    )
    .unwrap()
}

fn product_begin() -> RoundScanHandle {
    // The public product ABI, including its supported-era admission capture.
    let result = crate::vault_custody_round_scan_begin();
    assert_eq!(result.status, VaultNativeStatus::Ok);
    RoundScanHandle::from_token(result.scan)
}

#[test]
fn nu8_product_scan_review_fresh_lease_and_original_bound_signature() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let request = final_one_child_round(child(
        selection.account_commitment,
        0x71,
        fresh_pczt().to_vec(),
    ));
    let pools = sign_and_verify(&selection, request, SupportedConsensusBranch::Nu8);
    eprintln!("NU8 product signature pools: {pools:?}");
    assert!(
        pools
            .iter()
            .all(|pool| *pool == vault_protocol::PoolId::Ironwood)
    );
}

fn sign_and_verify(
    selection: &fixture_tests::InstalledSelection,
    request: SigningRoundRequest,
    branch: SupportedConsensusBranch,
) -> Vec<vault_protocol::PoolId> {
    let begun = intake_tests::complete_intake(product_begin(), &request);
    let terminal = begun.terminal_cancel();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let finished = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        &selection.payload,
        NOW_MS,
    )
    .unwrap();
    let response = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round")
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("response")
        };
        responded
            .value
            .response
            .response
            .response()
            .encode()
            .unwrap()
    };
    let identity = selection.material.process_viewing_identity().unwrap();
    let prepared = vault_core::signing_round_verification::prepare_request(
        identity.signing_account(),
        SpendPolicy::provisional_exact(crate::selected_network(), branch),
        request,
        vault_core::signing_round_verification::SigningRoundLimits::new(
            64,
            4096,
            64,
            8 * 1024 * 1024,
            64,
        )
        .unwrap(),
    )
    .unwrap();
    let verified = prepared.verify_response(&response).unwrap();
    let pools = verified.response().children()[0]
        .signatures()
        .iter()
        .map(|s| s.pool)
        .collect();
    assert_ne!(finished.response.handle, VaultNativeToken::default());
    terminal_cancel(terminal).unwrap();
    pools
}

#[test]
fn nu8_native_supported_intake_rejects_mixed_unknown_and_wrong_network_before_authority() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let first = child(selection.account_commitment, 0x73, fresh_pczt().to_vec());
    let second = child(
        selection.account_commitment,
        0x74,
        changed_global(
            fresh_pczt(),
            "consensus_branch_id",
            u32::from(SupportedConsensusBranch::Nu7),
        ),
    );
    let mixed = SigningRoundRequest::new(
        vault_protocol::logical_manifest::LogicalOperationId::new([0x75; 32]),
        first.network,
        first.account_commitment,
        vec![
            vault_protocol::signing_round::SigningRoundRequestChild::new(0, first),
            vault_protocol::signing_round::SigningRoundRequestChild::new(1, second),
        ],
    )
    .unwrap();
    let admission = crate::branch_admission::RoundAdmission::Supported(crate::selected_network());
    assert!(matches!(
        admission.resolve(&mixed),
        Err(VaultNativeStatus::InvalidInput)
    ));
    let unknown = final_one_child_round(child(
        selection.account_commitment,
        0x76,
        changed_global(fresh_pczt(), "consensus_branch_id", 0xdead_beef),
    ));
    assert!(matches!(
        admission.resolve(&unknown),
        Err(VaultNativeStatus::UnsupportedVersion)
    ));
    for raw in [0x42e1_3091, 0x42e1_3093, 0x7719_0ad8] {
        let neighbour = final_one_child_round(child(
            selection.account_commitment,
            0x77,
            changed_global(fresh_pczt(), "consensus_branch_id", raw),
        ));
        assert!(matches!(
            admission.resolve(&neighbour),
            Err(VaultNativeStatus::UnsupportedVersion)
        ));
    }
    let other = match crate::selected_network() {
        vault_protocol::NetworkId::Mainnet => vault_protocol::NetworkId::Testnet,
        vault_protocol::NetworkId::Testnet => vault_protocol::NetworkId::Mainnet,
    };
    assert!(matches!(
        crate::branch_admission::RoundAdmission::Supported(other).resolve(&unknown),
        Err(VaultNativeStatus::NetworkMismatch)
    ));
    // The core exact-policy seam must also reject every mismatched member.
    let identity = selection.material.process_viewing_identity().unwrap();
    assert!(
        vault_core::signing_round_verification::prepare_request(
            identity.signing_account(),
            SpendPolicy::provisional_exact(
                crate::selected_network(),
                SupportedConsensusBranch::Nu8
            ),
            mixed,
            vault_core::signing_round_verification::SigningRoundLimits::new(
                64,
                4096,
                64,
                8 * 1024 * 1024,
                64
            )
            .unwrap(),
        )
        .is_err()
    );
}

/// Requires the process-owner test guard. Selects `network` through the production
/// network switch and returns the selection the native owner now holds.
fn select(network: vault_protocol::NetworkId) -> fixture_tests::InstalledSelection {
    let selection = match network {
        vault_protocol::NetworkId::Mainnet => install_base_selection(),
        vault_protocol::NetworkId::Testnet => {
            let switched = super::tests::install_one_time_testnet_selection();
            // The switch keeps the installed custody payload; the Testnet material
            // supplies the host-side identity that verifies the response.
            let material = fixture_tests::public_bip39_vault(network);
            let selected = crate::viewing_api::snapshot().unwrap();
            let account_commitment = selected
                .identity
                .signing_account()
                .account_context()
                .account_commitment();
            assert_eq!(
                material
                    .process_viewing_identity()
                    .unwrap()
                    .signing_account()
                    .account_context()
                    .account_commitment(),
                account_commitment
            );
            fixture_tests::InstalledSelection {
                material,
                payload: switched.payload,
                generation: selected.generation,
                account_commitment,
                hidden_context: None,
            }
        }
    };
    assert_eq!(crate::selected_network(), network);
    selection
}

/// The lowest NU8 expiry from each standard network's configured activation.
/// The fresh Builder fixture uses a separate synthetic NU8 activation.
fn nu8_floor(network: vault_protocol::NetworkId) -> u32 {
    vault_test_host::fixture::standard_nu8_activation_height(network)
        .expect("configured standard NU8 activation")
}

#[test]
fn nu8_expiry_outside_the_floor_and_node_maximum_is_refused_before_review() {
    for network in [
        vault_protocol::NetworkId::Mainnet,
        vault_protocol::NetworkId::Testnet,
    ] {
        for (expiry, expected) in [
            (0, VaultNativeStatus::ExpiryOutOfRange),
            (
                nu8_floor(network) - 1,
                VaultNativeStatus::ConsensusBranchExpiry,
            ),
            (500_000_000, VaultNativeStatus::ExpiryOutOfRange),
        ] {
            let _guard = crate::lock_process_owner_for_test();
            let selection = select(network);
            let request = final_one_child_round(child(
                selection.account_commitment,
                0x72,
                changed_global(fresh_pczt(), "expiry_height", expiry),
            ));
            let scan = product_begin();
            intake_tests::feed(&scan, &request);
            let hidden = camera_stopped(&scan).unwrap().hidden;
            let outcome = acknowledge_hidden(&hidden).map(|_| ());
            assert_eq!(outcome, Err(expected), "{network:?} expiry={expiry}");
            assert!(matches!(
                scan_status(&scan),
                Err(VaultNativeStatus::InvalidHandle)
            ));
            // Failure grants no lease and drains enough to admit a fresh exchange.
            let again = product_begin();
            cancel_intake(&again).unwrap();
        }
    }
}

#[test]
fn nu8_request_with_an_expiry_inside_the_window_is_signed_on_both_networks() {
    for network in [
        vault_protocol::NetworkId::Mainnet,
        vault_protocol::NetworkId::Testnet,
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = select(network);
        let pczt = fresh_pczt();
        let expiry = *pczt::Pczt::parse(pczt).unwrap().global().expiry_height();
        assert!(
            expiry >= nu8_floor(network) && expiry <= 499_999_999,
            "{network:?} fixture expiry={expiry}"
        );
        let request =
            final_one_child_round(child(selection.account_commitment, 0x78, pczt.to_vec()));
        let pools = sign_and_verify(&selection, request, SupportedConsensusBranch::Nu8);
        assert!(!pools.is_empty(), "{network:?} expiry={expiry}");
    }
}

#[test]
fn nu7_pczt_relabelled_as_nu8_is_admitted_as_nu8_and_then_refused_by_its_own_signatures() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let nu7 =
        vault_test_host::fixture::build_vault_nu7_fixture_for_network(crate::selected_network())
            .unwrap()
            .signer_pczt;
    let request = final_one_child_round(child(
        selection.account_commitment,
        0x7a,
        changed_global(&nu7, "consensus_branch_id", 0x42e1_3092),
    ));
    let admission = crate::branch_admission::RoundAdmission::Supported(crate::selected_network());
    let policy = admission.resolve(&request).unwrap();
    assert_eq!(policy.consensus_branch, SupportedConsensusBranch::Nu8);
    let scan = product_begin();
    intake_tests::feed(&scan, &request);
    let hidden = camera_stopped(&scan).unwrap().hidden;
    let outcome = acknowledge_hidden(&hidden).map(|_| ());
    eprintln!("NU7 PCZT relabelled NU8: {outcome:?}");
    assert!(outcome.is_err());
    let again = product_begin();
    cancel_intake(&again).unwrap();
}

#[test]
fn newer_pczt_encoding_asks_for_an_update_before_review() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    // Version 3 carries Quantum-Safe payments; the first unknown encoding is 4.
    let mut bytes = fresh_pczt().to_vec();
    bytes[4..8].copy_from_slice(&4u32.to_le_bytes());
    let request = final_one_child_round(child(selection.account_commitment, 0x79, bytes));
    let scan = product_begin();
    intake_tests::feed(&scan, &request);
    let hidden = camera_stopped(&scan).unwrap().hidden;
    assert!(matches!(
        acknowledge_hidden(&hidden),
        Err(VaultNativeStatus::UnsupportedVersion)
    ));
    // Failure grants no lease and drains enough to admit a fresh exchange.
    let again = product_begin();
    cancel_intake(&again).unwrap();
}

/// An Ironwood note of the selected account pays a Quantum-Safe output and returns
/// Ironwood change, as one version 7 round member.
fn quantum_safe_round(own_key: bool, false_claim: bool) -> SigningRoundRequest {
    quantum_safe_round_spending(own_key, false_claim, true)
}

fn quantum_safe_round_spending(
    own_key: bool,
    false_claim: bool,
    own_note: bool,
) -> SigningRoundRequest {
    use vault_test_host::pq_wallet::{EXPIRY_HEIGHT, Output, Payment, PqWallet, Receiver};
    let network = crate::selected_network();
    let wallet = PqWallet::public_on(network, "").unwrap();
    let other = PqWallet::public_on(network, "other").unwrap();
    let paid = if own_key {
        let mut origin = wallet.origin(0).unwrap();
        let commitment = if false_claim {
            // Our seed's origin on another seed's key: only the seed can tell.
            origin.public_key = other.origin(0).unwrap().public_key;
            other.commitment(0).unwrap()
        } else {
            wallet.commitment(0).unwrap()
        };
        Output {
            to: Receiver::PqTransparent(commitment),
            value: Some(300_000),
            origin: Some(origin),
        }
    } else {
        Output {
            to: Receiver::PqTransparent(other.commitment(0).unwrap()),
            value: Some(300_000),
            origin: None,
        }
    };
    let payment = Payment {
        inputs: vec![],
        coins: vec![],
        outputs: vec![
            paid,
            Output {
                to: wallet.shield().unwrap().outputs[0].to,
                value: None,
                origin: None,
            },
        ],
        paths: vec![],
        memo: vec![],
        note: Some(2_000_000),
        expiry_height: EXPIRY_HEIGHT,
    };
    let unsigned = if own_note {
        wallet.build_spending_own_note(&payment).unwrap()
    } else {
        wallet.build(&payment).unwrap()
    };
    let account = crate::round_api::pq_tests::account_for(network, None);
    final_one_child_round(
        SigningRequest::new(RequestId::new([0x73; 32]), network, account, unsigned.pczt).unwrap(),
    )
}

#[test]
fn quantum_safe_round_members_sign_only_after_the_seed_proves_each_claim() {
    for network in [
        vault_protocol::NetworkId::Testnet,
        vault_protocol::NetworkId::Mainnet,
    ] {
        for (own_key, false_claim, expected) in [
            (false, false, Ok(())),
            (true, false, Ok(())),
            (true, true, Err(VaultNativeStatus::PqTransparentNotOwned)),
        ] {
            let _guard = crate::lock_process_owner_for_test();
            let selection = crate::round_api::pq_tests::install_on(network);
            let begun = prepare_request(
                quantum_safe_round(own_key, false_claim),
                vault_core::spend::SpendPolicy::provisional_exact(
                    network,
                    SupportedConsensusBranch::Nu8,
                ),
                SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 64).unwrap(),
            )
            .unwrap();
            let snapshot = review(begun.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let finished = finish(
                approve(begun.review(), binding, NOW_MS).unwrap().lease,
                selection.payload.as_slice(),
                NOW_MS,
            );
            assert_eq!(
                finished.as_ref().map(|_| ()).map_err(|status| *status),
                expected,
                "{network:?} own {own_key} false {false_claim}"
            );
            if let Ok(finished) = finished {
                assert!(redisplay(&finished.response, NOW_MS).is_ok());
            }
            let _ = terminal_cancel(begun.terminal_cancel());
        }
    }
}

#[test]
fn version_3_members_outside_the_quantum_safe_shape_are_invalid_input() {
    // A version 2 body labelled version 3 is not a newer encoding to update for.
    {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_base_selection();
        let mut bytes = fresh_pczt().to_vec();
        bytes[4..8].copy_from_slice(&3u32.to_le_bytes());
        let request = final_one_child_round(child(selection.account_commitment, 0x7a, bytes));
        let scan = product_begin();
        intake_tests::feed(&scan, &request);
        let hidden = camera_stopped(&scan).unwrap().hidden;
        assert!(matches!(
            acknowledge_hidden(&hidden),
            Err(VaultNativeStatus::InvalidInput)
        ));
        let again = product_begin();
        cancel_intake(&again).unwrap();
    }
    // A version 7 payment that spends another key's Ironwood note is refused
    // before review.
    let _guard = crate::lock_process_owner_for_test();
    let network = vault_protocol::NetworkId::Testnet;
    let _selection = crate::round_api::pq_tests::install_on(network);
    let refused = prepare_request(
        quantum_safe_round_spending(false, false, false),
        vault_core::spend::SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu8),
        SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 64).unwrap(),
    )
    .err();
    assert_eq!(refused, Some(VaultNativeStatus::BindingMismatch));
}

/// A version 7 round that pays Quantum-Safe outputs pays one other wallet, as
/// Quantum-Safe funds do. The rule counts external roles in every pool; this
/// builder writes no user address for an external Ironwood output, so only
/// Quantum-Safe recipients are exercised here.
#[test]
fn version_7_quantum_safe_payments_pay_one_other_wallet() {
    use vault_test_host::pq_wallet::{EXPIRY_HEIGHT, Output, Payment, PqWallet, Receiver};
    let network = vault_protocol::NetworkId::Testnet;
    let wallet = PqWallet::public_on(network, "").unwrap();
    let other = PqWallet::public_on(network, "other").unwrap();
    let pay = |to, origin| Output {
        to,
        value: Some(300_000),
        origin,
    };
    let theirs = || pay(Receiver::PqTransparent(other.commitment(0).unwrap()), None);
    let ours = || {
        pay(
            Receiver::PqTransparent(wallet.commitment(0).unwrap()),
            Some(wallet.origin(0).unwrap()),
        )
    };
    for (case, (outputs, expected)) in [
        // Two Quantum-Safe recipients, as Vault 26f8a7c79 accepted.
        (
            vec![theirs(), theirs()],
            Some(VaultNativeStatus::MultipleExternalRecipients),
        ),
        // One recipient beside a payment to our own key.
        (vec![theirs(), ours()], None),
    ]
    .into_iter()
    .enumerate()
    {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = crate::round_api::pq_tests::install_on(network);
        let mut outputs = outputs;
        // Change to the account's first internal Ironwood address.
        outputs.push(Output {
            to: wallet.shield().unwrap().outputs[0].to,
            value: None,
            origin: None,
        });
        let payment = Payment {
            inputs: vec![],
            coins: vec![],
            outputs,
            paths: vec![],
            memo: vec![],
            note: Some(2_000_000),
            expiry_height: EXPIRY_HEIGHT,
        };
        let unsigned = wallet.build_spending_own_note(&payment).unwrap();
        let account = crate::round_api::pq_tests::account_for(network, None);
        let request = final_one_child_round(
            SigningRequest::new(RequestId::new([0x74; 32]), network, account, unsigned.pczt)
                .unwrap(),
        );
        let prepared = prepare_request(
            request,
            vault_core::spend::SpendPolicy::provisional_exact(
                network,
                SupportedConsensusBranch::Nu8,
            ),
            SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 64).unwrap(),
        );
        match (prepared, expected) {
            (Ok(begun), None) => {
                let _ = terminal_cancel(begun.terminal_cancel());
            }
            (Err(status), Some(expected)) => assert_eq!(status, expected, "case {case}"),
            (Ok(_), Some(expected)) => panic!("case {case}: expected {expected:?}"),
            (Err(status), None) => panic!("case {case}: refused {status:?}"),
        }
    }
}
