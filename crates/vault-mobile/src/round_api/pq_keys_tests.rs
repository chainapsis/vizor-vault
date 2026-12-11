//! A request for post-quantum public keys through the entry points that native
//! code calls.

use super::fixture_tests::{InstalledSelection, install_base_selection, public_bip39_vault};
use super::pq_tests::{
    self, HIDDEN, Refusal, Reviewed, acknowledge, assert_frame_shows, assert_retired, completes,
    enable, finish_with, frame, open_hidden_vault, responded, scan_frames, testnet_account, wallet,
};
use super::tests::install_one_time_testnet_selection as install_testnet;
use super::*;
use crate::{
    VaultRoundResponseHandle,
    pq_transparent_api::{PqKeysPrepared, PqPrepared},
    pq_transparent_policy::POLICY,
};
use serde_json::{Value, json};
use vault_protocol::{
    ReassemblyLifetime, RequestId, ReviewHash, UrFragmentEncoder,
    pq_keys::{PQ_KEY_INDEX_END, PqKeysRequest, PqKeysResponse},
    pq_transparent::{PqTransparentReassembler, PqTransparentReceiveStatus},
};
use vault_store::{
    native_vault::pq_transparent::{PqError, VaultPqError},
    passphrase::NativePassphrase,
};
use vault_test_host::pq_wallet::PqWallet;

fn request_for(network: NetworkId, account: AccountCommitment) -> PqKeysRequest {
    PqKeysRequest::new(RequestId::new([0x61; 32]), network, account, 3, 10).unwrap()
}

fn request() -> PqKeysRequest {
    request_for(NetworkId::Testnet, testnet_account(None))
}

/// The request as the wallet shows it, which is one QR code.
fn fragments(request: &PqKeysRequest) -> Vec<String> {
    let mut encoder = UrFragmentEncoder::for_pq_keys_request(request, 400).unwrap();
    assert_eq!(encoder.fragment_count(), 1);
    vec![encoder.next_fragment().unwrap()]
}

fn review(request: &PqKeysRequest) -> Result<Reviewed, Refusal> {
    acknowledge(scan_frames(&fragments(request))?)
}

fn cancel(reviewed: &Reviewed) {
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_retired();
}

fn conceal(reviewed: &Reviewed) {
    assert_eq!(
        crate::vault_round_conceal_request(reviewed.request_retire),
        VaultNativeStatus::Ok
    );
    assert_retired();
}

/// Reads every displayed frame, which must show the response's own fragments,
/// and reassembles the response as the wallet does.
fn displayed(handle: VaultRoundResponseHandle) -> (Value, PqKeysResponse) {
    let (metadata, canonical) = responded(handle);
    let response = PqKeysResponse::decode(&canonical).unwrap();
    let (mut slot, mut previous) = (0, 0);
    for size in [600, 200, 100] {
        let mut encoder = UrFragmentEncoder::for_pq_keys_response(&response, size).unwrap();
        let count = encoder.fragment_count();
        if count <= previous {
            continue;
        }
        previous = count;
        let mut reassembler = PqTransparentReassembler::key_responses(ReassemblyLifetime::Untimed);
        let mut reassembled = None;
        for _ in 0..count {
            let fragment = encoder.next_fragment().unwrap();
            assert!(fragment.starts_with("ur:vv-pq-keys-response/"));
            assert_frame_shows(handle, (slot, count), &fragment);
            if let PqTransparentReceiveStatus::Complete(value) =
                reassembler.receive(&fragment, Duration::ZERO).unwrap()
            {
                reassembled = Some(value);
            }
            slot += 1;
        }
        assert_eq!(reassembled.as_ref(), Some(&response));
    }
    // The primary playback continues with its repair tail.
    let encoder = UrFragmentEncoder::for_pq_keys_response(&response, 600).unwrap();
    let slot = super::pq_tests::assert_repair_tail_shows(handle, slot, &encoder);
    assert_ne!(
        crate::vault_round_response_frame(handle, slot).status,
        VaultNativeStatus::Ok
    );
    (metadata, response)
}

fn export(request: &PqKeysRequest, selection: &InstalledSelection) -> (Reviewed, PqKeysResponse) {
    let reviewed = review(request).unwrap();
    let lease = reviewed.approve().unwrap();
    let (_, response) = displayed(finish_with(lease, selection).unwrap());
    (reviewed, response)
}

#[test]
fn a_scanned_request_is_reviewed_and_answered_with_upstream_keys() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let request = request();
    let reviewed = review(&request).unwrap();
    assert_eq!(reviewed.outcome, 1);
    let (shown, binding) = reviewed.shown().unwrap();
    // The whole review: nothing in it is a payment or an amount.
    let digest = hex::encode(request.request_digest().as_bytes());
    assert_eq!(
        shown,
        json!({
            "schema_version": 2,
            "profile": "signing_round_v1",
            "purpose": "pq_keys",
            "operation_id": hex::encode([0x61; 32]),
            "manifest_digest": digest,
            "round_index": 0,
            "roundCount": 1,
            "first_ordinal": 0,
            "end_ordinal": 1,
            "expected_prefix_digest": null,
            "projected_prefix_digest": digest,
            "final_round": true,
            "review_binding": hex::encode(binding),
            "projected_response_geometry": {
                "canonical_bytes": 571,
                "fragment_count": 1,
                "max_qr_side": null,
                "qr_payload_bytes": null,
            },
            "content": {
                "members": [{
                    "global_ordinal": 0,
                    "review": {
                        "network": "testnet",
                        "account_commitment":
                            hex::encode(testnet_account(None).as_bytes()),
                        "key_count": 10,
                    },
                }],
            },
        })
    );

    let handle = finish_with(reviewed.approve().unwrap(), &selection).unwrap();
    let (metadata, response) = displayed(handle);
    assert_eq!(metadata["kind"], "signingRoundResponse");
    assert_eq!(metadata["operationId"], shown["operation_id"]);
    assert_eq!(metadata["aggregateReviewHash"], shown["review_binding"]);
    assert_eq!(metadata["acceptedPrefixDigest"], digest);
    assert_eq!(metadata["canonicalBytes"], 571);
    assert_eq!(metadata["frameCount"], 1);
    response.verify_binding(&request).unwrap();
    assert_eq!(response.public_keys(), wallet().public_keys(3, 10).unwrap());
    assert_eq!(
        *response.seed_fingerprint().as_bytes(),
        wallet().origin(0).unwrap().seed_fingerprint
    );
    cancel(&reviewed);
}

#[test]
fn every_projected_response_size_is_exact() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    // Each width of the start index, and a response of one frame.
    for (id, (start, count)) in (1..).zip([
        (0, 10),
        (24, 1),
        (256, 1),
        (65_536, 1),
        (PQ_KEY_INDEX_END - 1, 1),
    ]) {
        let request = PqKeysRequest::new(
            RequestId::new([id; 32]),
            NetworkId::Testnet,
            testnet_account(None),
            start,
            count,
        )
        .unwrap();
        let (reviewed, response) = export(&request, &selection);
        response.verify_binding(&request).unwrap();
        cancel(&reviewed);
    }
}

#[test]
fn a_request_of_several_frames_is_collected_from_either_scan() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    enable(true);
    let mut encoder = UrFragmentEncoder::for_pq_keys_request(&request(), 40).unwrap();
    let frames: Vec<_> = (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect();
    assert!(frames.len() > 1);
    cancel(&acknowledge(scan_frames(&frames).unwrap()).unwrap());
    for frames in [frames, fragments(&request())] {
        let begun = crate::vault_custody_round_scan_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        for fragment in &frames {
            frame(begun.scan, fragment).unwrap();
        }
        cancel(&acknowledge(begun.scan).unwrap());
    }
}

#[test]
fn a_coin_paid_to_an_exported_key_is_spent_by_a_payment() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let (reviewed, keys) = export(&request(), &selection);
    cancel(&reviewed);
    let wallet = wallet();
    let mut spend = wallet.payment().unwrap();
    spend.inputs[0] = wallet.input(keys.start_index() + 9).unwrap();
    spend.inputs[0].exported_key = Some(keys.public_keys()[9]);
    let unsigned = wallet.build(&spend).unwrap();
    let payment = pq_tests::request(0x51, &unsigned);
    let (_, response) = pq_tests::sign(&payment, &selection).unwrap();
    let (_, response) = pq_tests::displayed(response);
    completes(&unsigned, &response, &wallet);
}

#[test]
fn the_setting_off_refuses_every_step() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let request = request();
    let disabled = VaultNativeStatus::PqTransparentSigningDisabled;
    assert_eq!(review(&request).err(), Some(disabled));
    assert_retired();
    let begun = crate::vault_custody_round_scan_begin();
    assert_eq!(frame(begun.scan, &fragments(&request)[0]), Err(disabled));
    assert_retired();
    // Scanned before the setting changed.
    enable(true);
    let scanned = scan_frames(&fragments(&request)).unwrap();
    POLICY.reset_for_test();
    assert_eq!(acknowledge(scanned).err(), Some(disabled));
    assert_retired();
    // Reviewed.
    enable(true);
    let reviewed = review(&request).unwrap();
    let (_, binding) = reviewed.shown().unwrap();
    POLICY.reset_for_test();
    assert_eq!(reviewed.approve_observed(&binding).err(), Some(disabled));
    conceal(&reviewed);
    // Approved.
    enable(true);
    let reviewed = review(&request).unwrap();
    let lease = reviewed.approve().unwrap();
    POLICY.reset_for_test();
    assert!(matches!(finish_with(lease, &selection), Err(status) if status == disabled));
    conceal(&reviewed);
}

#[test]
fn mainnet_is_refused_at_every_step() {
    let _guard = crate::lock_process_owner_for_test();
    let testnet = request();
    let mainnet = request_for(NetworkId::Mainnet, testnet_account(None));
    // Mainnet selected, where every process starts.
    let selection = install_base_selection();
    enable(true);
    for request in [&testnet, &mainnet] {
        assert_eq!(
            review(request).err(),
            Some(VaultNativeStatus::NetworkMismatch)
        );
        assert_retired();
    }
    // The review refuses a Mainnet identity, and the seed owner Mainnet material.
    let identity = selection.material.process_viewing_identity().unwrap();
    assert_eq!(
        identity.review_pq_keys(&testnet).unwrap_err(),
        PqError::WrongNetwork
    );
    assert_eq!(
        selection
            .material
            .export_pq_keys(None, &identity, &testnet, ReviewHash::new([0; 32]))
            .unwrap_err(),
        VaultPqError::Request(PqError::WrongNetwork)
    );
}

#[test]
fn another_network_account_or_seed_is_refused() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let base = request();
    let hidden = request_for(NetworkId::Testnet, testnet_account(Some(HIDDEN)));
    let mainnet = request_for(NetworkId::Mainnet, testnet_account(None));
    assert_eq!(
        review(&mainnet).err(),
        Some(VaultNativeStatus::NetworkMismatch)
    );
    assert_retired();
    let mismatch = Some(VaultNativeStatus::BindingMismatch);
    assert_eq!(review(&hidden).err(), mismatch);
    assert_retired();

    // The identity that the seed gives is not the one that approved.
    let material = public_bip39_vault(NetworkId::Testnet);
    let identity = material.process_viewing_identity().unwrap();
    let approved = identity.review_pq_keys(&base).unwrap();
    let passphrase =
        NativePassphrase::from_utf8(Zeroizing::new(HIDDEN.as_bytes().to_vec())).unwrap();
    assert_eq!(
        material
            .export_pq_keys(Some(&passphrase), &identity, &base, approved)
            .unwrap_err(),
        VaultPqError::IdentityMismatch
    );

    // A hidden vault exports its own keys, and only its own.
    open_hidden_vault(&selection);
    assert_eq!(review(&base).err(), mismatch);
    let (_, response) = export(&hidden, &selection);
    let hidden_wallet = PqWallet::public(HIDDEN).unwrap();
    assert_eq!(
        response.public_keys(),
        hidden_wallet.public_keys(3, 10).unwrap()
    );
}

#[test]
fn a_bad_range_is_refused_as_unreadable() {
    // `ResourceLimit` would advise sending a smaller amount.
    for (start, count) in [(0, 0), (0, 11), (PQ_KEY_INDEX_END, 1), (u32::MAX, 1)] {
        let error = PqKeysRequest::new(
            RequestId::new([0x61; 32]),
            NetworkId::Testnet,
            AccountCommitment::new([0; 32]),
            start,
            count,
        )
        .unwrap_err();
        assert_eq!(
            intake::map_receive("ur:vv-pq-keys-request/aa", error),
            VaultNativeStatus::InvalidInput
        );
    }
}

#[test]
fn an_approval_of_one_kind_never_approves_the_other() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    enable(true);
    let payment = pq_tests::request(0x51, &pq_tests::unsigned());
    let keys = request();
    let reviewed = review(&keys).unwrap();
    let (_, keys_binding) = reviewed.shown().unwrap();
    cancel(&reviewed);
    let reviewed = pq_tests::review(&payment).unwrap();
    let (_, payment_binding) = reviewed.shown().unwrap();
    let mismatch = Some(VaultNativeStatus::BindingMismatch);
    let handle = RoundReviewHandle(reviewed.review.bytes);
    assert_eq!(reviewed.approve_observed(&keys_binding).err(), mismatch);
    // Nor does the right hash under the wrong kind.
    assert_eq!(
        approve(
            handle,
            RoundReviewBinding::PqKeys(ReviewHash::new(payment_binding))
        )
        .err(),
        mismatch
    );
    reviewed.approve_observed(&payment_binding).unwrap();
    conceal(&reviewed);

    let reviewed = review(&keys).unwrap();
    let handle = RoundReviewHandle(reviewed.review.bytes);
    assert_eq!(reviewed.approve_observed(&payment_binding).err(), mismatch);
    assert_eq!(
        approve(
            handle,
            RoundReviewBinding::Pq(ReviewHash::new(keys_binding))
        )
        .err(),
        mismatch
    );
    reviewed.approve_observed(&keys_binding).unwrap();
    conceal(&reviewed);
}

/// The owner compares the binding first, so only a direct call reaches this check.
#[test]
fn a_prepared_request_approves_only_its_own_kind_and_hash() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    enable(true);
    let identity = public_bip39_vault(NetworkId::Testnet)
        .process_viewing_identity()
        .unwrap();
    let mismatch = Some(VaultNativeStatus::BindingMismatch);
    let keys = || PqKeysPrepared::new(&identity, request()).unwrap().0;
    let hash = keys().review();
    for observed in [
        RoundReviewBinding::Pq(hash),
        RoundReviewBinding::PqKeys(ReviewHash::new([0; 32])),
    ] {
        let prepared = RoundPrepared::PqKeys(keys());
        assert_eq!(prepared.approve(observed).err(), mismatch);
    }
    let prepared = RoundPrepared::PqKeys(keys());
    assert!(prepared.approve(RoundReviewBinding::PqKeys(hash)).is_ok());

    let unsigned = pq_tests::unsigned();
    let payment = PqPrepared::new(&identity, pq_tests::request(0x51, &unsigned));
    let payment = payment.unwrap().0;
    let observed = RoundReviewBinding::PqKeys(payment.review().hash());
    let prepared = RoundPrepared::Pq(Box::new(payment));
    assert_eq!(prepared.approve(observed).err(), mismatch);
}

#[test]
fn one_scan_collects_one_kind_of_request() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    enable(true);
    let mut encoder = UrFragmentEncoder::for_pq_keys_request(&request(), 40).unwrap();
    let begun = crate::vault_custody_round_scan_begin();
    frame(begun.scan, &encoder.next_fragment().unwrap()).unwrap();
    let payment = encoder
        .next_fragment()
        .unwrap()
        .replace("vv-pq-keys-request", "vv-pq-request");
    assert!(frame(begun.scan, &payment).is_err());
    assert_retired();
}
