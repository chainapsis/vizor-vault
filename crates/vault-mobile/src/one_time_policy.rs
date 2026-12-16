//! Process-local opt-in for experimental one-time input verification.

use crate::experimental_policy::ExperimentalPolicy;
use crate::native_api::VaultNativeStatus;

pub(crate) static POLICY: ExperimentalPolicy =
    ExperimentalPolicy::new(VaultNativeStatus::OneTimeAddressVerificationDisabled);

/// Publishes the persisted setting to this process.
#[unsafe(no_mangle)]
pub extern "C" fn vault_one_time_address_verification_policy_set(
    enabled: u32,
) -> VaultNativeStatus {
    POLICY.set(enabled)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_time_policy_preserves_one_canonical_context_across_networks_and_hidden_identities() {
        let _guard = crate::lock_process_owner_for_test();
        let mut words = [0; vault_store::native_vault::WORD_COUNT];
        words[23] = 102;
        for network in [
            vault_protocol::NetworkId::Mainnet,
            vault_protocol::NetworkId::Testnet,
        ] {
            let material =
                vault_store::native_vault::VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap();
            let passphrase = vault_store::passphrase::NativePassphrase::from_utf8(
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
                let canonical = identity.account_export().unwrap();
                for enabled in [false, true] {
                    assert_eq!(
                        vault_one_time_address_verification_policy_set(u32::from(enabled)),
                        VaultNativeStatus::Ok
                    );
                    assert!(
                        identity
                            .signing_account()
                            .account_export()
                            .same_account_and_fingerprint(&canonical)
                    );
                    assert_eq!(
                        identity.signing_account().transparent_context().network(),
                        identity.signing_account().account_context().network()
                    );
                    assert!(
                        identity
                            .account_export()
                            .unwrap()
                            .same_account_and_fingerprint(&canonical)
                    );
                }
            }
        }
    }

    #[test]
    fn stale_one_time_claim_never_revives_but_standard_claim_survives() {
        let _guard = crate::lock_process_owner_for_test();
        let standard = POLICY.capture(false).unwrap();
        assert_eq!(
            POLICY.capture(true),
            Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
        );
        assert_eq!(
            vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        let approved = POLICY.capture(true).unwrap();
        assert_eq!(approved.check(), Ok(()));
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
        assert_eq!(POLICY.capture(true).unwrap().check(), Ok(()));
    }

    #[test]
    fn policy_starts_off_and_preserves_state_for_invalid_and_busy_updates() {
        let _guard = crate::lock_process_owner_for_test();
        assert!(!POLICY.enabled());
        assert_eq!(
            vault_one_time_address_verification_policy_set(2),
            VaultNativeStatus::InvalidInput
        );
        assert!(!POLICY.enabled());
        assert_eq!(
            vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        assert!(POLICY.enabled());
        let scan = crate::vault_viewing_install_begin();
        assert_eq!(scan.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_one_time_address_verification_policy_set(0),
            VaultNativeStatus::Pending
        );
        assert!(POLICY.enabled());
        assert_eq!(
            crate::vault_viewing_install_cancel(scan.install),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_one_time_address_verification_policy_set(0),
            VaultNativeStatus::Ok
        );
        assert!(!POLICY.enabled());
    }
}
