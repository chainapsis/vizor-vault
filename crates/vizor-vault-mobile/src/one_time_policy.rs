//! Process-local opt-in for experimental one-time input verification.

use crate::experimental_policy::ExperimentalPolicy;
use crate::native_api::VaultNativeStatus;

pub(crate) static POLICY: ExperimentalPolicy =
    ExperimentalPolicy::new(VaultNativeStatus::OneTimeAddressVerificationDisabled);

#[cfg(test)]
mod tests;
