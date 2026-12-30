//! Every site classifies every Rust status. Unknown numbers have a separate
//! failure path and cannot become a successful result or a typed refusal.
use super::{Action, Site, Target, VaultNativeStatus};
use Action::{Local, Native, Own, Reject};
use VaultNativeStatus::*;
// Group like outcomes without a catch-all. Rust checks both completeness and
// overlap, even when two platform call sites fold different statuses together.
macro_rules! policy {
    ($($action:expr => [$($status:ident),+ $(,)?]),+ $(,)?) => {
        |status| match status {
            $($($status)|+ => $action,)+
        }
    };
}
// PQ ownership is a signing refusal outside the scan vocabulary.
pub(super) const UNIFIED_SCAN: fn(VaultNativeStatus) -> Action = policy! {
    Own => [
        InvalidInput, InvalidHandle, BindingMismatch, Pending, Expired, InvalidLease,
        Unavailable, SigningFailed, Internal, NetworkMismatch, ResourceLimit,
        ViewingUnavailable, ViewingStale, UnsupportedSapling, ConsensusBranchExpiry,
        OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
        RoundContinuationUnavailable, ExternalSaplingRecipient, OrchardInflow,
        SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum,
    ],
    Native => [
        Ok, ResponseLimit, PassphraseMismatch, BackupMismatch, BackupExhausted,
        PqTransparentNotOwned,
    ],
};
pub(super) const SITES: &[Site] = &[
    Site {
        target: Target::Both,
        name: "custodyValidationFailure",
        doc: "Validation of a fixed protected payload.",
        unknown: Native,
        action: policy! {
            Local("custody_corrupt") => [InvalidInput],
            Native => [
                Ok, InvalidHandle, BindingMismatch, Pending, Expired, InvalidLease, Unavailable,
                SigningFailed, Internal, ResponseLimit, NetworkMismatch, ResourceLimit,
                ViewingUnavailable, ViewingStale, PassphraseMismatch, UnsupportedSapling,
                ConsensusBranchExpiry, OneTimeAddressVerificationDisabled, UnsupportedRequest,
                UnsupportedVersion, BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "custodyNetworkFailure",
        doc: "Network check after protected payload validation.",
        unknown: Native,
        action: policy! {
            Local("custody_corrupt") => [InvalidInput],
            Local("network_mismatch") => [NetworkMismatch],
            Native => [
                Ok, InvalidHandle, BindingMismatch, Pending, Expired, InvalidLease, Unavailable,
                SigningFailed, Internal, ResponseLimit, ResourceLimit, ViewingUnavailable,
                ViewingStale, PassphraseMismatch, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Kotlin,
        name: "draftPayloadFailure",
        doc: "Draft finish before creating a protected record.",
        unknown: Native,
        action: policy! {
            Own => [
                Expired, NetworkMismatch, ViewingUnavailable, UnsupportedRequest,
                UnsupportedVersion, RoundContinuationUnavailable,
            ],
            Local("custody_corrupt") => [ViewingStale],
            Native => [
                Ok, InvalidInput, InvalidHandle, BindingMismatch, Pending, InvalidLease,
                Unavailable, SigningFailed, Internal, ResponseLimit, ResourceLimit,
                PassphraseMismatch, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, BackupMismatch, BackupExhausted,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "unifiedFailure",
        doc: "Unified scan and its signing handoff.",
        unknown: Native,
        action: UNIFIED_SCAN,
    },
    Site {
        target: Target::Both,
        name: "vaultBeginRejectionFailure",
        doc: "Rejected native begin packets; null is not a begin rejection.",
        unknown: Reject,
        action: policy! {
            Own => [
                InvalidInput, InvalidHandle, BindingMismatch, Pending, Expired, InvalidLease,
                Unavailable, SigningFailed, NetworkMismatch, ResourceLimit, ViewingUnavailable,
                ViewingStale, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                RoundContinuationUnavailable, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum,
            ],
            Reject => [
                Ok, Internal, ResponseLimit, PassphraseMismatch, BackupMismatch, BackupExhausted,
                PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Kotlin,
        name: "vaultProductPacketFailure",
        doc: "Native product packets with a nonzero status.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidInput, BindingMismatch, Pending, Expired, Unavailable, SigningFailed,
                Internal, NetworkMismatch, ResourceLimit, ViewingUnavailable, ViewingStale,
                UnsupportedSapling, ConsensusBranchExpiry, OneTimeAddressVerificationDisabled,
                UnsupportedRequest, UnsupportedVersion, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum,
            ],
            Native => [
                Ok, InvalidHandle, InvalidLease, ResponseLimit, PassphraseMismatch, BackupMismatch,
                BackupExhausted, MixedPurpose, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Kotlin,
        name: "vaultAccountDisplayFailure",
        doc: "Account display packets with a nonzero status.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidInput, BindingMismatch, Expired, SigningFailed, Internal, NetworkMismatch,
                ResourceLimit, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum,
            ],
            Native => [
                Ok, InvalidHandle, Pending, InvalidLease, Unavailable, ResponseLimit,
                ViewingUnavailable, ViewingStale, PassphraseMismatch, BackupMismatch,
                BackupExhausted, RoundContinuationUnavailable, MixedPurpose, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "vaultPassphraseSubmitFailure",
        doc: "Passphrase submission statuses that are not a submit result.",
        unknown: Native,
        action: policy! {
            Own => [
                BindingMismatch, Pending, Expired, Unavailable, SigningFailed,
                Internal, NetworkMismatch, ViewingUnavailable, ViewingStale,
                UnsupportedSapling, ConsensusBranchExpiry, OneTimeAddressVerificationDisabled,
                UnsupportedRequest, UnsupportedVersion, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum,
            ],
            Local("resource_limit") => [ResourceLimit],
            Local("invalid_input") => [InvalidInput],
            Native => [
                Ok, InvalidHandle, InvalidLease, ResponseLimit, PassphraseMismatch, BackupMismatch,
                BackupExhausted, RoundContinuationUnavailable, MixedPurpose, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Kotlin,
        name: "vaultPassphraseCommitFailure",
        doc: "Passphrase commit.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidInput, BindingMismatch, Pending, Expired, Unavailable, SigningFailed,
                Internal, NetworkMismatch, ResourceLimit, ViewingUnavailable, ViewingStale,
                UnsupportedSapling, ConsensusBranchExpiry, OneTimeAddressVerificationDisabled,
                UnsupportedRequest, UnsupportedVersion, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum,
            ],
            Native => [
                Ok, InvalidHandle, InvalidLease, ResponseLimit, PassphraseMismatch, BackupMismatch,
                BackupExhausted, RoundContinuationUnavailable, MixedPurpose, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "roundPacketFailure",
        doc: "Round packets and response frames after checking the error envelope.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidInput, BindingMismatch, Pending, Expired, SigningFailed, Internal,
                NetworkMismatch, ResourceLimit, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                RoundContinuationUnavailable, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
            Native => [
                Ok, InvalidHandle, InvalidLease, Unavailable, ResponseLimit, ViewingUnavailable,
                ViewingStale, PassphraseMismatch, BackupMismatch, BackupExhausted,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "roundFinishFailure",
        doc: "Protected round completion. A changed binding refuses the request.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidInput, InvalidHandle, BindingMismatch, Pending, Expired, InvalidLease,
                SigningFailed, Internal, NetworkMismatch, ResourceLimit, ViewingUnavailable,
                ViewingStale, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                RoundContinuationUnavailable, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
            Native => [
                Ok, Unavailable, ResponseLimit, PassphraseMismatch, BackupMismatch, BackupExhausted,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "roundCommitFailure",
        doc: "Canonical refusal before a round commit.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidInput, InvalidHandle, BindingMismatch, Pending, Expired, InvalidLease,
                SigningFailed, Internal, NetworkMismatch, ResourceLimit, UnsupportedSapling,
                ConsensusBranchExpiry, OneTimeAddressVerificationDisabled, UnsupportedRequest,
                UnsupportedVersion, RoundContinuationUnavailable, ExternalSaplingRecipient,
                OrchardInflow, SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum,
                PqTransparentNotOwned,
            ],
            Native => [
                Ok, Unavailable, ResponseLimit, ViewingUnavailable, ViewingStale,
                PassphraseMismatch, BackupMismatch, BackupExhausted,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "roundReviewFailure",
        doc: "Review of a prepared or active round.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidInput, InvalidHandle, BindingMismatch, Pending, Expired, Unavailable,
                SigningFailed, Internal, NetworkMismatch, ResourceLimit, ViewingUnavailable,
                ViewingStale, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                RoundContinuationUnavailable, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
            Native => [
                Ok, InvalidLease, ResponseLimit, PassphraseMismatch, BackupMismatch,
                BackupExhausted,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "roundHiddenFailure",
        doc: "Hidden acknowledgement and response redisplay.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidInput, BindingMismatch, Pending, Expired, SigningFailed, Internal,
                NetworkMismatch, ResourceLimit, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                RoundContinuationUnavailable, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
            Native => [
                Ok, InvalidHandle, InvalidLease, Unavailable, ResponseLimit, ViewingUnavailable,
                ViewingStale, PassphraseMismatch, BackupMismatch, BackupExhausted,
            ],
        },
    },
    Site {
        target: Target::Swift,
        name: "signingBeginFailure",
        doc: "Protected signing lease; impossible statuses fault custody.",
        unknown: Local("storage"),
        action: policy! {
            Own => [
                InvalidInput, BindingMismatch, Pending, Expired, Unavailable, SigningFailed,
                Internal, NetworkMismatch, ViewingUnavailable, ViewingStale, UnsupportedSapling,
                ConsensusBranchExpiry, UnsupportedRequest, UnsupportedVersion,
                RoundContinuationUnavailable, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
            Local("resource_limit") => [ResourceLimit],
            Local("one_time_address_verification_disabled") => [
                OneTimeAddressVerificationDisabled,
            ],
            Local("storage") => [
                Ok, InvalidHandle, InvalidLease, ResponseLimit, PassphraseMismatch, BackupMismatch,
                BackupExhausted,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "pqDisplayFailure",
        doc: "Protected account disclosure. Binding is not a corrupt record.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidInput, BindingMismatch, Pending, Unavailable, SigningFailed, Internal,
                ResourceLimit, ViewingUnavailable, ViewingStale, UnsupportedSapling,
                ConsensusBranchExpiry, OneTimeAddressVerificationDisabled, UnsupportedRequest,
                UnsupportedVersion, RoundContinuationUnavailable, ExternalSaplingRecipient,
                OrchardInflow, SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum,
                PqTransparentNotOwned,
            ],
            Local("network_mismatch") => [NetworkMismatch],
            Native => [
                Ok, InvalidHandle, Expired, InvalidLease, ResponseLimit, PassphraseMismatch,
                BackupMismatch, BackupExhausted,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "networkEntryFailure",
        doc: "Network preparation from a protected record.",
        unknown: Native,
        action: policy! {
            Own => [InvalidHandle, Pending, Expired, InvalidLease, Internal],
            Local("cancelled") => [ViewingStale],
            Local("network_mismatch") => [NetworkMismatch],
            Local("custody_corrupt") => [InvalidInput],
            Native => [
                Ok, BindingMismatch, Unavailable, SigningFailed, ResponseLimit, ResourceLimit,
                ViewingUnavailable, PassphraseMismatch, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "viewingInstallFailure",
        doc: "Viewing installation.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidHandle, Pending, Expired, Internal, ViewingUnavailable, ViewingStale,
            ],
            Local("network_mismatch") => [NetworkMismatch],
            Native => [
                Ok, InvalidInput, BindingMismatch, InvalidLease, Unavailable, SigningFailed,
                ResponseLimit, ResourceLimit, PassphraseMismatch, UnsupportedSapling,
                ConsensusBranchExpiry, OneTimeAddressVerificationDisabled, UnsupportedRequest,
                UnsupportedVersion, BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "passphrasePrepareFailure",
        doc: "Fresh passphrase context preparation.",
        unknown: Native,
        action: policy! {
            Own => [
                InvalidHandle, Pending, Expired, Unavailable, Internal, ViewingUnavailable,
                ViewingStale,
            ],
            Local("network_mismatch") => [NetworkMismatch],
            Local("custody_corrupt") => [BindingMismatch],
            Native => [
                Ok, InvalidInput, InvalidLease, SigningFailed, ResponseLimit, ResourceLimit,
                PassphraseMismatch, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Swift,
        name: "accountRenderFailure",
        doc: "Public account export and render.",
        unknown: Native,
        action: policy! {
            Own => [Expired],
            Local("binding_mismatch") => [BindingMismatch],
            Local("network_mismatch") => [NetworkMismatch],
            Native => [
                Ok, InvalidInput, InvalidHandle, Pending, InvalidLease, Unavailable, SigningFailed,
                Internal, ResponseLimit, ResourceLimit, ViewingUnavailable, ViewingStale,
                PassphraseMismatch, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Swift,
        name: "creationFailure",
        doc: "Creation result before protected storage.",
        unknown: Native,
        action: policy! {
            Own => [Expired],
            Local("invalid_input") => [InvalidInput],
            Local("binding_mismatch") => [BindingMismatch, InvalidLease],
            Local("backup_mismatch") => [BackupMismatch],
            Local("backup_exhausted") => [BackupExhausted],
            Native => [
                Ok, InvalidHandle, Pending, Unavailable, SigningFailed, Internal, ResponseLimit,
                NetworkMismatch, ResourceLimit, ViewingUnavailable, ViewingStale,
                PassphraseMismatch, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                RoundContinuationUnavailable, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "addressVerificationFailure",
        doc: "Address proof. An unrecognised status is a malformed packet.",
        unknown: Local("storage"),
        action: policy! {
            Own => [Pending, Expired, Unavailable, Internal, ViewingUnavailable, ViewingStale],
            Native => [InvalidInput, InvalidHandle],
            Local("storage") => [
                Ok, BindingMismatch, InvalidLease, SigningFailed, ResponseLimit, NetworkMismatch,
                ResourceLimit, PassphraseMismatch, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "addressCandidateFailure",
        doc: "Address classification. Ignore success and non-address input.",
        unknown: Native,
        action: policy! {
            Own => [Internal],
            Reject => [Ok, InvalidInput],
            Native => [
                InvalidHandle, BindingMismatch, Pending, Expired, InvalidLease, Unavailable,
                SigningFailed, ResponseLimit, NetworkMismatch, ResourceLimit, ViewingUnavailable,
                ViewingStale, PassphraseMismatch, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "recoveryFailure",
        doc: "Recovery draft result.",
        unknown: Native,
        action: policy! {
            Own => [Pending, Expired, Unavailable],
            Local("corrupt") => [InvalidInput],
            Native => [
                Ok, InvalidHandle, BindingMismatch, InvalidLease, SigningFailed, Internal,
                ResponseLimit, NetworkMismatch, ResourceLimit, ViewingUnavailable, ViewingStale,
                PassphraseMismatch, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Swift,
        name: "accountBeginFailure",
        doc: "Account export lease.",
        unknown: Local("storage"),
        action: policy! {
            Own => [Pending, Unavailable, ViewingUnavailable, ViewingStale],
            Local("storage") => [
                Ok, InvalidInput, InvalidHandle, BindingMismatch, Expired, InvalidLease,
                SigningFailed, Internal, ResponseLimit, NetworkMismatch, ResourceLimit,
                PassphraseMismatch, UnsupportedSapling, ConsensusBranchExpiry,
                OneTimeAddressVerificationDisabled, UnsupportedRequest, UnsupportedVersion,
                BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Swift,
        name: "passphraseBeginFailure",
        doc: "Passphrase context lease.",
        unknown: Local("storage"),
        action: policy! {
            Own => [Pending, Expired, Unavailable, ViewingUnavailable, ViewingStale],
            Local("storage") => [
                Ok, InvalidInput, InvalidHandle, BindingMismatch, InvalidLease, SigningFailed,
                Internal, ResponseLimit, NetworkMismatch, ResourceLimit, PassphraseMismatch,
                UnsupportedSapling, ConsensusBranchExpiry, OneTimeAddressVerificationDisabled,
                UnsupportedRequest, UnsupportedVersion, BackupMismatch, BackupExhausted,
                RoundContinuationUnavailable, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Swift,
        name: "scanBeginFailure",
        doc: "Keyless address scan or phrase lease.",
        unknown: Local("storage"),
        action: policy! {
            Own => [Pending, Unavailable],
            Local("storage") => [
                Ok, InvalidInput, InvalidHandle, BindingMismatch, Expired, InvalidLease,
                SigningFailed, Internal, ResponseLimit, NetworkMismatch, ResourceLimit,
                ViewingUnavailable, ViewingStale, PassphraseMismatch, UnsupportedSapling,
                ConsensusBranchExpiry, OneTimeAddressVerificationDisabled, UnsupportedRequest,
                UnsupportedVersion, BackupMismatch, BackupExhausted, RoundContinuationUnavailable,
                ExternalSaplingRecipient, OrchardInflow, SaplingNewFunds, MixedPurpose,
                ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
        },
    },
    Site {
        target: Target::Both,
        name: "roundBeginFailure",
        doc: "Standalone signing scan lease.",
        unknown: Local("storage"),
        action: policy! {
            Local("storage") => [
                Ok, InvalidInput, InvalidHandle, BindingMismatch, InvalidLease, SigningFailed,
                Internal, ResponseLimit, NetworkMismatch, ResourceLimit, PassphraseMismatch,
                UnsupportedSapling, ConsensusBranchExpiry, OneTimeAddressVerificationDisabled,
                UnsupportedRequest, UnsupportedVersion, BackupMismatch, BackupExhausted,
                RoundContinuationUnavailable, ExternalSaplingRecipient, OrchardInflow,
                SaplingNewFunds, MixedPurpose, ExpiryOutOfRange, UnreviewableMemo,
                MainnetBlockedPendingAudit, HybridNotSupported, FeeExceedsMinimum, PqTransparentNotOwned,
            ],
            Own => [Pending, Expired, Unavailable, ViewingUnavailable, ViewingStale],
        },
    },
];
pub(super) fn status_sets(
    statuses: &[VaultNativeStatus],
) -> Vec<(&'static str, Vec<VaultNativeStatus>)> {
    let unified: Vec<_> = statuses
        .iter()
        .copied()
        .filter(|s| {
            UNIFIED_SCAN(*s) == Action::Own || matches!(s, Ok | ResponseLimit | PassphraseMismatch)
        })
        .collect();
    vec![
        ("unifiedPacketStatuses", unified),
        (
            "unifiedRefusalStatuses",
            statuses
                .iter()
                .copied()
                .filter(|s| s.refusal_name().is_some() && UNIFIED_SCAN(*s) == Own)
                .collect(),
        ),
        (
            "roundInvalidatingRefusals",
            vec![BindingMismatch, NetworkMismatch],
        ),
        (
            "sessionTransitionStatuses",
            vec![Ok, InvalidInput, InvalidHandle, Pending, Internal],
        ),
        (
            "sessionContextErrors",
            vec![InvalidInput, Internal, ViewingStale],
        ),
        (
            "privacyTransitionStatuses",
            vec![Ok, InvalidInput, Internal, ViewingStale],
        ),
        ("releasedStatuses", vec![Ok, InvalidHandle, Expired]),
        ("detachedStatuses", vec![Ok, InvalidHandle]),
        (
            "staleRoundStatuses",
            vec![InvalidHandle, Expired, ViewingStale],
        ),
        ("exportCancelStatuses", vec![Ok, Expired, InvalidLease]),
        (
            "passphraseCancelStatuses",
            vec![Ok, Expired, InvalidLease, ViewingStale],
        ),
        (
            "installCancelStatuses",
            vec![Ok, InvalidHandle, Expired, ViewingStale],
        ),
        (
            "networkCancelStatuses",
            vec![Ok, InvalidHandle, InvalidLease],
        ),
        (
            "recoveryCancelStatuses",
            vec![Ok, InvalidHandle, ViewingStale],
        ),
        ("roundProgressStatuses", vec![Ok, Pending]),
        ("passphraseDrainStatuses", vec![Pending, Expired]),
        ("draftReleasedStatuses", vec![Ok, Expired]),
    ]
}
