//! Process-local opt-in shared by the experimental settings.

use std::sync::atomic::{AtomicU64, Ordering};

use crate::native_api::VaultNativeStatus;

/// One setting's publication epoch; the low bit is ON. Each setting owns its
/// own static, so changing one never changes another.
#[derive(Debug)]
pub(crate) struct ExperimentalPolicy {
    epoch: AtomicU64,
    disabled: VaultNativeStatus,
}

/// A policy is a process static, so its address is its identity.
impl PartialEq for ExperimentalPolicy {
    fn eq(&self, other: &Self) -> bool {
        std::ptr::eq(self, other)
    }
}

impl Eq for ExperimentalPolicy {}

/// Standard operations carry no policy restriction. Opted-in operations retain
/// the exact native publication epoch, including an OFF-then-ON transition.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Claim(Option<(&'static ExperimentalPolicy, u64)>);

impl Claim {
    /// An operation that has no experimental setting gate.
    pub(crate) const fn unrestricted() -> Self {
        Self(None)
    }

    pub(crate) fn check(self) -> Result<(), VaultNativeStatus> {
        let Some((policy, epoch)) = self.0 else {
            return Ok(());
        };
        if epoch & 1 == 0 || policy.epoch.load(Ordering::Acquire) != epoch {
            Err(policy.disabled)
        } else {
            Ok(())
        }
    }
}

impl ExperimentalPolicy {
    /// Starts OFF. `disabled` is the refusal for a claim without a current ON.
    pub(crate) const fn new(disabled: VaultNativeStatus) -> Self {
        Self {
            epoch: AtomicU64::new(2),
            disabled,
        }
    }

    pub(crate) fn capture(&'static self, required: bool) -> Result<Claim, VaultNativeStatus> {
        let epoch = self.epoch.load(Ordering::Acquire);
        if required && epoch & 1 == 0 {
            return Err(self.disabled);
        }
        Ok(Claim(required.then_some((self, epoch))))
    }

    /// Updates native policy only when every private operation has retired.
    /// Persistence is owned by each native platform before it publishes success.
    pub(crate) fn set(&self, enabled: u32) -> VaultNativeStatus {
        let _network = crate::network_api::entry();
        let enabled = match enabled {
            0 => false,
            1 => true,
            _ => return VaultNativeStatus::InvalidInput,
        };
        std::panic::catch_unwind(|| {
            crate::viewing_api::with_experimental_policy_update(|| {
                let current = self.epoch.load(Ordering::Acquire);
                if current & 1 != u64::from(enabled) {
                    let next = current
                        .checked_add(2)
                        .ok_or(VaultNativeStatus::ResourceLimit)?;
                    self.epoch
                        .store((next & !1) | u64::from(enabled), Ordering::Release);
                }
                Ok(())
            })
        })
        .unwrap_or(VaultNativeStatus::Internal)
    }

    #[cfg(test)]
    pub(crate) fn enabled(&self) -> bool {
        self.epoch.load(Ordering::Acquire) & 1 != 0
    }

    #[cfg(test)]
    pub(crate) fn reset_for_test(&self) {
        self.epoch.store(2, Ordering::Release);
    }
}
