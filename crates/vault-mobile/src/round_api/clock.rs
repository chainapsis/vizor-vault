//! The window of one approval, on native's sleep-inclusive clock.
//!
//! `Instant` stops while the phone sleeps, so it never decides an approval by
//! itself. Native reports its clock with `approve`, `finish`, the first display
//! and every lifecycle event. `Instant` only adds the time since that report.

use super::*;

const WINDOW_MS: u64 = SESSION_TIMEOUT.as_millis() as u64;
const MAX_REPORTED_MS: u64 = u64::MAX - WINDOW_MS;

/// Rejects native clock values whose deadline arithmetic would overflow.
///
/// The largest window is the approval timeout, so a report past this bound
/// cannot open or expire a round. Rejected values must not reach `observe`,
/// which would keep them as the process-wide maximum.
pub(crate) fn validate_now_ms(now_ms: u64) -> Result<(), VaultNativeStatus> {
    if now_ms > MAX_REPORTED_MS {
        Err(VaultNativeStatus::InvalidInput)
    } else {
        Ok(())
    }
}

#[derive(Default)]
pub(super) struct ActionClock(Option<(u64, Instant)>);

impl ActionClock {
    /// Takes a native report. Time never moves back.
    pub(super) fn observe(&mut self, now_ms: u64) -> u64 {
        let now = self.now().max(now_ms);
        self.0 = Some((now, Instant::now()));
        now
    }

    pub(super) fn now(&self) -> u64 {
        self.0.map_or(0, |(reported, at)| {
            let since = u64::try_from(at.elapsed().as_millis()).unwrap_or(u64::MAX);
            reported.saturating_add(since)
        })
    }

    pub(super) fn window(&mut self, now_ms: u64) -> Result<u64, VaultNativeStatus> {
        let deadline = self
            .now()
            .max(now_ms)
            .checked_add(WINDOW_MS)
            .ok_or(VaultNativeStatus::Internal)?;
        self.observe(now_ms);
        Ok(deadline)
    }

    pub(super) fn check(&self, deadline: u64) -> Result<(), VaultNativeStatus> {
        if self.now() >= deadline {
            Err(VaultNativeStatus::Expired)
        } else {
            Ok(())
        }
    }
}
