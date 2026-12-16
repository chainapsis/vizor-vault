use super::*;
use std::cell::Cell;

#[test]
fn prepared_jni_layout_and_allocation_failure_abort_the_exact_candidate() {
    let aborted = Cell::new(false);
    let result = VaultRoundPreparedResult {
        status: VaultNativeStatus::Ok,
        outcome: 3,
        candidate: VaultNativeToken { bytes: [1; 32] },
        request_retire: VaultNativeToken { bytes: [2; 32] },
        terminal_cancel: VaultNativeToken { bytes: [3; 32] },
        review_binding: [4; 32],
        review_bytes: 0x1234,
        response: VaultRoundResponseHandle::empty(),
    };
    let delivery: Result<(), _> = deliver_prepared(
        result,
        |status, packet| {
            assert_eq!(status, VaultNativeStatus::Ok);
            assert_eq!(packet.len(), 200);
            assert_eq!(&packet[..4], &3_u32.to_be_bytes());
            assert_eq!(&packet[4..36], &[1; 32]);
            assert_eq!(&packet[36..68], &[2; 32]);
            assert_eq!(&packet[68..100], &[3; 32]);
            assert_eq!(&packet[100..132], &[4; 32]);
            assert_eq!(&packet[132..136], &0x1234_u32.to_be_bytes());
            assert_eq!(&packet[136..], &[0; 64]);
            Err(VaultNativeStatus::ResourceLimit)
        },
        |candidate| {
            assert_eq!(candidate.bytes, [1; 32]);
            aborted.set(true);
        },
    );
    assert_eq!(delivery, Err(VaultNativeStatus::ResourceLimit));
    assert!(aborted.get());
}

#[test]
fn replay_jni_failure_keeps_predecessor_and_errors_are_canonical() {
    let replay = VaultRoundPreparedResult {
        outcome: 2,
        response: VaultRoundResponseHandle {
            display: VaultNativeToken { bytes: [5; 32] },
            acknowledgement: VaultNativeToken { bytes: [6; 32] },
        },
        ..VaultRoundPreparedResult::error(VaultNativeStatus::Ok)
    };
    let delivery: Result<(), _> = deliver_prepared(
        replay,
        |_, packet| {
            assert_eq!(&packet[4..136], &[0; 132]);
            assert_eq!(&packet[136..168], &[5; 32]);
            assert_eq!(&packet[168..200], &[6; 32]);
            Err(VaultNativeStatus::ResourceLimit)
        },
        |_| panic!("replay must not abort the predecessor"),
    );
    assert!(delivery.is_err());
    deliver_prepared(
        VaultRoundPreparedResult::error(VaultNativeStatus::InvalidHandle),
        |status, packet| {
            assert_eq!(status, VaultNativeStatus::InvalidHandle);
            assert_eq!(packet, &[0; 200]);
            Ok(())
        },
        |_| panic!("no capability on error"),
    )
    .unwrap();
}

#[test]
fn committed_jni_receipt_has_no_destructive_delivery_callback() {
    let result = VaultRoundCommitResult {
        status: VaultNativeStatus::Ok,
        state: 2,
        review: VaultNativeToken { bytes: [1; 32] },
        request_retire: VaultNativeToken { bytes: [2; 32] },
        terminal_cancel: VaultNativeToken { bytes: [3; 32] },
    };
    let packet = commit_bytes(&result);
    assert_eq!(&packet[..4], &2_u32.to_be_bytes());
    assert_eq!(&packet[4..36], &[1; 32]);
    assert_eq!(&packet[36..68], &[2; 32]);
    assert_eq!(&packet[68..100], &[3; 32]);
    assert_eq!(
        commit_bytes(&VaultRoundCommitResult::error(
            VaultNativeStatus::InvalidHandle
        ))
        .as_slice(),
        &[0; 100]
    );
}
