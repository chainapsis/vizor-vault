use super::fixture_tests::{
    RetainedRoundCase, final_one_child_round, install_base_selection,
    install_nfkd_hidden_selection, nfkd_hidden_request, retained_round_fixture,
};
use super::*;
use seal_protocol::{
    RequestId, SigningRequest, UrFragmentEncoder,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
    signing_round::SigningRoundRequestChild,
};

struct IndependentRounds {
    first: SigningRoundRequest,
    operation: LogicalOperationId,
    manifest: seal_protocol::logical_manifest::LogicalManifestDigest,
    second: SigningRequest,
}

fn limits() -> NativeSigningRoundLimits {
    NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
}

fn fragments(request: &SigningRoundRequest) -> Vec<String> {
    let mut encoder = UrFragmentEncoder::for_signing_round_request(request, 80).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect()
}

fn begin_base() -> (
    fixture_tests::InstalledSelection,
    SigningRoundRequest,
    RoundScanBegin,
) {
    let selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let begun = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    (selection, request, begun)
}

pub(crate) fn abi_begin_and_fragments() -> (RoundScanBegin, Vec<String>) {
    let (_selection, request, begun) = begin_base();
    (begun, fragments(&request))
}

pub(crate) fn abi_begin_fragments_and_record() -> (RoundScanBegin, Vec<String>, Vec<u8>) {
    let (selection, request, begun) = begin_base();
    (begun, fragments(&request), selection.payload.to_vec())
}

pub(crate) fn abi_begin_nonfinal_fragments_and_record() -> (RoundScanBegin, Vec<String>, Vec<u8>) {
    let selection = install_base_selection();
    let request = independent_rounds().first;
    let begun = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    (begun, fragments(&request), selection.payload.to_vec())
}

pub(crate) fn abi_expire_collecting(scan: RoundScanHandle) {
    let mut owner = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &mut owner.state else {
        panic!("round owner must be live")
    };
    let RoundSession::Intake(intake) = round.as_mut() else {
        panic!("intake owner must be live")
    };
    let RoundIntakePhase::Collecting(collecting) = &mut intake.phase else {
        panic!("intake must be collecting")
    };
    assert_eq!(collecting.context.scan, scan.0);
    collecting.context.deadline = Instant::now();
}

pub(crate) fn abi_arm_receive_pause() {
    arm_pause(&INTAKE_RECEIVE_PAUSE);
}

pub(crate) fn abi_wait_receive_pause() {
    wait_for_pause(&INTAKE_RECEIVE_PAUSE);
}

pub(crate) fn abi_release_receive_pause() {
    release_pause(&INTAKE_RECEIVE_PAUSE);
}

pub(crate) fn abi_arm_prepare_pause() {
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
}

pub(crate) fn abi_wait_prepare_pause() {
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
}

pub(crate) fn abi_release_prepare_pause() {
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
}

pub(crate) fn abi_arm_redisplay_pause() {
    arm_pause(&REDISPLAY_PAUSE);
}

pub(crate) fn abi_wait_redisplay_pause() {
    wait_for_pause(&REDISPLAY_PAUSE);
}

pub(crate) fn abi_release_redisplay_pause() {
    release_pause(&REDISPLAY_PAUSE);
}

pub(crate) fn abi_expire_responded() {
    let mut session = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &mut session.state else {
        panic!("round owner must be live")
    };
    let RoundSession::Responded(responded) = round.as_mut() else {
        panic!("round owner must be responded")
    };
    responded.value.deadline = Instant::now();
}

fn independent_rounds() -> IndependentRounds {
    let account = retained_round_fixture(RetainedRoundCase::Ordinary)
        .pairing
        .base_account
        .account_commitment;
    let requests = [0_usize, 1].map(|ordinal| {
        let fixture = seal_test_host::fixture::build_independent_batch_item_for_seed_and_network(
            &seal_test_host::fixture::SYNTHETIC_VAULT_SEED,
            ordinal,
            true,
            crate::SIGNER_NETWORK,
        )
        .unwrap();
        SigningRequest::new(
            RequestId::new([0xa0 + u8::try_from(ordinal).unwrap(); 32]),
            crate::SIGNER_NETWORK,
            account,
            fixture.signer_pczt,
        )
        .unwrap()
    });
    let [first, second] = requests;
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0xa0; 32]),
        crate::SIGNER_NETWORK,
        account,
        vec![
            LogicalManifestChild::new(0, first.request_id, first.request_digest),
            LogicalManifestChild::new(1, second.request_id, second.request_digest),
        ],
        vec![
            LogicalManifestRound::new(0, 0, 1),
            LogicalManifestRound::new(1, 1, 2),
        ],
        vec![],
    )
    .unwrap();
    let operation = manifest.operation_id();
    let manifest_digest = manifest.digest();
    let first =
        SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, first)])
            .unwrap();
    IndependentRounds {
        first,
        operation,
        manifest: manifest_digest,
        second,
    }
}

fn nfkd_hidden_rounds(selection: &fixture_tests::InstalledSelection) -> IndependentRounds {
    let first = nfkd_hidden_request(selection);
    let seed = hex::decode(concat!(
        "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
        "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
    ))
    .unwrap();
    let fixture = seal_test_host::fixture::build_independent_batch_item_for_seed_and_network(
        &seed,
        1,
        true,
        crate::SIGNER_NETWORK,
    )
    .unwrap();
    let second = SigningRequest::new(
        RequestId::new([0xc9; 32]),
        crate::SIGNER_NETWORK,
        selection.account_commitment,
        fixture.signer_pczt,
    )
    .unwrap();
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0xc8; 32]),
        crate::SIGNER_NETWORK,
        selection.account_commitment,
        vec![
            LogicalManifestChild::new(0, first.request_id, first.request_digest),
            LogicalManifestChild::new(1, second.request_id, second.request_digest),
        ],
        vec![
            LogicalManifestRound::new(0, 0, 1),
            LogicalManifestRound::new(1, 1, 2),
        ],
        vec![],
    )
    .unwrap();
    let operation = manifest.operation_id();
    let manifest_digest = manifest.digest();
    let first =
        SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, first)])
            .unwrap();
    IndependentRounds {
        first,
        operation,
        manifest: manifest_digest,
        second,
    }
}

fn complete_intake(scan: RoundScanHandle, request: &SigningRoundRequest) -> RoundBegin {
    feed(scan, request);
    let hidden = camera_stopped(scan).unwrap().hidden;
    acknowledge_hidden(hidden).unwrap()
}

fn sign_and_ack(
    begun: RoundBegin,
    selection: &fixture_tests::InstalledSelection,
) -> RoundDeliveryState {
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    acknowledge(response).unwrap()
}

fn feed(scan: RoundScanHandle, request: &SigningRoundRequest) {
    let fragments = fragments(request);
    for (index, fragment) in fragments.iter().enumerate() {
        let result = scan_frame(scan, fragment).unwrap();
        if index + 1 == fragments.len() {
            assert!(matches!(
                result.status,
                RoundScanFrameStatus::RequestReady { .. }
            ));
        } else {
            assert!(matches!(
                result.status,
                RoundScanFrameStatus::Incomplete { .. }
            ));
        }
    }
}

fn arm_pause(pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>) {
    let (state, _) =
        pause.get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    let mut state = state.lock().unwrap();
    *state = SigningPauseState {
        armed: true,
        reached: false,
        released: false,
    };
}

fn wait_for_pause(pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>) {
    let (state, wake) = pause.get().unwrap();
    let mut state = state.lock().unwrap();
    while !state.reached {
        state = wake.wait(state).unwrap();
    }
}

fn release_pause(pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>) {
    let (state, wake) = pause.get().unwrap();
    let mut state = state.lock().unwrap();
    state.released = true;
    wake.notify_all();
}

fn assert_reset_pending() {
    let mut owner = crate::OWNER.get().unwrap().lock().unwrap();
    assert_eq!(
        owner
            .dispatch(&crate::Command::Reset {}, Instant::now())
            .unwrap_err()
            .code(),
        crate::StableError::SessionPending.code()
    );
}

#[test]
fn abi_progress_is_native_owned_across_all_intake_phases_and_duplicates() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let frames = fragments(&request);
    assert!(frames.len() > 1);
    let initial = scan_status(begun.scan).unwrap();
    assert_eq!(initial.phase, RoundScanPhase::Collecting);
    assert_eq!(
        (initial.unique_fragments, initial.expected_fragments),
        (0, 0)
    );

    let first = scan_frame(begun.scan, &frames[0]).unwrap();
    let RoundScanFrameStatus::Incomplete {
        unique_fragments,
        expected_fragments,
    } = first.status
    else {
        panic!("first multipart frame must remain incomplete")
    };
    assert_eq!(unique_fragments, 1);
    assert!(expected_fragments > 1);
    let duplicate = scan_frame(begun.scan, &frames[0]).unwrap();
    assert_eq!(
        duplicate.status,
        RoundScanFrameStatus::Duplicate {
            unique_fragments,
            expected_fragments
        }
    );

    for frame in &frames[1..frames.len() - 1] {
        scan_frame(begun.scan, frame).unwrap();
    }
    let before_complete = scan_status(begun.scan).unwrap();
    let ready = scan_frame(begun.scan, frames.last().unwrap()).unwrap();
    assert_eq!(
        ready.status,
        RoundScanFrameStatus::RequestReady {
            unique_fragments: before_complete.unique_fragments + 1,
            expected_fragments: before_complete.expected_fragments,
        }
    );
    let decoded = scan_status(begun.scan).unwrap();
    assert_eq!(decoded.phase, RoundScanPhase::AwaitingCameraStop);
    assert_eq!(
        (decoded.unique_fragments, decoded.expected_fragments),
        (
            before_complete.unique_fragments + 1,
            before_complete.expected_fragments
        )
    );

    let hidden = camera_stopped(begun.scan).unwrap();
    assert!(hidden.remaining_ms > 0);
    let hidden_status = scan_status(begun.scan).unwrap();
    assert_eq!(
        hidden_status.phase,
        RoundScanPhase::AwaitingHiddenAcknowledgement
    );
    assert_eq!(
        (
            hidden_status.unique_fragments,
            hidden_status.expected_fragments
        ),
        (decoded.unique_fragments, decoded.expected_fragments)
    );

    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let hidden_handle = hidden.hidden;
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden_handle));
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let preparing = scan_status(begun.scan).unwrap();
    assert_eq!(preparing.phase, RoundScanPhase::Preparing);
    assert_eq!(
        (preparing.unique_fragments, preparing.expected_fragments),
        (decoded.unique_fragments, decoded.expected_fragments)
    );
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let begun = worker.join().unwrap().unwrap();
    assert_eq!(terminal_cancel(begun.terminal_cancel()), Ok(()));
}

#[test]
fn abi_receiving_reports_only_the_last_committed_progress_snapshot() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let frames = fragments(&request);
    let first = scan_frame(begun.scan, &frames[0]).unwrap();
    let RoundScanFrameStatus::Incomplete {
        unique_fragments,
        expected_fragments,
    } = first.status
    else {
        panic!("first multipart frame must remain incomplete")
    };
    arm_pause(&INTAKE_RECEIVE_PAUSE);
    let scan = begun.scan;
    let frame = frames[1].clone();
    let worker = std::thread::spawn(move || scan_frame(scan, &frame));
    wait_for_pause(&INTAKE_RECEIVE_PAUSE);
    let receiving = scan_status(scan).unwrap();
    assert_eq!(receiving.phase, RoundScanPhase::Receiving);
    assert_eq!(
        (receiving.unique_fragments, receiving.expected_fragments),
        (unique_fragments, expected_fragments)
    );
    release_pause(&INTAKE_RECEIVE_PAUSE);
    worker.join().unwrap().unwrap();
    assert_eq!(cancel_intake(scan), Ok(()));
}

#[test]
fn abi_single_part_completion_progress_is_one_of_one() {
    assert_eq!(
        completed_progress(RoundScanProgress::default()).unwrap(),
        RoundScanProgress {
            unique: 1,
            expected: 1
        }
    );
}

#[test]
fn closed_intake_requires_camera_stop_and_hidden_ack_before_review() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    feed(begun.scan, &request);
    assert_eq!(
        scan_status(begun.scan).unwrap().phase,
        RoundScanPhase::AwaitingCameraStop
    );
    assert_reset_pending();
    assert!(matches!(
        acknowledge_hidden(RoundHiddenHandle(begun.scan.0)),
        Err(SealNativeStatus::Pending)
    ));
    let hidden = camera_stopped(begun.scan).unwrap().hidden;
    assert_eq!(
        scan_status(begun.scan).unwrap().phase,
        RoundScanPhase::AwaitingHiddenAcknowledgement
    );
    assert_reset_pending();
    let round = acknowledge_hidden(hidden).unwrap();
    let snapshot = review(round.review()).unwrap();
    assert_eq!(snapshot.fee_zat(), 20_000);
    drop(snapshot);
    assert_eq!(
        cancel_intake(begun.scan),
        Err(SealNativeStatus::InvalidHandle)
    );
    assert_eq!(conceal_request(round.request_retire()), Ok(()));
}

#[test]
fn intake_reports_duplicates_and_rejects_wrong_handles() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let fragments = fragments(&request);
    assert!(fragments.len() > 1);
    assert!(matches!(
        scan_frame(begun.scan, &fragments[0]).unwrap().status,
        RoundScanFrameStatus::Incomplete { .. }
    ));
    assert!(matches!(
        scan_frame(begun.scan, &fragments[0]).unwrap().status,
        RoundScanFrameStatus::Duplicate { .. }
    ));
    assert!(matches!(
        scan_frame(RoundScanHandle([0x55; HANDLE_BYTES]), &fragments[1]),
        Err(SealNativeStatus::InvalidHandle)
    ));
    assert_eq!(cancel_intake(begun.scan), Ok(()));
}

#[test]
fn cancellation_waits_for_the_real_receive_payload_to_drop() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let fragment = fragments(&request).into_iter().next().unwrap();
    arm_pause(&INTAKE_RECEIVE_PAUSE);
    let scan = begun.scan;
    let receiving = std::thread::spawn(move || {
        let result = scan_frame(scan, &fragment);
        let violations = WORKER_DRAIN_VIOLATIONS.with(std::cell::Cell::get);
        (result, violations)
    });
    wait_for_pause(&INTAKE_RECEIVE_PAUSE);
    assert_eq!(scan_status(scan).unwrap().phase, RoundScanPhase::Receiving);
    assert_reset_pending();
    assert_eq!(cancel_intake(scan), Err(SealNativeStatus::Pending));
    release_pause(&INTAKE_RECEIVE_PAUSE);
    let (result, violations) = receiving.join().unwrap();
    assert!(matches!(result, Err(SealNativeStatus::ViewingStale)));
    assert_eq!(violations, 0);
    assert_eq!(cancel_intake(scan), Ok(()));
    assert!(matches!(
        scan_status(scan),
        Err(SealNativeStatus::InvalidHandle)
    ));
}

#[test]
fn hidden_selection_uses_the_selected_identity_only_after_ack() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    let request = final_one_child_round(nfkd_hidden_request(&selection));
    let begun = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;
    let round = acknowledge_hidden(hidden).unwrap();
    assert_eq!(review(round.review()).unwrap().fee_zat(), 10_000);
    assert_eq!(conceal_request(round.request_retire()), Ok(()));
}

#[test]
fn nfkd_hidden_continuation_keeps_exact_origin_identity_and_prefix() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    let rounds = nfkd_hidden_rounds(&selection);
    let first_scan =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    assert_eq!(
        sign_and_ack(first, &selection),
        RoundDeliveryState::ContinuationEligible
    );
    let (prior, digest, origin, generation) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        (
            Arc::clone(&accepted.accepted),
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
            accepted.origin,
            accepted.generation,
        )
    };
    assert_eq!(origin, viewing_api::SelectedOrigin::Passphrase);
    assert_eq!(generation, selection.generation);
    let second_request = SigningRoundRequest::later(
        rounds.operation,
        crate::SIGNER_NETWORK,
        selection.account_commitment,
        rounds.manifest,
        1,
        digest,
        vec![SigningRoundRequestChild::new(1, rounds.second)],
    )
    .unwrap();
    let second_scan =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        assert!(Arc::ptr_eq(&accepted.accepted, &prior));
        assert_eq!(accepted.origin, origin);
        assert_eq!(accepted.generation, generation);
    }
    let second = complete_intake(second_scan.scan, &second_request);
    assert_eq!(
        sign_and_ack(second, &selection),
        RoundDeliveryState::Completed
    );
}

#[test]
fn accepted_prefix_continuation_stays_native_owned_across_intakes() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    assert_eq!(
        sign_and_ack(first, &selection),
        RoundDeliveryState::ContinuationEligible
    );
    let (prior, digest) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let prior = viewing.accepted_round.as_ref().unwrap();
        (
            Arc::clone(&prior.accepted),
            AcceptedPrefixDigest::new(prior.accepted.prefix.digest()),
        )
    };
    let second_request = SigningRoundRequest::later(
        rounds.operation,
        crate::SIGNER_NETWORK,
        selection.account_commitment,
        rounds.manifest,
        1,
        digest,
        vec![SigningRoundRequestChild::new(1, rounds.second)],
    )
    .unwrap();
    let second_scan =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(Arc::ptr_eq(
            &viewing.accepted_round.as_ref().unwrap().accepted,
            &prior
        ));
    }
    let second = complete_intake(second_scan.scan, &second_request);
    assert_eq!(
        sign_and_ack(second, &selection),
        RoundDeliveryState::Completed
    );
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .accepted_round
            .is_none()
    );
}

#[test]
fn typed_resource_failure_retires_only_the_linked_intake() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let constrained = NativeSigningRoundLimits::new(1, 1, 1, 1, 1, 1).unwrap();
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
        constrained,
    )
    .unwrap();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;
    assert!(matches!(
        acknowledge_hidden(hidden),
        Err(SealNativeStatus::ResourceLimit)
    ));
    assert_eq!(
        cancel_intake(begun.scan),
        Err(SealNativeStatus::InvalidHandle)
    );
    assert!(viewing_api::owner().lock().unwrap().closing_round.is_none());
}

#[test]
fn generic_reset_cannot_cross_the_intake_owner() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, _request, begun) = begin_base();
    assert_reset_pending();
    assert_eq!(cancel_intake(begun.scan), Ok(()));
}

#[test]
fn status_expires_the_exact_intake_without_renewal() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, _request, begun) = begin_base();
    assert_eq!(
        scan_status(begun.scan).unwrap().phase,
        RoundScanPhase::Collecting
    );
    {
        let mut owner = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!("round intake is active")
        };
        let RoundSession::Intake(intake) = round.as_mut() else {
            panic!("intake owns the session")
        };
        let RoundIntakePhase::Collecting(collecting) = &mut intake.phase else {
            panic!("new intake is collecting")
        };
        collecting.context.deadline = Instant::now();
    }
    assert!(matches!(
        scan_status(begun.scan),
        Err(SealNativeStatus::Expired)
    ));
    assert!(matches!(
        scan_status(begun.scan),
        Err(SealNativeStatus::InvalidHandle)
    ));
}

#[test]
fn frame_entry_expiry_retires_partial_transport_and_allows_a_fresh_scan() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let first = fragments(&request).into_iter().next().unwrap();
    assert!(matches!(
        scan_frame(begun.scan, &first).unwrap().status,
        RoundScanFrameStatus::Incomplete { .. }
    ));
    {
        let mut owner = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!("round intake is active")
        };
        let RoundSession::Intake(intake) = round.as_mut() else {
            panic!("intake owns the session")
        };
        let RoundIntakePhase::Collecting(collecting) = &mut intake.phase else {
            panic!("incomplete intake returned to collecting")
        };
        collecting.context.deadline = Instant::now();
    }
    assert!(matches!(
        scan_frame(begun.scan, &first),
        Err(SealNativeStatus::Expired)
    ));
    assert!(matches!(
        scan_status(begun.scan),
        Err(SealNativeStatus::InvalidHandle)
    ));
    let replacement =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    assert_eq!(cancel_intake(replacement.scan), Ok(()));
}

#[test]
fn expiry_retires_decoded_and_counted_preparing_boundaries() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, decoded) = begin_base();
    feed(decoded.scan, &request);
    {
        let mut owner = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!("decoded intake is active")
        };
        let RoundSession::Intake(intake) = round.as_mut() else {
            panic!("intake owns the session")
        };
        let RoundIntakePhase::AwaitingCameraStop(value) = &mut intake.phase else {
            panic!("request awaits camera stop")
        };
        value.context.deadline = Instant::now();
    }
    assert!(matches!(
        scan_status(decoded.scan),
        Err(SealNativeStatus::Expired)
    ));
    let next = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    assert_eq!(cancel_intake(next.scan), Ok(()));

    let (_selection, request, preparing) = begin_base();
    feed(preparing.scan, &request);
    let hidden = camera_stopped(preparing.scan).unwrap().hidden;
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
    assert_eq!(
        scan_status(preparing.scan).unwrap().phase,
        RoundScanPhase::Preparing
    );
    assert_reset_pending();
    {
        let mut owner = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!("preparing intake is active")
        };
        let RoundSession::Active(active) = round.as_mut() else {
            panic!("preparing intake is active")
        };
        let ActiveRoundPhase::Preparing(value) = &mut active.phase else {
            panic!("intake is preparing")
        };
        value.deadline = Instant::now();
    }
    assert!(matches!(
        scan_status(preparing.scan),
        Err(SealNativeStatus::Expired)
    ));
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(SealNativeStatus::ViewingStale)
    ));
    assert_eq!(cancel_intake(preparing.scan), Ok(()));
    let replacement =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    assert_eq!(cancel_intake(replacement.scan), Ok(()));
}

#[test]
fn expiry_retires_receiving_and_hidden_acknowledgement_boundaries() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, receiving) = begin_base();
    let fragment = fragments(&request).into_iter().next().unwrap();
    arm_pause(&INTAKE_RECEIVE_PAUSE);
    let scan = receiving.scan;
    let worker = std::thread::spawn(move || {
        let result = scan_frame(scan, &fragment);
        let violations = WORKER_DRAIN_VIOLATIONS.with(std::cell::Cell::get);
        (result, violations)
    });
    wait_for_pause(&INTAKE_RECEIVE_PAUSE);
    assert_eq!(scan_status(scan).unwrap().phase, RoundScanPhase::Receiving);
    assert_reset_pending();
    {
        let mut owner = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!("receiving intake is active")
        };
        let RoundSession::Intake(intake) = round.as_mut() else {
            panic!("intake owns the session")
        };
        let RoundIntakePhase::Receiving(value) = &mut intake.phase else {
            panic!("intake is receiving")
        };
        value.deadline = Instant::now();
    }
    assert!(matches!(scan_status(scan), Err(SealNativeStatus::Expired)));
    release_pause(&INTAKE_RECEIVE_PAUSE);
    let (result, violations) = worker.join().unwrap();
    assert!(matches!(result, Err(SealNativeStatus::ViewingStale)));
    assert_eq!(violations, 0);
    assert_eq!(cancel_intake(scan), Ok(()));
    let replacement =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    assert_eq!(cancel_intake(replacement.scan), Ok(()));

    let (_selection, request, awaiting_hidden_ack) = begin_base();
    feed(awaiting_hidden_ack.scan, &request);
    camera_stopped(awaiting_hidden_ack.scan).unwrap();
    {
        let mut owner = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!("hidden acknowledgement intake is active")
        };
        let RoundSession::Intake(intake) = round.as_mut() else {
            panic!("intake owns the session")
        };
        let RoundIntakePhase::AwaitingHiddenAcknowledgement(value) = &mut intake.phase else {
            panic!("intake awaits hidden acknowledgement")
        };
        value.context.deadline = Instant::now();
    }
    assert!(matches!(
        scan_status(awaiting_hidden_ack.scan),
        Err(SealNativeStatus::Expired)
    ));
    let replacement =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    assert_eq!(cancel_intake(replacement.scan), Ok(()));
}

#[test]
fn cancellation_during_prepare_waits_for_private_preparation_payloads() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let preparing = std::thread::spawn(move || {
        let result = acknowledge_hidden(hidden);
        let violations = WORKER_DRAIN_VIOLATIONS.with(std::cell::Cell::get);
        (result, violations)
    });
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
    assert_eq!(
        scan_status(begun.scan).unwrap().phase,
        RoundScanPhase::Preparing
    );
    assert_reset_pending();
    assert_eq!(cancel_intake(begun.scan), Err(SealNativeStatus::Pending));
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let (result, violations) = preparing.join().unwrap();
    assert!(matches!(result, Err(SealNativeStatus::ViewingStale)));
    assert_eq!(violations, 0);
    assert_eq!(cancel_intake(begun.scan), Ok(()));
}

#[test]
fn full_invalidation_terminally_retires_a_collecting_intake() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, _request, begun) = begin_base();
    assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Pending);
    assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Ok);
    assert!(matches!(
        scan_status(begun.scan),
        Err(SealNativeStatus::InvalidHandle)
    ));
    assert!(viewing_api::owner().lock().unwrap().closing_round.is_none());
}

#[test]
fn actual_same_round_transparent_graph_reaches_native_review() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::LinkedTransparentParent);
    let begun = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    let round = complete_intake(begun.scan, &fixture.request);
    let snapshot = review(round.review()).unwrap();
    assert_eq!(snapshot.fee_zat(), fixture.fee_zat);
    assert_eq!(snapshot.total_leaving_zat(), fixture.total_leaving_zat);
    assert_eq!(snapshot.verified_intermediates().len(), 1);
    drop(snapshot);
    assert_eq!(conceal_request(round.request_retire()), Ok(()));
}

#[test]
fn continuation_request_loss_preserves_the_exact_eligible_prior() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    assert_eq!(
        sign_and_ack(first, &selection),
        RoundDeliveryState::ContinuationEligible
    );
    let (prior, terminal, digest) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        (
            Arc::clone(&accepted.accepted),
            accepted.terminal_cancel,
            AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
        )
    };
    let later = SigningRoundRequest::later(
        rounds.operation,
        crate::SIGNER_NETWORK,
        selection.account_commitment,
        rounds.manifest,
        1,
        digest,
        vec![SigningRoundRequestChild::new(1, rounds.second)],
    )
    .unwrap();
    let next = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    let first_fragment = fragments(&later).into_iter().next().unwrap();
    assert!(matches!(
        scan_frame(next.scan, &first_fragment).unwrap().status,
        RoundScanFrameStatus::Incomplete { .. }
    ));
    assert_eq!(cancel_intake(next.scan), Ok(()));
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        assert!(Arc::ptr_eq(&accepted.accepted, &prior));
        assert_eq!(accepted.delivery, RoundDeliveryState::ContinuationEligible);
        assert!(viewing.closing_round.is_none());
    }
    assert_eq!(terminal_cancel(RoundTerminalCancelToken(terminal)), Ok(()));
}

#[test]
fn scan_reservation_keeps_explicit_policy_and_all_six_limits() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let mut policy = SpendPolicyV2::provisional(crate::SIGNER_NETWORK);
    policy.max_review_cbor_bytes -= 1;
    let explicit_limits = NativeSigningRoundLimits::new(7, 701, 31, 900_001, 700_003, 29).unwrap();
    let begun = scan_begin(policy, explicit_limits).unwrap();
    {
        let owner = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round intake is active")
        };
        let RoundSession::Intake(intake) = round.as_ref() else {
            panic!("intake owns the session")
        };
        let RoundIntakePhase::Collecting(collecting) = &intake.phase else {
            panic!("new intake is collecting")
        };
        assert_eq!(collecting.context.policy, policy);
        assert_eq!(collecting.context.limits, explicit_limits);
    }
    assert_eq!(cancel_intake(begun.scan), Ok(()));
}

#[test]
fn nondefault_policy_reaches_core_preparation_as_a_typed_failure() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let mut policy = SpendPolicyV2::provisional(crate::SIGNER_NETWORK);
    policy.max_review_cbor_bytes = 1;
    let begun = scan_begin(policy, limits()).unwrap();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;
    assert!(matches!(
        acknowledge_hidden(hidden),
        Err(SealNativeStatus::ResourceLimit)
    ));
    assert_eq!(
        cancel_intake(begun.scan),
        Err(SealNativeStatus::InvalidHandle)
    );
}

#[test]
fn reviewing_publication_wins_before_the_acknowledgement_reply_returns() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;
    arm_pause(&PREPARE_REPLY_PAUSE);
    let reply = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&PREPARE_REPLY_PAUSE);
    assert_eq!(
        cancel_intake(begun.scan),
        Err(SealNativeStatus::InvalidHandle)
    );
    release_pause(&PREPARE_REPLY_PAUSE);
    let round = reply.join().unwrap().unwrap();
    assert!(review(round.review()).is_ok());
    assert_eq!(conceal_request(round.request_retire()), Ok(()));
}

#[test]
fn direct_preparation_has_no_scan_capability_link() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let round = prepare_round_zero(
        request,
        SpendPolicyV2::provisional(crate::SIGNER_NETWORK),
        limits(),
    )
    .unwrap();
    let unrelated_scan = RoundScanHandle(round.review().0);
    assert!(matches!(
        scan_status(unrelated_scan),
        Err(SealNativeStatus::InvalidHandle)
    ));
    assert_eq!(
        cancel_intake(unrelated_scan),
        Err(SealNativeStatus::InvalidHandle)
    );
    assert!(review(round.review()).is_ok());
    assert_eq!(conceal_request(round.request_retire()), Ok(()));
}

#[test]
fn malformed_transport_and_concurrent_begin_retire_only_the_exact_scan() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let begun = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    assert!(matches!(
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()),
        Err(SealNativeStatus::Pending)
    ));
    assert!(matches!(
        scan_frame(begun.scan, "not-a-ur-fragment"),
        Err(SealNativeStatus::BindingMismatch)
    ));
    assert!(matches!(
        scan_status(begun.scan),
        Err(SealNativeStatus::InvalidHandle)
    ));
}

#[test]
fn full_invalidation_waits_for_a_receiving_worker_payload() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let fragment = fragments(&request).into_iter().next().unwrap();
    arm_pause(&INTAKE_RECEIVE_PAUSE);
    let scan = begun.scan;
    let receiving = std::thread::spawn(move || {
        let result = scan_frame(scan, &fragment);
        let violations = WORKER_DRAIN_VIOLATIONS.with(std::cell::Cell::get);
        (result, violations)
    });
    wait_for_pause(&INTAKE_RECEIVE_PAUSE);
    assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Pending);
    release_pause(&INTAKE_RECEIVE_PAUSE);
    let (result, violations) = receiving.join().unwrap();
    assert!(matches!(result, Err(SealNativeStatus::ViewingStale)));
    assert_eq!(violations, 0);
    assert_eq!(crate::seal_viewing_invalidate(), SealNativeStatus::Ok);
}

#[test]
fn hidden_context_close_terminally_retires_active_intake() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    let begun = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    let close = crate::seal_passphrase_context_close_begin();
    assert_eq!(close.status, SealNativeStatus::Ok);
    assert_eq!(
        crate::seal_passphrase_context_close_commit(close.close),
        SealNativeStatus::Ok
    );
    assert!(matches!(
        scan_status(begun.scan),
        Err(SealNativeStatus::InvalidHandle)
    ));
    assert_eq!(
        crate::seal_passphrase_context_status().kind,
        1,
        "hidden close returns to the base viewing identity"
    );
    drop(selection);
}

#[test]
fn exact_cancel_covers_both_hidden_presentation_boundaries() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;

    let before_stop =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    feed(before_stop.scan, &request);
    assert_eq!(cancel_intake(before_stop.scan), Ok(()));

    let before_hidden_ack =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    feed(before_hidden_ack.scan, &request);
    camera_stopped(before_hidden_ack.scan).unwrap();
    assert_eq!(cancel_intake(before_hidden_ack.scan), Ok(()));
}

#[test]
fn mixed_request_fragments_fail_closed_without_review_publication() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let ordinary = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let transparent = retained_round_fixture(RetainedRoundCase::LinkedTransparentParent).request;
    let begun = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    let ordinary_fragments = fragments(&ordinary);
    let transparent_fragments = fragments(&transparent);
    assert!(ordinary_fragments.len() > 1);
    assert!(transparent_fragments.len() > 1);
    assert!(matches!(
        scan_frame(begun.scan, &ordinary_fragments[0])
            .unwrap()
            .status,
        RoundScanFrameStatus::Incomplete { .. }
    ));
    assert!(scan_frame(begun.scan, &transparent_fragments[1]).is_err());
    assert!(matches!(
        scan_status(begun.scan),
        Err(SealNativeStatus::InvalidHandle)
    ));
}

#[test]
fn projection_schema3_freezes_exact_empty_transparent_member_before_publication() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let round = complete_intake(begun.scan, &request);
    let snapshot = review(round.review()).unwrap();
    let projection: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    assert_eq!(projection["schema_version"], 1);
    assert_eq!(projection["profile"], "signing_round_v1");
    assert_eq!(projection["members"].as_array().unwrap().len(), 1);
    assert_eq!(projection["members"][0]["global_ordinal"], 0);
    assert_eq!(projection["members"][0]["review"]["schema_version"], 3);
    assert_eq!(
        projection["members"][0]["review"]["transparent_inputs"],
        serde_json::json!([])
    );
    assert_eq!(
        projection["review_binding"],
        hex::encode(snapshot.review_binding().as_bytes())
    );
    assert!(
        projection["projected_response_geometry"]["canonical_bytes"]
            .as_u64()
            .unwrap()
            > 0
    );
    assert!(
        projection["projected_response_geometry"]["fragment_count"]
            .as_u64()
            .unwrap()
            > 0
    );
    drop(snapshot);
    assert_eq!(conceal_request(round.request_retire()), Ok(()));
}

#[test]
fn projection_schema3_owned_transparent_member_contains_all_validated_fields() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::OrdinaryTransparentInput).request;
    let begun = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    let round = complete_intake(begun.scan, &request);
    let snapshot = review(round.review()).unwrap();
    let projection: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    let inputs = projection["members"][0]["review"]["transparent_inputs"]
        .as_array()
        .unwrap();
    assert_eq!(inputs.len(), 1);
    let input = inputs[0].as_object().unwrap();
    assert_eq!(input.len(), 9);
    for field in [
        "action_index",
        "prevout_txid",
        "prevout_index",
        "value_zat",
        "pubkey",
        "scope",
        "child_index",
        "sighash_type",
        "sighash",
    ] {
        assert!(input.contains_key(field), "missing {field}");
    }
    assert_eq!(input["prevout_txid"].as_str().unwrap().len(), 64);
    assert_eq!(input["pubkey"].as_str().unwrap().len(), 66);
    assert_eq!(input["sighash"].as_str().unwrap().len(), 64);
    let binding = snapshot.review_binding();
    drop(snapshot);
    let response = finish(
        approve(round.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response;
    assert_eq!(acknowledge(response), Ok(RoundDeliveryState::Completed));
}

#[test]
fn projection_snapshot_counts_borrowed_json_until_drop() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let round = complete_intake(begun.scan, &request);
    let snapshot = review(round.review()).unwrap();
    assert!(!snapshot.review_json().is_empty());
    assert_eq!(
        conceal_request(round.request_retire()),
        Err(SealNativeStatus::Pending)
    );
    drop(snapshot);
    assert_eq!(conceal_request(round.request_retire()), Ok(()));
}

#[test]
fn projection_failures_publish_no_review_and_drain_before_fresh_intake() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;

    for (fault, expected) in [
        (
            crate::spend_api::RoundProjectionTestFault::Reserve,
            SealNativeStatus::ResourceLimit,
        ),
        (
            crate::spend_api::RoundProjectionTestFault::Write,
            SealNativeStatus::ResponseLimit,
        ),
    ] {
        let begun =
            scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
        feed(begun.scan, &request);
        let hidden = camera_stopped(begun.scan).unwrap().hidden;
        crate::spend_api::fail_next_round_projection(fault);
        assert!(matches!(acknowledge_hidden(hidden), Err(status) if status == expected));
        assert!(matches!(
            scan_status(begun.scan),
            Err(SealNativeStatus::InvalidHandle)
        ));

        let replacement =
            scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
        assert_eq!(cancel_intake(replacement.scan), Ok(()));
    }
}

#[test]
fn projection_worker_cannot_publish_after_exact_cancel() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let begun = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;

    arm_pause(&ROUND_PROJECTION_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&ROUND_PROJECTION_PAUSE);
    assert_eq!(cancel_intake(begun.scan), Err(SealNativeStatus::Pending));
    release_pause(&ROUND_PROJECTION_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(SealNativeStatus::ViewingStale)
    ));
    assert_eq!(cancel_intake(begun.scan), Ok(()));

    let replacement =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    assert_eq!(cancel_intake(replacement.scan), Ok(()));
}

#[test]
fn projection_worker_cannot_publish_after_deadline_retirement() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let begun = scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;

    arm_pause(&ROUND_PROJECTION_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&ROUND_PROJECTION_PAUSE);
    {
        let mut owner = crate::OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!("round owner expected")
        };
        let RoundSession::Active(active) = round.as_mut() else {
            panic!("active round expected")
        };
        let ActiveRoundPhase::Preparing(preparing) = &mut active.phase else {
            panic!("preparing phase expected")
        };
        preparing.deadline = Instant::now();
    }
    assert!(matches!(
        scan_status(begun.scan),
        Err(SealNativeStatus::Expired)
    ));
    release_pause(&ROUND_PROJECTION_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(SealNativeStatus::ViewingStale)
    ));
    assert_eq!(cancel_intake(begun.scan), Ok(()));

    let replacement =
        scan_begin(SpendPolicyV2::provisional(crate::SIGNER_NETWORK), limits()).unwrap();
    assert_eq!(cancel_intake(replacement.scan), Ok(()));
}
