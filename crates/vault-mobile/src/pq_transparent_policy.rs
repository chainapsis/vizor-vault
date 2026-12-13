//! Process-local opt-in for experimental post-quantum transparent signing.
//!
//! The setter publishes the persisted Settings value. The request path in
//! [`crate::pq_transparent_api`] captures a claim before review and checks it
//! again before and after signing.

use crate::experimental_policy::ExperimentalPolicy;
use crate::native_api::VaultNativeStatus;

pub(crate) static POLICY: ExperimentalPolicy =
    ExperimentalPolicy::new(VaultNativeStatus::PqTransparentSigningDisabled);

/// Publishes the persisted setting to this process.
#[unsafe(no_mangle)]
pub extern "C" fn vault_pq_transparent_signing_policy_set(enabled: u32) -> VaultNativeStatus {
    POLICY.set(enabled)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::one_time_policy::POLICY as ONE_TIME;

    #[test]
    fn pq_transparent_policy_starts_off_and_refuses_with_its_own_status() {
        let _guard = crate::lock_process_owner_for_test();
        assert_eq!(
            POLICY.capture(true),
            Err(VaultNativeStatus::PqTransparentSigningDisabled)
        );
        assert_eq!(
            vault_pq_transparent_signing_policy_set(2),
            VaultNativeStatus::InvalidInput
        );
        assert!(!POLICY.enabled());
        assert_eq!(
            vault_pq_transparent_signing_policy_set(1),
            VaultNativeStatus::Ok
        );
        let approved = POLICY.capture(true).unwrap();
        assert_eq!(approved.check(), Ok(()));
        assert_eq!(
            vault_pq_transparent_signing_policy_set(0),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            approved.check(),
            Err(VaultNativeStatus::PqTransparentSigningDisabled)
        );
    }

    #[test]
    fn pq_transparent_and_one_time_policies_are_independent() {
        let _guard = crate::lock_process_owner_for_test();
        assert_eq!(
            vault_pq_transparent_signing_policy_set(1),
            VaultNativeStatus::Ok
        );
        assert!(POLICY.enabled() && !ONE_TIME.enabled());
        assert_eq!(
            crate::vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        let one_time = ONE_TIME.capture(true).unwrap();
        // Same epoch, different policy.
        assert_ne!(POLICY.capture(true).unwrap(), one_time);
        assert_eq!(
            vault_pq_transparent_signing_policy_set(0),
            VaultNativeStatus::Ok
        );
        assert!(!POLICY.enabled() && ONE_TIME.enabled());
        assert_eq!(one_time.check(), Ok(()));
    }
}
