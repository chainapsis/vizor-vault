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
