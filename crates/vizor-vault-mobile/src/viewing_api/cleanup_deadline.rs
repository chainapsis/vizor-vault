//! One cleanup deadline shared by the passphrase-account and addition owners.
//!
//! A cleanup that was still pending when the process slept past its deadline
//! gets one new 10-second budget. The existing retry back-off (10 ms to 1 s)
//! continues inside that budget, and only a claim still held when it ends
//! latches the cleanup fault. A later gap never renews the budget.

const SLEEP_GRACE_MS: u64 = 10_000;
/// Normal wakes follow the 1 s retry ceiling, so a longer silence is a gap.
const WAKE_GAP_MS: u64 = 1_000;

#[derive(Clone, Copy, Debug)]
pub(super) struct CleanupDeadline {
    base_ms: u64,
    grace_until_ms: Option<u64>,
    last_attempt_ms: u64,
}

impl CleanupDeadline {
    pub(super) fn new(now_ms: u64, base_ms: u64) -> Self {
        Self {
            base_ms,
            grace_until_ms: None,
            last_attempt_ms: now_ms,
        }
    }

    /// Effective deadline: the base deadline until a sleep gap starts the one
    /// grace budget, then that fixed end. Never renewed by a later gap.
    pub(super) fn due_ms(&self) -> u64 {
        self.grace_until_ms.unwrap_or(self.base_ms)
    }

    pub(super) fn due(&self, now_ms: u64) -> bool {
        now_ms >= self.due_ms()
    }

    pub(super) fn in_grace(&self) -> bool {
        self.grace_until_ms.is_some()
    }

    /// Records a Pending cleanup result at `now_ms` and returns whether the
    /// cleanup budget has ended with the claim still held.
    pub(super) fn pending(&mut self, now_ms: u64) -> bool {
        let gap = now_ms.saturating_sub(self.last_attempt_ms) > WAKE_GAP_MS;
        self.last_attempt_ms = now_ms;
        if now_ms < self.base_ms {
            return false;
        }
        if self.grace_until_ms.is_none() {
            if gap {
                self.grace_until_ms = Some(now_ms.saturating_add(SLEEP_GRACE_MS));
                return false;
            }
            return true;
        }
        now_ms >= self.due_ms()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normal_deadline_latches_without_a_sleep_gap() {
        let mut deadline = CleanupDeadline::new(1_000, 121_000);
        let mut now = 1_000;
        while now < 121_000 {
            assert!(!deadline.pending(now));
            now += 1_000;
        }
        assert!(deadline.pending(now));
        assert!(!deadline.in_grace());
    }

    #[test]
    fn sleep_gap_grants_one_fixed_ten_second_budget() {
        let mut deadline = CleanupDeadline::new(1_000, 121_000);
        assert!(!deadline.pending(1_000));
        assert!(!deadline.pending(200_000));
        assert!(deadline.in_grace());
        assert_eq!(deadline.due_ms(), 210_000);
        // A second gap inside the budget does not renew it.
        assert!(!deadline.pending(209_999));
        assert_eq!(deadline.due_ms(), 210_000);
        assert!(deadline.pending(210_000));
    }
}
