//! Closed C adapter for the native signing-round owner.

use std::panic::{AssertUnwindSafe, catch_unwind};

#[cfg(test)]
use std::cell::Cell;

use seal_protocol::MAX_UR_FRAGMENT_BYTES;

use crate::{
    MAX_OUTPUT_BYTES, SealMobileBuffer,
    native_api::{SealNativeStatus, SealNativeToken},
    round_api::{
        self, RoundHiddenHandle, RoundRequestRetireToken, RoundReviewHandle, RoundScanFrameStatus,
        RoundScanHandle, RoundScanPhase, RoundTerminalCancelToken,
    },
};

const FRAME_INCOMPLETE: u32 = 1;
const FRAME_DUPLICATE: u32 = 2;
const FRAME_READY: u32 = 3;

#[cfg(test)]
thread_local! {
    static FAIL_REVIEW_COPY: Cell<bool> = const { Cell::new(false) };
}

#[repr(C)]
pub struct SealRoundScanResult {
    pub status: SealNativeStatus,
    pub scan: SealNativeToken,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
    pub remaining_ms: u32,
    pub frame_state: u32,
}

#[repr(C)]
pub struct SealRoundScanStatusResult {
    pub status: SealNativeStatus,
    pub phase: u32,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct SealRoundHiddenResult {
    pub status: SealNativeStatus,
    pub hidden: SealNativeToken,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct SealRoundBeginResult {
    pub status: SealNativeStatus,
    pub review: SealNativeToken,
    pub request_retire: SealNativeToken,
    pub terminal_cancel: SealNativeToken,
    pub remaining_ms: u32,
}

#[repr(C)]
pub struct SealRoundReviewResult {
    pub status: SealNativeStatus,
    pub review: SealNativeToken,
    pub review_binding: [u8; 32],
    pub review_json: SealMobileBuffer,
    pub remaining_ms: u32,
}

fn token(bytes: [u8; 32]) -> SealNativeToken {
    SealNativeToken { bytes }
}
fn empty_token() -> SealNativeToken {
    token([0; 32])
}

impl SealRoundScanResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            scan: empty_token(),
            unique_fragments: 0,
            expected_fragments: 0,
            remaining_ms: 0,
            frame_state: 0,
        }
    }
}
impl SealRoundScanStatusResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            phase: 0,
            unique_fragments: 0,
            expected_fragments: 0,
            remaining_ms: 0,
        }
    }
}
impl SealRoundHiddenResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            hidden: empty_token(),
            remaining_ms: 0,
        }
    }
}
impl SealRoundBeginResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            review: empty_token(),
            request_retire: empty_token(),
            terminal_cancel: empty_token(),
            remaining_ms: 0,
        }
    }
}
impl SealRoundReviewResult {
    fn error(status: SealNativeStatus) -> Self {
        Self {
            status,
            review: empty_token(),
            review_binding: [0; 32],
            review_json: SealMobileBuffer::empty(),
            remaining_ms: 0,
        }
    }
}

fn catch_result<T>(f: impl FnOnce() -> T, internal: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|_| internal())
}

/// # Safety
/// `fragment` must identify a readable region of `len` bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_round_scan_frame(
    scan: SealNativeToken,
    fragment: *const u8,
    len: usize,
) -> SealRoundScanResult {
    catch_result(
        || {
            if fragment.is_null() || len == 0 || len > MAX_UR_FRAGMENT_BYTES {
                return SealRoundScanResult::error(SealNativeStatus::InvalidInput);
            }
            // SAFETY: pointer/length bounds were checked and the caller contract guarantees readability.
            let bytes = unsafe { std::slice::from_raw_parts(fragment, len) };
            let Ok(fragment) = std::str::from_utf8(bytes) else {
                return SealRoundScanResult::error(SealNativeStatus::InvalidInput);
            };
            let scan_handle = RoundScanHandle::from_bytes(scan.bytes);
            match round_api::scan_frame(scan_handle, fragment) {
                Ok(value) => {
                    let (status, unique_fragments, expected_fragments, frame_state) =
                        match value.status {
                            RoundScanFrameStatus::Incomplete {
                                unique_fragments,
                                expected_fragments,
                            } => (
                                SealNativeStatus::Pending,
                                unique_fragments,
                                expected_fragments,
                                FRAME_INCOMPLETE,
                            ),
                            RoundScanFrameStatus::Duplicate {
                                unique_fragments,
                                expected_fragments,
                            } => (
                                SealNativeStatus::Pending,
                                unique_fragments,
                                expected_fragments,
                                FRAME_DUPLICATE,
                            ),
                            RoundScanFrameStatus::RequestReady {
                                unique_fragments,
                                expected_fragments,
                            } => (
                                SealNativeStatus::Ok,
                                unique_fragments,
                                expected_fragments,
                                FRAME_READY,
                            ),
                        };
                    SealRoundScanResult {
                        status,
                        scan: token(scan_handle.bytes()),
                        unique_fragments,
                        expected_fragments,
                        remaining_ms: value.remaining_ms,
                        frame_state,
                    }
                }
                Err(status) => SealRoundScanResult::error(status),
            }
        },
        || SealRoundScanResult::error(SealNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_scan_status(scan: SealNativeToken) -> SealRoundScanStatusResult {
    catch_result(
        || match round_api::scan_status(RoundScanHandle::from_bytes(scan.bytes)) {
            Ok(value) => SealRoundScanStatusResult {
                status: SealNativeStatus::Ok,
                phase: match value.phase {
                    RoundScanPhase::Collecting => 1,
                    RoundScanPhase::Receiving => 2,
                    RoundScanPhase::AwaitingCameraStop => 3,
                    RoundScanPhase::AwaitingHiddenAcknowledgement => 4,
                    RoundScanPhase::Preparing => 5,
                },
                unique_fragments: value.unique_fragments,
                expected_fragments: value.expected_fragments,
                remaining_ms: value.remaining_ms,
            },
            Err(status) => SealRoundScanStatusResult::error(status),
        },
        || SealRoundScanStatusResult::error(SealNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_camera_stopped(scan: SealNativeToken) -> SealRoundHiddenResult {
    catch_result(
        || match round_api::camera_stopped(RoundScanHandle::from_bytes(scan.bytes)) {
            Ok(value) => SealRoundHiddenResult {
                status: SealNativeStatus::Ok,
                hidden: token(value.hidden.bytes()),
                remaining_ms: value.remaining_ms,
            },
            Err(status) => SealRoundHiddenResult::error(status),
        },
        || SealRoundHiddenResult::error(SealNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_acknowledge_hidden(hidden: SealNativeToken) -> SealRoundBeginResult {
    catch_result(
        || match round_api::acknowledge_hidden(RoundHiddenHandle::from_bytes(hidden.bytes)) {
            Ok(value) => SealRoundBeginResult {
                status: SealNativeStatus::Ok,
                review: token(value.review().bytes()),
                request_retire: token(value.request_retire().bytes()),
                terminal_cancel: token(value.terminal_cancel().bytes()),
                remaining_ms: value.remaining_ms(),
            },
            Err(status) => SealRoundBeginResult::error(status),
        },
        || SealRoundBeginResult::error(SealNativeStatus::Internal),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_cancel_intake(scan: SealNativeToken) -> SealNativeStatus {
    catch_result(
        || {
            round_api::cancel_intake(RoundScanHandle::from_bytes(scan.bytes))
                .map_or_else(|e| e, |()| SealNativeStatus::Ok)
        },
        || SealNativeStatus::Internal,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_conceal_request(token_value: SealNativeToken) -> SealNativeStatus {
    catch_result(
        || {
            round_api::conceal_request(RoundRequestRetireToken::from_bytes(token_value.bytes))
                .map_or_else(|e| e, |()| SealNativeStatus::Ok)
        },
        || SealNativeStatus::Internal,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_round_terminal_cancel(token_value: SealNativeToken) -> SealNativeStatus {
    catch_result(
        || {
            round_api::terminal_cancel(RoundTerminalCancelToken::from_bytes(token_value.bytes))
                .map_or_else(|e| e, |()| SealNativeStatus::Ok)
        },
        || SealNativeStatus::Internal,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_round_review(review: SealNativeToken) -> SealRoundReviewResult {
    catch_result(
        || {
            let snapshot = match round_api::review(RoundReviewHandle::from_bytes(review.bytes)) {
                Ok(value) => value,
                Err(status) => return SealRoundReviewResult::error(status),
            };
            let source = snapshot.review_json();
            if source.is_empty() || source.len() > MAX_OUTPUT_BYTES {
                return SealRoundReviewResult::error(SealNativeStatus::ResponseLimit);
            }
            let mut copied = Vec::new();
            #[cfg(test)]
            if FAIL_REVIEW_COPY.with(|fault| fault.replace(false)) {
                return SealRoundReviewResult::error(SealNativeStatus::ResourceLimit);
            }
            if copied.try_reserve_exact(source.len()).is_err() {
                return SealRoundReviewResult::error(SealNativeStatus::ResourceLimit);
            }
            copied.extend_from_slice(source);
            let binding = *snapshot.review_binding().as_bytes();
            let remaining_ms = snapshot.remaining_ms();
            drop(snapshot);
            SealRoundReviewResult {
                status: SealNativeStatus::Ok,
                review,
                review_binding: binding,
                review_json: crate::into_buffer(copied),
                remaining_ms,
            }
        },
        || SealRoundReviewResult::error(SealNativeStatus::Internal),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::mem::{align_of, offset_of, size_of};

    #[test]
    fn result_layouts_are_fixed_and_failure_payloads_are_zero() {
        assert_eq!(align_of::<SealRoundScanResult>(), align_of::<u32>());
        assert_eq!(offset_of!(SealRoundScanResult, status), 0);
        assert_eq!(offset_of!(SealRoundScanResult, scan), 4);
        assert_eq!(offset_of!(SealRoundScanResult, unique_fragments), 36);
        assert_eq!(offset_of!(SealRoundScanResult, expected_fragments), 40);
        assert_eq!(offset_of!(SealRoundScanResult, remaining_ms), 44);
        assert_eq!(offset_of!(SealRoundScanResult, frame_state), 48);
        assert_eq!(size_of::<SealRoundScanResult>(), 52);

        assert_eq!(align_of::<SealRoundScanStatusResult>(), align_of::<u32>());
        assert_eq!(offset_of!(SealRoundScanStatusResult, status), 0);
        assert_eq!(offset_of!(SealRoundScanStatusResult, phase), 4);
        assert_eq!(offset_of!(SealRoundScanStatusResult, unique_fragments), 8);
        assert_eq!(
            offset_of!(SealRoundScanStatusResult, expected_fragments),
            12
        );
        assert_eq!(offset_of!(SealRoundScanStatusResult, remaining_ms), 16);
        assert_eq!(size_of::<SealRoundScanStatusResult>(), 20);

        assert_eq!(align_of::<SealRoundHiddenResult>(), align_of::<u32>());
        assert_eq!(offset_of!(SealRoundHiddenResult, status), 0);
        assert_eq!(offset_of!(SealRoundHiddenResult, hidden), 4);
        assert_eq!(offset_of!(SealRoundHiddenResult, remaining_ms), 36);
        assert_eq!(size_of::<SealRoundHiddenResult>(), 40);

        assert_eq!(align_of::<SealRoundBeginResult>(), align_of::<u32>());
        assert_eq!(offset_of!(SealRoundBeginResult, status), 0);
        assert_eq!(offset_of!(SealRoundBeginResult, review), 4);
        assert_eq!(offset_of!(SealRoundBeginResult, request_retire), 36);
        assert_eq!(offset_of!(SealRoundBeginResult, terminal_cancel), 68);
        assert_eq!(offset_of!(SealRoundBeginResult, remaining_ms), 100);
        assert_eq!(size_of::<SealRoundBeginResult>(), 104);

        assert_eq!(align_of::<SealRoundReviewResult>(), align_of::<usize>());
        assert_eq!(offset_of!(SealRoundReviewResult, status), 0);
        assert_eq!(offset_of!(SealRoundReviewResult, review), 4);
        assert_eq!(offset_of!(SealRoundReviewResult, review_binding), 36);
        assert_eq!(size_of::<SealRoundReviewResult>(), 96);
        assert_eq!(offset_of!(SealRoundReviewResult, review_json), 72);
        assert_eq!(offset_of!(SealRoundReviewResult, remaining_ms), 88);

        let scan = SealRoundScanResult::error(SealNativeStatus::InvalidHandle);
        assert_eq!(scan.scan.bytes, [0; 32]);
        assert_eq!(scan.unique_fragments, 0);
        assert_eq!(scan.expected_fragments, 0);
        assert_eq!(scan.remaining_ms, 0);
        assert_eq!(scan.frame_state, 0);
        let status = SealRoundScanStatusResult::error(SealNativeStatus::InvalidHandle);
        assert_eq!(status.phase, 0);
        assert_eq!(status.unique_fragments, 0);
        assert_eq!(status.expected_fragments, 0);
        assert_eq!(status.remaining_ms, 0);
        let hidden = SealRoundHiddenResult::error(SealNativeStatus::InvalidHandle);
        assert_eq!(hidden.hidden.bytes, [0; 32]);
        assert_eq!(hidden.remaining_ms, 0);
        let begin = SealRoundBeginResult::error(SealNativeStatus::InvalidHandle);
        assert_eq!(begin.review.bytes, [0; 32]);
        assert_eq!(begin.request_retire.bytes, [0; 32]);
        assert_eq!(begin.terminal_cancel.bytes, [0; 32]);
        assert_eq!(begin.remaining_ms, 0);
        let review = SealRoundReviewResult::error(SealNativeStatus::InvalidHandle);
        assert_eq!(review.review.bytes, [0; 32]);
        assert_eq!(review.review_binding, [0; 32]);
        assert!(review.review_json.data.is_null());
        assert_eq!(review.review_json.len, 0);
        assert_eq!(review.remaining_ms, 0);
    }

    #[test]
    fn public_header_matches_all_round_result_fields_and_prototypes() {
        let compact = include_str!("../include/seal_mobile.h")
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        for declaration in [
            "typedef struct SealRoundScanResult { uint32_t status; SealNativeToken scan; uint32_t unique_fragments; uint32_t expected_fragments; uint32_t remaining_ms; uint32_t frame_state; /* 1 incomplete, 2 duplicate, 3 request ready */ } SealRoundScanResult;",
            "typedef struct SealRoundScanStatusResult { uint32_t status; uint32_t phase; /* 1 collecting, 2 receiving, 3 camera stop, 4 hidden ack, 5 preparing */ uint32_t unique_fragments; uint32_t expected_fragments; uint32_t remaining_ms; } SealRoundScanStatusResult;",
            "typedef struct SealRoundHiddenResult { uint32_t status; SealNativeToken hidden; uint32_t remaining_ms; } SealRoundHiddenResult;",
            "typedef struct SealRoundBeginResult { uint32_t status; SealNativeToken review; SealNativeToken request_retire; SealNativeToken terminal_cancel; uint32_t remaining_ms; } SealRoundBeginResult;",
            "typedef struct SealRoundReviewResult { uint32_t status; SealNativeToken review; uint8_t review_binding[32]; SealMobileBuffer review_json; uint32_t remaining_ms; } SealRoundReviewResult;",
            "SealRoundScanResult seal_round_scan_frame(SealNativeToken scan, const uint8_t *fragment, size_t len);",
            "SealRoundScanStatusResult seal_round_scan_status(SealNativeToken scan);",
            "SealRoundHiddenResult seal_round_camera_stopped(SealNativeToken scan);",
            "SealRoundBeginResult seal_round_acknowledge_hidden(SealNativeToken hidden);",
            "uint32_t seal_round_cancel_intake(SealNativeToken scan);",
            "SealRoundReviewResult seal_vault_round_review(SealNativeToken review);",
            "uint32_t seal_round_conceal_request(SealNativeToken request_retire);",
            "uint32_t seal_round_terminal_cancel(SealNativeToken terminal_cancel);",
        ] {
            assert!(
                compact.contains(declaration),
                "missing header declaration: {declaration}"
            );
        }
    }

    fn token_from_scan(scan: round_api::RoundScanHandle) -> SealNativeToken {
        token(scan.bytes())
    }

    #[test]
    fn c_round_intake_copies_review_and_keeps_retirement_capabilities_distinct() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
        let scan = token_from_scan(begun.scan);
        let collecting = seal_round_scan_status(scan);
        assert_eq!(collecting.status, SealNativeStatus::Ok);
        assert_eq!(collecting.phase, 1);
        assert_eq!(
            (collecting.unique_fragments, collecting.expected_fragments),
            (0, 0)
        );
        let wrong_phase = seal_round_acknowledge_hidden(scan);
        assert_eq!(wrong_phase.status, SealNativeStatus::Pending);
        assert_eq!(wrong_phase.review.bytes, [0; 32]);
        for (index, fragment) in fragments.iter().enumerate() {
            // SAFETY: the string remains readable for this call.
            let result = unsafe { seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
            if index + 1 == fragments.len() {
                assert_eq!(result.status, SealNativeStatus::Ok);
                assert_eq!(result.frame_state, FRAME_READY);
            } else {
                assert_eq!(result.status, SealNativeStatus::Pending);
                assert_eq!(result.frame_state, FRAME_INCOMPLETE);
            }
            assert!(result.unique_fragments > 0);
            assert!(result.expected_fragments > 0);
            if index == 0 && fragments.len() > 1 {
                // SAFETY: the string remains readable for this call.
                let duplicate =
                    unsafe { seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
                assert_eq!(duplicate.status, SealNativeStatus::Pending);
                assert_eq!(duplicate.frame_state, FRAME_DUPLICATE);
                assert_eq!(duplicate.unique_fragments, result.unique_fragments);
            }
        }
        let decoded = seal_round_scan_status(scan);
        assert_eq!(decoded.status, SealNativeStatus::Ok);
        assert_eq!(decoded.phase, 3);
        let hidden = seal_round_camera_stopped(scan);
        assert_eq!(hidden.status, SealNativeStatus::Ok);
        assert!(hidden.remaining_ms > 0);
        let begun = seal_round_acknowledge_hidden(hidden.hidden);
        assert_eq!(begun.status, SealNativeStatus::Ok);
        assert_ne!(begun.request_retire.bytes, begun.terminal_cancel.bytes);
        assert!(begun.remaining_ms > 0);

        let copied = seal_vault_round_review(begun.review);
        assert_eq!(copied.status, SealNativeStatus::Ok);
        assert!(!copied.review_json.data.is_null());
        assert!(copied.review_json.len > 0);
        assert_ne!(copied.review_binding, [0; 32]);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::seal_mobile_free(copied.review_json) };

        assert_eq!(
            seal_round_terminal_cancel(begun.request_retire),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(
            seal_round_conceal_request(begun.terminal_cancel),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(
            seal_round_terminal_cancel(begun.terminal_cancel),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn c_round_review_copy_failure_is_empty_and_retryable() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
        let scan = token_from_scan(begun.scan);
        for fragment in &fragments {
            // SAFETY: the string remains readable for this call.
            let _ = unsafe { seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
        }
        let hidden = seal_round_camera_stopped(scan);
        let begun = seal_round_acknowledge_hidden(hidden.hidden);
        FAIL_REVIEW_COPY.with(|fault| fault.set(true));
        let failed = seal_vault_round_review(begun.review);
        assert_eq!(failed.status, SealNativeStatus::ResourceLimit);
        assert!(failed.review_json.data.is_null());
        assert_eq!(failed.review_json.len, 0);
        assert_eq!(failed.review_binding, [0; 32]);

        let retried = seal_vault_round_review(begun.review);
        assert_eq!(retried.status, SealNativeStatus::Ok);
        // SAFETY: ownership of this exact Rust allocation is released once.
        unsafe { crate::seal_mobile_free(retried.review_json) };
        assert_eq!(
            seal_round_conceal_request(begun.request_retire),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn c_round_frame_rejects_pointer_length_and_utf8_before_codec_with_zero_payload() {
        let bad = [0xff];
        for result in [
            // SAFETY: null is rejected before dereference.
            unsafe { seal_round_scan_frame(empty_token(), std::ptr::null(), 1) },
            // SAFETY: non-null region is readable and zero is rejected before slicing.
            unsafe { seal_round_scan_frame(empty_token(), bad.as_ptr(), 0) },
            // SAFETY: the length cap is rejected before dereference.
            unsafe {
                seal_round_scan_frame(empty_token(), bad.as_ptr(), MAX_UR_FRAGMENT_BYTES + 1)
            },
            // SAFETY: the one-byte region is readable; UTF-8 validation rejects it.
            unsafe { seal_round_scan_frame(empty_token(), bad.as_ptr(), 1) },
        ] {
            assert_eq!(result.status, SealNativeStatus::InvalidInput);
            assert_eq!(result.scan.bytes, [0; 32]);
            assert_eq!(result.unique_fragments, 0);
            assert_eq!(result.expected_fragments, 0);
            assert_eq!(result.remaining_ms, 0);
            assert_eq!(result.frame_state, 0);
        }
    }

    #[test]
    fn c_round_status_expiry_retires_exact_intake_and_zeros_payload() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, _) = round_api::intake_tests::abi_begin_and_fragments();
        round_api::intake_tests::abi_expire_collecting(begun.scan);
        let expired = seal_round_scan_status(token_from_scan(begun.scan));
        assert_eq!(expired.status, SealNativeStatus::Expired);
        assert_eq!(expired.phase, 0);
        assert_eq!(expired.unique_fragments, 0);
        assert_eq!(expired.expected_fragments, 0);
        assert_eq!(expired.remaining_ms, 0);
    }

    #[test]
    fn c_round_cancel_is_exact_and_stale_status_outputs_are_zero() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, _) = round_api::intake_tests::abi_begin_and_fragments();
        let scan = token_from_scan(begun.scan);
        let mut foreign = scan;
        foreign.bytes[0] ^= 1;
        assert_eq!(
            seal_round_cancel_intake(foreign),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(seal_round_scan_status(scan).status, SealNativeStatus::Ok);
        assert_eq!(seal_round_cancel_intake(scan), SealNativeStatus::Ok);

        let stale = seal_round_scan_status(scan);
        assert_eq!(stale.status, SealNativeStatus::InvalidHandle);
        assert_eq!(stale.phase, 0);
        assert_eq!(stale.unique_fragments, 0);
        assert_eq!(stale.expected_fragments, 0);
        assert_eq!(stale.remaining_ms, 0);
    }

    #[test]
    fn c_failed_hidden_and_begin_exports_zero_every_payload_field() {
        let _guard = crate::global_c_abi_test_guard();
        let hidden = seal_round_camera_stopped(empty_token());
        assert_eq!(hidden.status, SealNativeStatus::InvalidHandle);
        assert_eq!(hidden.hidden.bytes, [0; 32]);
        assert_eq!(hidden.remaining_ms, 0);

        let begin = seal_round_acknowledge_hidden(empty_token());
        assert_eq!(begin.status, SealNativeStatus::ViewingUnavailable);
        assert_eq!(begin.review.bytes, [0; 32]);
        assert_eq!(begin.request_retire.bytes, [0; 32]);
        assert_eq!(begin.terminal_cancel.bytes, [0; 32]);
        assert_eq!(begin.remaining_ms, 0);
    }

    #[test]
    fn c_scan_status_maps_all_five_native_phases_with_committed_progress() {
        let _guard = crate::global_c_abi_test_guard();
        let (begun, fragments) = round_api::intake_tests::abi_begin_and_fragments();
        assert!(fragments.len() > 1);
        let scan = token_from_scan(begun.scan);
        let collecting = seal_round_scan_status(scan);
        assert_eq!(collecting.phase, 1);
        assert_eq!(
            (collecting.unique_fragments, collecting.expected_fragments),
            (0, 0)
        );

        round_api::intake_tests::abi_arm_receive_pause();
        let first = fragments[0].clone();
        let receiving_worker = std::thread::spawn(move || {
            // SAFETY: the thread-owned string remains readable for this call.
            unsafe { seal_round_scan_frame(scan, first.as_ptr(), first.len()) }
        });
        round_api::intake_tests::abi_wait_receive_pause();
        let receiving = seal_round_scan_status(scan);
        assert_eq!(receiving.phase, 2);
        assert_eq!(
            (receiving.unique_fragments, receiving.expected_fragments),
            (0, 0)
        );
        round_api::intake_tests::abi_release_receive_pause();
        let first = receiving_worker.join().unwrap();
        assert_eq!(first.status, SealNativeStatus::Pending);

        for fragment in &fragments[1..] {
            // SAFETY: the borrowed string remains readable for this call.
            let _ = unsafe { seal_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
        }
        let decoded = seal_round_scan_status(scan);
        assert_eq!(decoded.phase, 3);
        assert!(decoded.unique_fragments > 1);
        assert!(decoded.expected_fragments > 1);

        let hidden = seal_round_camera_stopped(scan);
        assert_eq!(hidden.status, SealNativeStatus::Ok);
        let awaiting_ack = seal_round_scan_status(scan);
        assert_eq!(awaiting_ack.phase, 4);
        assert_eq!(awaiting_ack.unique_fragments, decoded.unique_fragments);
        assert_eq!(awaiting_ack.expected_fragments, decoded.expected_fragments);

        round_api::intake_tests::abi_arm_prepare_pause();
        let hidden_token = hidden.hidden;
        let preparing_worker =
            std::thread::spawn(move || seal_round_acknowledge_hidden(hidden_token));
        round_api::intake_tests::abi_wait_prepare_pause();
        let preparing = seal_round_scan_status(scan);
        assert_eq!(preparing.phase, 5);
        assert_eq!(preparing.unique_fragments, decoded.unique_fragments);
        assert_eq!(preparing.expected_fragments, decoded.expected_fragments);
        round_api::intake_tests::abi_release_prepare_pause();
        let begin = preparing_worker.join().unwrap();
        assert_eq!(begin.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_round_terminal_cancel(begin.terminal_cancel),
            SealNativeStatus::Ok
        );
    }
}
