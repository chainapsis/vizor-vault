//! Public zero-entropy fixtures shared with store authorization tests.
use super::nu8_tests::{product_begin, select};
use super::*;
use vizor_vault_protocol::{
    QrFrameEncoder, RequestFormat, RequestId, SigningRequest,
    signing_limits::PQ_RESPONSE,
    signing_round::{
        ShieldedAuthorization, SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus,
    },
};

const HYBRID_PAYMENT: &[u8] =
    include_bytes!("../../../vizor-vault-store/tests/hwks/hybrid-payment.hwks");
const MAIN_HYBRID_PAYMENT: &[u8] =
    include_bytes!("../../../vizor-vault-store/tests/hwks/mainnet-hybrid-payment.hwks");
const MAIN_PAY: &[u8] = include_bytes!("../../../vizor-vault-store/tests/hwks/mainnet-pay.hwks");
const MAIN_PAYMENT: &[u8] =
    include_bytes!("../../../vizor-vault-store/tests/hwks/mainnet-payment.hwks");
const SELF: &[u8] = include_bytes!("../../../vizor-vault-store/tests/hwks/self.hwks");
const PAY: &[u8] = include_bytes!("../../../vizor-vault-store/tests/hwks/pay.hwks");
const MAX: &[u8] = include_bytes!("../../../vizor-vault-store/tests/hwks/max.hwks");
const PAYMENT: &[u8] = include_bytes!("../../../vizor-vault-store/tests/hwks/payment.hwks");
const HYBRID: &[u8] = include_bytes!("../../../vizor-vault-store/tests/hwks/hybrid.hwks");
const UNDERPAY: &[u8] = include_bytes!("../../../vizor-vault-store/tests/hwks/underpay.hwks");
const FEE: &[u8] = include_bytes!("../../../vizor-vault-store/tests/hwks/fee.hwks");

fn request(account: AccountCommitment, body: &[u8]) -> SigningRoundRequest {
    let format = if body[5] == 3 {
        RequestFormat::HwksPqShielded
    } else {
        RequestFormat::HwksKeySwitch
    };
    fixture_tests::final_one_child_round(
        SigningRequest::with_format(
            RequestId::new([17; 32]),
            crate::selected_network(),
            account,
            format,
            body.to_vec(),
        )
        .unwrap(),
    )
}

impl rqrr::BitGrid for &RoundResponseFrameSnapshot {
    fn size(&self) -> usize {
        self.side()
    }
    fn bit(&self, y: usize, x: usize) -> bool {
        let index = y * self.side() + x;
        self.modules()[index / 8] & (0x80 >> (index % 8)) != 0
    }
}

#[test]
fn hwks_refusals_are_terminal_before_approval() {
    let mut wrong_branch = SELF.to_vec();
    wrong_branch[6] ^= 1;
    let mut early = PAYMENT.to_vec();
    early[10..14].copy_from_slice(&1u32.to_le_bytes());
    let mut zero = SELF.to_vec();
    zero[10..14].fill(0);
    let mut too_late = PAYMENT.to_vec();
    too_late[10..14].copy_from_slice(&500_000_000u32.to_le_bytes());
    let mut with_coin = PAYMENT.to_vec();
    *with_coin.last_mut().unwrap() = 1;
    // The JoinSplit count follows the header, fee and sighash.
    const COUNT: usize = 6 + 4 + 4 + 8 + 1 + 32;
    let mut no_splits = PAYMENT.to_vec();
    no_splits[COUNT] = 0;
    let mut too_many_payment_splits = PAYMENT.to_vec();
    too_many_payment_splits[COUNT] = 4;
    let mut too_many_switch_splits = SELF.to_vec();
    too_many_switch_splits[COUNT] = 3;
    let mut changed = MAIN_HYBRID_PAYMENT.to_vec();
    let last_key = changed.len() - 3;
    changed[last_key] ^= 1;
    for (network, body, status) in [
        (
            NetworkId::Mainnet,
            changed.as_slice(),
            VaultNativeStatus::InvalidInput,
        ),
        (
            NetworkId::Testnet,
            no_splits.as_slice(),
            VaultNativeStatus::UnsupportedRequest,
        ),
        (
            NetworkId::Testnet,
            too_many_payment_splits.as_slice(),
            VaultNativeStatus::ResourceLimit,
        ),
        (
            NetworkId::Testnet,
            too_many_switch_splits.as_slice(),
            VaultNativeStatus::ResourceLimit,
        ),
        (
            NetworkId::Testnet,
            &HYBRID_PAYMENT[..HYBRID_PAYMENT.len() - 3],
            VaultNativeStatus::InvalidInput,
        ),
        (
            NetworkId::Testnet,
            with_coin.as_slice(),
            VaultNativeStatus::UnsupportedRequest,
        ),
        (
            NetworkId::Testnet,
            &PAYMENT[..PAYMENT.len() - 2],
            VaultNativeStatus::InvalidInput,
        ),
        (NetworkId::Mainnet, PAY, VaultNativeStatus::NetworkMismatch),
        (NetworkId::Mainnet, SELF, VaultNativeStatus::BindingMismatch),
        (
            NetworkId::Testnet,
            wrong_branch.as_slice(),
            VaultNativeStatus::UnsupportedVersion,
        ),
        (
            NetworkId::Testnet,
            early.as_slice(),
            VaultNativeStatus::ConsensusBranchExpiry,
        ),
        (
            NetworkId::Testnet,
            zero.as_slice(),
            VaultNativeStatus::ExpiryOutOfRange,
        ),
        (
            NetworkId::Testnet,
            too_late.as_slice(),
            VaultNativeStatus::ExpiryOutOfRange,
        ),
        (
            NetworkId::Testnet,
            HYBRID,
            VaultNativeStatus::HybridNotSupported,
        ),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = select(network);
        let scan = product_begin();
        intake_tests::feed(&scan, &request(selection.account_commitment, body));
        let hidden = camera_stopped(&scan).unwrap().hidden;
        assert_eq!(acknowledge_hidden(&hidden).map(|_| ()), Err(status));
        cancel_intake(&product_begin()).unwrap();
    }
}

#[test]
fn only_damaged_hwks_bytes_ask_for_another_scan() {
    use vizor_vault_core::shielded_pq::KeySwitchError as Error;
    for (error, status) in [
        (Error::InvalidShape, VaultNativeStatus::UnsupportedRequest),
        (Error::OutputMismatch, VaultNativeStatus::UnsupportedRequest),
        (Error::MissingChange, VaultNativeStatus::UnsupportedRequest),
        (Error::ZeroFee, VaultNativeStatus::UnsupportedRequest),
        (Error::TooLarge, VaultNativeStatus::ResourceLimit),
        (Error::InvalidWire, VaultNativeStatus::InvalidInput),
        (Error::SighashMismatch, VaultNativeStatus::InvalidInput),
        (Error::BalanceMismatch, VaultNativeStatus::InvalidInput),
    ] {
        assert_eq!(map_hwks(error), status);
    }
}

#[test]
fn hwks_nonstandard_fees_reach_review_with_a_directional_warning() {
    for (body, warning) in [(UNDERPAY, "below_standard"), (FEE, "above_standard")] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = select(NetworkId::Testnet);
        let scan = product_begin();
        intake_tests::feed(&scan, &request(selection.account_commitment, body));
        let hidden = camera_stopped(&scan).unwrap().hidden;
        let RoundHiddenOutcome::Reviewed(round) = acknowledge_hidden(&hidden).unwrap() else {
            panic!("expected fee warning on an admitted request");
        };
        let snapshot = review(round.review()).unwrap();
        let json: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
        assert_eq!(json["content"]["fee_warning"], warning);
        assert_eq!(json["content"]["fee_zat"], snapshot.fee_zat());
        assert_eq!(json["content"]["rule_min_fee_zat"], 120_000);
        drop(snapshot);
        conceal_request(round.request_retire()).unwrap();
    }
}

#[test]
fn hwks_round_review_authorization_and_display() {
    for (network, body, fixture) in [
        (
            NetworkId::Testnet,
            SELF,
            include_bytes!("../../../../fixtures/app/nu9/self_upgrade.json").as_slice(),
        ),
        (
            NetworkId::Testnet,
            PAY,
            include_bytes!("../../../../fixtures/app/nu9/pay_and_upgrade.json").as_slice(),
        ),
        (
            NetworkId::Testnet,
            MAX,
            include_bytes!("../../../../fixtures/app/nu9/pay_and_upgrade_max.json").as_slice(),
        ),
        (
            NetworkId::Testnet,
            PAYMENT,
            include_bytes!("../../../../fixtures/app/nu9/pq_shielded.json").as_slice(),
        ),
        (
            NetworkId::Mainnet,
            MAIN_PAY,
            include_bytes!("../../../../fixtures/app/nu9/mainnet_pay_and_upgrade.json").as_slice(),
        ),
        (
            NetworkId::Mainnet,
            MAIN_HYBRID_PAYMENT,
            include_bytes!("../../../../fixtures/app/nu9/mainnet_hybrid_payment.json").as_slice(),
        ),
        (
            NetworkId::Testnet,
            HYBRID_PAYMENT,
            include_bytes!("../../../../fixtures/app/nu9/hybrid_payment.json").as_slice(),
        ),
        (
            NetworkId::Mainnet,
            MAIN_PAYMENT,
            include_bytes!("../../../../fixtures/app/nu9/mainnet_pq_shielded.json").as_slice(),
        ),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = select(network);
        let hybrid = body == HYBRID_PAYMENT || body == MAIN_HYBRID_PAYMENT;
        let payment = body[5] == 3;
        let request = request(selection.account_commitment, body);
        let mut frames = QrFrameEncoder::for_signing_round_request(&request, 800).unwrap();
        let first = frames.next_frame().unwrap();
        let ticket = crate::viewing_api::unified_flow::test_begin_unified(Some(&first));
        let adopted = crate::viewing_api::unified_flow::test_adopt_round(ticket);
        // The classical v16 payment fits in the first 800-byte fragment.
        assert_eq!(
            frames.fragment_count(),
            if hybrid {
                5
            } else if payment {
                1
            } else if body == SELF {
                2
            } else {
                3
            }
        );
        assert_eq!(
            adopted.status,
            if frames.fragment_count() == 1 {
                VaultNativeStatus::Ok
            } else {
                VaultNativeStatus::Pending
            }
        );
        for _ in 1..frames.fragment_count() {
            let frame = frames.next_frame().unwrap();
            // SAFETY: The frame lives for the entire call.
            unsafe {
                crate::vault_round_scan_frame(adopted.scan.clone(), frame.as_ptr(), frame.len())
            };
        }
        let hidden = crate::round_camera_stopped_test(adopted.scan);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let begun = crate::vault_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let result = crate::vault_custody_round_review(begun.review.clone());
        let handle = RoundReviewHandle::from_token(begun.review);
        assert_eq!(result.status, VaultNativeStatus::Ok);
        let snapshot = review(&handle).unwrap();
        let binding = snapshot.review_binding();
        assert_eq!(&result.review_binding, binding.as_bytes());
        // SAFETY: The successful ABI result owns this buffer until the one free below.
        unsafe {
            assert_eq!(
                std::slice::from_raw_parts(result.review_json.data, result.review_json.len),
                snapshot.review_json()
            );
            crate::vault_mobile_free(result.review_json);
        }
        let json: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
        assert!(
            snapshot.review_json() == fixture,
            "NU9 review fixture drift"
        );
        let content = &json["content"];
        assert_eq!(content.get("fee_warning"), Some(&serde_json::Value::Null));
        assert_eq!(content["fee_zat"], snapshot.fee_zat());
        assert_eq!(content["total_leaving_zat"], snapshot.total_leaving_zat());
        let projected = snapshot.projected_response_geometry();
        let payload = snapshot.review_payload();
        assert_eq!(&payload[..5], b"SRVW\x02");
        assert_eq!(payload[13], if payment { 3 } else { 2 });
        assert_eq!(
            u32::from_be_bytes(payload[14..18].try_into().unwrap()) as usize,
            payload.len() - 18
        );
        if payment {
            assert_eq!(
                content
                    .get("hybrid_encrypted")
                    .and_then(serde_json::Value::as_bool),
                hybrid.then_some(true)
            );
            assert_eq!(json["purpose"], "pq_shielded");
            assert!(content.get("split_amounts_zat").is_none());
            assert_eq!(content["total_inputs"], 2);
            assert_eq!(content["funded_notes"], 1);
            assert_eq!(content["rule_min_fee_zat"], 64_000);
            assert_eq!(content["payment"]["memo"], "invoice 7");
            assert_eq!(content["payment"]["amount_zat"], 336_000);
            assert_eq!(content["change_zat"], 100_000);
            assert_eq!(snapshot.total_leaving_zat(), 400_000);
        } else {
            assert_eq!(json["purpose"], "key_switch");
            assert_eq!(content["orchard_released_zat"], 0);
            assert_eq!(content["self_upgrade_only"], body == SELF);
            assert_eq!(
                content["moved_to_new_keys_zat"],
                if body == SELF {
                    380_000
                } else if body == MAX {
                    0
                } else {
                    290_000
                }
            );
            assert_eq!(content["funded_notes"], 1);
            assert_eq!(content["fee_zat"], 120_000);
            assert_eq!(
                snapshot.total_leaving_zat(),
                if body == SELF {
                    120_000
                } else if body == MAX {
                    500_000
                } else {
                    210_000
                }
            );
            let outputs = content["external_outputs"].as_array().unwrap();
            assert_eq!(outputs.len(), usize::from(body != SELF));
            if body != SELF {
                assert_eq!(
                    outputs[0]["amount_zat"],
                    if body == MAX { 380_000 } else { 90_000 }
                );
                let prefix = match network {
                    NetworkId::Mainnet => "u1",
                    NetworkId::Testnet => "utest1",
                };
                assert!(outputs[0]["address"].as_str().unwrap().starts_with(prefix));
            }
            assert_eq!(projected.canonical_bytes, PQ_RESPONSE.bytes);
        }
        drop(snapshot);
        let lease = approve(&handle, binding, NOW_MS).unwrap().lease;
        let replay = RoundLease(lease.0.clone());
        let finished = finish(lease, &selection.payload, NOW_MS).unwrap();
        assert!(matches!(
            finish(replay, &selection.payload, NOW_MS),
            Err(VaultNativeStatus::InvalidLease)
        ));
        let handle = &finished.response;
        let meta: serde_json::Value =
            serde_json::from_slice(redisplay(handle, NOW_MS).unwrap().metadata()).unwrap();
        let response = {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &owner.state else {
                panic!("round")
            };
            let RoundSession::Responded(responded) = round.as_ref() else {
                panic!("response")
            };
            SigningRoundResponse::decode_for_request(
                responded.value.response.response.canonical_response(),
                &request,
                false,
            )
            .unwrap()
        };
        assert_eq!(
            response.aggregate_review_hash().as_bytes(),
            binding.as_bytes()
        );
        assert_eq!(response.limit(), PQ_RESPONSE);
        let size = response.encode_sensitive().unwrap().len();
        assert_eq!(meta["canonicalBytes"], size);
        let encoder = QrFrameEncoder::for_signing_round_response(&response, 882).unwrap();
        let count = encoder.fragment_count();
        assert_eq!(meta["frameCount"], count);
        match response.children()[0].authorization().unwrap() {
            ShieldedAuthorization::KeySwitch(proof) => {
                assert!(!payment);
                assert!((50_000..65_000).contains(&proof.len()));
                assert_eq!(meta["coarserFrameCounts"], serde_json::json!([]));
                assert!(display::ResponseEncoder::new(&response, size, 441).is_err());
                assert!(matches!(
                    response_frame(handle, 2 * count),
                    Err(VaultNativeStatus::InvalidInput)
                ));
            }
            ShieldedAuthorization::PqShielded(signature) => {
                assert!(payment);
                assert_eq!(signature.len(), 8954);
                assert_eq!(size, projected.canonical_bytes);
            }
        }
        if body == SELF {
            // Exercise both sides of the 128-slot boundary independently
            // of the random proof length and cross the ordinary ceiling.
            for length in [55_000, 60_000] {
                let item =
                    vizor_vault_protocol::signing_round::SigningRoundResponseItem::key_switch(
                        vec![1; length],
                    )
                    .unwrap();
                let synthetic = SigningRoundResponse::new(
                    &request,
                    response.aggregate_review_hash(),
                    vec![item],
                )
                .unwrap();
                let len = synthetic.encode_sensitive().unwrap().len();
                let dense = display::ResponseEncoder::new(&synthetic, len, 882).unwrap();
                let geometry = dense.geometry(len, synthetic.limit()).unwrap();
                assert_eq!(geometry.fragment_count, len.div_ceil(882));
                assert!(display::ResponseEncoder::new(&synthetic, len, 441).is_err());
                assert!(
                    display::ResponseSchedule::for_response(&synthetic, len)
                        .unwrap()
                        .coarser_frame_counts()
                        .next()
                        .is_none()
                );
            }
        }
        let mut receiver = SigningRoundResponseReassembler::for_request_untimed(&request, false);
        let mut complete = None;
        // Replace the first original with a repair slot. Check every displayed
        // matrix against the exact fragment sent to the wallet reassembler.
        for index in 1..=count {
            let actual = response_frame(handle, index).unwrap();
            let mut fragment = Zeroizing::new(Vec::new());
            rqrr::Grid::new(&actual).decode_to(&mut *fragment).unwrap();
            assert_eq!(
                fragment,
                encoder.frame_with_sequence((index + 1) as u32).unwrap()
            );
            if let SigningRoundResponseReceiveStatus::Complete(value) =
                receiver.receive(&fragment, Duration::ZERO).unwrap()
            {
                complete = Some(value);
            }
        }
        assert_eq!(*complete.unwrap(), response);
        assert_eq!(
            crate::vault_round_terminal_cancel(begun.terminal_cancel),
            VaultNativeStatus::Ok
        );
    }
}

#[test]
#[ignore = "regenerate public NU9 reviews"]
fn write_nu9_reviews() {
    for (network, body, name) in [
        (NetworkId::Testnet, SELF, "self_upgrade"),
        (NetworkId::Testnet, PAY, "pay_and_upgrade"),
        (NetworkId::Testnet, MAX, "pay_and_upgrade_max"),
        (NetworkId::Testnet, PAYMENT, "pq_shielded"),
        (NetworkId::Testnet, HYBRID_PAYMENT, "hybrid_payment"),
        (
            NetworkId::Mainnet,
            MAIN_HYBRID_PAYMENT,
            "mainnet_hybrid_payment",
        ),
        (NetworkId::Mainnet, MAIN_PAY, "mainnet_pay_and_upgrade"),
        (NetworkId::Mainnet, MAIN_PAYMENT, "mainnet_pq_shielded"),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = select(network);
        let scan = product_begin();
        intake_tests::feed(&scan, &request(selection.account_commitment, body));
        let hidden = camera_stopped(&scan).unwrap().hidden;
        let RoundHiddenOutcome::Reviewed(round) = acknowledge_hidden(&hidden).unwrap() else {
            panic!("expected an admitted request");
        };
        let snapshot = review(round.review()).unwrap();
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/app/nu9")
            .join(format!("{name}.json"));
        std::fs::write(path, snapshot.review_json()).unwrap();
        drop(snapshot);
        conceal_request(round.request_retire()).unwrap();
    }
}

#[test]
fn hybrid_address_scan_delivers_the_exact_receiver_on_both_networks() {
    for (network, fixture) in [
        (
            NetworkId::Mainnet,
            include_bytes!("../../../../fixtures/app/nu9/mainnet_hybrid_payment.json").as_slice(),
        ),
        (
            NetworkId::Testnet,
            include_bytes!("../../../../fixtures/app/nu9/hybrid_payment.json").as_slice(),
        ),
    ] {
        let json: serde_json::Value = serde_json::from_slice(fixture).unwrap();
        let address = json["content"]["payment"]["address"]
            .as_str()
            .unwrap()
            .as_bytes();
        let _guard = crate::lock_process_owner_for_test();
        let _selection = select(network);
        let ticket = crate::viewing_api::unified_flow::test_begin_unified(Some(address));
        assert_eq!(
            crate::vault_unified_scan_adopt_address(ticket),
            VaultNativeStatus::Ok
        );
        let handle = crate::viewing_api::address_flow::detach_for_test().unwrap();
        crate::viewing_api::camera::test_finish_flow_camera(ticket);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let result = crate::address_api::verify(&handle, address);
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert_eq!(
            result.receiver_mask,
            vizor_vault_core::address_check::PQ_HYBRID_IRONWOOD
        );
        assert_eq!(
            result.verdict,
            vizor_vault_core::address_check::AddressVerdict::Foreign as u32
        );
        assert_eq!(
            &result.original_address[..result.address_len as usize],
            address
        );
        assert_eq!(
            crate::vault_native_cancel_handle(handle),
            VaultNativeStatus::Ok
        );
    }
}
