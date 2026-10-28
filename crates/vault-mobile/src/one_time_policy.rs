//! Process-local opt-in for experimental one-time input verification.

use std::sync::atomic::{AtomicU64, Ordering};

use vault_core::spend_v2::{AddressSourceV2, SpendReviewV2};
use vault_protocol::AccountPairingEnvelopeV1;

use crate::native_api::VaultNativeStatus;

static POLICY: AtomicU64 = AtomicU64::new(2);

#[cfg(test)]
pub(crate) fn enabled() -> bool {
    POLICY.load(Ordering::Acquire) & 1 != 0
}

/// Standard operations carry no policy restriction. OT operations retain the
/// exact native publication epoch, including an OFF-then-ON transition.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Claim(Option<u64>);

impl Claim {
    pub(crate) fn capture(required: bool) -> Result<Self, VaultNativeStatus> {
        let epoch = POLICY.load(Ordering::Acquire);
        if required && epoch & 1 == 0 {
            return Err(VaultNativeStatus::OneTimeAddressVerificationDisabled);
        }
        Ok(Self(required.then_some(epoch)))
    }

    pub(crate) fn for_review(review: &SpendReviewV2) -> Result<Self, VaultNativeStatus> {
        Self::capture(
            review
                .inputs
                .iter()
                .any(|input| input.address_source != AddressSourceV2::Standard),
        )
    }

    pub(crate) fn check(self) -> Result<(), VaultNativeStatus> {
        if self
            .0
            .is_some_and(|epoch| epoch & 1 == 0 || POLICY.load(Ordering::Acquire) != epoch)
        {
            Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
        } else {
            Ok(())
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Publication(u64);

impl Publication {
    pub(crate) fn capture() -> Self {
        Self(POLICY.load(Ordering::Acquire))
    }

    pub(crate) fn check(self) -> Result<(), VaultNativeStatus> {
        if POLICY.load(Ordering::Acquire) == self.0 {
            Ok(())
        } else {
            Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
        }
    }

    pub(crate) fn project_pairing(
        self,
        mut pairing: AccountPairingEnvelopeV1,
    ) -> AccountPairingEnvelopeV1 {
        if self.0 & 1 == 0 {
            pairing.base_account.capabilities.0 &=
                !vault_protocol::AccountCapabilities::SIGN_ONE_TIME_IVK_V1;
        }
        pairing
    }
}

pub(crate) fn select_context(
    identity: &vault_core::native_vault::VaultProcessViewingIdentity,
    requested: vault_protocol::OperationContextCommitment,
) -> Result<vault_core::transparent_operation::TransparentOperationContext, VaultNativeStatus> {
    for enabled in [false, true] {
        let context = identity
            .transparent_operation_projection(enabled)
            .map_err(|_| VaultNativeStatus::BindingMismatch)?;
        let commitment = context
            .paired_account()
            .operation_context_commitment()
            .map_err(|_| VaultNativeStatus::BindingMismatch)?;
        if commitment == requested {
            return Ok(context);
        }
    }
    Err(VaultNativeStatus::BindingMismatch)
}

/// Updates native policy only when every private operation has retired.
/// Persistence is owned by each native platform before it publishes success.
#[unsafe(no_mangle)]
pub extern "C" fn vault_one_time_address_verification_policy_set(
    enabled: u32,
) -> VaultNativeStatus {
    let _network = crate::network_api::entry();
    let enabled = match enabled {
        0 => false,
        1 => true,
        _ => return VaultNativeStatus::InvalidInput,
    };
    std::panic::catch_unwind(|| {
        crate::viewing_api::with_one_time_policy_update(|| {
            let current = POLICY.load(Ordering::Acquire);
            if current & 1 != u64::from(enabled) {
                let next = current
                    .checked_add(2)
                    .ok_or(VaultNativeStatus::ResourceLimit)?;
                POLICY.store((next & !1) | u64::from(enabled), Ordering::Release);
            }
            Ok(())
        })
    })
    .unwrap_or(VaultNativeStatus::Internal)
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    POLICY.store(2, Ordering::Release);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_time_policy_projects_only_capability_across_networks_and_hidden_identities() {
        let _guard = crate::lock_process_owner_for_test();
        let mut words = [0; vault_core::native_vault::WORD_COUNT];
        words[23] = 102;
        for network in [
            vault_protocol::NetworkId::Mainnet,
            vault_protocol::NetworkId::Testnet,
        ] {
            let material =
                vault_core::native_vault::VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap();
            let passphrase = vault_core::passphrase::NativePassphrase::from_utf8(
                zeroize::Zeroizing::new(b"D9 public fixture".to_vec()),
            )
            .unwrap();
            for hidden in [false, true] {
                let identity = if hidden {
                    material.process_viewing_identity_with_passphrase(&passphrase)
                } else {
                    material.process_viewing_identity()
                }
                .unwrap();
                let canonical = identity.account_pairing_envelope().unwrap();
                for enabled in [false, true] {
                    assert_eq!(
                        vault_one_time_address_verification_policy_set(u32::from(enabled)),
                        VaultNativeStatus::Ok
                    );
                    let published = Publication::capture().project_pairing(canonical.clone());
                    assert_eq!(
                        published.base_account.capabilities.0,
                        if enabled { 23 } else { 7 }
                    );
                    let context = select_context(
                        &identity,
                        published.operation_context_commitment().unwrap(),
                    )
                    .unwrap();
                    assert_eq!(context.paired_account(), &published);
                    let mut restored = published;
                    restored.base_account.capabilities.0 |=
                        vault_protocol::AccountCapabilities::SIGN_ONE_TIME_IVK_V1;
                    assert_eq!(restored, canonical);
                    assert_eq!(identity.account_pairing_envelope().unwrap(), canonical);
                }
            }
        }
    }

    #[test]
    fn stale_one_time_claim_never_revives_but_standard_claim_survives() {
        let _guard = crate::lock_process_owner_for_test();
        let standard = Claim::capture(false).unwrap();
        let disclosure = Publication::capture();
        assert_eq!(
            Claim::capture(true),
            Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
        );
        assert_eq!(
            vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        let approved = Claim::capture(true).unwrap();
        assert_eq!(approved.check(), Ok(()));
        assert!(disclosure.check().is_err());
        assert_eq!(
            vault_one_time_address_verification_policy_set(0),
            VaultNativeStatus::Ok
        );
        assert!(approved.check().is_err());
        assert_eq!(
            vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        assert!(approved.check().is_err());
        assert_eq!(standard.check(), Ok(()));
        assert_eq!(Claim::capture(true).unwrap().check(), Ok(()));
    }

    #[test]
    fn policy_starts_off_and_preserves_state_for_invalid_and_busy_updates() {
        let _guard = crate::lock_process_owner_for_test();
        assert!(!enabled());
        assert_eq!(
            vault_one_time_address_verification_policy_set(2),
            VaultNativeStatus::InvalidInput
        );
        assert!(!enabled());
        assert_eq!(
            vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        assert!(enabled());
        let scan = crate::vault_viewing_install_begin();
        assert_eq!(scan.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_one_time_address_verification_policy_set(0),
            VaultNativeStatus::Pending
        );
        assert!(enabled());
        assert_eq!(
            crate::vault_viewing_install_cancel(scan.install),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_one_time_address_verification_policy_set(0),
            VaultNativeStatus::Ok
        );
        assert!(!enabled());
    }
}
