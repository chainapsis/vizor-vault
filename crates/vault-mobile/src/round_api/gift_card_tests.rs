//! A Vizor Wallet Gift Card group of 100 cards is one transaction that Vault
//! reviews and signs in one request and one approval, through the product ABI.

use super::fixture_tests::{final_one_child_round, install_base_selection};
use super::*;
use vault_core::SupportedConsensusBranch;
use vault_protocol::{RequestId, SigningRequest, UrFragmentEncoder, signing_limits};
use vault_test_host::gift_card_fixture::{
    GIFT_CARD_ZAT, GiftCardFunding, GiftCardGroup, build_gift_card_group,
};

const CARDS: usize = 100;
const CHANGE: usize = 4;

fn group(
    branch: SupportedConsensusBranch,
    funding: GiftCardFunding,
    notes: usize,
    cards: usize,
) -> GiftCardGroup {
    let network = crate::selected_network();
    let target = match branch {
        SupportedConsensusBranch::Nu7 => vault_test_host::fixture::synthetic_nu7_target_height,
        SupportedConsensusBranch::Nu8 => vault_test_host::fixture::synthetic_nu8_target_height,
        SupportedConsensusBranch::Nu6_3 => unreachable!("Gift Card groups pay Ironwood"),
    }(network)
    .unwrap();
    // Each note covers its share of the cards and a generous fee.
    let note_zat = (cards as u64 * GIFT_CARD_ZAT + 2_000_000).div_ceil(notes as u64) + 100_000;
    build_gift_card_group(network, target, funding, notes, note_zat, cards, CHANGE).unwrap()
}

fn request(account: AccountCommitment, pczt: Vec<u8>) -> SigningRoundRequest {
    final_one_child_round(
        SigningRequest::new(
            RequestId::new([0x9a; 32]),
            crate::selected_network(),
            account,
            pczt,
        )
        .unwrap(),
    )
}

fn product_begin() -> RoundScanHandle {
    let result = crate::vault_custody_round_scan_begin();
    assert_eq!(result.status, VaultNativeStatus::Ok);
    RoundScanHandle(result.scan)
}

/// Feeds the request as the Wallet sends it: 300-byte Mobile or 600-byte
/// Desktop fragments.
fn feed(scan: &RoundScanHandle, request: &SigningRoundRequest, piece: usize) {
    let mut encoder = UrFragmentEncoder::for_signing_round_request(request, piece).unwrap();
    let count = encoder.fragment_count();
    assert!(count <= vault_protocol::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize);
    for index in 0..count {
        let result = scan_frame(scan, &encoder.next_fragment().unwrap()).unwrap();
        assert_eq!(
            matches!(result.status, RoundScanFrameStatus::RequestReady { .. }),
            index + 1 == count
        );
    }
}

/// Every output object in the round review JSON, at any depth.
fn outputs(value: &serde_json::Value, found: &mut Vec<serde_json::Value>) {
    match value {
        serde_json::Value::Object(map) => {
            for (key, value) in map {
                if key == "outputs" {
                    found.extend(value.as_array().unwrap().iter().cloned());
                } else {
                    outputs(value, found);
                }
            }
        }
        serde_json::Value::Array(values) => values.iter().for_each(|v| outputs(v, found)),
        _ => {}
    }
}

fn sign_group(branch: SupportedConsensusBranch, funding: GiftCardFunding) {
    let selection = install_base_selection();
    let group = group(branch, funding, 1, CARDS);
    assert_eq!(group.ironwood_actions, CARDS + CHANGE);
    assert!(group.ironwood_actions <= signing_limits::MAX_ACTIONS_PER_POOL);
    assert!(group.signer_pczt.len() > 64 * 1024, "the former child cap");
    let request = request(selection.account_commitment, group.signer_pczt.clone());

    // One-note groups of 100 cards still fit the 256 Mobile frames.
    let started = std::time::Instant::now();
    let scan = product_begin();
    feed(&scan, &request, 300);
    let hidden = camera_stopped(&scan).unwrap().hidden;
    let RoundHiddenOutcome::Reviewed(begun) = acknowledge_hidden(&hidden).unwrap() else {
        panic!("a fresh request is reviewed")
    };
    let terminal = begun.terminal_cancel();
    let intake = started.elapsed();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    let json = &snapshot.data.as_ref().unwrap().review_json;
    let review_json_bytes = json.len();
    assert!(json.len() <= crate::MAX_OUTPUT_BYTES);
    let value: serde_json::Value = serde_json::from_slice(json).unwrap();
    let mut reviewed = Vec::new();
    outputs(&value, &mut reviewed);
    // Every card is reviewed as its own external payment of its own amount.
    for address in &group.card_addresses {
        let output = reviewed
            .iter()
            .find(|output| output["address"] == address.as_str())
            .unwrap_or_else(|| panic!("card {address} is not reviewed"));
        assert_eq!(output["role"], "external_payment");
        assert_eq!(output["amount_zat"], GIFT_CARD_ZAT);
    }
    assert_eq!(
        reviewed
            .iter()
            .filter(|output| output["role"] == "external_payment")
            .count(),
        CARDS
    );
    assert_eq!(reviewed.len(), CARDS + CHANGE);
    drop(snapshot);

    let started = std::time::Instant::now();
    let finished = finish(
        approve(begun.review(), binding).unwrap().lease,
        &selection.payload,
    )
    .unwrap();
    // Host timing only; it does not stand for a phone.
    println!(
        "{branch:?} {funding:?}: intake+review {intake:?}, approve+sign {:?}, round review JSON {review_json_bytes} bytes",
        started.elapsed()
    );
    assert_ne!(finished.response.handle.bytes, [0; HANDLE_BYTES]);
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
    let verified = vault_core::signing_round_verification::prepare_request(
        identity.signing_account(),
        SpendPolicy::provisional_exact(crate::selected_network(), branch),
        request,
        vault_core::signing_round_verification::SigningRoundLimits::for_signing_request().unwrap(),
    )
    .unwrap()
    .verify_response(&response)
    .unwrap();
    let pools: Vec<_> = verified.response().children()[0]
        .signatures()
        .iter()
        .map(|signature| signature.pool)
        .collect();
    assert_eq!(
        pools,
        [match funding {
            GiftCardFunding::Orchard => vault_protocol::PoolId::Orchard,
            GiftCardFunding::Ironwood => vault_protocol::PoolId::Ironwood,
        }]
    );
    terminal_cancel(terminal).unwrap();
}

#[test]
fn a_100_card_group_from_one_orchard_note_signs_in_one_request() {
    let _guard = crate::lock_process_owner_for_test();
    sign_group(SupportedConsensusBranch::Nu7, GiftCardFunding::Orchard);
}

#[test]
fn a_100_card_group_from_one_ironwood_note_signs_in_one_request() {
    let _guard = crate::lock_process_owner_for_test();
    sign_group(SupportedConsensusBranch::Nu7, GiftCardFunding::Ironwood);
    sign_group(SupportedConsensusBranch::Nu8, GiftCardFunding::Ironwood);
}

fn refused(group: GiftCardGroup, cause: vault_core::spend::SpendError) {
    let selection = install_base_selection();
    let request = request(selection.account_commitment, group.signer_pczt);
    let identity = selection.material.process_viewing_identity().unwrap();
    let core = identity.signing_account().validate_member(
        SpendPolicy::provisional_exact(crate::selected_network(), SupportedConsensusBranch::Nu7),
        request.children()[0].request(),
        vault_core::spend::SpendScope::Single,
    );
    assert!(
        matches!(&core, Err(error) if *error == cause),
        "{:?}",
        core.err()
    );
    let scan = product_begin();
    feed(&scan, &request, 600);
    let hidden = camera_stopped(&scan).unwrap().hidden;
    assert!(matches!(
        acknowledge_hidden(&hidden),
        Err(VaultNativeStatus::ResourceLimit)
    ));
}

#[test]
fn a_group_over_the_per_pool_action_limit_is_refused_before_review() {
    let _guard = crate::lock_process_owner_for_test();
    // 125 cards and four change outputs: one Ironwood action over the limit.
    let cards = signing_limits::MAX_ACTIONS_PER_POOL - CHANGE + 1;
    let group = group(
        SupportedConsensusBranch::Nu7,
        GiftCardFunding::Ironwood,
        1,
        cards,
    );
    assert_eq!(
        group.ironwood_actions,
        signing_limits::MAX_ACTIONS_PER_POOL + 1
    );
    assert!(group.signer_pczt.len() <= vault_protocol::MAX_PCZT_BYTES);
    // The pre-parse allocation ceiling equals the per-pool limit, so the
    // parser refuses the extra action before any is allocated.
    refused(group, vault_core::spend::SpendError::ResourceCollections);
}

#[test]
fn a_group_needing_more_signatures_than_a_transaction_allows_is_refused() {
    let _guard = crate::lock_process_owner_for_test();
    let notes = vault_protocol::MAX_ACTION_SIGNATURES + 1;
    let group = group(
        SupportedConsensusBranch::Nu7,
        GiftCardFunding::Ironwood,
        notes,
        CARDS,
    );
    assert!(group.signer_pczt.len() <= vault_protocol::MAX_PCZT_BYTES);
    refused(group, vault_core::spend::SpendError::ResourceSignatures);
}

#[test]
fn a_group_over_the_request_bytes_cannot_form_a_request() {
    // 64 Orchard notes beside 104 Ironwood actions exceed the PCZT budget.
    let group = build_gift_card_group(
        vault_protocol::NetworkId::Testnet,
        vault_test_host::fixture::synthetic_nu7_target_height(vault_protocol::NetworkId::Testnet)
            .unwrap(),
        GiftCardFunding::Orchard,
        vault_protocol::MAX_ACTION_SIGNATURES,
        200_000,
        CARDS,
        CHANGE,
    )
    .unwrap();
    let size = group.signer_pczt.len();
    assert!(size > vault_protocol::MAX_SIGNING_TOTAL_PCZT_BYTES);
    assert!(matches!(
        SigningRequest::new(
            RequestId::new([0x9b; 32]),
            vault_protocol::NetworkId::Testnet,
            AccountCommitment::new([0; 32]),
            group.signer_pczt,
        ),
        Err(vault_protocol::Error::PcztTooLarge(bytes)) if bytes == size
    ));
}
