use super::fixture_tests::{
    RetainedRoundCase, current_public_round, current_public_round_pair, final_one_child_round,
    install_base_selection, install_nfkd_hidden_selection, nfkd_hidden_request,
    retained_round_fixture,
};
use super::*;
use sha2::Digest as _;
use std::path::Path;
use vault_protocol::{
    MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS, RequestId, SigningRequest, UrFragmentEncoder,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
    signing_round::SigningRoundRequestChild,
};

struct IndependentRounds {
    first: SigningRoundRequest,
    operation: LogicalOperationId,
    manifest: vault_protocol::logical_manifest::LogicalManifestDigest,
    second: SigningRequest,
}

fn limits() -> NativeSigningRoundLimits {
    NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap()
}

fn fragments(request: &SigningRoundRequest) -> Vec<String> {
    fragments_with_size(request, 80)
}

fn fragments_with_size(request: &SigningRoundRequest, fragment_data_bytes: usize) -> Vec<String> {
    let mut encoder =
        UrFragmentEncoder::for_signing_round_request(request, fragment_data_bytes).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect()
}

fn app_fixture_request(case: &str, round: u32) -> SigningRoundRequest {
    let network = match crate::selected_network() {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    };
    let root = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../vault-core/tests/fixtures/signing-round-v1")
        .join(network)
        .join(case);
    let read = |index| {
        SigningRoundRequest::decode(
            &std::fs::read(root.join(format!("rounds/{index:03}-request.cbor"))).unwrap(),
        )
        .unwrap()
    };
    if case == "base-owned-transparent-two-round" {
        let current = current_public_round_pair(&read(0), &read(1));
        current[round as usize].clone()
    } else {
        assert_eq!(round, 0);
        current_public_round(&read(0))
    }
}

fn begin_base() -> (
    fixture_tests::InstalledSelection,
    SigningRoundRequest,
    RoundScanBegin,
) {
    let selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (selection, request, begun)
}

pub(crate) fn abi_begin_and_fragments() -> (RoundScanBegin, Vec<String>) {
    let (_selection, request, begun) = begin_base();
    (begun, fragments(&request))
}

pub(crate) fn abi_unified_fragments(fragment_data_bytes: usize) -> Vec<String> {
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    fragments_with_size(&request, fragment_data_bytes)
}

pub(crate) fn abi_unified_single_fragment() -> String {
    let selection = install_base_selection();
    let child = SigningRequest::new(
        RequestId::new([0xa1; 32]),
        crate::selected_network(),
        selection.account_commitment,
        vec![0],
    )
    .unwrap();
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0xa2; 32]),
        crate::selected_network(),
        selection.account_commitment,
        vec![LogicalManifestChild::new(
            0,
            child.request_id,
            child.request_digest,
        )],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )
    .unwrap();
    let request =
        SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, child)])
            .unwrap();
    let fragments = fragments_with_size(&request, vault_protocol::MAX_FRAGMENT_DATA_BYTES);
    assert_eq!(fragments.len(), 1);
    fragments.into_iter().next().unwrap()
}

pub(crate) fn abi_begin_fragments_and_record() -> (RoundScanBegin, Vec<String>, Vec<u8>) {
    let (selection, request, begun) = begin_base();
    (begun, fragments(&request), selection.payload.to_vec())
}

pub(crate) fn abi_begin_app_fragments_and_record() -> (RoundScanBegin, Vec<String>, Vec<u8>) {
    let selection = install_base_selection();
    let request = app_fixture_request("base-ordinary-ironwood", 0);
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (
        begun,
        fragments_with_size(&request, 200),
        selection.payload.to_vec(),
    )
}

pub(crate) fn abi_begin_app_owned_transparent_rounds_and_record()
-> (RoundScanBegin, [Vec<String>; 2], Vec<u8>) {
    let selection = install_base_selection();
    let first = app_fixture_request("base-owned-transparent-two-round", 0);
    let second = app_fixture_request("base-owned-transparent-two-round", 1);
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (
        begun,
        [
            fragments_with_size(&first, 200),
            fragments_with_size(&second, 200),
        ],
        selection.payload.to_vec(),
    )
}

pub(crate) fn abi_begin_nonfinal_fragments_and_record() -> (RoundScanBegin, Vec<String>, Vec<u8>) {
    let selection = install_base_selection();
    let request = independent_rounds().first;
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
    collecting
        .context
        .lifetime
        .set_deadline_for_test(Instant::now());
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

fn independent_rounds() -> IndependentRounds {
    let account = retained_round_fixture(RetainedRoundCase::Ordinary)
        .account
        .account_commitment;
    let requests = [0_usize, 1].map(|ordinal| {
        let fixture = vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
            &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            ordinal,
            true,
            crate::selected_network(),
        )
        .unwrap();
        SigningRequest::new(
            RequestId::new([0xa0 + u8::try_from(ordinal).unwrap(); 32]),
            crate::selected_network(),
            account,
            fixture.signer_pczt,
        )
        .unwrap()
    });
    let [first, second] = requests;
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0xa0; 32]),
        crate::selected_network(),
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
    let fixture = vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
        &seed,
        1,
        true,
        crate::selected_network(),
    )
    .unwrap();
    let second = SigningRequest::new(
        RequestId::new([0xc9; 32]),
        crate::selected_network(),
        selection.account_commitment,
        fixture.signer_pczt,
    )
    .unwrap();
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0xc8; 32]),
        crate::selected_network(),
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

pub(super) fn complete_intake(scan: RoundScanHandle, request: &SigningRoundRequest) -> RoundBegin {
    feed(scan, request);
    let hidden = camera_stopped(scan).unwrap().hidden;
    reviewed(acknowledge_hidden(hidden).unwrap())
}

fn reviewed(outcome: RoundHiddenOutcome) -> RoundBegin {
    match outcome {
        RoundHiddenOutcome::Reviewed(begin) | RoundHiddenOutcome::ReviewedReplacement(begin) => {
            begin
        }
        RoundHiddenOutcome::Replay(_) => panic!("new intake unexpectedly replayed"),
    }
}

fn sign_response(
    begun: RoundBegin,
    selection: &fixture_tests::InstalledSelection,
) -> RoundResponseHandle {
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    finish(
        approve(begun.review(), binding).unwrap().lease,
        selection.payload.as_slice(),
    )
    .unwrap()
    .response
}

fn later_request(rounds: &IndependentRounds) -> SigningRoundRequest {
    let viewing = viewing_api::owner().lock().unwrap();
    let accepted = viewing.accepted_round.as_ref().unwrap();
    SigningRoundRequest::later(
        rounds.operation,
        crate::selected_network(),
        accepted.accepted.binding.request.account_commitment,
        rounds.manifest,
        1,
        AcceptedPrefixDigest::new(accepted.accepted.prefix.digest()),
        vec![SigningRoundRequestChild::new(1, rounds.second.clone())],
    )
    .unwrap()
}

pub(super) fn feed(scan: RoundScanHandle, request: &SigningRoundRequest) {
    let _ = feed_ready(scan, request);
}

fn feed_ready(scan: RoundScanHandle, request: &SigningRoundRequest) -> RoundScanFrameResult {
    let fragments = fragments(request);
    let mut ready = None;
    for (index, fragment) in fragments.iter().enumerate() {
        let result = scan_frame(scan, fragment).unwrap();
        if index + 1 == fragments.len() {
            assert!(matches!(
                result.status,
                RoundScanFrameStatus::RequestReady { .. }
            ));
            ready = Some(result);
        } else {
            assert!(matches!(
                result.status,
                RoundScanFrameStatus::Incomplete { .. }
            ));
        }
    }
    ready.expect("request fixture must contain a final frame")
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
    let response = crate::reset_bytes(br#"{"op":"reset"}"#);
    let response: serde_json::Value = serde_json::from_slice(&response).unwrap();
    assert_eq!(
        response,
        serde_json::json!({"ok": false, "error": "session_pending"})
    );
}

#[test]
fn wrong_network_request_reports_its_cause_and_drains_before_a_fresh_scan() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let selected = crate::selected_network();
    let other = match selected {
        NetworkId::Mainnet => "testnet",
        NetworkId::Testnet => "mainnet",
    };
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../vault-core/tests/fixtures/signing-round-v1")
        .join(other)
        .join("base-ordinary-ironwood/rounds/000-request.cbor");
    let request =
        current_public_round(&SigningRoundRequest::decode(&std::fs::read(path).unwrap()).unwrap());
    let begun = scan_begin(SpendPolicyV2::provisional(selected), limits()).unwrap();
    let frames = fragments_with_size(&request, 200);
    for frame in &frames[..frames.len() - 1] {
        scan_frame(begun.scan, frame).unwrap();
    }
    assert_eq!(
        scan_frame(begun.scan, frames.last().unwrap()).err(),
        Some(VaultNativeStatus::NetworkMismatch)
    );
    assert_eq!(
        scan_status(begun.scan).err(),
        Some(VaultNativeStatus::InvalidHandle)
    );
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(viewing.round_worker_claims, 0);
        assert!(viewing.closing_round.is_none());
        assert!(viewing.accepted_round.is_none());
    }
    let fresh = scan_begin(SpendPolicyV2::provisional(selected), limits()).unwrap();
    let request = app_fixture_request("base-ordinary-ironwood", 0);
    for frame in fragments_with_size(&request, 200) {
        scan_frame(fresh.scan, &frame).unwrap();
    }
    let hidden = camera_stopped(fresh.scan).unwrap();
    let prepared = reviewed(acknowledge_hidden(hidden.hidden).unwrap());
    assert_eq!(terminal_cancel(prepared.terminal_cancel()), Ok(()));
}

#[test]
fn wrong_network_replacement_preserves_the_exact_previous_response() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let selected = crate::selected_network();
    let original = app_fixture_request("base-ordinary-ironwood", 0);
    let first = scan_begin(SpendPolicyV2::provisional(selected), limits()).unwrap();
    let first = complete_intake(first.scan, &original);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let other = match selected {
        NetworkId::Mainnet => "testnet",
        NetworkId::Testnet => "mainnet",
    };
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../vault-core/tests/fixtures/signing-round-v1")
        .join(other)
        .join("base-ordinary-ironwood/rounds/000-request.cbor");
    let request =
        current_public_round(&SigningRoundRequest::decode(&std::fs::read(path).unwrap()).unwrap());
    let staged = scan_begin(SpendPolicyV2::provisional(selected), limits()).unwrap();
    let frames = fragments(&request);
    for frame in &frames[..frames.len() - 1] {
        scan_frame(staged.scan, frame).unwrap();
    }
    assert_eq!(
        scan_frame(staged.scan, frames.last().unwrap()).err(),
        Some(VaultNativeStatus::NetworkMismatch)
    );
    assert!(redisplay(response).is_ok());
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert_eq!(viewing.round_worker_claims, 0);
        assert!(viewing.closing_round.is_none());
    }
    terminal_cancel(terminal).unwrap();
    assert!(redisplay(response).is_err());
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
    assert_eq!(hidden.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    assert_eq!(hidden.remaining_ms, 0);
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
    let begun = reviewed(worker.join().unwrap().unwrap());
    assert_eq!(terminal_cancel(begun.terminal_cancel()), Ok(()));
}

#[test]
fn request_profile_180_source_progress_and_duplicate_stay_native_owned() {
    const REQUEST: &[u8] = include_bytes!("../../../../fixtures/source-part-boundary/request.cbor");
    const MANIFEST: &[u8] =
        include_bytes!("../../../../fixtures/source-part-boundary/manifest.json");
    const FRAMES: &[u8] =
        include_bytes!("../../../../fixtures/source-part-boundary/at-source-limit/frames.json");

    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();

    let manifest: serde_json::Value = serde_json::from_slice(MANIFEST).unwrap();
    let frame_set: serde_json::Value = serde_json::from_slice(FRAMES).unwrap();
    let frames = frame_set["frames"]
        .as_array()
        .unwrap()
        .iter()
        .map(|frame| frame.as_str().unwrap())
        .collect::<Vec<_>>();
    assert_eq!(manifest["schema"], "seal.source-part-boundary-fixtures.v2");
    assert_eq!(
        manifest["sourcePartLimit"],
        u64::from(MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS)
    );
    assert_eq!(manifest["requestBytes"], REQUEST.len());
    assert_eq!(
        manifest["requestSha256"],
        hex::encode(sha2::Sha256::digest(REQUEST))
    );
    assert_eq!(manifest["sameCanonicalRequestForEveryCarrier"], true);
    assert_eq!(frame_set["schema"], "seal.source-part-carrier.v1");
    assert_eq!(
        frame_set["urType"],
        vault_protocol::UrMessageType::RoundRequest.as_str()
    );
    assert_eq!(
        frame_set["primarySourceParts"],
        u64::from(MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS)
    );
    assert_eq!(
        frames.len(),
        MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize
    );

    let request = SigningRoundRequest::decode(REQUEST).unwrap();
    assert_eq!(request.encode().unwrap(), REQUEST);
    assert_eq!(
        manifest["accountCommitment"],
        hex::encode(request.account_commitment().as_bytes())
    );
    let mut reassembler =
        vault_protocol::UrReassembler::new_for(vault_protocol::UrMessageType::RoundRequest);
    let mut completed = None;
    for (index, frame) in frames.iter().enumerate() {
        let status = reassembler
            .receive(frame, std::time::Duration::from_millis(index as u64))
            .unwrap();
        if let vault_protocol::ReceiveStatus::Complete(message) = status {
            completed = Some(message);
        }
    }
    let Some(vault_protocol::Message::SigningRoundRequest(completed)) = completed else {
        panic!("fixed source-part carrier must complete as one signing-round request")
    };
    assert_eq!(*completed, request);

    let first_fragment = frames[0];
    assert_eq!(
        manifest["cases"][0]["framesSha256"],
        hex::encode(sha2::Sha256::digest(FRAMES))
    );
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();

    let first = scan_frame(begun.scan, first_fragment).unwrap();
    assert_eq!(
        first.status,
        RoundScanFrameStatus::Incomplete {
            unique_fragments: 1,
            expected_fragments: MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS,
        }
    );
    let after_first = scan_status(begun.scan).unwrap();
    assert_eq!(after_first.phase, RoundScanPhase::Collecting);
    assert_eq!(
        (after_first.unique_fragments, after_first.expected_fragments),
        (1, MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS)
    );

    let duplicate = scan_frame(begun.scan, first_fragment).unwrap();
    assert_eq!(
        duplicate.status,
        RoundScanFrameStatus::Duplicate {
            unique_fragments: 1,
            expected_fragments: MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS,
        }
    );
    let after_duplicate = scan_status(begun.scan).unwrap();
    assert_eq!(after_duplicate.phase, after_first.phase);
    assert_eq!(
        (
            after_duplicate.unique_fragments,
            after_duplicate.expected_fragments,
        ),
        (after_first.unique_fragments, after_first.expected_fragments)
    );
    assert_eq!(cancel_intake(begun.scan), Ok(()));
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
        Err(VaultNativeStatus::Pending)
    ));
    let hidden = camera_stopped(begun.scan).unwrap().hidden;
    assert_eq!(
        scan_status(begun.scan).unwrap().phase,
        RoundScanPhase::AwaitingHiddenAcknowledgement
    );
    assert_reset_pending();
    let round = reviewed(acknowledge_hidden(hidden).unwrap());
    let snapshot = review(round.review()).unwrap();
    assert_eq!(snapshot.fee_zat(), 20_000);
    drop(snapshot);
    assert_eq!(
        cancel_intake(begun.scan),
        Err(VaultNativeStatus::InvalidHandle)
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
        Err(VaultNativeStatus::InvalidHandle)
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
    assert_eq!(cancel_intake(scan), Err(VaultNativeStatus::Pending));
    release_pause(&INTAKE_RECEIVE_PAUSE);
    let (result, violations) = receiving.join().unwrap();
    assert!(matches!(result, Err(VaultNativeStatus::ViewingStale)));
    assert_eq!(violations, 0);
    assert_eq!(cancel_intake(scan), Ok(()));
    assert!(matches!(
        scan_status(scan),
        Err(VaultNativeStatus::InvalidHandle)
    ));
}

#[test]
fn hidden_selection_uses_the_selected_identity_only_after_ack() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    let request = final_one_child_round(nfkd_hidden_request(&selection));
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;
    let round = reviewed(acknowledge_hidden(hidden).unwrap());
    assert_eq!(review(round.review()).unwrap().fee_zat(), 10_000);
    assert_eq!(conceal_request(round.request_retire()), Ok(()));
}

#[test]
fn nfkd_hidden_continuation_keeps_exact_origin_identity_and_prefix() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    let rounds = nfkd_hidden_rounds(&selection);
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let first_terminal = first.terminal_cancel();
    let first_response = sign_response(first, &selection);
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
        crate::selected_network(),
        selection.account_commitment,
        rounds.manifest,
        1,
        digest,
        vec![SigningRoundRequestChild::new(1, rounds.second)],
    )
    .unwrap();
    let second_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        assert!(Arc::ptr_eq(&accepted.accepted, &prior));
        assert_eq!(accepted.origin, origin);
        assert_eq!(accepted.generation, generation);
    }
    let second = complete_intake(second_scan.scan, &second_request);
    assert_eq!(second.terminal_cancel(), first_terminal);
    assert!(redisplay(first_response).is_err());
    let second_response = sign_response(second, &selection);
    assert!(redisplay(second_response).is_ok());
    terminal_cancel(first_terminal).unwrap();
}

#[test]
fn accepted_prefix_continuation_stays_native_owned_across_intakes() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let first_terminal = first.terminal_cancel();
    let first_response = sign_response(first, &selection);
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
        crate::selected_network(),
        selection.account_commitment,
        rounds.manifest,
        1,
        digest,
        vec![SigningRoundRequestChild::new(1, rounds.second)],
    )
    .unwrap();
    let second_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(Arc::ptr_eq(
            &viewing.accepted_round.as_ref().unwrap().accepted,
            &prior
        ));
    }
    let second = complete_intake(second_scan.scan, &second_request);
    assert_eq!(second.terminal_cancel(), first_terminal);
    assert!(redisplay(first_response).is_err());
    let second_response = sign_response(second, &selection);
    assert!(redisplay(second_response).is_ok());
    terminal_cancel(first_terminal).unwrap();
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
        SpendPolicyV2::provisional(crate::selected_network()),
        constrained,
    )
    .unwrap();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;
    assert!(matches!(
        acknowledge_hidden(hidden),
        Err(VaultNativeStatus::ResourceLimit)
    ));
    assert_eq!(
        cancel_intake(begun.scan),
        Err(VaultNativeStatus::InvalidHandle)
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
        collecting
            .context
            .lifetime
            .set_deadline_for_test(Instant::now());
    }
    assert!(matches!(
        scan_status(begun.scan),
        Err(VaultNativeStatus::Expired)
    ));
    assert!(matches!(
        scan_status(begun.scan),
        Err(VaultNativeStatus::InvalidHandle)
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
        collecting
            .context
            .lifetime
            .set_deadline_for_test(Instant::now());
    }
    assert!(matches!(
        scan_frame(begun.scan, &first),
        Err(VaultNativeStatus::Expired)
    ));
    assert!(matches!(
        scan_status(begun.scan),
        Err(VaultNativeStatus::InvalidHandle)
    ));
    let replacement = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
        value.context.lifetime.set_deadline_for_test(Instant::now());
    }
    assert!(matches!(
        scan_status(decoded.scan),
        Err(VaultNativeStatus::Expired)
    ));
    let next = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
        value.lifetime.set_deadline_for_test(Instant::now());
    }
    assert!(matches!(
        scan_status(preparing.scan),
        Err(VaultNativeStatus::Expired)
    ));
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::ViewingStale)
    ));
    assert_eq!(cancel_intake(preparing.scan), Ok(()));
    let replacement = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
        value.lifetime.set_deadline_for_test(Instant::now());
    }
    assert!(matches!(scan_status(scan), Err(VaultNativeStatus::Expired)));
    release_pause(&INTAKE_RECEIVE_PAUSE);
    let (result, violations) = worker.join().unwrap();
    assert!(matches!(result, Err(VaultNativeStatus::ViewingStale)));
    assert_eq!(violations, 0);
    assert_eq!(cancel_intake(scan), Ok(()));
    let replacement = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
        value.context.lifetime.set_deadline_for_test(Instant::now());
    }
    assert!(matches!(
        scan_status(awaiting_hidden_ack.scan),
        Err(VaultNativeStatus::Expired)
    ));
    let replacement = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
    assert_eq!(cancel_intake(begun.scan), Err(VaultNativeStatus::Pending));
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let (result, violations) = preparing.join().unwrap();
    assert!(matches!(result, Err(VaultNativeStatus::ViewingStale)));
    assert_eq!(violations, 0);
    assert_eq!(cancel_intake(begun.scan), Ok(()));
}

#[test]
fn full_invalidation_terminally_retires_a_collecting_intake() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, _request, begun) = begin_base();
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Pending
    );
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert!(matches!(
        scan_status(begun.scan),
        Err(VaultNativeStatus::InvalidHandle)
    ));
    assert!(viewing_api::owner().lock().unwrap().closing_round.is_none());
}

#[test]
fn actual_same_round_transparent_graph_reaches_native_review() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let fixture = retained_round_fixture(RetainedRoundCase::LinkedTransparentParent);
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let first_terminal = first.terminal_cancel();
    let first_response = sign_response(first, &selection);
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
        crate::selected_network(),
        selection.account_commitment,
        rounds.manifest,
        1,
        digest,
        vec![SigningRoundRequestChild::new(1, rounds.second)],
    )
    .unwrap();
    let next = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
        assert_eq!(
            accepted.delivery,
            RoundDeliveryState::AwaitingExplicitAcknowledgement
        );
        assert!(viewing.closing_round.is_none());
    }
    assert!(redisplay(first_response).is_ok());
    assert_eq!(terminal_cancel(RoundTerminalCancelToken(terminal)), Ok(()));
    assert_eq!(first_terminal.0, terminal);
}

#[test]
fn scan_reservation_keeps_explicit_policy_and_all_six_limits() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let mut policy = SpendPolicyV2::provisional(crate::selected_network());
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
        assert!(
            matches!(collecting.context.policy, crate::branch_admission::RoundAdmission::Exact(captured) if captured == policy)
        );
        assert_eq!(collecting.context.limits, explicit_limits);
    }
    assert_eq!(cancel_intake(begun.scan), Ok(()));
}

#[test]
fn nondefault_policy_reaches_core_preparation_as_a_typed_failure() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let mut policy = SpendPolicyV2::provisional(crate::selected_network());
    policy.max_review_cbor_bytes = 1;
    let begun = scan_begin(policy, limits()).unwrap();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;
    assert!(matches!(
        acknowledge_hidden(hidden),
        Err(VaultNativeStatus::ResourceLimit)
    ));
    assert_eq!(
        cancel_intake(begun.scan),
        Err(VaultNativeStatus::InvalidHandle)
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
        Err(VaultNativeStatus::InvalidHandle)
    );
    release_pause(&PREPARE_REPLY_PAUSE);
    let round = reviewed(reply.join().unwrap().unwrap());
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
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let unrelated_scan = RoundScanHandle(round.review().0);
    assert!(matches!(
        scan_status(unrelated_scan),
        Err(VaultNativeStatus::InvalidHandle)
    ));
    assert_eq!(
        cancel_intake(unrelated_scan),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert!(review(round.review()).is_ok());
    assert_eq!(conceal_request(round.request_retire()), Ok(()));
}

#[test]
fn next_request_nonfinal_k_plus_one_promotes_only_after_hidden_ack() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let old_retire = first.request_retire();
    let old_response = sign_response(first, &selection);
    let (prior, selected_identity, generation, origin) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        (
            Arc::clone(&accepted.accepted),
            Arc::clone(accepted.selected_identity.as_ref().unwrap()),
            accepted.generation,
            accepted.origin,
        )
    };
    let next = later_request(&rounds);

    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert_eq!(staged.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    assert!(redisplay(old_response).is_ok());
    feed(staged.scan, &next);
    assert!(redisplay(old_response).is_ok());
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    assert!(review(RoundReviewHandle([0; HANDLE_BYTES])).is_err());
    let promoted = reviewed(acknowledge_hidden(hidden).unwrap());
    assert_eq!(promoted.lifetime_kind(), qr_lifetime::QR_LIFETIME_UNTIMED);
    assert_eq!(promoted.terminal_cancel(), terminal);
    assert_ne!(promoted.request_retire(), old_retire);
    assert_eq!(
        conceal_request(old_retire),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert!(redisplay(old_response).is_err());
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        assert!(Arc::ptr_eq(&accepted.accepted, &prior));
        assert!(Arc::ptr_eq(
            accepted.selected_identity.as_ref().unwrap(),
            &selected_identity
        ));
        assert_eq!(accepted.generation, generation);
        assert_eq!(accepted.origin, origin);
    }
    assert!(review(promoted.review()).is_ok());
    assert_eq!(conceal_request(promoted.request_retire()), Ok(()));
}

#[test]
fn next_request_exact_replay_returns_same_pair_without_resigning() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);

    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert_eq!(staged.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        let RoundStagePhase::Intake(phase) = &mut staging.phase else {
            panic!()
        };
        let RoundIntakePhase::Collecting(collecting) = phase.as_mut() else {
            panic!()
        };
        let deadline = Instant::now()
            .checked_add(std::time::Duration::from_secs(2))
            .unwrap();

        collecting.context.deadline = deadline;

        collecting.context.lifetime.set_deadline_for_test(deadline);
    }
    feed(staged.scan, &rounds.first);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    let RoundHiddenOutcome::Replay(replay) = acknowledge_hidden(hidden).unwrap() else {
        panic!("exact predecessor request must replay")
    };
    assert_eq!(replay.response, response);
    assert_eq!(replay.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    assert_eq!(replay.remaining_ms, 0);
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_replay_expiry_retires_the_composite_before_detach() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &rounds.first);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    arm_pause(&REPLAY_FINAL_FENCE_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&REPLAY_FINAL_FENCE_PAUSE);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        staging.predecessor.value.deadline = Instant::now();
        staging
            .predecessor
            .value
            .lifetime
            .set_deadline_for_test(Instant::now());
    }
    release_pause(&REPLAY_FINAL_FENCE_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::Expired)
    ));
    assert!(redisplay(response).is_err());
    assert_eq!(
        terminal_cancel(terminal),
        Err(VaultNativeStatus::InvalidHandle)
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
fn next_request_replay_budget_fence_retires_after_the_outer_expiry_check() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &rounds.first);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        let deadline = Instant::now()
            .checked_add(std::time::Duration::from_millis(100))
            .unwrap();

        staging.predecessor.value.deadline = deadline;

        staging
            .predecessor
            .value
            .lifetime
            .set_deadline_for_test(deadline);
    }
    arm_pause(&REPLAY_BUDGET_FENCE_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&REPLAY_BUDGET_FENCE_PAUSE);
    std::thread::sleep(std::time::Duration::from_millis(150));
    release_pause(&REPLAY_BUDGET_FENCE_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::Expired)
    ));
    assert!(redisplay(response).is_err());
    assert_eq!(
        terminal_cancel(terminal),
        Err(VaultNativeStatus::InvalidHandle)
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
fn next_request_replay_budget_fence_restores_predecessor_after_stage_only_expiry() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let original_deadline = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        responded.value.deadline
    };
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &rounds.first);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        let RoundStagePhase::Intake(phase) = &mut staging.phase else {
            panic!()
        };
        let RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded) = phase.as_mut() else {
            panic!()
        };
        let deadline = Instant::now()
            .checked_add(std::time::Duration::from_millis(100))
            .unwrap();

        decoded.context.deadline = deadline;

        decoded.context.lifetime.set_deadline_for_test(deadline);
    }
    arm_pause(&REPLAY_BUDGET_FENCE_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&REPLAY_BUDGET_FENCE_PAUSE);
    std::thread::sleep(std::time::Duration::from_millis(150));
    release_pause(&REPLAY_BUDGET_FENCE_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::Expired)
    ));
    let owner = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &owner.state else {
        panic!()
    };
    let RoundSession::Responded(responded) = round.as_ref() else {
        panic!()
    };
    assert_eq!(responded.value.deadline, original_deadline);
    drop(owner);
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_cancel_restores_exact_predecessor() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let request_retire = first.request_retire();
    let response = sign_response(first, &selection);
    let (published, selected_identity, generation, origin, deadline) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        let session = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        (
            Arc::clone(&accepted.accepted),
            Arc::clone(accepted.selected_identity.as_ref().unwrap()),
            accepted.generation,
            accepted.origin,
            responded.value.deadline,
        )
    };

    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(matches!(
        scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits()
        ),
        Err(VaultNativeStatus::Pending)
    ));
    assert_eq!(
        mark_delivery_lost(response),
        Err(VaultNativeStatus::Pending)
    );
    assert_eq!(cancel_intake(staged.scan), Ok(()));
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        let session = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        assert!(Arc::ptr_eq(&accepted.accepted, &published));
        assert!(Arc::ptr_eq(
            accepted.selected_identity.as_ref().unwrap(),
            &selected_identity
        ));
        assert_eq!(accepted.generation, generation);
        assert_eq!(accepted.origin, origin);
        assert_eq!(responded.value.deadline, deadline);
        assert_eq!(responded.value.request_retire, request_retire.0);
        assert_eq!(responded.value.terminal_cancel, terminal.0);
    }
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_receiving_cancel_revokes_publication_until_payload_drain() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let fragment = fragments(&later_request(&rounds)).remove(0);
    arm_pause(&INTAKE_RECEIVE_PAUSE);
    let scan = staged.scan;
    let worker = std::thread::spawn(move || scan_frame(scan, &fragment));
    wait_for_pause(&INTAKE_RECEIVE_PAUSE);
    assert_eq!(cancel_intake(scan), Err(VaultNativeStatus::Pending));
    arm_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    release_pause(&INTAKE_RECEIVE_PAUSE);
    wait_for_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_ref() else {
            panic!()
        };
        assert_eq!(Arc::strong_count(&staging.predecessor.value.response), 1);
        drop(owner);
        assert_eq!(viewing_api::owner().lock().unwrap().round_worker_claims, 1);
    }
    assert!(matches!(
        scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits()
        ),
        Err(VaultNativeStatus::Pending)
    ));
    release_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::ViewingStale)
    ));
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_detached_cancel_payload_blocks_terminal_escalation_until_drop() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();

    arm_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
    let scan = staged.scan;
    let cancel = std::thread::spawn(move || cancel_intake(scan));
    wait_for_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
    assert_eq!(viewing_api::owner().lock().unwrap().round_worker_claims, 1);
    assert_eq!(terminal_cancel(terminal), Err(VaultNativeStatus::Pending));
    assert!(matches!(
        scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits()
        ),
        Err(VaultNativeStatus::Pending)
    ));

    arm_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    release_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
    wait_for_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    assert_eq!(viewing_api::owner().lock().unwrap().round_worker_claims, 0);
    assert_eq!(terminal_cancel(terminal), Ok(()));
    let fresh = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    release_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    assert_eq!(cancel.join().unwrap(), Err(VaultNativeStatus::Pending));
    assert_eq!(
        scan_status(fresh.scan).unwrap().phase,
        RoundScanPhase::Collecting
    );
    cancel_intake(fresh.scan).unwrap();
    assert!(redisplay(response).is_err());
}

#[test]
fn next_request_detached_conceal_payload_blocks_global_invalidation_until_drop() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let response = sign_response(first, &selection);
    let _staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let retire = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_ref() else {
            panic!()
        };
        let RoundStagePhase::Intake(phase) = &staging.phase else {
            panic!()
        };
        let RoundIntakePhase::Collecting(collecting) = phase.as_ref() else {
            panic!()
        };
        RoundRequestRetireToken(collecting.context.request_retire)
    };

    arm_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
    let conceal = std::thread::spawn(move || conceal_request(retire));
    wait_for_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
    assert_eq!(viewing_api::owner().lock().unwrap().round_worker_claims, 1);
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Pending
    );
    assert!(matches!(
        scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits()
        ),
        Err(VaultNativeStatus::Pending)
    ));

    arm_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    release_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
    wait_for_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    assert_eq!(viewing_api::owner().lock().unwrap().round_worker_claims, 0);
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    release_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    assert_eq!(conceal.join().unwrap(), Err(VaultNativeStatus::Pending));
    assert!(matches!(
        scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits()
        ),
        Err(VaultNativeStatus::ViewingUnavailable)
    ));
    assert!(redisplay(response).is_err());
}

#[test]
fn next_request_preparing_conceal_revokes_publication_and_restores_live_prior() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &later_request(&rounds));
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let retire = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_ref() else {
            panic!()
        };
        let RoundStagePhase::Preparing(preparing) = &staging.phase else {
            panic!()
        };
        RoundRequestRetireToken(preparing.request_retire)
    };
    assert_eq!(conceal_request(retire), Err(VaultNativeStatus::Pending));
    arm_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    wait_for_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    assert!(matches!(
        scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits()
        ),
        Err(VaultNativeStatus::Pending)
    ));
    release_pause(&STAGE_ROLLBACK_DRAIN_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::ViewingStale)
    ));
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_cancel_after_frame_publication_finalizes_closing_on_normal_worker_finish() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let fragment = fragments(&later_request(&rounds)).remove(0);

    arm_pause(&INTAKE_FRAME_REPLY_PAUSE);
    let scan = staged.scan;
    let worker = std::thread::spawn(move || scan_frame(scan, &fragment));
    wait_for_pause(&INTAKE_FRAME_REPLY_PAUSE);
    assert_eq!(cancel_intake(scan), Err(VaultNativeStatus::Pending));
    release_pause(&INTAKE_FRAME_REPLY_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::ViewingStale)
    ));
    let fresh = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert_eq!(
        scan_status(fresh.scan).unwrap().phase,
        RoundScanPhase::Collecting
    );
    cancel_intake(fresh.scan).unwrap();
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_frame_reply_fence_retires_predecessor_expiry_without_positive_budget() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let fragment = fragments(&later_request(&rounds)).remove(0);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        let deadline = Instant::now()
            .checked_add(std::time::Duration::from_millis(100))
            .unwrap();

        staging.predecessor.value.deadline = deadline;

        staging
            .predecessor
            .value
            .lifetime
            .set_deadline_for_test(deadline);
    }
    arm_pause(&INTAKE_FRAME_REPLY_PAUSE);
    let scan = staged.scan;
    let worker = std::thread::spawn(move || scan_frame(scan, &fragment));
    wait_for_pause(&INTAKE_FRAME_REPLY_PAUSE);
    std::thread::sleep(std::time::Duration::from_millis(150));
    release_pause(&INTAKE_FRAME_REPLY_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::Expired)
    ));
    assert!(redisplay(response).is_err());
    let fresh = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    cancel_intake(fresh.scan).unwrap();
}

#[test]
fn next_request_frame_reply_stage_expiry_restores_the_exact_live_predecessor() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let original_deadline = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        responded.value.deadline
    };
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let fragment = fragments(&later_request(&rounds)).remove(0);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        let RoundStagePhase::Intake(phase) = &mut staging.phase else {
            panic!()
        };
        let RoundIntakePhase::Collecting(collecting) = phase.as_mut() else {
            panic!()
        };
        let deadline = Instant::now()
            .checked_add(std::time::Duration::from_millis(100))
            .unwrap();

        collecting.context.deadline = deadline;

        collecting.context.lifetime.set_deadline_for_test(deadline);
    }
    arm_pause(&INTAKE_FRAME_FINAL_FENCE_PAUSE);
    let scan = staged.scan;
    let worker = std::thread::spawn(move || scan_frame(scan, &fragment));
    wait_for_pause(&INTAKE_FRAME_FINAL_FENCE_PAUSE);
    std::thread::sleep(std::time::Duration::from_millis(150));
    release_pause(&INTAKE_FRAME_FINAL_FENCE_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::Expired)
    ));
    let owner = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &owner.state else {
        panic!()
    };
    let RoundSession::Responded(responded) = round.as_ref() else {
        panic!()
    };
    assert_eq!(responded.value.deadline, original_deadline);
    drop(owner);
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_stale_frame_reply_cannot_retire_a_later_stage() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let fragment = fragments(&later_request(&rounds)).remove(0);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        let RoundStagePhase::Intake(phase) = &mut staging.phase else {
            panic!()
        };
        let RoundIntakePhase::Collecting(collecting) = phase.as_mut() else {
            panic!()
        };
        let deadline = Instant::now()
            .checked_add(std::time::Duration::from_millis(100))
            .unwrap();

        collecting.context.deadline = deadline;

        collecting.context.lifetime.set_deadline_for_test(deadline);
    }
    arm_pause(&INTAKE_FRAME_REPLY_PAUSE);
    arm_pause(&INTAKE_FRAME_FINAL_FENCE_PAUSE);
    let scan = staged.scan;
    let worker = std::thread::spawn(move || scan_frame(scan, &fragment));
    wait_for_pause(&INTAKE_FRAME_REPLY_PAUSE);
    assert_eq!(cancel_intake(scan), Err(VaultNativeStatus::Pending));
    release_pause(&INTAKE_FRAME_REPLY_PAUSE);
    wait_for_pause(&INTAKE_FRAME_FINAL_FENCE_PAUSE);
    let later = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    std::thread::sleep(std::time::Duration::from_millis(150));
    release_pause(&INTAKE_FRAME_FINAL_FENCE_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::ViewingStale)
    ));
    assert_eq!(
        scan_status(later.scan).unwrap().phase,
        RoundScanPhase::Collecting
    );
    cancel_intake(later.scan).unwrap();
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_predecessor_expiry_escalates_a_live_closing_composite() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();

    arm_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
    let scan = staged.scan;
    let cancel = std::thread::spawn(move || cancel_intake(scan));
    wait_for_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        staging.predecessor.value.deadline = Instant::now();
        staging
            .predecessor
            .value
            .lifetime
            .set_deadline_for_test(Instant::now());
    }
    assert!(matches!(
        scan_status(staged.scan),
        Err(VaultNativeStatus::Expired)
    ));
    assert!(matches!(
        scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits()
        ),
        Err(VaultNativeStatus::Pending)
    ));
    release_pause(&STAGE_DETACHED_PAYLOAD_DROP_PAUSE);
    assert_eq!(cancel.join().unwrap(), Err(VaultNativeStatus::Pending));
    assert_eq!(viewing_api::owner().lock().unwrap().round_worker_claims, 0);
    assert!(redisplay(response).is_err());
    assert_eq!(terminal_cancel(terminal), Ok(()));
    let fresh = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    cancel_intake(fresh.scan).unwrap();
}

#[test]
fn next_request_stage_expiry_restores_live_predecessor_with_original_deadline() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let original_deadline = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(value) = round.as_ref() else {
            panic!()
        };
        value.value.deadline
    };
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(value) = round.as_mut() else {
            panic!()
        };
        let RoundStagePhase::Intake(phase) = &mut value.phase else {
            panic!()
        };
        let RoundIntakePhase::Collecting(value) = phase.as_mut() else {
            panic!()
        };
        value.context.deadline = Instant::now();
        value.context.lifetime.set_deadline_for_test(Instant::now());
    }
    assert!(matches!(
        scan_status(staged.scan),
        Err(VaultNativeStatus::Expired)
    ));
    let owner = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &owner.state else {
        panic!()
    };
    let RoundSession::Responded(value) = round.as_ref() else {
        panic!()
    };
    assert_eq!(value.value.deadline, original_deadline);
    drop(owner);
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_preparing_expiry_restores_only_the_exact_live_predecessor() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let (prefix, identity, deadline) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        (
            Arc::clone(&accepted.accepted),
            Arc::clone(accepted.selected_identity.as_ref().unwrap()),
            responded.value.deadline,
        )
    };
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &later_request(&rounds));
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        let RoundStagePhase::Intake(phase) = &mut staging.phase else {
            panic!()
        };
        let RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded) = phase.as_mut() else {
            panic!()
        };
        let deadline = Instant::now()
            .checked_add(std::time::Duration::from_millis(200))
            .unwrap();

        decoded.context.deadline = deadline;

        decoded.context.lifetime.set_deadline_for_test(deadline);
    }
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
    std::thread::sleep(std::time::Duration::from_millis(250));
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::Expired)
    ));
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        assert!(Arc::ptr_eq(&accepted.accepted, &prefix));
        assert!(Arc::ptr_eq(
            accepted.selected_identity.as_ref().unwrap(),
            &identity
        ));
        assert_eq!(responded.value.deadline, deadline);
    }
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_predecessor_expiry_drains_stage_and_response_once() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(value) = round.as_mut() else {
            panic!()
        };
        value.predecessor.value.deadline = Instant::now();
        value
            .predecessor
            .value
            .lifetime
            .set_deadline_for_test(Instant::now());
        let RoundStagePhase::Intake(phase) = &mut value.phase else {
            panic!()
        };
        let RoundIntakePhase::Collecting(stage) = phase.as_mut() else {
            panic!()
        };
        stage.context.deadline = Instant::now();
        stage.context.lifetime.set_deadline_for_test(Instant::now());
    }
    assert!(matches!(
        scan_status(staged.scan),
        Err(VaultNativeStatus::Expired)
    ));
    assert!(redisplay(response).is_err());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_precommit_fences_prefer_predecessor_expiry() {
    let _guard = crate::lock_process_owner_for_test();
    for boundary in 0..3 {
        let selection = install_base_selection();
        let rounds = independent_rounds();
        let first_scan = scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let first = complete_intake(first_scan.scan, &rounds.first);
        let terminal = first.terminal_cancel();
        let response = sign_response(first, &selection);
        let staged = scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        if boundary == 2 {
            feed(staged.scan, &later_request(&rounds));
        }
        {
            let mut owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Round(round) = &mut owner.state else {
                panic!()
            };
            let RoundSession::Staging(staging) = round.as_mut() else {
                panic!()
            };
            staging.predecessor.value.deadline = Instant::now();
            staging
                .predecessor
                .value
                .lifetime
                .set_deadline_for_test(Instant::now());
            assert!(!stage_phase_lifetime(&staging.phase).is_expired());
        }
        let result = match boundary {
            0 => scan_status(staged.scan).map(|_| ()),
            1 => scan_frame(staged.scan, &fragments(&later_request(&rounds))[0]).map(|_| ()),
            2 => camera_stopped(staged.scan).map(|_| ()),
            _ => unreachable!(),
        };
        assert_eq!(result, Err(VaultNativeStatus::Expired));
        assert!(redisplay(response).is_err());
        assert_eq!(terminal_cancel(terminal), Ok(()));
        drop(selection);
    }
}

#[test]
fn next_request_final_distinct_round_zero_replaces_only_after_full_preparation() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let first_request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &first_request);
    let old_terminal = first.terminal_cancel();
    let old_retire = first.request_retire();
    let old_response = sign_response(first, &selection);
    let replacement = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(staged.staged_final_candidate);
    assert_eq!(staged.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    feed(staged.scan, &replacement);
    assert!(redisplay(old_response).is_ok());
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    let RoundHiddenOutcome::ReviewedReplacement(promoted) = acknowledge_hidden(hidden).unwrap()
    else {
        panic!("both-untimed final candidate must publish a replacement")
    };
    assert_ne!(promoted.terminal_cancel(), old_terminal);
    assert_eq!(
        conceal_request(old_retire),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert!(redisplay(old_response).is_err());
    assert_eq!(
        terminal_cancel(old_terminal),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert!(review(promoted.review()).is_ok());
    assert_eq!(conceal_request(promoted.request_retire()), Ok(()));
}

#[test]
fn next_request_nonfinal_promotion_counts_predecessor_until_off_lock_drop() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let response_payload = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        Arc::downgrade(&responded.value.response)
    };
    let next = later_request(&rounds);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &next);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    arm_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    assert!(response_payload.upgrade().is_some());
    assert_eq!(terminal_cancel(terminal), Err(VaultNativeStatus::Pending));
    release_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let outcome = worker.join().unwrap().unwrap();
    assert!(matches!(
        outcome,
        RoundHiddenOutcome::Reviewed(_) | RoundHiddenOutcome::ReviewedReplacement(_)
    ));
    assert!(response_payload.upgrade().is_none());
    assert_eq!(terminal_cancel(terminal), Ok(()));
    assert!(redisplay(response).is_err());
}

#[test]
fn next_request_final_replacement_counts_old_response_and_prefix_until_drop() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let first_request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &first_request);
    let old_terminal = first.terminal_cancel();
    let old_response = sign_response(first, &selection);
    let (response_payload, old_prefix) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        (
            Arc::downgrade(&responded.value.response),
            Arc::downgrade(&accepted.accepted),
        )
    };
    let replacement = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let ready = feed_ready(staged.scan, &replacement);
    assert_eq!(ready.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    assert_eq!(ready.remaining_ms, 0);
    let hidden = camera_stopped(staged.scan).unwrap();
    assert_eq!(hidden.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    assert_eq!(hidden.remaining_ms, 0);
    let hidden = hidden.hidden;
    arm_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    assert!(response_payload.upgrade().is_some());
    assert!(old_prefix.upgrade().is_some());
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Pending
    );
    release_pause(&PUBLICATION_RETIREMENT_DROP_PAUSE);
    let replacement = reviewed(worker.join().unwrap().unwrap());
    assert!(response_payload.upgrade().is_none());
    assert!(old_prefix.upgrade().is_none());
    assert_ne!(old_terminal, replacement.terminal_cancel());
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert!(redisplay(old_response).is_err());
}

#[test]
fn final_replacement_promotes_untimed_policy_captured_at_scan_admission() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let first_request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &first_request);
    assert_eq!(first.lifetime_kind(), qr_lifetime::QR_LIFETIME_TIMED);
    let _response = sign_response(first, &selection);

    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_UNTIMED).status,
        VaultNativeStatus::Ok
    );
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert_eq!(staged.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    assert!(staged.staged_final_candidate);
    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let replacement = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    let ready = feed_ready(staged.scan, &replacement);
    assert_eq!(ready.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    assert_eq!(ready.remaining_ms, 0);
    let hidden = camera_stopped(staged.scan).unwrap();
    assert_eq!(hidden.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    assert_eq!(hidden.remaining_ms, 0);
    let hidden = hidden.hidden;
    let RoundHiddenOutcome::ReviewedReplacement(replacement) = acknowledge_hidden(hidden).unwrap()
    else {
        panic!("distinct final replacement must be classified explicitly")
    };
    assert_eq!(
        replacement.lifetime_kind(),
        qr_lifetime::QR_LIFETIME_UNTIMED
    );
    assert_eq!(replacement.remaining_ms(), 0);
    assert_eq!(terminal_cancel(replacement.terminal_cancel()), Ok(()));
}

#[test]
fn final_replacement_promotes_timed_policy_captured_at_scan_admission() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let first_request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &first_request);
    assert_eq!(first.lifetime_kind(), qr_lifetime::QR_LIFETIME_UNTIMED);
    let _response = sign_response(first, &selection);

    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert_eq!(staged.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    assert!(staged.staged_final_candidate);
    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_UNTIMED).status,
        VaultNativeStatus::Ok
    );
    let replacement = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    let ready = feed_ready(staged.scan, &replacement);
    assert_eq!(ready.lifetime_kind, qr_lifetime::QR_LIFETIME_TIMED);
    assert!(ready.remaining_ms > 0);
    let hidden = camera_stopped(staged.scan).unwrap();
    assert_eq!(hidden.lifetime_kind, qr_lifetime::QR_LIFETIME_TIMED);
    assert!(hidden.remaining_ms > 0);
    let hidden = hidden.hidden;
    let RoundHiddenOutcome::ReviewedReplacement(replacement) = acknowledge_hidden(hidden).unwrap()
    else {
        panic!("distinct final replacement must be classified explicitly")
    };
    assert_eq!(replacement.lifetime_kind(), qr_lifetime::QR_LIFETIME_TIMED);
    assert!(replacement.remaining_ms() > 0);
    assert_eq!(terminal_cancel(replacement.terminal_cancel()), Ok(()));
}

#[test]
fn final_candidate_both_timed_uses_the_later_admission_and_fresh_replacement() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let first_request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &first_request);
    let _response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(staged.staged_final_candidate);
    assert_eq!(staged.lifetime_kind, qr_lifetime::QR_LIFETIME_TIMED);
    {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_ref() else {
            panic!()
        };
        assert_eq!(staging_lifetime(staging), staging.fresh_lifetime);
        assert!(
            staging.fresh_lifetime.deadline().unwrap()
                >= staging.predecessor.value.lifetime.deadline().unwrap()
        );
    }
    let replacement = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    feed(staged.scan, &replacement);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    let RoundHiddenOutcome::ReviewedReplacement(replacement) = acknowledge_hidden(hidden).unwrap()
    else {
        panic!("both-timed final candidate must publish a replacement")
    };
    assert_eq!(replacement.lifetime_kind(), qr_lifetime::QR_LIFETIME_TIMED);
    assert!(replacement.remaining_ms() > 0);
    assert_eq!(terminal_cancel(replacement.terminal_cancel()), Ok(()));
}

#[test]
fn final_candidate_replay_survives_expired_fresh_timed_policy() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &request);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(staged.staged_final_candidate);
    assert_eq!(staged.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        staging.fresh_lifetime.set_deadline_for_test(Instant::now());
    }
    feed(staged.scan, &request);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    let RoundHiddenOutcome::Replay(replay) = acknowledge_hidden(hidden).unwrap() else {
        panic!("fresh expiry must not close an eligible predecessor replay")
    };
    assert_eq!(replay.response, response);
    assert_eq!(replay.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    assert_eq!(replay.remaining_ms, 0);
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn final_candidate_replay_reports_the_predecessor_lifetime_after_classification() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &request);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);

    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_UNTIMED).status,
        VaultNativeStatus::Ok
    );
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(staged.staged_final_candidate);
    assert_eq!(staged.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);

    let ready = feed_ready(staged.scan, &request);
    assert_eq!(ready.lifetime_kind, qr_lifetime::QR_LIFETIME_TIMED);
    assert!(ready.remaining_ms > 0);
    let hidden = camera_stopped(staged.scan).unwrap();
    assert_eq!(hidden.lifetime_kind, qr_lifetime::QR_LIFETIME_TIMED);
    assert!(hidden.remaining_ms > 0);
    let RoundHiddenOutcome::Replay(replay) = acknowledge_hidden(hidden.hidden).unwrap() else {
        panic!("exact final request must replay")
    };
    assert_eq!(replay.response, response);
    assert_eq!(replay.lifetime_kind, qr_lifetime::QR_LIFETIME_TIMED);
    assert!(replay.remaining_ms > 0);
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn expired_fresh_replacement_rolls_back_to_the_eligible_predecessor() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let first_request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &first_request);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let replacement = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    feed(staged.scan, &replacement);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        staging.fresh_lifetime.set_deadline_for_test(Instant::now());
    }
    assert!(matches!(
        camera_stopped(staged.scan),
        Err(VaultNativeStatus::Expired)
    ));
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn final_replacement_can_handoff_after_predecessor_expires_during_preparation() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let first_request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &first_request);
    let old_response = sign_response(first, &selection);

    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_UNTIMED).status,
        VaultNativeStatus::Ok
    );
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let replacement = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    feed(staged.scan, &replacement);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    {
        let deadline = Instant::now()
            .checked_add(std::time::Duration::from_millis(200))
            .unwrap();
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        staging
            .predecessor
            .value
            .lifetime
            .set_deadline_for_test(deadline);
        let RoundStagePhase::Intake(phase) = &mut staging.phase else {
            panic!()
        };
        let RoundIntakePhase::AwaitingHiddenAcknowledgement(decoded) = phase.as_mut() else {
            panic!()
        };
        decoded.context.deadline = deadline;
        decoded.context.lifetime.set_deadline_for_test(deadline);
    }
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
    std::thread::sleep(std::time::Duration::from_millis(250));
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let RoundHiddenOutcome::ReviewedReplacement(replacement) = worker.join().unwrap().unwrap()
    else {
        panic!("replacement must retain its fresh lifetime through predecessor expiry")
    };
    assert_eq!(
        replacement.lifetime_kind(),
        qr_lifetime::QR_LIFETIME_UNTIMED
    );
    assert!(redisplay(old_response).is_err());
    assert_eq!(terminal_cancel(replacement.terminal_cancel()), Ok(()));
}

#[test]
fn final_replacement_scan_survives_expired_timed_predecessor_with_untimed_admission() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
        VaultNativeStatus::Ok
    );
    let first_request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &first_request);
    let old_response = sign_response(first, &selection);

    assert_eq!(
        qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_UNTIMED).status,
        VaultNativeStatus::Ok
    );
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(staged.staged_final_candidate);
    assert_eq!(staged.lifetime_kind, qr_lifetime::QR_LIFETIME_UNTIMED);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        staging
            .predecessor
            .value
            .lifetime
            .set_deadline_for_test(Instant::now());
    }
    assert_eq!(
        scan_status(staged.scan).unwrap().lifetime_kind,
        qr_lifetime::QR_LIFETIME_UNTIMED
    );
    let replacement = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    feed(staged.scan, &replacement);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    let RoundHiddenOutcome::ReviewedReplacement(replacement) = acknowledge_hidden(hidden).unwrap()
    else {
        panic!("expired predecessor must not close a viable replacement scan")
    };
    assert_eq!(
        replacement.lifetime_kind(),
        qr_lifetime::QR_LIFETIME_UNTIMED
    );
    assert!(redisplay(old_response).is_err());
    assert_eq!(terminal_cancel(replacement.terminal_cancel()), Ok(()));
}

#[test]
fn next_request_predecessor_expiry_at_promotion_fence_publishes_nothing() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let next = later_request(&rounds);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &next);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    arm_pause(&PREPARE_FINAL_FENCE_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&PREPARE_FINAL_FENCE_PAUSE);
    {
        let mut owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &mut owner.state else {
            panic!()
        };
        let RoundSession::Staging(staging) = round.as_mut() else {
            panic!()
        };
        staging.predecessor.value.deadline = Instant::now();
        staging
            .predecessor
            .value
            .lifetime
            .set_deadline_for_test(Instant::now());
    }
    release_pause(&PREPARE_FINAL_FENCE_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::Expired)
    ));
    assert!(review(RoundReviewHandle([0; HANDLE_BYTES])).is_err());
    assert!(redisplay(response).is_err());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_full_identity_classification_rejects_every_partial_match() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let _response = sign_response(first, &selection);
    let prior = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        responded.value.binding.request
    };
    let changed = [
        RoundRequestIdentity {
            operation_id: LogicalOperationId::new([1; 32]),
            ..prior
        },
        RoundRequestIdentity {
            network: match prior.network {
                NetworkId::Mainnet => NetworkId::Testnet,
                NetworkId::Testnet => NetworkId::Mainnet,
            },
            ..prior
        },
        RoundRequestIdentity {
            account_commitment: AccountCommitment([2; 32]),
            ..prior
        },
        RoundRequestIdentity {
            manifest_digest: vault_protocol::logical_manifest::LogicalManifestDigest::new([3; 32]),
            ..prior
        },
        RoundRequestIdentity {
            round_index: prior.round_index + 1,
            ..prior
        },
        RoundRequestIdentity {
            expected_prefix: Some(AcceptedPrefixDigest::new([4; 32])),
            ..prior
        },
        RoundRequestIdentity {
            round_digest: vault_protocol::signing_round::SigningRoundDigest::new([5; 32]),
            ..prior
        },
        RoundRequestIdentity {
            first_ordinal: prior.first_ordinal + 1,
            ..prior
        },
        RoundRequestIdentity {
            end_ordinal: prior.end_ordinal + 1,
            ..prior
        },
    ];
    let owner = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &owner.state else {
        panic!()
    };
    let RoundSession::Responded(responded) = round.as_ref() else {
        panic!()
    };
    assert_eq!(
        classify_staged_request(responded, prior),
        Ok(RoundRequestClassification::Replay)
    );
    for identity in changed {
        assert_ne!(
            classify_staged_request(responded, identity),
            Ok(RoundRequestClassification::Replay)
        );
    }
    drop(owner);
    terminal_cancel(terminal).unwrap();
}

#[test]
fn next_request_effect_equivalent_replacement_is_reviewed_instead_of_replayed() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let original = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &original);
    let terminal = first.terminal_cancel();
    let old_response = sign_response(first, &selection);
    let original_child = original.children()[0].request();
    let alternate = SigningRequest::new(
        RequestId::new([0xef; 32]),
        original_child.network,
        original_child.account_commitment,
        original_child.pczt().to_vec(),
    )
    .unwrap();
    let same_operation_manifest = LogicalSigningManifest::new(
        original.operation_id(),
        crate::selected_network(),
        selection.account_commitment,
        vec![LogicalManifestChild::new(
            0,
            alternate.request_id,
            alternate.request_digest,
        )],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )
    .unwrap();
    let same_operation = SigningRoundRequest::round_zero(
        same_operation_manifest,
        vec![SigningRoundRequestChild::new(0, alternate.clone())],
    )
    .unwrap();
    let rejected = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let rejected_fragments = fragments(&same_operation);
    for fragment in &rejected_fragments[..rejected_fragments.len() - 1] {
        scan_frame(rejected.scan, fragment).unwrap();
    }
    assert!(matches!(
        scan_frame(rejected.scan, rejected_fragments.last().unwrap()),
        Err(VaultNativeStatus::BindingMismatch)
    ));
    assert!(redisplay(old_response).is_ok());
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new([0xee; 32]),
        crate::selected_network(),
        selection.account_commitment,
        vec![LogicalManifestChild::new(
            0,
            alternate.request_id,
            alternate.request_digest,
        )],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )
    .unwrap();
    let request = SigningRoundRequest::round_zero(
        manifest,
        vec![SigningRoundRequestChild::new(0, alternate)],
    )
    .unwrap();
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &request);
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    let RoundHiddenOutcome::ReviewedReplacement(reviewed) = acknowledge_hidden(hidden).unwrap()
    else {
        panic!("effect-equivalent replacement must be classified as replacement")
    };
    assert!(redisplay(old_response).is_err());
    assert_ne!(reviewed.terminal_cancel(), terminal);
    conceal_request(reviewed.request_retire()).unwrap();
}

#[test]
fn next_request_delivery_loss_is_pending_while_staged_and_exact_after_rollback() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let wrong = RoundResponseHandle {
        handle: response.acknowledgement,
        acknowledgement: response.handle,
    };
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert_eq!(
        mark_delivery_lost(wrong),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert_eq!(
        mark_delivery_lost(response),
        Err(VaultNativeStatus::Pending)
    );
    assert_eq!(cancel_intake(staged.scan), Ok(()));
    assert_eq!(
        mark_delivery_lost(response),
        Ok(RoundDeliveryState::DeliveryLost)
    );
    assert!(redisplay(response).is_err());
    assert_eq!(terminal_cancel(terminal), Ok(()));
}

#[test]
fn next_request_promotion_makes_old_and_wrong_delivery_pairs_stale() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let old = sign_response(first, &selection);
    let wrong = RoundResponseHandle {
        handle: old.acknowledgement,
        acknowledgement: old.handle,
    };
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &later_request(&rounds));
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    let reviewed = reviewed(acknowledge_hidden(hidden).unwrap());
    assert_eq!(
        mark_delivery_lost(old),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert_eq!(
        mark_delivery_lost(wrong),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert_eq!(reviewed.terminal_cancel(), terminal);
    assert!(review(reviewed.review()).is_ok());
    assert_eq!(conceal_request(reviewed.request_retire()), Ok(()));
}

#[test]
fn next_request_lifecycle_invalidation_drains_staged_predecessor_and_payload() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let response = sign_response(first, &selection);
    let (response_payload, prefix) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        (
            Arc::downgrade(&responded.value.response),
            Arc::downgrade(&accepted.accepted),
        )
    };
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let fragment = fragments(&later_request(&rounds)).remove(0);
    scan_frame(staged.scan, &fragment).unwrap();
    arm_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    let worker = std::thread::spawn(|| crate::vault_viewing_invalidate());
    wait_for_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    assert!(response_payload.upgrade().is_some());
    assert!(prefix.upgrade().is_some());
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Pending
    );
    release_pause(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
    assert_eq!(worker.join().unwrap(), VaultNativeStatus::Pending);
    assert!(response_payload.upgrade().is_none());
    assert!(prefix.upgrade().is_none());
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert!(redisplay(response).is_err());
}

#[test]
fn next_request_projection_failure_restores_the_exact_live_predecessor() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let retire = first.request_retire();
    let response = sign_response(first, &selection);
    let (published, selected_identity, generation, origin, deadline) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        (
            Arc::clone(&accepted.accepted),
            Arc::clone(accepted.selected_identity.as_ref().unwrap()),
            accepted.generation,
            accepted.origin,
            responded.value.deadline,
        )
    };
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &later_request(&rounds));
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    crate::spend_api::fail_next_round_projection(
        crate::spend_api::RoundProjectionTestFault::Reserve,
    );
    assert!(matches!(
        acknowledge_hidden(hidden),
        Err(VaultNativeStatus::ResourceLimit)
    ));
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        assert!(Arc::ptr_eq(&accepted.accepted, &published));
        assert!(Arc::ptr_eq(
            accepted.selected_identity.as_ref().unwrap(),
            &selected_identity
        ));
        assert_eq!(accepted.generation, generation);
        assert_eq!(accepted.origin, origin);
        assert_eq!(responded.value.deadline, deadline);
        assert_eq!(responded.value.request_retire, retire.0);
        assert_eq!(responded.value.terminal_cancel, terminal.0);
        assert!(viewing.closing_round.is_none());
        assert_eq!(viewing.round_worker_claims, 0);
    }
    assert!(redisplay(response).is_ok());
    terminal_cancel(terminal).unwrap();
}

pub(crate) fn abi_next_request_successor() -> (
    RoundScanBegin,
    Vec<String>,
    RoundResponseHandle,
    RoundTerminalCancelToken,
) {
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let next = later_request(&rounds);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (staged, fragments(&next), response, terminal)
}

pub(crate) fn abi_next_request_replay() -> (
    RoundScanBegin,
    Vec<String>,
    RoundResponseHandle,
    RoundTerminalCancelToken,
) {
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (staged, fragments(&rounds.first), response, terminal)
}

pub(crate) fn abi_next_request_replacement() -> (
    RoundScanBegin,
    Vec<String>,
    RoundResponseHandle,
    RoundTerminalCancelToken,
) {
    let selection = install_base_selection();
    let first_request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &first_request);
    let terminal = first.terminal_cancel();
    let response = sign_response(first, &selection);
    let replacement = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (staged, fragments(&replacement), response, terminal)
}

#[test]
fn malformed_transport_and_concurrent_begin_retire_only_the_exact_scan() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(matches!(
        scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits()
        ),
        Err(VaultNativeStatus::Pending)
    ));
    assert!(matches!(
        scan_frame(
            begun.scan,
            &format!(
                "ur:{}/invalid",
                vault_protocol::UrMessageType::RoundRequest.as_str()
            )
        ),
        Err(VaultNativeStatus::InvalidInput)
    ));
    assert!(matches!(
        scan_status(begun.scan),
        Err(VaultNativeStatus::InvalidHandle)
    ));
}

#[test]
fn unknown_round_request_family_is_distinct_from_malformed_known_family() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert!(matches!(
        scan_frame(begun.scan, "ur:future-request/invalid"),
        Err(VaultNativeStatus::UnsupportedRequest)
    ));
    assert!(matches!(
        scan_status(begun.scan),
        Err(VaultNativeStatus::InvalidHandle)
    ));
}

#[test]
fn closed_round_stream_refusal_checks_identity_before_continuation() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let next = app_fixture_request("base-owned-transparent-two-round", 1);
    let foreign_network = match next.network() {
        NetworkId::Mainnet => NetworkId::Testnet,
        NetworkId::Testnet => NetworkId::Mainnet,
    };
    let foreign_account = vault_protocol::AccountCommitment([0x42; 32]);
    assert_ne!(foreign_account, next.account_commitment());
    for (network, account, expected) in [
        (
            foreign_network,
            next.account_commitment(),
            VaultNativeStatus::NetworkMismatch,
        ),
        (
            next.network(),
            foreign_account,
            VaultNativeStatus::BindingMismatch,
        ),
        (
            next.network(),
            next.account_commitment(),
            VaultNativeStatus::RoundContinuationUnavailable,
        ),
    ] {
        let children = next
            .children()
            .iter()
            .map(|child| {
                SigningRoundRequestChild::new(
                    child.global_ordinal(),
                    SigningRequest::new(
                        child.request().request_id,
                        network,
                        account,
                        child.request().pczt().to_vec(),
                    )
                    .unwrap(),
                )
            })
            .collect();
        let request = SigningRoundRequest::later(
            next.operation_id(),
            network,
            account,
            next.manifest_digest(),
            next.round_index(),
            next.expected_prefix_digest().unwrap(),
            children,
        )
        .unwrap();
        let scan = scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let frames = fragments_with_size(&request, 200);
        for frame in &frames[..frames.len() - 1] {
            assert!(matches!(
                scan_frame(scan.scan, frame).unwrap().status,
                RoundScanFrameStatus::Incomplete { .. }
            ));
        }
        assert!(
            matches!(scan_frame(scan.scan, frames.last().unwrap()), Err(status) if status == expected)
        );
        assert!(matches!(
            scan_status(scan.scan),
            Err(VaultNativeStatus::InvalidHandle)
        ));
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.accepted_round.is_none());
        assert!(viewing.closing_round.is_none());
        assert_eq!(viewing.round_worker_claims, 0);
    }
}

#[test]
fn removed_version_key_is_invalid_and_unknown_protocol_kind_keeps_status_23() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    // Both old numeric version values are invalid in the versionless body.
    // These public maps include the transport CRC32; neither may enter review.
    for (kind, fragment, expected) in [
        (
            "vv-round-request",
            "oeadaobdaemwasgydn",
            VaultNativeStatus::InvalidInput,
        ),
        (
            "vv-round-request",
            "oeadadbdaemtgwwsjp",
            VaultNativeStatus::InvalidInput,
        ),
        (
            "vv-future-round-request",
            "public",
            VaultNativeStatus::UnsupportedVersion,
        ),
    ] {
        let begun = scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        let fragment = format!("ur:{kind}/{fragment}");
        assert_eq!(
            scan_frame(begun.scan, &fragment).err(),
            Some(expected),
            "{kind}"
        );
        assert!(matches!(
            scan_status(begun.scan),
            Err(VaultNativeStatus::InvalidHandle)
        ));
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
    }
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
    assert_eq!(
        crate::vault_viewing_invalidate(),
        VaultNativeStatus::Pending
    );
    release_pause(&INTAKE_RECEIVE_PAUSE);
    let (result, violations) = receiving.join().unwrap();
    assert!(matches!(result, Err(VaultNativeStatus::ViewingStale)));
    assert_eq!(violations, 0);
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
}

#[test]
fn hidden_context_close_terminally_retires_active_intake() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_nfkd_hidden_selection();
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let close = crate::vault_passphrase_context_close_begin();
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_passphrase_context_close_commit(close.close),
        VaultNativeStatus::Ok
    );
    assert!(matches!(
        scan_status(begun.scan),
        Err(VaultNativeStatus::InvalidHandle)
    ));
    assert_eq!(
        crate::vault_passphrase_context_status().kind,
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

    let before_stop = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(before_stop.scan, &request);
    assert_eq!(cancel_intake(before_stop.scan), Ok(()));

    let before_hidden_ack = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
        Err(VaultNativeStatus::InvalidHandle)
    ));
}

#[test]
fn projection_schema3_freezes_exact_empty_transparent_member_before_publication() {
    let _guard = crate::lock_process_owner_for_test();
    let (_selection, request, begun) = begin_base();
    let round = complete_intake(begun.scan, &request);
    let snapshot = review(round.review()).unwrap();
    let projection: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    assert_eq!(projection["schema_version"], 2);
    assert_eq!(projection["profile"], "signing_round_v1");
    assert_eq!(
        projection["content"]["members"].as_array().unwrap().len(),
        1
    );
    assert_eq!(projection["content"]["members"][0]["global_ordinal"], 0);
    assert_eq!(
        projection["content"]["members"][0]["review"]["schema_version"],
        3
    );
    assert_eq!(
        projection["content"]["members"][0]["review"]["transparent_inputs"],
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
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let round = complete_intake(begun.scan, &request);
    let snapshot = review(round.review()).unwrap();
    let projection: serde_json::Value = serde_json::from_slice(snapshot.review_json()).unwrap();
    let inputs = projection["content"]["members"][0]["review"]["transparent_inputs"]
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
    assert!(redisplay(response).is_ok());
    assert_eq!(terminal_cancel(round.terminal_cancel()), Ok(()));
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
        Err(VaultNativeStatus::Pending)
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
            VaultNativeStatus::ResourceLimit,
        ),
        (
            crate::spend_api::RoundProjectionTestFault::Write,
            VaultNativeStatus::ResponseLimit,
        ),
    ] {
        let begun = scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        feed(begun.scan, &request);
        let hidden = camera_stopped(begun.scan).unwrap().hidden;
        crate::spend_api::fail_next_round_projection(fault);
        assert!(matches!(acknowledge_hidden(hidden), Err(status) if status == expected));
        assert!(matches!(
            scan_status(begun.scan),
            Err(VaultNativeStatus::InvalidHandle)
        ));

        let replacement = scan_begin(
            SpendPolicyV2::provisional(crate::selected_network()),
            limits(),
        )
        .unwrap();
        assert_eq!(cancel_intake(replacement.scan), Ok(()));
    }
}

#[test]
fn next_request_projected_response_limit_restores_the_exact_live_predecessor() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let retire = first.request_retire();
    let response = sign_response(first, &selection);
    let (published, selected_identity, generation, origin, deadline) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        (
            Arc::clone(&accepted.accepted),
            Arc::clone(accepted.selected_identity.as_ref().unwrap()),
            accepted.generation,
            accepted.origin,
            responded.value.deadline,
        )
    };
    let staged = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(staged.scan, &later_request(&rounds));
    let hidden = camera_stopped(staged.scan).unwrap().hidden;
    // Raw geometry override exercises the refusal path; this is not an
    // encoded current-schema fixture or an authorization-valid response.
    let over_limit_geometry = (12_798, 33);

    PROJECTED_RESPONSE_GEOMETRY_OVERRIDE.with(|value| value.replace(Some(over_limit_geometry)));
    assert!(matches!(
        acknowledge_hidden(hidden),
        Err(VaultNativeStatus::ResponseLimit)
    ));
    {
        let viewing = viewing_api::owner().lock().unwrap();
        let accepted = viewing.accepted_round.as_ref().unwrap();
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!()
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!()
        };
        assert!(Arc::ptr_eq(&accepted.accepted, &published));
        assert!(Arc::ptr_eq(
            accepted.selected_identity.as_ref().unwrap(),
            &selected_identity
        ));
        assert_eq!(accepted.generation, generation);
        assert_eq!(accepted.origin, origin);
        assert_eq!(responded.value.deadline, deadline);
        assert_eq!(responded.value.request_retire, retire.0);
        assert_eq!(responded.value.terminal_cancel, terminal.0);
        assert!(viewing.closing_round.is_none());
        assert_eq!(viewing.round_worker_claims, 0);
    }
    assert!(redisplay(response).is_ok());
    terminal_cancel(terminal).unwrap();
}

#[test]
fn projection_worker_cannot_publish_after_exact_cancel() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    feed(begun.scan, &request);
    let hidden = camera_stopped(begun.scan).unwrap().hidden;

    arm_pause(&ROUND_PROJECTION_PAUSE);
    let worker = std::thread::spawn(move || acknowledge_hidden(hidden));
    wait_for_pause(&ROUND_PROJECTION_PAUSE);
    assert_eq!(cancel_intake(begun.scan), Err(VaultNativeStatus::Pending));
    release_pause(&ROUND_PROJECTION_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::ViewingStale)
    ));
    assert_eq!(cancel_intake(begun.scan), Ok(()));

    let replacement = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert_eq!(cancel_intake(replacement.scan), Ok(()));
}

#[test]
fn projection_worker_cannot_publish_after_deadline_retirement() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let begun = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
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
        preparing.lifetime.set_deadline_for_test(Instant::now());
    }
    assert!(matches!(
        scan_status(begun.scan),
        Err(VaultNativeStatus::Expired)
    ));
    release_pause(&ROUND_PROJECTION_PAUSE);
    assert!(matches!(
        worker.join().unwrap(),
        Err(VaultNativeStatus::ViewingStale)
    ));
    assert_eq!(cancel_intake(begun.scan), Ok(()));

    let replacement = scan_begin(
        SpendPolicyV2::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    assert_eq!(cancel_intake(replacement.scan), Ok(()));
}

#[test]
fn network_target_cancel_and_fault_preserve_the_exact_retained_response() {
    let _guard = crate::lock_process_owner_for_test();
    let (selection, request, scan) = begin_base();
    let begun = complete_intake(scan.scan, &request);
    let response = sign_response(begun, &selection);
    let (lifetime, prefix) = {
        let viewing = viewing_api::owner().lock().unwrap();
        let session = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &session.state else {
            panic!()
        };
        (
            round.lifetime(),
            viewing
                .accepted_round
                .as_ref()
                .unwrap()
                .accepted
                .prefix
                .digest(),
        )
    };
    let original = redisplay(response).unwrap().metadata().to_vec();
    let namespace = [1; 32];
    let staged =
        unsafe { crate::vault_network_switch_begin(2, namespace.as_ptr(), namespace.len()) };
    assert_eq!(staged.status, VaultNativeStatus::Ok);
    // A malformed shared custody record cannot replace the selected view.
    let mut corrupt = Zeroizing::new(selection.payload.to_vec());
    corrupt[48] ^= 1;
    assert_eq!(
        unsafe {
            crate::vault_network_switch_prepare(staged.token, corrupt.as_ptr(), corrupt.len())
        },
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        crate::vault_network_switch_cancel(staged.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(crate::vault_network_state().network, 1);
    assert_eq!(redisplay(response).unwrap().metadata(), original);
    let viewing = viewing_api::owner().lock().unwrap();
    let session = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &session.state else {
        panic!()
    };
    assert_eq!(round.lifetime(), lifetime);
    assert_eq!(
        viewing
            .accepted_round
            .as_ref()
            .unwrap()
            .accepted
            .prefix
            .digest(),
        prefix
    );
}

#[test]
fn network_activation_waits_for_response_workers_then_retires_the_old_round() {
    let _guard = crate::lock_process_owner_for_test();
    let (selection, request, scan) = begin_base();
    let begun = complete_intake(scan.scan, &request);
    let response = sign_response(begun, &selection);
    let namespace = [1; 32];
    let staged =
        unsafe { crate::vault_network_switch_begin(2, namespace.as_ptr(), namespace.len()) };
    assert_eq!(staged.status, VaultNativeStatus::Ok);
    let target = fixture_tests::public_bip39_vault(NetworkId::Mainnet)
        .protected_payload()
        .unwrap();
    assert_eq!(
        unsafe { crate::vault_network_switch_prepare(staged.token, target.as_ptr(), target.len()) },
        VaultNativeStatus::Ok
    );
    let borrowed = redisplay(response).unwrap();
    assert_eq!(
        crate::vault_network_switch_commit(staged.token),
        VaultNativeStatus::Pending
    );
    assert_eq!(crate::vault_network_state().network, 1);
    drop(borrowed);
    assert_eq!(
        crate::vault_network_switch_commit(staged.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(crate::vault_network_state().network, 2);
    assert!(redisplay(response).is_err());
    assert!(
        viewing_api::owner()
            .lock()
            .unwrap()
            .accepted_round
            .is_none()
    );
}
