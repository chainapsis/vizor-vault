//! Signing error translation and response geometry checks.

use super::*;

pub(super) fn map_geometry(value: display::SigningRoundResponseGeometry) -> RoundResponseGeometry {
    RoundResponseGeometry {
        canonical_bytes: value.canonical_bytes,
        fragment_count: value.fragment_count,
        max_qr_side: Some(value.max_side),
        qr_payload_bytes: Some(value.qr_payload_bytes),
    }
}

pub(super) fn map_prepare(
    error: vizor_vault_core::signing_round_verification::SigningRoundPrepareError,
) -> VaultNativeStatus {
    use vizor_vault_core::{
        signing_round_verification::SigningRoundPrepareError, spend::SpendError,
    };
    match error {
        SigningRoundPrepareError::InvalidTransaction(SpendError::UnreviewableMemo) => {
            VaultNativeStatus::UnreviewableMemo
        }
        SigningRoundPrepareError::Binding => VaultNativeStatus::BindingMismatch,
        // Scanning again cannot help: the wallet has to prepare a new request.
        SigningRoundPrepareError::InvalidTransaction(
            SpendError::MissingData(_)
            | SpendError::UnsupportedShape(_)
            | SpendError::InvalidCommitment(_)
            | SpendError::TransparentInput(_),
        ) => VaultNativeStatus::UnsupportedRequest,
        SigningRoundPrepareError::MixedPurpose => VaultNativeStatus::MixedPurpose,
        SigningRoundPrepareError::NetworkMismatch => VaultNativeStatus::NetworkMismatch,
        SigningRoundPrepareError::UnsupportedSapling => VaultNativeStatus::UnsupportedSapling,
        SigningRoundPrepareError::ExternalSaplingRecipient => {
            VaultNativeStatus::ExternalSaplingRecipient
        }
        SigningRoundPrepareError::OrchardInflow => VaultNativeStatus::OrchardInflow,
        SigningRoundPrepareError::SaplingNewFunds => VaultNativeStatus::SaplingNewFunds,
        SigningRoundPrepareError::UnsupportedConsensusBranch => {
            VaultNativeStatus::UnsupportedVersion
        }
        SigningRoundPrepareError::ConsensusBranchExpiry => VaultNativeStatus::ConsensusBranchExpiry,
        SigningRoundPrepareError::ExpiryOutOfRange => VaultNativeStatus::ExpiryOutOfRange,
        SigningRoundPrepareError::ResourceLimit | SigningRoundPrepareError::Arithmetic => {
            VaultNativeStatus::ResourceLimit
        }
        _ => VaultNativeStatus::InvalidInput,
    }
}

pub(super) fn map_hwks(error: vizor_vault_core::shielded_pq::KeySwitchError) -> VaultNativeStatus {
    use vizor_vault_core::shielded_pq::KeySwitchError as Error;
    match error {
        Error::HybridNotSupported => VaultNativeStatus::HybridNotSupported,
        // Readable, but not a transaction Vault signs. Scanning it again cannot help.
        Error::ExternalRecipient
        | Error::UnsupportedCoins
        | Error::InvalidShape
        | Error::OutputMismatch
        | Error::MissingChange
        | Error::ZeroFee => VaultNativeStatus::UnsupportedRequest,
        Error::UnsupportedConsensusBranch => VaultNativeStatus::UnsupportedVersion,
        Error::NetworkMismatch => VaultNativeStatus::NetworkMismatch,
        Error::ConsensusBranchExpiry => VaultNativeStatus::ConsensusBranchExpiry,
        Error::ExpiryOutOfRange => VaultNativeStatus::ExpiryOutOfRange,
        Error::InvalidKey | Error::WrongAccount | Error::ReviewChanged => {
            VaultNativeStatus::BindingMismatch
        }
        Error::TooLarge => VaultNativeStatus::ResourceLimit,
        Error::InvalidMemo | Error::NonEmptyMemo => VaultNativeStatus::UnreviewableMemo,
        // Damaged or inconsistent bytes.
        Error::InvalidWire
        | Error::InvalidInput
        | Error::InvalidInputRange
        | Error::DuplicateNullifier
        | Error::SighashMismatch
        | Error::BalanceMismatch
        | Error::ProofFailed
        | Error::SigningFailed => VaultNativeStatus::InvalidInput,
    }
}

pub(super) fn map_projection(
    error: vizor_vault_core::signing_round_verification::SigningRoundProjectionError,
) -> VaultNativeStatus {
    use vizor_vault_core::signing_round_verification::SigningRoundProjectionError;
    match error {
        SigningRoundProjectionError::ResourceLimit => VaultNativeStatus::ResourceLimit,
        SigningRoundProjectionError::Protocol => VaultNativeStatus::ResponseLimit,
    }
}

pub(super) fn validate_projected_response_fragment_count(
    fragment_count: usize,
    limit: display::ResponseLimit,
) -> Result<(), VaultNativeStatus> {
    if fragment_count > limit.frames {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    Ok(())
}

pub(super) fn validate_projected_response_geometry(
    bytes: usize,
    fragments: usize,
    limit: display::ResponseLimit,
) -> Result<(), VaultNativeStatus> {
    if bytes == 0
        || bytes > limit.bytes
        || fragments != bytes.div_ceil(display::SPEND_RESPONSE_FRAGMENT_BYTES)
    {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    validate_projected_response_fragment_count(fragments, limit)
}

pub(super) fn projected_response_geometry(
    canonical_bytes: usize,
    fragment_count: usize,
) -> (usize, usize) {
    #[cfg(test)]
    if let Some(overridden) = PROJECTED_RESPONSE_GEOMETRY_OVERRIDE.with(|value| value.take()) {
        return overridden;
    }
    (canonical_bytes, fragment_count)
}

pub(super) fn map_finish(
    error: vizor_vault_store::native_operation::SigningRoundFinishError,
) -> VaultNativeStatus {
    use vizor_vault_store::native_operation::SigningRoundFinishError;
    match error {
        SigningRoundFinishError::ResourceLimit => VaultNativeStatus::ResourceLimit,
        SigningRoundFinishError::LeaseMismatch => VaultNativeStatus::InvalidLease,
        SigningRoundFinishError::PqKeyNotOwned => VaultNativeStatus::PqTransparentNotOwned,
        SigningRoundFinishError::IdentityMismatch
        | SigningRoundFinishError::Revalidation
        | SigningRoundFinishError::BindingMismatch => VaultNativeStatus::BindingMismatch,
        SigningRoundFinishError::Signing | SigningRoundFinishError::Protocol => {
            VaultNativeStatus::SigningFailed
        }
    }
}
