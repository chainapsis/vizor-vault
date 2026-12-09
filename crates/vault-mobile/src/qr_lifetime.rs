use std::time::{Duration, Instant};

use crate::native_api::{VaultNativeStatus, VaultNativeToken};

pub(crate) const QR_LIFETIME_TIMED: u32 = 1;
pub(crate) const QR_LIFETIME_UNTIMED: u32 = 2;

/// QR presentation does not expire with elapsed time. A finite deadline can
/// only be injected by boundary tests; protected work owns its separate budget.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct QrLifetime {
    deadline: Option<Instant>,
}

impl QrLifetime {
    pub(crate) fn capture(duration: Duration) -> Result<Self, VaultNativeStatus> {
        Self::capture_at(Instant::now(), duration)
    }

    pub(crate) fn capture_at(
        _now: Instant,
        _duration: Duration,
    ) -> Result<Self, VaultNativeStatus> {
        #[cfg(test)]
        if FINITE_TEST_CAPTURES.load(std::sync::atomic::Ordering::SeqCst) {
            return Ok(Self {
                deadline: Some(
                    _now.checked_add(_duration)
                        .ok_or(VaultNativeStatus::Internal)?,
                ),
            });
        }
        Ok(Self { deadline: None })
    }

    pub(crate) const fn kind(self) -> u32 {
        if self.deadline.is_some() {
            QR_LIFETIME_TIMED
        } else {
            QR_LIFETIME_UNTIMED
        }
    }

    pub(crate) const fn deadline(self) -> Option<Instant> {
        self.deadline
    }

    pub(crate) fn is_expired(self) -> bool {
        self.is_expired_at(Instant::now())
    }

    pub(crate) fn is_expired_at(self, now: Instant) -> bool {
        self.deadline.is_some_and(|deadline| deadline <= now)
    }

    pub(crate) fn remaining_ms(self) -> u32 {
        self.remaining_ms_at(Instant::now())
    }

    pub(crate) fn remaining_ms_at(self, now: Instant) -> u32 {
        self.deadline.map_or(0, |deadline| {
            deadline
                .saturating_duration_since(now)
                .as_millis()
                .min(u128::from(u32::MAX)) as u32
        })
    }

    pub(crate) fn permissive_union(self, other: Self) -> Self {
        match (self.deadline, other.deadline) {
            (None, _) => self,
            (_, None) => other,
            (Some(left), Some(right)) if left >= right => self,
            (Some(_), Some(_)) => other,
        }
    }

    pub(crate) fn bounded_action_deadline(
        self,
        duration: Duration,
    ) -> Result<Instant, VaultNativeStatus> {
        let action = Instant::now()
            .checked_add(duration)
            .ok_or(VaultNativeStatus::Internal)?;
        Ok(self.deadline.map_or(action, |parent| parent.min(action)))
    }

    #[cfg(test)]
    pub(crate) fn set_deadline_for_test(&mut self, deadline: Instant) {
        self.deadline = Some(deadline);
    }

    #[cfg(test)]
    pub(crate) const fn timed_for_test(deadline: Instant) -> Self {
        Self {
            deadline: Some(deadline),
        }
    }
}

#[repr(C)]
pub struct VaultQrLifetimeLeaseResult {
    pub status: VaultNativeStatus,
    pub lease: VaultNativeToken,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

impl VaultQrLifetimeLeaseResult {
    pub(crate) fn success(lease: VaultNativeToken, lifetime: QrLifetime) -> Self {
        Self {
            status: VaultNativeStatus::Ok,
            lease,
            lifetime_kind: lifetime.kind(),
            remaining_ms: lifetime.remaining_ms(),
        }
    }
    pub(crate) fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            lease: VaultNativeToken { bytes: [0; 32] },
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn qr_presentation_is_untimed_but_protected_work_remains_bounded() {
        let _guard = crate::global_c_abi_test_guard();
        let lifetime = QrLifetime::capture(Duration::from_secs(120)).unwrap();
        let later = Instant::now() + Duration::from_secs(3600);
        assert_eq!(lifetime.kind(), QR_LIFETIME_UNTIMED);
        assert_eq!(lifetime.remaining_ms_at(later), 0);
        assert!(!lifetime.is_expired_at(later));
        let before = Instant::now();
        let deadline = lifetime
            .bounded_action_deadline(Duration::from_secs(120))
            .unwrap();
        assert!(deadline >= before);
        assert!(deadline <= Instant::now() + Duration::from_secs(120));
    }
    #[test]
    fn permissive_union_preserves_the_longer_boundary_deadline() {
        let now = Instant::now();
        let later = QrLifetime::timed_for_test(now + Duration::from_secs(60));
        assert_eq!(
            QrLifetime::timed_for_test(now + Duration::from_secs(30)).permissive_union(later),
            later
        );
        let untimed = QrLifetime { deadline: None };
        assert_eq!(later.permissive_union(untimed), untimed);
    }
}

// Fault injection for finite-boundary cleanup tests; no production setting or ABI.
#[cfg(test)]
static FINITE_TEST_CAPTURES: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);
#[cfg(test)]
pub(crate) fn finite_captures_for_test(finite: bool) {
    FINITE_TEST_CAPTURES.store(finite, std::sync::atomic::Ordering::SeqCst);
}
