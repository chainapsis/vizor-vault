//! A Vizor Wallet Gift Card group splits into transactions that each stay
//! within the per-transaction limits. Vault reviews and signs them as one
//! request with one approval, through the product ABI. The request is bounded
//! by its bytes; the member limit is only a ceiling.

use super::fixture_tests::install_base_selection;
use super::*;
use vault_core::{SupportedConsensusBranch, spend::CompactSignerView};
use vault_protocol::{
    RequestId, SigningRequest, UrFragmentEncoder, logical_manifest::LogicalOperationId,
    signing_limits, signing_round::SigningRoundRequestChild,
};
use vault_test_host::gift_card_fixture::{
    GIFT_CARD_ZAT, GiftCardFunding, GiftCardGroup, GiftCardTransaction, build_gift_card_transaction,
};

const CHANGE: usize = 4;

fn target(branch: SupportedConsensusBranch) -> u32 {
    let network = crate::selected_network();
    let height = match branch {
        SupportedConsensusBranch::Nu7 => vault_test_host::fixture::synthetic_nu7_target_height,
        SupportedConsensusBranch::Nu8 => vault_test_host::fixture::synthetic_nu8_target_height,
        SupportedConsensusBranch::Nu6_3 => unreachable!("Gift Card groups pay Ironwood"),
    };
    height(network).unwrap()
}

/// One transaction per entry, each funded by its own note, paying the next
/// cards of the group.
fn split(
    branch: SupportedConsensusBranch,
    parts: &[(GiftCardFunding, usize)],
) -> Vec<(GiftCardFunding, GiftCardGroup)> {
    let mut first_card = 0;
    parts
        .iter()
        .enumerate()
        .map(|(index, &(funding, cards))| {
            let transaction = GiftCardTransaction {
                funding,
                notes: 1,
                note_zat: cards as u64 * GIFT_CARD_ZAT + 2_000_000,
                cards,
                change: CHANGE,
                first_card,
                first_note: index,
                card_memo_bytes: 0,
            };
            first_card += cards;
            let group =
                build_gift_card_transaction(crate::selected_network(), target(branch), transaction)
                    .unwrap();
            (funding, group)
        })
        .collect()
}

fn request(
    account: AccountCommitment,
    groups: &[(GiftCardFunding, GiftCardGroup)],
) -> Result<SigningRoundRequest, vault_protocol::Error> {
    let children = groups
        .iter()
        .enumerate()
        .map(|(index, (_, group))| {
            let child = SigningRequest::new(
                RequestId::new([0x90 + index as u8; 32]),
                crate::selected_network(),
                account,
                group.signer_pczt.clone(),
            )?;
            Ok(SigningRoundRequestChild::new(index as u32, child))
        })
        .collect::<Result<_, vault_protocol::Error>>()?;
    SigningRoundRequest::new(
        LogicalOperationId::new([0x9f; 32]),
        crate::selected_network(),
        account,
        children,
    )
}

fn product_begin() -> RoundScanHandle {
    let result = crate::vault_custody_round_scan_begin();
    assert_eq!(result.status, VaultNativeStatus::Ok);
    RoundScanHandle(result.scan)
}

/// Feeds the request as the Wallet's Desktop and MobileWide profiles send it.
fn feed(scan: &RoundScanHandle, request: &SigningRoundRequest) {
    let mut encoder = UrFragmentEncoder::for_signing_round_request(request, 600).unwrap();
    let count = encoder.fragment_count();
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

fn sign_group(branch: SupportedConsensusBranch, parts: &[(GiftCardFunding, usize)]) {
    let selection = install_base_selection();
    let groups = split(branch, parts);
    let request = request(selection.account_commitment, &groups).unwrap();
    let envelope = request.encode_sensitive().unwrap().len();
    let frames = [300, 600].map(|piece| {
        UrFragmentEncoder::for_signing_round_request(&request, piece)
            .map(|encoder| encoder.fragment_count())
            .ok()
    });

    let started = std::time::Instant::now();
    let scan = product_begin();
    feed(&scan, &request);
    let hidden = camera_stopped(&scan).unwrap().hidden;
    let RoundHiddenOutcome::Reviewed(begun) = acknowledge_hidden(&hidden).unwrap() else {
        panic!("a fresh request is reviewed")
    };
    let intake = started.elapsed();
    let terminal = begun.terminal_cancel();
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    let json = &snapshot.data.as_ref().unwrap().review_json;
    let review_json_bytes = json.len();
    let value: serde_json::Value = serde_json::from_slice(json).unwrap();
    assert_eq!(value["member_count"], groups.len());
    let mut reviewed = Vec::new();
    outputs(&value, &mut reviewed);
    // Every card is reviewed as its own external payment of its own amount.
    let cards: usize = parts.iter().map(|(_, cards)| cards).sum();
    for (_, group) in &groups {
        for address in &group.card_addresses {
            let output = reviewed
                .iter()
                .find(|output| output["address"] == address.as_str())
                .unwrap_or_else(|| panic!("card {address} is not reviewed"));
            assert_eq!(output["role"], "external_payment");
            assert_eq!(output["amount_zat"], GIFT_CARD_ZAT);
        }
    }
    let paid = reviewed
        .iter()
        .filter(|output| output["role"] == "external_payment")
        .count();
    assert_eq!(paid, cards);
    assert_eq!(reviewed.len(), cards + CHANGE * groups.len());
    drop(snapshot);

    // One approval signs every transaction of the request.
    let started = std::time::Instant::now();
    let finished = finish(
        approve(begun.review(), binding).unwrap().lease,
        &selection.payload,
    )
    .unwrap();
    assert_ne!(finished.response.handle.bytes, [0; HANDLE_BYTES]);
    // Host timing only; it does not stand for a phone.
    println!(
        "{branch:?} {} transactions: request {envelope} bytes, frames 300/600 {frames:?}, \
         intake+review {intake:?}, approve+sign {:?}, round review JSON {review_json_bytes} bytes",
        groups.len(),
        started.elapsed()
    );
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
    let children = verified.response().children();
    assert_eq!(children.len(), groups.len());
    for (child, (funding, _)) in children.iter().zip(&groups) {
        let pools: Vec<_> = child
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
    }
    terminal_cancel(terminal).unwrap();
}

#[test]
fn a_100_card_group_in_two_transactions_signs_with_one_approval() {
    let _guard = crate::lock_process_owner_for_test();
    use GiftCardFunding::{Ironwood, Orchard};
    sign_group(
        SupportedConsensusBranch::Nu7,
        &[(Orchard, 50), (Ironwood, 50)],
    );
    sign_group(
        SupportedConsensusBranch::Nu8,
        &[(Ironwood, 50), (Ironwood, 50)],
    );
}

#[test]
fn a_100_card_group_in_four_transactions_signs_with_one_approval() {
    let _guard = crate::lock_process_owner_for_test();
    use GiftCardFunding::{Ironwood, Orchard};
    sign_group(
        SupportedConsensusBranch::Nu7,
        &[(Orchard, 25), (Ironwood, 25), (Orchard, 25), (Ironwood, 25)],
    );
}

fn refusal(groups: &[(GiftCardFunding, GiftCardGroup)]) -> VaultNativeStatus {
    let selection = install_base_selection();
    let request = request(selection.account_commitment, groups).unwrap();
    let scan = product_begin();
    feed(&scan, &request);
    let hidden = camera_stopped(&scan).unwrap().hidden;
    match acknowledge_hidden(&hidden) {
        Err(status) => status,
        Ok(_) => panic!("the request is refused before review"),
    }
}

#[test]
fn a_transaction_over_the_per_pool_action_limit_is_refused_before_review() {
    let _guard = crate::lock_process_owner_for_test();
    // 61 cards and four change outputs: one Ironwood action over the limit.
    let cards = signing_limits::MAX_ACTIONS_PER_POOL - CHANGE + 1;
    let groups = split(
        SupportedConsensusBranch::Nu7,
        &[(GiftCardFunding::Ironwood, cards)],
    );
    assert_eq!(
        groups[0].1.ironwood_actions,
        signing_limits::MAX_ACTIONS_PER_POOL + 1
    );
    assert_eq!(refusal(&groups), VaultNativeStatus::ResourceLimit);
}

/// What the Wallet knows before building a transaction of `cards` cards.
fn planned(cards: usize, address_bytes: usize) -> CompactSignerView {
    CompactSignerView {
        actions: cards + CHANGE,
        paying_outputs: cards + CHANGE,
        user_address_bytes: cards * address_bytes,
        memos: 0,
    }
}

/// Packs the largest transactions one Ironwood note can fund until the
/// compact-view bound says the next card would not fit the request.
fn pack_by_bytes(address_bytes: usize) -> Vec<usize> {
    let largest = signing_limits::MAX_ACTIONS_PER_POOL - CHANGE;
    let mut plan: Vec<usize> = Vec::new();
    loop {
        let mut next = plan.clone();
        match next.last_mut() {
            Some(cards) if *cards < largest => *cards += 1,
            _ => next.push(1),
        }
        let views: Vec<_> = next.iter().map(|&c| planned(c, address_bytes)).collect();
        if !CompactSignerView::fit_one_request(&views) {
            return plan;
        }
        plan = next;
    }
}

fn packed_plan() -> Vec<usize> {
    let address_bytes = split(
        SupportedConsensusBranch::Nu7,
        &[(GiftCardFunding::Ironwood, 1)],
    )[0]
    .1
    .card_addresses[0]
        .len();
    pack_by_bytes(address_bytes)
}

#[test]
fn a_group_packed_by_bytes_signs_as_one_request() {
    let _guard = crate::lock_process_owner_for_test();
    let plan = packed_plan();
    let cards: usize = plan.iter().sum();
    println!("packed by bytes: {cards} cards in transactions of {plan:?}");
    // Whole transactions of the largest size, then what is left of the bytes.
    assert!(plan.len() > 1);
    let parts: Vec<_> = plan
        .iter()
        .map(|&cards| (GiftCardFunding::Ironwood, cards))
        .collect();
    sign_group(SupportedConsensusBranch::Nu7, &parts);
}

#[test]
fn a_group_just_over_the_request_bytes_cannot_form_one_request() {
    // Grow the packed group's last transaction until its actual PCZT bytes
    // pass the request budget.
    let mut plan = packed_plan();
    let groups = loop {
        *plan.last_mut().unwrap() += 1;
        assert!(*plan.last().unwrap() <= signing_limits::MAX_ACTIONS_PER_POOL - CHANGE);
        let parts: Vec<_> = plan
            .iter()
            .map(|&cards| (GiftCardFunding::Ironwood, cards))
            .collect();
        let groups = split(SupportedConsensusBranch::Nu7, &parts);
        let total: usize = groups.iter().map(|(_, g)| g.signer_pczt.len()).sum();
        if total > vault_protocol::MAX_SIGNING_TOTAL_PCZT_BYTES {
            println!("just over: transactions of {plan:?}, {total} PCZT bytes");
            break groups;
        }
    };
    assert!(matches!(
        request(AccountCommitment::new([0; 32]), &groups),
        Err(vault_protocol::Error::ResourceLimit)
    ));
}

/// `first`, then transactions of `cards` cards and `change` change outputs,
/// each from its own note, added until one more would not form a request: the
/// envelope, the PCZT budget or the member limit stops it.
fn packed_to_the_cap(
    account: AccountCommitment,
    branch: SupportedConsensusBranch,
    first: Vec<SigningRequest>,
    (funding, cards, change, card_memo_bytes): (GiftCardFunding, usize, usize, usize),
) -> SigningRoundRequest {
    let network = crate::selected_network();
    let operation = LogicalOperationId::new([0x9e; 32]);
    let mut children: Vec<_> = first
        .into_iter()
        .enumerate()
        .map(|(index, request)| SigningRoundRequestChild::new(index as u32, request))
        .collect();
    for index in children.len()..=vault_protocol::MAX_SIGNING_ROUND_MEMBERS {
        let transaction = GiftCardTransaction {
            funding,
            notes: 1,
            note_zat: cards as u64 * GIFT_CARD_ZAT + 2_000_000,
            cards,
            change,
            first_card: index * cards,
            first_note: index,
            card_memo_bytes,
        };
        let group = build_gift_card_transaction(network, target(branch), transaction).unwrap();
        let child = SigningRequest::new(
            RequestId::new([index as u8 + 1; 32]),
            network,
            account,
            group.signer_pczt,
        )
        .unwrap();
        children.push(SigningRoundRequestChild::new(index as u32, child));
        if SigningRoundRequest::new(operation, network, account, children.clone()).is_err() {
            children.pop();
            return SigningRoundRequest::new(operation, network, account, children).unwrap();
        }
    }
    unreachable!("the member limit stops a request")
}

/// Scans `request` and requires its review within every limit.
fn expect_review(request: &SigningRoundRequest, name: &str) {
    let pczt: usize = request
        .children()
        .iter()
        .map(|child| child.request().pczt().len())
        .sum();
    let scan = product_begin();
    feed(&scan, request);
    let hidden = camera_stopped(&scan).unwrap().hidden;
    let outcome = acknowledge_hidden(&hidden);
    let Ok(RoundHiddenOutcome::Reviewed(begun)) = outcome else {
        panic!("{name}: {:?}", outcome.err())
    };
    let snapshot = review(begun.review()).unwrap();
    let json = snapshot.data.as_ref().unwrap().review_json.len();
    println!(
        "{name}: {} transactions, {pczt} PCZT bytes, round review JSON {json} of {}",
        request.children().len(),
        signing_limits::REVIEW_JSON_BYTES
    );
    assert!(json <= signing_limits::REVIEW_JSON_BYTES);
    drop(snapshot);
    terminal_cancel(begun.terminal_cancel()).unwrap();
}

#[test]
fn a_request_at_the_transport_cap_always_fits_every_review_limit() {
    let _guard = crate::lock_process_owner_for_test();
    use GiftCardFunding::{Ironwood, Orchard};
    // The most review per PCZT byte: the smallest transactions, which carry
    // the most fixed review, and the largest, with empty and full memos.
    for (funding, cards, change, memo) in [
        (Ironwood, 1, 1, 0),
        (Ironwood, 1, 2, 0),
        (Ironwood, 1, CHANGE, 0),
        (Orchard, 1, CHANGE, 0),
        (Ironwood, 1, CHANGE, 512),
        (Ironwood, 10, CHANGE, 512),
        (
            Ironwood,
            signing_limits::MAX_ACTIONS_PER_POOL - CHANGE,
            CHANGE,
            0,
        ),
    ] {
        let selection = install_base_selection();
        let request = packed_to_the_cap(
            selection.account_commitment,
            SupportedConsensusBranch::Nu7,
            Vec::new(),
            (funding, cards, change, memo),
        );
        expect_review(
            &request,
            &format!("{funding:?} {cards} cards + {change} change, memo {memo}"),
        );
    }
    // A Quantum-Safe coin payment beside the transactions that expand most.
    let selection = install_base_selection();
    let network = crate::selected_network();
    let wallet = vault_test_host::pq_wallet::PqWallet::public_on(network, "").unwrap();
    let coins = wallet.build(&wallet.payment().unwrap()).unwrap();
    let coin = SigningRequest::new(
        RequestId::new([0xfe; 32]),
        network,
        selection.account_commitment,
        coins.pczt,
    )
    .unwrap();
    let request = packed_to_the_cap(
        selection.account_commitment,
        SupportedConsensusBranch::Nu8,
        vec![coin],
        (Ironwood, 1, 2, 0),
    );
    expect_review(
        &request,
        "Quantum-Safe coins, then Ironwood 1 card + 2 change",
    );
}
