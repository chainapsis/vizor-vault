//! Process-local opt-in for experimental one-time input verification.

use crate::experimental_policy::ExperimentalPolicy;
use crate::native_api::VaultNativeStatus;

const fn mobile_policy() -> ExperimentalPolicy {
    ExperimentalPolicy::new(
        VaultNativeStatus::OneTimeAddressVerificationDisabled,
        vizor_vault_core::spend::SpendPolicy::ONE_TIME_ADDRESS_SIGNING_AVAILABLE,
    )
}

#[cfg(not(test))]
pub(crate) static POLICY: ExperimentalPolicy = mobile_policy();

// Only unit tests may exercise the retained opt-in and revocation machinery.
#[cfg(test)]
pub(crate) static POLICY: ExperimentalPolicy =
    ExperimentalPolicy::new(VaultNativeStatus::OneTimeAddressVerificationDisabled, true);

#[cfg(test)]
mod tests;
