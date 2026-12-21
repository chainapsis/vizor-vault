//! Set up round owners and frames for the C ABI tests.

use super::*;

pub(crate) fn abi_begin_and_fragments() -> (RoundScanBegin, Vec<zeroize::Zeroizing<Vec<u8>>>) {
    let (_selection, request, begun) = begin_base();
    (begun, fragments(&request))
}

pub(crate) fn abi_unified_fragments(
    fragment_data_bytes: usize,
) -> Vec<zeroize::Zeroizing<Vec<u8>>> {
    let _selection = install_base_selection();
    let request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    fragments_with_size(&request, fragment_data_bytes)
}

pub(crate) fn abi_unified_single_fragment() -> zeroize::Zeroizing<Vec<u8>> {
    let selection = install_base_selection();
    let child = SigningRequest::new(
        RequestId::new([0xa1; 32]),
        crate::selected_network(),
        selection.account_commitment,
        vec![0],
    )
    .unwrap();
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0xa2; 32]),
        crate::selected_network(),
        selection.account_commitment,
        vec![SigningRoundRequestChild::new(0, child)],
    )
    .unwrap();
    let fragments = fragments_with_size(&request, vault_protocol::MAX_FRAGMENT_DATA_BYTES);
    assert_eq!(fragments.len(), 1);
    fragments.into_iter().next().unwrap()
}

pub(crate) fn abi_begin_fragments_and_record()
-> (RoundScanBegin, Vec<zeroize::Zeroizing<Vec<u8>>>, Vec<u8>) {
    let (selection, request, begun) = begin_base();
    (begun, fragments(&request), selection.payload.to_vec())
}

pub(crate) fn abi_begin_app_fragments_and_record()
-> (RoundScanBegin, Vec<zeroize::Zeroizing<Vec<u8>>>, Vec<u8>) {
    let selection = install_base_selection();
    let request = app_fixture_request("base-ordinary-ironwood", 0);
    let begun = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (
        begun,
        fragments_with_size(&request, 200),
        selection.payload.to_vec(),
    )
}

pub(crate) fn abi_begin_app_owned_transparent_rounds_and_record() -> (
    RoundScanBegin,
    [Vec<zeroize::Zeroizing<Vec<u8>>>; 2],
    Vec<u8>,
) {
    let selection = install_base_selection();
    let first = app_fixture_request("base-owned-transparent-two-round", 0);
    let second = app_fixture_request("base-owned-transparent-two-round", 1);
    let begun = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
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

pub(crate) fn abi_begin_nonfinal_fragments_and_record()
-> (RoundScanBegin, Vec<zeroize::Zeroizing<Vec<u8>>>, Vec<u8>) {
    let selection = install_base_selection();
    let request = independent_rounds().first;
    let begun = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (begun, fragments(&request), selection.payload.to_vec())
}

pub(crate) fn abi_cancel_collecting(scan: RoundScanHandle) {
    cancel_intake(&scan).unwrap();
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

pub(crate) fn abi_next_request_successor() -> (
    RoundScanBegin,
    Vec<zeroize::Zeroizing<Vec<u8>>>,
    RoundResponseHandle,
    RoundTerminalCancelToken,
) {
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(&first, &selection);
    let next = later_request(&rounds);
    let staged = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (staged, fragments(&next), response, terminal.clone())
}

pub(crate) fn abi_next_request_replay() -> (
    RoundScanBegin,
    Vec<zeroize::Zeroizing<Vec<u8>>>,
    RoundResponseHandle,
    RoundTerminalCancelToken,
) {
    let selection = install_base_selection();
    let rounds = independent_rounds();
    let first_scan = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &rounds.first);
    let terminal = first.terminal_cancel();
    let response = sign_response(&first, &selection);
    let staged = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (staged, fragments(&rounds.first), response, terminal.clone())
}

pub(crate) fn abi_next_request_replacement() -> (
    RoundScanBegin,
    Vec<zeroize::Zeroizing<Vec<u8>>>,
    RoundResponseHandle,
    RoundTerminalCancelToken,
) {
    let selection = install_base_selection();
    let first_request = retained_round_fixture(RetainedRoundCase::Ordinary).request;
    let first_scan = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    let first = complete_intake(first_scan.scan, &first_request);
    let terminal = first.terminal_cancel();
    let response = sign_response(&first, &selection);
    let replacement = retained_round_fixture(RetainedRoundCase::SelfPayment).request;
    let staged = scan_begin(
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap();
    (staged, fragments(&replacement), response, terminal.clone())
}
