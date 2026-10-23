use std::{
    sync::{Mutex, OnceLock},
    time::{Duration, Instant},
};

use serde::Serialize;

use crate::native_api::{VaultNativeStatus, VaultNativeToken};

pub(crate) const QR_LIFETIME_TIMED: u32 = 1;
pub(crate) const QR_LIFETIME_UNTIMED: u32 = 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum QrLifetimePolicyKind {
    Timed,
    Untimed,
}

impl QrLifetimePolicyKind {
    const fn tag(self) -> u32 {
        match self {
            Self::Timed => QR_LIFETIME_TIMED,
            Self::Untimed => QR_LIFETIME_UNTIMED,
        }
    }
}

#[derive(Clone, Copy, Debug)]
struct QrLifetimePolicy {
    kind: QrLifetimePolicyKind,
    revision: u64,
}

impl Default for QrLifetimePolicy {
    fn default() -> Self {
        Self {
            kind: QrLifetimePolicyKind::Untimed,
            revision: 1,
        }
    }
}

static QR_LIFETIME_POLICY: OnceLock<Mutex<QrLifetimePolicy>> = OnceLock::new();

fn policy() -> &'static Mutex<QrLifetimePolicy> {
    QR_LIFETIME_POLICY.get_or_init(|| Mutex::new(QrLifetimePolicy::default()))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum QrLifetime {
    Timed { deadline: Instant, revision: u64 },
    Untimed { revision: u64 },
}

impl QrLifetime {
    pub(crate) fn capture(duration: Duration) -> Result<Self, VaultNativeStatus> {
        Self::capture_at(Instant::now(), duration)
    }

    pub(crate) fn capture_at(now: Instant, duration: Duration) -> Result<Self, VaultNativeStatus> {
        let current = *policy()
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        match current.kind {
            QrLifetimePolicyKind::Timed => Ok(Self::Timed {
                deadline: now
                    .checked_add(duration)
                    .ok_or(VaultNativeStatus::Internal)?,
                revision: current.revision,
            }),
            QrLifetimePolicyKind::Untimed => Ok(Self::Untimed {
                revision: current.revision,
            }),
        }
    }

    pub(crate) const fn kind(self) -> u32 {
        match self {
            Self::Timed { .. } => QR_LIFETIME_TIMED,
            Self::Untimed { .. } => QR_LIFETIME_UNTIMED,
        }
    }

    pub(crate) const fn deadline(self) -> Option<Instant> {
        match self {
            Self::Timed { deadline, .. } => Some(deadline),
            Self::Untimed { .. } => None,
        }
    }

    pub(crate) fn is_expired(self) -> bool {
        self.is_expired_at(Instant::now())
    }

    pub(crate) fn is_expired_at(self, now: Instant) -> bool {
        self.deadline().is_some_and(|deadline| deadline <= now)
    }

    pub(crate) fn remaining_ms(self) -> u32 {
        self.remaining_ms_at(Instant::now())
    }

    pub(crate) fn remaining_ms_at(self, now: Instant) -> u32 {
        match self {
            Self::Timed { deadline, .. } => deadline
                .saturating_duration_since(now)
                .as_millis()
                .min(u128::from(u32::MAX)) as u32,
            Self::Untimed { .. } => 0,
        }
    }

    pub(crate) fn permissive_union(self, other: Self) -> Self {
        match (self.deadline(), other.deadline()) {
            (None, _) => self,
            (_, None) => other,
            (Some(left), Some(right)) if left >= right => self,
            (Some(_), Some(_)) => other,
        }
    }

    pub(crate) fn as_json(self) -> QrLifetimeJson {
        match self {
            Self::Timed { .. } => QrLifetimeJson::Timed {
                remaining_ms: self.remaining_ms(),
            },
            Self::Untimed { .. } => QrLifetimeJson::Untimed,
        }
    }

    pub(crate) fn bounded_action_deadline(
        self,
        duration: Duration,
    ) -> Result<Instant, VaultNativeStatus> {
        let action = Instant::now()
            .checked_add(duration)
            .ok_or(VaultNativeStatus::Internal)?;
        Ok(self.deadline().map_or(action, |parent| parent.min(action)))
    }

    pub(crate) fn fresh_phase(self, duration: Duration) -> Result<Self, VaultNativeStatus> {
        match self {
            Self::Timed { revision, .. } => Ok(Self::Timed {
                deadline: Instant::now()
                    .checked_add(duration)
                    .ok_or(VaultNativeStatus::Internal)?,
                revision,
            }),
            Self::Untimed { revision } => Ok(Self::Untimed { revision }),
        }
    }

    pub(crate) fn bounded_phase(self, duration: Duration) -> Result<Self, VaultNativeStatus> {
        match self {
            Self::Timed {
                deadline: parent,
                revision,
            } => Ok(Self::Timed {
                deadline: parent.min(
                    Instant::now()
                        .checked_add(duration)
                        .ok_or(VaultNativeStatus::Internal)?,
                ),
                revision,
            }),
            Self::Untimed { revision } => Ok(Self::Untimed { revision }),
        }
    }

    #[cfg(test)]
    pub(crate) fn set_deadline_for_test(&mut self, deadline: Instant) {
        let revision = match *self {
            Self::Timed { revision, .. } | Self::Untimed { revision } => revision,
        };
        *self = Self::Timed { deadline, revision };
    }

    #[cfg(test)]
    pub(crate) const fn timed_for_test(deadline: Instant) -> Self {
        Self::Timed {
            deadline,
            revision: 1,
        }
    }
}

#[derive(Clone, Copy, Debug, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub(crate) enum QrLifetimeJson {
    Timed {
        #[serde(rename = "remainingMs")]
        remaining_ms: u32,
    },
    Untimed,
}

#[repr(C)]
pub struct VaultQrLifetimePolicyResult {
    pub status: VaultNativeStatus,
    pub lifetime_kind: u32,
    pub revision: u64,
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

fn policy_result(current: QrLifetimePolicy) -> VaultQrLifetimePolicyResult {
    VaultQrLifetimePolicyResult {
        status: VaultNativeStatus::Ok,
        lifetime_kind: current.kind.tag(),
        revision: current.revision,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_qr_lifetime_policy() -> VaultQrLifetimePolicyResult {
    let current = *policy()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    policy_result(current)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_qr_lifetime_policy_set(lifetime_kind: u32) -> VaultQrLifetimePolicyResult {
    let requested = match lifetime_kind {
        QR_LIFETIME_TIMED => QrLifetimePolicyKind::Timed,
        QR_LIFETIME_UNTIMED => QrLifetimePolicyKind::Untimed,
        _ => {
            return VaultQrLifetimePolicyResult {
                status: VaultNativeStatus::InvalidInput,
                lifetime_kind: 0,
                revision: 0,
            };
        }
    };
    let mut current = policy()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    if current.kind != requested {
        current.kind = requested;
        current.revision = current.revision.saturating_add(1);
    }
    policy_result(*current)
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    let mut current = policy()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    *current = QrLifetimePolicy::default();
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn json_contract_uses_camel_case_for_timed_remaining_duration() {
        assert_eq!(
            serde_json::to_value(QrLifetimeJson::Timed { remaining_ms: 1234 }).unwrap(),
            json!({"kind": "timed", "remainingMs": 1234}),
        );
    }

    #[test]
    fn json_contract_keeps_untimed_lifetime_minimal() {
        assert_eq!(
            serde_json::to_value(QrLifetimeJson::Untimed).unwrap(),
            json!({"kind": "untimed"}),
        );
    }

    #[test]
    fn policy_is_revisioned_only_on_change_and_captures_per_exchange() {
        let _guard = crate::global_c_abi_test_guard();
        let initial = vault_qr_lifetime_policy();
        assert_eq!(initial.status, VaultNativeStatus::Ok);
        assert_eq!(initial.lifetime_kind, QR_LIFETIME_UNTIMED);
        assert_eq!(initial.revision, 1);

        let unchanged = vault_qr_lifetime_policy_set(QR_LIFETIME_UNTIMED);
        assert_eq!(unchanged.revision, 1);
        let untimed = QrLifetime::capture(Duration::from_secs(120)).unwrap();

        let changed = vault_qr_lifetime_policy_set(QR_LIFETIME_TIMED);
        assert_eq!(changed.lifetime_kind, QR_LIFETIME_TIMED);
        assert_eq!(changed.revision, 2);
        let timed = QrLifetime::capture(Duration::from_secs(120)).unwrap();
        assert_eq!(untimed.kind(), QR_LIFETIME_UNTIMED);
        assert_eq!(timed.kind(), QR_LIFETIME_TIMED);
        assert_eq!(untimed.remaining_ms(), 0);
        assert!(timed.remaining_ms() > 0);

        let repeated = vault_qr_lifetime_policy_set(QR_LIFETIME_TIMED);
        assert_eq!(repeated.revision, 2);
        let invalid = vault_qr_lifetime_policy_set(0);
        assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
        assert_eq!(invalid.lifetime_kind, 0);
        assert_eq!(invalid.revision, 0);
        assert_eq!(vault_qr_lifetime_policy().revision, 2);
    }

    #[test]
    fn fresh_and_bounded_phase_transitions_keep_their_distinct_contracts() {
        let now = Instant::now();
        let parent_deadline = now + Duration::from_secs(30);
        let fresh = QrLifetime::timed_for_test(parent_deadline)
            .fresh_phase(Duration::from_secs(120))
            .unwrap();
        assert!(fresh.deadline().unwrap() >= now + Duration::from_secs(119));
        assert!(fresh.deadline().unwrap() <= now + Duration::from_secs(121));

        let bounded = QrLifetime::timed_for_test(parent_deadline)
            .bounded_phase(Duration::from_secs(120))
            .unwrap();
        assert_eq!(bounded.deadline(), Some(parent_deadline));

        let short_child = QrLifetime::timed_for_test(now + Duration::from_secs(300))
            .bounded_phase(Duration::from_secs(1))
            .unwrap();
        assert!(short_child.deadline().unwrap() <= now + Duration::from_secs(2));

        let untimed_fresh = QrLifetime::Untimed { revision: 7 }
            .fresh_phase(Duration::from_secs(1))
            .unwrap();
        let untimed_bounded = QrLifetime::Untimed { revision: 7 }
            .bounded_phase(Duration::from_secs(1))
            .unwrap();
        assert_eq!(untimed_fresh, QrLifetime::Untimed { revision: 7 });
        assert_eq!(untimed_bounded, QrLifetime::Untimed { revision: 7 });

        let later = QrLifetime::Timed {
            deadline: now + Duration::from_secs(60),
            revision: 9,
        };
        assert_eq!(
            QrLifetime::timed_for_test(parent_deadline).permissive_union(later),
            later
        );
        assert_eq!(
            later.permissive_union(QrLifetime::Untimed { revision: 10 }),
            QrLifetime::Untimed { revision: 10 }
        );
    }
}
