//! Shared deadlines on the native sleep-inclusive clock.
//!
//! `Instant` stops while the phone sleeps, so it never decides an approval by
//! itself. Native reports its clock with `approve`, `finish`, the first display
//! and every lifecycle event. `Instant` counts time since the last anchor.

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
pub(super) struct ActionClock {
    // Keep the native high-water mark separate from elapsed time.
    pub(super) reported_ms: u64,
    anchor: Option<(u64, Instant)>,
    #[cfg(test)]
    fixed_instant: Option<Instant>,
}

/// Scripted native timelines pin only the Instant input for this owner.
/// The same anchor and high-water logic still processes every native report.
#[cfg(test)]
pub(crate) fn freeze_elapsed_time_for_test() {
    let mut owner = viewing_api::owner().lock().unwrap();
    let clock = &mut owner.scans.round.clock;
    assert!(clock.anchor.is_none(), "freeze before the first report");
    clock.fixed_instant = Some(Instant::now());
}

impl ActionClock {
    fn sample(&self) -> Instant {
        #[cfg(test)]
        if let Some(at) = self.fixed_instant {
            return at;
        }
        Instant::now()
    }

    /// Return the effective time at the same instant used to update the anchor.
    pub(super) fn observe(&mut self, now_ms: u64) -> u64 {
        let at = self.sample();
        let current = self.now_at(at);
        self.reported_ms = self.reported_ms.max(now_ms);
        // Only a report ahead of the running clock starts a new interval.
        // Replaying stale reports must not discard fractional milliseconds.
        if self.anchor.is_none() || now_ms > current {
            self.anchor = Some((now_ms, at));
        }
        self.reported_ms.max(current)
    }

    pub(super) fn now(&self) -> u64 {
        self.now_at(self.sample())
    }

    fn now_at(&self, at: Instant) -> u64 {
        self.anchor.map_or(0, |(reported, anchor)| {
            let elapsed = at.saturating_duration_since(anchor).as_millis();
            reported.saturating_add(u64::try_from(elapsed).unwrap_or(u64::MAX))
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

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn backward_reports_count_elapsed_time_and_forward_jumps_reanchor_once() {
        let mut clock = ActionClock::default();
        assert_eq!(clock.observe(1_000), 1_000);
        let original = clock.anchor;
        let mut previous = 1_000;
        for report in [900, 800] {
            std::thread::sleep(Duration::from_millis(10));
            let effective = clock.observe(report);
            assert!(effective >= previous + 10);
            assert_eq!(clock.reported_ms, 1_000);
            assert_eq!(clock.anchor, original);
            previous = effective;
        }

        // A report can advance the native high-water mark but still lag Rust.
        assert!(clock.observe(1_001) >= previous);
        assert_eq!(clock.reported_ms, 1_001);
        assert_eq!(clock.anchor, original);

        let jump = previous + 60_000;
        assert_eq!(clock.observe(jump), jump);
        assert_eq!(clock.reported_ms, jump);
        let anchor = clock.anchor;
        let (_, at) = anchor.unwrap();
        assert_eq!(clock.now_at(at + Duration::from_millis(10)), jump + 10);
        std::thread::sleep(Duration::from_millis(10));
        let effective = clock.observe(jump);
        assert!(effective >= jump + 10);
        assert!(clock.now() >= effective);
        assert_eq!(clock.anchor, anchor);
    }

    #[test]
    fn elapsed_time_saturates_without_accepting_overflowing_reports() {
        let mut clock = ActionClock::default();
        assert_eq!(validate_now_ms(MAX_REPORTED_MS), Ok(()));
        assert_eq!(
            validate_now_ms(MAX_REPORTED_MS + 1),
            Err(VaultNativeStatus::InvalidInput)
        );
        assert_eq!(clock.window(MAX_REPORTED_MS), Ok(u64::MAX));
        let (_, at) = clock.anchor.unwrap();
        assert_eq!(
            clock.now_at(at + Duration::from_millis(WINDOW_MS + 1)),
            u64::MAX
        );
        assert_eq!(clock.window(u64::MAX), Err(VaultNativeStatus::Internal));
        assert_eq!(clock.reported_ms, MAX_REPORTED_MS);
    }
}
