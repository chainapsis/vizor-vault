//! Build intake requests and exercise scan, preparation, and delivery state.

use super::*;

#[derive(Clone)]
pub(super) struct IndependentRounds {
    pub(super) first: SigningRoundRequest,
    second: SigningRequest,
}

pub(super) fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 64).unwrap()
}

pub(super) fn fragments(request: &SigningRoundRequest) -> Vec<zeroize::Zeroizing<Vec<u8>>> {
    fragments_with_size(request, 80)
}

pub(super) fn fragments_with_size(
    request: &SigningRoundRequest,
    fragment_data_bytes: usize,
) -> Vec<zeroize::Zeroizing<Vec<u8>>> {
    let mut encoder =
        QrFrameEncoder::for_signing_round_request(request, fragment_data_bytes).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_frame().unwrap())
        .collect()
}

pub(super) fn app_fixture_request(case: &str, round: u32) -> SigningRoundRequest {
    let network = match crate::selected_network() {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    };
    let root = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/signing-round-v1")
        .join(network)
        .join(case);
    let read = |index| {
        vizor_vault_test_host::round_fixture::retained_public_request(
            &std::fs::read(root.join(format!("rounds/{index:03}-request.pb"))).unwrap(),
        )
    };
    if case == "base-owned-transparent-two-round" {
        let current = current_public_round_pair(&read(0), &read(1));
        current[round as usize].clone()
    } else {
        assert_eq!(round, 0);
        current_public_round(&read(0))
    }
}

pub(super) fn begin_base() -> (
    fixture_tests::InstalledSelection,
    SigningRoundRequest,
    RoundScanBegin,
) {
    let selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let begun = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (selection, request, begun)
}

pub(super) fn independent_rounds() -> IndependentRounds {
    static ROUNDS: [std::sync::OnceLock<IndependentRounds>; 2] =
        [const { std::sync::OnceLock::new() }; 2];
    ROUNDS[crate::selected_network() as usize - 1]
        .get_or_init(build_independent_rounds)
        .clone()
}

fn build_independent_rounds() -> IndependentRounds {
    let account = retained_round_fixture(RetainedRoundCase::Ordinary)
        .account
        .account_commitment;
    let requests = [0_usize, 1].map(|ordinal| {
        let fixture =
            vizor_vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
                &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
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
    IndependentRounds {
        first: final_one_child_round(first),
        second,
    }
}

pub(super) fn nfkd_hidden_rounds(
    selection: &fixture_tests::InstalledSelection,
) -> IndependentRounds {
    let first = nfkd_hidden_request(selection);
    let seed = hex::decode(concat!(
        "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
        "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
    ))
    .unwrap();
    let fixture =
        vizor_vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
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
    IndependentRounds {
        first: final_one_child_round(first),
        second,
    }
}

pub(in crate::round_api) fn complete_intake(
    scan: RoundScanHandle,
    request: &SigningRoundRequest,
) -> RoundBegin {
    feed(&scan, request);
    let hidden = camera_stopped(&scan).unwrap().hidden;
    reviewed(acknowledge_hidden(&hidden).unwrap())
}

pub(super) fn reviewed(outcome: RoundHiddenOutcome) -> RoundBegin {
    match outcome {
        RoundHiddenOutcome::Reviewed(begin) | RoundHiddenOutcome::ReviewedReplacement(begin) => {
            begin
        }
        RoundHiddenOutcome::Replay(_) => panic!("new intake unexpectedly replayed"),
    }
}

pub(super) fn sign_response(
    begun: &RoundBegin,
    selection: &fixture_tests::InstalledSelection,
) -> RoundResponseHandle {
    let snapshot = review(begun.review()).unwrap();
    let binding = snapshot.review_binding();
    drop(snapshot);
    finish(
        approve(begun.review(), binding, NOW_MS).unwrap().lease,
        selection.payload.as_slice(),
        NOW_MS,
    )
    .unwrap()
    .response
}

pub(super) fn later_request(rounds: &IndependentRounds) -> SigningRoundRequest {
    final_one_child_round(rounds.second.clone())
}

pub(in crate::round_api) fn feed(scan: &RoundScanHandle, request: &SigningRoundRequest) {
    let _ = feed_ready(scan, request);
}

pub(super) fn feed_ready(
    scan: &RoundScanHandle,
    request: &SigningRoundRequest,
) -> RoundScanFrameResult {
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

pub(super) fn arm_pause(pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>) {
    let (state, _) =
        pause.get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    let mut state = state.lock().unwrap();
    *state = SigningPauseState {
        armed: true,
        reached: false,
        released: false,
    };
}

pub(super) fn wait_for_pause(
    pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>,
) {
    let (state, wake) = pause.get().unwrap();
    let mut state = state.lock().unwrap();
    while !state.reached {
        state = wake.wait(state).unwrap();
    }
}

pub(super) fn release_pause(
    pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>,
) {
    let (state, wake) = pause.get().unwrap();
    let mut state = state.lock().unwrap();
    state.released = true;
    wake.notify_all();
}

pub(super) fn assert_reset_pending() {
    let response = crate::reset_bytes(br#"{"op":"reset"}"#);
    let response: serde_json::Value = serde_json::from_slice(&response).unwrap();
    assert_eq!(
        response,
        serde_json::json!({"ok": false, "error": "session_pending"})
    );
}

pub(super) fn prepared_candidate(outcome: RoundPreparationOutcome) -> RoundPreparedBegin {
    match outcome {
        RoundPreparationOutcome::Prepared(value) => value,
        RoundPreparationOutcome::Replay(_) => panic!("candidate expected"),
    }
}

pub(super) fn uncommitted_review_handle() -> RoundReviewHandle {
    let session = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &session.state else {
        panic!("round owner");
    };
    let value = match round.as_ref() {
        RoundSession::Active(active) => match &active.phase {
            ActiveRoundPhase::Preparing(value) => value,
            _ => panic!("preparing owner"),
        },
        RoundSession::Staging(stage) => match &stage.phase {
            RoundStagePhase::Preparing(value) => value,
            _ => panic!("preparing stage"),
        },
        _ => panic!("preparing owner"),
    };
    RoundReviewHandle(value.handle.clone())
}
