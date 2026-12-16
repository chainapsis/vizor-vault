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
mod tests;
