//! A payment to more recipients than one transaction carries splits into
//! transactions that each stay within the per-transaction limits. Vault
//! reviews and signs them as one request with one approval, through the
//! product ABI. A Vizor Wallet Gift Card group is one such payment. The
//! request is bounded by its bytes; the member limit is only a ceiling.

use super::fixture_tests::install_base_selection;
use super::request_kind_budget_tests::{feed, target};
use super::*;
use vizor_vault_core::{
    SupportedConsensusBranch,
    spend::{CompactSignerView, SpendShape, VarintBytes},
};
use vizor_vault_protocol::{
    QrFrameEncoder, RequestId, SigningRequest, logical_manifest::LogicalOperationId,
    signing_limits, signing_round::SigningRoundRequestChild,
};
use vizor_vault_test_host::payment_fixture::{
    BuiltPayment, PAID_ZAT, Payment, build_payment, without_account_fvks,
};

const CHANGE: usize = 4;

/// The pool of the one note that funds a transaction.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Funding {
    Orchard,
    Ironwood,
}

/// One transaction per entry, each funded by its own note, paying the next
/// recipients of the payment.
fn split(
    branch: SupportedConsensusBranch,
    parts: &[(Funding, usize)],
) -> Vec<(Funding, BuiltPayment)> {
    let mut first_recipient = 0;
    parts
        .iter()
        .enumerate()
        .map(|(index, &(funding, recipients))| {
            let shape = Payment {
                orchard_notes: usize::from(funding == Funding::Orchard),
                ironwood_notes: usize::from(funding == Funding::Ironwood),
                recipients,
                change: CHANGE,
                first_recipient,
                first_input: index,
                ..Payment::default()
            }
            .funded();
            first_recipient += recipients;
            let built = build_payment(crate::selected_network(), target(branch), shape).unwrap();
            (funding, built)
        })
        .collect()
}

fn request(
    account: AccountCommitment,
    groups: &[(Funding, BuiltPayment)],
) -> Result<SigningRoundRequest, vizor_vault_protocol::Error> {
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
        .collect::<Result<_, vizor_vault_protocol::Error>>()?;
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

fn sign_split(branch: SupportedConsensusBranch, parts: &[(Funding, usize)]) {
    let selection = install_base_selection();
    let mut groups = split(branch, parts);
    for (_, group) in &mut groups {
        group.signer_pczt = without_account_fvks(&group.signer_pczt);
    }
    let request = request(selection.account_commitment, &groups).unwrap();
    let signed = sign_reviewed(&selection, branch, request, |value| {
        assert_eq!(value["member_count"], groups.len());
        let mut reviewed = Vec::new();
        outputs(value, &mut reviewed);
        // Every recipient is reviewed as its own external payment of its own
        // amount.
        let recipients: usize = parts.iter().map(|(_, recipients)| recipients).sum();
        for (_, group) in &groups {
            for address in &group.recipient_addresses {
                let output = reviewed
                    .iter()
                    .find(|output| output["address"] == address.as_str())
                    .unwrap_or_else(|| panic!("recipient {address} is not reviewed"));
                assert_eq!(output["role"], "external_payment");
                assert_eq!(output["amount_zat"], PAID_ZAT);
            }
        }
        let paid = reviewed
            .iter()
            .filter(|output| output["role"] == "external_payment")
            .count();
        assert_eq!(paid, recipients);
        assert_eq!(reviewed.len(), recipients + CHANGE * groups.len());
    });
    let expected: Vec<_> = groups
        .iter()
        .map(|(funding, _)| {
            vec![match funding {
                Funding::Orchard => vizor_vault_protocol::PoolId::Orchard,
                Funding::Ironwood => vizor_vault_protocol::PoolId::Ironwood,
            }]
        })
        .collect();
    assert_eq!(signed, expected);
}

/// Scans, reviews, approves and signs `request` through the product ABI, and
/// verifies the response. Returns the pool of each member's signatures.
fn sign_reviewed(
    selection: &fixture_tests::InstalledSelection,
    branch: SupportedConsensusBranch,
    request: SigningRoundRequest,
    check: impl FnOnce(&serde_json::Value),
) -> Vec<Vec<vizor_vault_protocol::PoolId>> {
    let members = request.children().len();
    let envelope = request.encode_sensitive().unwrap().len();
    let frames = [420, 882].map(|piece| {
        QrFrameEncoder::for_signing_round_request(&request, piece)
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
    check(&value);
    drop(snapshot);

    // One approval signs every transaction of the request.
    let started = std::time::Instant::now();
    let finished = finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        &selection.payload,
        NOW_MS,
    )
    .unwrap();
    assert_ne!(finished.response.handle.bytes, [0; HANDLE_BYTES]);
    // Host timing only; it does not stand for a phone.
    println!(
        "{branch:?} {} transactions: request {envelope} bytes, frames 420/882 {frames:?}, \
         intake+review {intake:?}, approve+sign {:?}, round review JSON {review_json_bytes} bytes",
        members,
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
    let verified = vizor_vault_core::signing_round_verification::prepare_request(
        identity.signing_account(),
        SpendPolicy::provisional_exact(crate::selected_network(), branch),
        request,
        vizor_vault_core::signing_round_verification::SigningRoundLimits::for_signing_request()
            .unwrap(),
    )
    .unwrap()
    .verify_response(&response)
    .unwrap();
    let children = verified.response().children();
    assert_eq!(children.len(), members);
    terminal_cancel(terminal).unwrap();
    children
        .iter()
        .map(|child| child.signatures().iter().map(|s| s.pool).collect())
        .collect()
}

/// The most Orchard notes one send holds without spend key paths. The producer
/// plans it and Vault signs every note.
#[test]
fn a_send_of_61_orchard_notes_plans_and_signs() {
    const NOTES: usize = 61;
    let _guard = crate::lock_process_owner_for_test();
    let branch = SupportedConsensusBranch::Nu7;
    let payment = Payment {
        orchard_notes: NOTES,
        recipients: 1,
        change: 1,
        ..Payment::default()
    }
    .funded();
    let mut built = build_payment(crate::selected_network(), target(branch), payment).unwrap();
    built.signer_pczt = without_account_fvks(&built.signer_pczt);
    // Two padded Ironwood actions carry the payment and its change.
    let shape = SpendShape {
        orchard_actions: NOTES,
        ironwood_actions: 2,
        required_signatures: NOTES,
        ..SpendShape::default()
    };
    let change = payment.input_zat * NOTES as u64 - PAID_ZAT - built.fee_zat;
    let view = CompactSignerView {
        actions: NOTES + 2,
        recoverable_outputs: 2,
        signed_spends: NOTES,
        spend_key_paths_cleared: true,
        user_address_bytes: built.recipient_addresses[0].len(),
        amounts: VarintBytes::of(
            std::iter::repeat_n(payment.input_zat, NOTES)
                .chain([PAID_ZAT, change])
                // Two dummy spends and an empty output beside every note.
                .chain(std::iter::repeat_n(0, 2 + NOTES)),
        ),
        ..CompactSignerView::default()
    };
    let policy = SpendPolicy::provisional_exact(crate::selected_network(), branch);
    assert!(CompactSignerView::fit_one_request(
        &policy,
        &[(shape, view)]
    ));
    assert!(built.signer_pczt.len() <= view.upper_bound_bytes().unwrap());
    let selection = install_base_selection();
    let groups = [(Funding::Orchard, built)];
    let request = request(selection.account_commitment, &groups).unwrap();
    let signed = sign_reviewed(&selection, branch, request, |_| ());
    assert_eq!(signed, [vec![vizor_vault_protocol::PoolId::Orchard; NOTES]]);
}

/// 100 recipients, the size of a large Gift Card group.
#[test]
fn a_100_recipient_payment_in_two_transactions_signs_with_one_approval() {
    let _guard = crate::lock_process_owner_for_test();
    use Funding::{Ironwood, Orchard};
    sign_split(
        SupportedConsensusBranch::Nu7,
        &[(Orchard, 50), (Ironwood, 50)],
    );
    sign_split(
        SupportedConsensusBranch::Nu8,
        &[(Ironwood, 50), (Ironwood, 50)],
    );
}

#[test]
fn a_100_recipient_payment_in_four_transactions_signs_with_one_approval() {
    let _guard = crate::lock_process_owner_for_test();
    use Funding::{Ironwood, Orchard};
    sign_split(
        SupportedConsensusBranch::Nu7,
        &[(Orchard, 25), (Ironwood, 25), (Orchard, 25), (Ironwood, 25)],
    );
}

fn refusal(groups: &[(Funding, BuiltPayment)]) -> VaultNativeStatus {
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
    // 61 recipients and four change outputs: one Ironwood action over the
    // limit.
    let recipients = signing_limits::MAX_ACTIONS_PER_POOL - CHANGE + 1;
    let groups = split(
        SupportedConsensusBranch::Nu7,
        &[(Funding::Ironwood, recipients)],
    );
    assert_eq!(
        groups[0].1.ironwood_actions,
        signing_limits::MAX_ACTIONS_PER_POOL + 1
    );
    assert_eq!(refusal(&groups), VaultNativeStatus::ResourceLimit);
}

/// What the Wallet knows before building a transaction of `recipients`
/// recipients.
fn planned(recipients: usize, address_bytes: usize) -> CompactSignerView {
    CompactSignerView {
        actions: recipients + CHANGE,
        recoverable_outputs: recipients + CHANGE,
        signed_spends: 1,
        user_address_bytes: recipients * address_bytes,
        ..CompactSignerView::default()
    }
}

/// Packs the largest transactions one Ironwood note can fund until the
/// compact-view bound says the next recipient would not fit the request.
fn pack_by_bytes(address_bytes: usize) -> Vec<usize> {
    let largest = signing_limits::MAX_ACTIONS_PER_POOL - CHANGE;
    let policy =
        SpendPolicy::provisional_exact(crate::selected_network(), SupportedConsensusBranch::Nu7);
    let mut plan: Vec<usize> = Vec::new();
    loop {
        let mut next = plan.clone();
        match next.last_mut() {
            Some(recipients) if *recipients < largest => *recipients += 1,
            _ => next.push(1),
        }
        let children: Vec<_> = next
            .iter()
            .map(|&recipients| {
                let shape = SpendShape {
                    ironwood_actions: recipients + CHANGE,
                    required_signatures: 1,
                    ..SpendShape::default()
                };
                (shape, planned(recipients, address_bytes))
            })
            .collect();
        if !CompactSignerView::fit_one_request(&policy, &children) {
            return plan;
        }
        plan = next;
    }
}

fn packed_plan() -> Vec<usize> {
    let address_bytes = split(SupportedConsensusBranch::Nu7, &[(Funding::Ironwood, 1)])[0]
        .1
        .recipient_addresses[0]
        .len();
    pack_by_bytes(address_bytes)
}

#[test]
fn a_group_packed_by_bytes_signs_as_one_request() {
    let _guard = crate::lock_process_owner_for_test();
    let plan = packed_plan();
    let recipients: usize = plan.iter().sum();
    println!("packed by bytes: {recipients} recipients in transactions of {plan:?}");
    // Whole transactions of the largest size, then what is left of the bytes.
    assert!(plan.len() > 1);
    let parts: Vec<_> = plan
        .iter()
        .map(|&recipients| (Funding::Ironwood, recipients))
        .collect();
    sign_split(SupportedConsensusBranch::Nu7, &parts);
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
            .map(|&recipients| (Funding::Ironwood, recipients))
            .collect();
        let groups = split(SupportedConsensusBranch::Nu7, &parts);
        let total: usize = groups.iter().map(|(_, g)| g.signer_pczt.len()).sum();
        if total > vizor_vault_protocol::MAX_SIGNING_TOTAL_PCZT_BYTES {
            println!("just over: transactions of {plan:?}, {total} PCZT bytes");
            break groups;
        }
    };
    assert!(matches!(
        request(AccountCommitment::new([0; 32]), &groups),
        Err(vizor_vault_protocol::Error::ResourceLimit)
    ));
}
