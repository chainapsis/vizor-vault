//! Fixed big-endian JNI carriers. They carry only opaque capabilities and
//! bounded descriptors; transaction/review policy stays in the round owner.

use super::*;

pub(crate) fn deliver_prepared<T>(
    result: VaultRoundPreparedResult,
    deliver: impl FnOnce(VaultNativeStatus, &[u8]) -> Result<T, VaultNativeStatus>,
    abort: impl FnOnce(VaultNativeToken),
) -> Result<T, VaultNativeStatus> {
    let mut output = Zeroizing::new([0; 200]);
    output[..4].copy_from_slice(&result.outcome.to_be_bytes());
    output[4..36].copy_from_slice(&result.candidate.bytes);
    output[36..68].copy_from_slice(&result.request_retire.bytes);
    output[68..100].copy_from_slice(&result.terminal_cancel.bytes);
    output[100..132].copy_from_slice(&result.review_binding);
    output[132..136].copy_from_slice(&result.review_bytes.to_be_bytes());
    output[136..168].copy_from_slice(&result.response.display.bytes);
    output[168..200].copy_from_slice(&result.response.acknowledgement.bytes);
    let delivered = deliver(result.status, output.as_slice());
    if delivered.is_err()
        && result.status == VaultNativeStatus::Ok
        && matches!(result.outcome, 1 | 3)
    {
        abort(result.candidate);
    }
    delivered
}

pub(crate) const ROUND_SCAN_PAYLOAD_BYTES: usize = 48;

pub(crate) fn scan_bytes(
    result: &VaultRoundScanResult,
) -> Zeroizing<[u8; ROUND_SCAN_PAYLOAD_BYTES]> {
    let mut output = Zeroizing::new([0; ROUND_SCAN_PAYLOAD_BYTES]);
    output[..32].copy_from_slice(&result.scan.bytes);
    output[32..36].copy_from_slice(&result.unique_fragments.to_be_bytes());
    output[36..40].copy_from_slice(&result.expected_fragments.to_be_bytes());
    output[40..44].copy_from_slice(&result.frame_state.to_be_bytes());
    output[44..48].copy_from_slice(&result.frame_reply.to_be_bytes());
    output
}

pub(crate) const fn scan_failure_bytes() -> [u8; ROUND_SCAN_PAYLOAD_BYTES] {
    [0; ROUND_SCAN_PAYLOAD_BYTES]
}

pub(crate) fn commit_bytes(result: &VaultRoundCommitResult) -> Zeroizing<[u8; 100]> {
    let mut output = Zeroizing::new([0; 100]);
    output[..4].copy_from_slice(&result.state.to_be_bytes());
    output[4..36].copy_from_slice(&result.review.bytes);
    output[36..68].copy_from_slice(&result.request_retire.bytes);
    output[68..100].copy_from_slice(&result.terminal_cancel.bytes);
    output
}

#[cfg(test)]
mod tests;
