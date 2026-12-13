//! Common fixed-layout native owner types and exact cancellation.

use super::*;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VaultNativeRollbackResult {
    pub status: VaultNativeStatus,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

impl VaultNativeRollbackResult {
    pub(crate) const fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }
}

/// An owned native capability. Borrow it for checks and clone only when another
/// owner must outlive the call. The platform owns its copy across the C ABI.
#[repr(C)]
#[derive(Clone, Default, PartialEq, Eq)]
pub struct VaultNativeToken {
    pub bytes: [u8; HANDLE_BYTES],
}

impl Zeroize for VaultNativeToken {
    fn zeroize(&mut self) {
        self.bytes.zeroize();
    }
}

impl Drop for VaultNativeToken {
    fn drop(&mut self) {
        self.zeroize();
        #[cfg(test)]
        TOKEN_DROPS.with(|drops| {
            let (count, cleared) = drops.get();
            drops.set((count + 1, cleared && self.bytes == [0; HANDLE_BYTES]));
        });
    }
}

impl zeroize::ZeroizeOnDrop for VaultNativeToken {}

impl std::fmt::Debug for VaultNativeToken {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("VaultNativeToken(..)")
    }
}

#[cfg(test)]
thread_local! {
    static TOKEN_DROPS: std::cell::Cell<(usize, bool)> = const { std::cell::Cell::new((0, true)) };
}

#[repr(u32)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VaultNativeStatus {
    Ok = 0,
    InvalidInput = 1,
    InvalidHandle = 2,
    BindingMismatch = 3,
    Pending = 4,
    Expired = 5,
    InvalidLease = 6,
    Unavailable = 7,
    SigningFailed = 8,
    Internal = 9,
    ResponseLimit = 10,
    NetworkMismatch = 11,
    ResourceLimit = 13,
    ViewingUnavailable = 14,
    ViewingStale = 15,
    PassphraseMismatch = 16,
    UnsupportedSapling = 19,
    ConsensusBranchExpiry = 20,
    OneTimeAddressVerificationDisabled = 21,
    UnsupportedRequest = 22,
    UnsupportedVersion = 23,
    BackupMismatch = 24,
    BackupExhausted = 25,
    RoundContinuationUnavailable = 26,
    ExternalSaplingRecipient = 27,
    OrchardInflow = 28,
    SaplingNewFunds = 29,
    MixedPurpose = 30,
    ExpiryOutOfRange = 31,
    PqTransparentSigningDisabled = 32,
    PqTransparentNotOwned = 33,
}

impl VaultNativeStatus {
    /// The name that Kotlin, Swift and Flutter use for a request refusal, the
    /// status a signing request or round can end with for a reason of its own.
    /// Other statuses are folded by each caller and cross no channel by name.
    /// scripts/check-native-refusal-names.py checks every platform table
    /// against this list.
    pub const fn refusal_name(self) -> Option<&'static str> {
        Some(match self {
            Self::InvalidInput => "invalid_input",
            Self::BindingMismatch => "binding_mismatch",
            Self::SigningFailed => "signing_failed",
            Self::NetworkMismatch => "network_mismatch",
            Self::ResourceLimit => "resource_limit",
            Self::UnsupportedSapling => "unsupported_address",
            Self::ConsensusBranchExpiry => "consensus_branch_expiry",
            Self::OneTimeAddressVerificationDisabled => "one_time_address_verification_disabled",
            Self::UnsupportedRequest => "unsupported_request",
            Self::UnsupportedVersion => "unsupported_version",
            Self::RoundContinuationUnavailable => "round_continuation_unavailable",
            Self::ExternalSaplingRecipient => "external_sapling_recipient",
            Self::OrchardInflow => "orchard_inflow",
            Self::SaplingNewFunds => "sapling_new_funds",
            Self::MixedPurpose => "mixed_purpose",
            Self::ExpiryOutOfRange => "expiry_out_of_range",
            Self::PqTransparentSigningDisabled => "pq_transparent_signing_disabled",
            Self::PqTransparentNotOwned => "pq_transparent_not_owned",
            Self::Ok
            | Self::InvalidHandle
            | Self::Pending
            | Self::Expired
            | Self::InvalidLease
            | Self::Unavailable
            | Self::Internal
            | Self::ResponseLimit
            | Self::ViewingUnavailable
            | Self::ViewingStale
            | Self::PassphraseMismatch
            | Self::BackupMismatch
            | Self::BackupExhausted => return None,
        })
    }
}

#[repr(C)]
pub struct VaultNativeLeaseResult {
    pub status: VaultNativeStatus,
    pub lease: VaultNativeToken,
}

#[repr(C)]
pub struct VaultNativeFinishResult {
    pub status: VaultNativeStatus,
    pub response: VaultMobileBuffer,
}

#[repr(C)]
pub struct VaultNativeDisplayResult {
    pub status: VaultNativeStatus,
    pub display: VaultMobileBuffer,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

impl VaultNativeLeaseResult {
    pub(super) fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            lease: VaultNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
        }
    }
}

impl VaultNativeFinishResult {
    pub(super) fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            response: VaultMobileBuffer::empty(),
        }
    }
}

pub(super) fn with_owner<T>(
    f: impl FnOnce(&mut SessionOwner) -> T,
) -> Result<T, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let mut owner = owner.lock().map_err(|_| VaultNativeStatus::Internal)?;
    Ok(f(&mut owner))
}

/// Cancels only the exact active common owner. A foreign or stale token never
/// resets a replacement phrase, address, export, unified-scan, or round owner.
#[unsafe(no_mangle)]
pub extern "C" fn vault_native_cancel_handle(handle: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        with_owner(
            |owner| match owner.cancel_handle(&handle.bytes, Instant::now()) {
                Ok(()) => VaultNativeStatus::Ok,
                Err(StableError::SessionExpired) => VaultNativeStatus::Expired,
                Err(StableError::InvalidHandle) => VaultNativeStatus::InvalidHandle,
                Err(_) => VaultNativeStatus::Internal,
            },
        )
        .unwrap_or(VaultNativeStatus::Internal)
    })
    .unwrap_or(VaultNativeStatus::Internal)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_token_clears_each_owner_before_release() {
        assert_eq!(size_of::<VaultNativeToken>(), HANDLE_BYTES);
        assert_eq!(align_of::<VaultNativeToken>(), align_of::<u8>());
        let original = VaultNativeToken {
            bytes: [0xa5; HANDLE_BYTES],
        };
        TOKEN_DROPS.with(|drops| {
            drops.set((0, true));
            let second = original.clone();
            drop(second);
            assert_eq!(drops.get(), (1, true));
            assert_eq!(original.bytes, [0xa5; HANDLE_BYTES]);
            drop(original);
            assert_eq!(drops.get(), (2, true));
        });
    }

    #[test]
    fn surviving_status_discriminants_remain_stable_across_retired_slots() {
        assert_eq!(VaultNativeStatus::PassphraseMismatch as u32, 16);
        assert_eq!(VaultNativeStatus::UnsupportedSapling as u32, 19);
        assert_eq!(VaultNativeStatus::RoundContinuationUnavailable as u32, 26);
        assert_eq!(VaultNativeStatus::ExternalSaplingRecipient as u32, 27);
        assert_eq!(VaultNativeStatus::OrchardInflow as u32, 28);
        assert_eq!(VaultNativeStatus::SaplingNewFunds as u32, 29);
        assert_eq!(VaultNativeStatus::MixedPurpose as u32, 30);
        assert_eq!(VaultNativeStatus::ExpiryOutOfRange as u32, 31);
        assert_eq!(VaultNativeStatus::PqTransparentSigningDisabled as u32, 32);
        assert_eq!(VaultNativeStatus::PqTransparentNotOwned as u32, 33);
    }

    #[test]
    fn refusal_names_are_distinct_snake_case() {
        let names: Vec<_> = (0..=u32::from(u8::MAX))
            .filter_map(|value| status_from_u32(value).and_then(VaultNativeStatus::refusal_name))
            .collect();
        assert_eq!(names.len(), 18);
        let mut unique = names.clone();
        unique.sort_unstable();
        unique.dedup();
        assert_eq!(unique.len(), names.len());
        assert!(names.iter().all(|name| {
            name.bytes()
                .all(|byte| byte.is_ascii_lowercase() || byte == b'_')
        }));
    }

    fn status_from_u32(value: u32) -> Option<VaultNativeStatus> {
        use VaultNativeStatus::*;
        [
            Ok,
            InvalidInput,
            InvalidHandle,
            BindingMismatch,
            Pending,
            Expired,
            InvalidLease,
            Unavailable,
            SigningFailed,
            Internal,
            ResponseLimit,
            NetworkMismatch,
            ResourceLimit,
            ViewingUnavailable,
            ViewingStale,
            PassphraseMismatch,
            UnsupportedSapling,
            ConsensusBranchExpiry,
            OneTimeAddressVerificationDisabled,
            UnsupportedRequest,
            UnsupportedVersion,
            BackupMismatch,
            BackupExhausted,
            RoundContinuationUnavailable,
            ExternalSaplingRecipient,
            OrchardInflow,
            SaplingNewFunds,
            MixedPurpose,
            ExpiryOutOfRange,
            PqTransparentSigningDisabled,
            PqTransparentNotOwned,
        ]
        .into_iter()
        .find(|status| *status as u32 == value)
    }

    #[test]
    fn exact_cancel_retires_phrase_owner_and_foreign_token_does_not() {
        let _guard = crate::global_c_abi_test_guard();
        let begun = crate::vault_phrase_reveal_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_native_cancel_handle(VaultNativeToken { bytes: [0x55; 32] }),
            VaultNativeStatus::InvalidHandle
        );
        assert!(!with_owner(|owner| owner.is_idle()).unwrap());
        assert_eq!(
            vault_native_cancel_handle(begun.handle),
            VaultNativeStatus::Ok
        );
        assert!(with_owner(|owner| owner.is_idle()).unwrap());
    }

    #[test]
    fn poisoned_owner_stays_closed_until_test_cleanup() {
        let _guard = crate::global_c_abi_test_guard();
        let owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let _ = std::thread::spawn(move || {
            let _locked = owner.lock().unwrap();
            panic!("poison common owner");
        })
        .join();
        assert_eq!(with_owner(|_| ()), Err(VaultNativeStatus::Internal));
        assert_eq!(
            vault_native_cancel_handle(VaultNativeToken { bytes: [0x11; 32] }),
            VaultNativeStatus::Internal
        );
    }
}
