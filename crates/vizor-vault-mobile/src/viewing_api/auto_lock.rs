//! Process Auto-lock presence and deadline.
//!
//! [`lifecycle`](super::lifecycle) feeds this machine OS lifecycle events with
//! the native sleep-inclusive monotonic millisecond clock. It never reads
//! `Instant`, which stops while the phone sleeps. A decision to lock installs
//! the session fence in the same critical section, and `admitted` stays false
//! until that Lock drains and a safe foreground check follows.

/// The delays a user can choose.
pub(crate) const AUTO_LOCK_DELAYS_SECONDS: [u64; 3] = [0, 30, 60];

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
enum Presence {
    #[default]
    Foreground,
    Inactive,
    /// `None` after expiry or an immediate lock consumed the deadline.
    Background {
        deadline_ms: Option<u64>,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum AutoLockEvent {
    Active,
    Inactive,
    Background,
    LockNow,
    /// The grace deadline may have passed.
    Wake,
    Admission,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(super) struct AutoLockDecision {
    /// The session must be locked, whether or not a Lock already runs.
    pub(super) lock: bool,
    /// This decision needs a new session fence and one Lock.
    pub(super) request: bool,
    pub(super) admitted: bool,
    pub(super) background: bool,
    /// This event began a new background epoch.
    pub(super) entered: bool,
}

/// A fresh process has no deadline; restart begins locked in the wallet owner.
#[derive(Default)]
pub(super) struct AutoLock {
    presence: Presence,
    // Cap the configured delay for hidden accounts. Preserve the first
    // focus loss across duplicate callbacks and escalation to background.
    hidden_deadline: Option<u64>,
    /// Start of the current external inactivity period when no internal OS
    /// prompt owned it, so a hidden context published mid-inactivity inherits
    /// the original deadline.
    external_inactive_since: Option<u64>,
    /// Auto-lock asked for a Lock and has admitted nothing since.
    requested: bool,
    /// Stored delay; zero until policy storage reads a valid record or fails
    /// closed to immediate locking.
    delay_seconds: u64,
}

impl AutoLock {
    pub(super) fn set_delay_seconds(&mut self, delay: u64) {
        self.delay_seconds = if AUTO_LOCK_DELAYS_SECONDS.contains(&delay) {
            delay
        } else {
            0
        };
    }

    pub(super) fn observe_hidden(
        &mut self,
        event: AutoLockEvent,
        now_ms: u64,
        hidden: bool,
        prompt: bool,
    ) {
        if event == AutoLockEvent::Inactive && !prompt && !self.requested {
            self.external_inactive_since.get_or_insert(now_ms);
        }
        if !hidden {
            self.hidden_deadline = None;
        } else if !self.requested
            && (event == AutoLockEvent::Background || (event == AutoLockEvent::Inactive && !prompt))
        {
            let since = self.external_inactive_since.unwrap_or(now_ms);
            self.arm_hidden(since);
        }
    }

    fn arm_hidden(&mut self, since_ms: u64) {
        let delay_ms = self.delay_seconds.min(15) * 1_000;
        self.hidden_deadline
            .get_or_insert(since_ms.saturating_add(delay_ms));
    }

    /// Arms the capped hidden deadline when a hidden context becomes
    /// pending or active while the app is already in external inactivity.
    pub(super) fn arm_hidden_if_inactive(&mut self) {
        if !self.requested
            && self.presence == Presence::Inactive
            && let Some(since_ms) = self.external_inactive_since
        {
            self.arm_hidden(since_ms);
        }
    }

    /// `lock_pending` is the session fence before this event.
    pub(super) fn apply(
        &mut self,
        event: AutoLockEvent,
        now_ms: u64,
        device_safe: bool,
        lock_pending: bool,
    ) -> AutoLockDecision {
        let mut entered = false;
        let lock = match event {
            AutoLockEvent::Active => {
                let lock = !device_safe || self.expired(now_ms);
                self.hidden_deadline = None;
                self.external_inactive_since = None;
                // A completed drain may reactivate registration only for a safe return.
                self.presence = if device_safe {
                    Presence::Foreground
                } else {
                    Presence::Inactive
                };
                lock
            }
            AutoLockEvent::Inactive => {
                // Only a hidden session arms grace on inactivity. The screen
                // turning off also arrives as inactivity, and it locks.
                if self.presence == Presence::Foreground {
                    self.presence = Presence::Inactive;
                }
                !device_safe || self.expired(now_ms)
            }
            AutoLockEvent::Background => {
                if self.is_background() {
                    // Duplicate callbacks share the first captured epoch.
                    self.hidden_deadline.is_some() && (!device_safe || self.expired(now_ms))
                } else if self.requested {
                    // Nothing was admitted after the requested Lock, so this
                    // background has no session to keep through a grace period.
                    entered = true;
                    self.external_inactive_since = None;
                    self.presence = Presence::Background { deadline_ms: None };
                    false
                } else {
                    entered = true;
                    self.external_inactive_since = None;
                    let deadline_ms = self.hidden_deadline.or_else(|| {
                        self.delay_seconds
                            .checked_mul(1_000)
                            .and_then(|delay| now_ms.checked_add(delay))
                    });
                    self.presence = Presence::Background { deadline_ms };
                    deadline_ms.is_none() || !device_safe || self.expired(now_ms)
                }
            }
            AutoLockEvent::LockNow => true,
            // Native also wakes for other work. Without a deadline there is
            // nothing to decide, and before it this only looks again later.
            AutoLockEvent::Wake => {
                self.deadline().is_some() && (!device_safe || self.expired(now_ms))
            }
            AutoLockEvent::Admission => !device_safe || self.expired(now_ms),
        };
        // One Lock covers every check until the next admission. An explicit
        // LockNow always locks, and an actual return to an unsafe device asks
        // again because Android resumes from that Lock's completion.
        let request = lock
            && !lock_pending
            && (!self.requested || matches!(event, AutoLockEvent::LockNow | AutoLockEvent::Active));
        if lock {
            self.consume_deadline();
            self.requested = true;
        } else if !lock_pending
            && !self.is_background()
            && matches!(event, AutoLockEvent::Active | AutoLockEvent::Admission)
        {
            self.requested = false;
        }
        AutoLockDecision {
            lock,
            request,
            admitted: self.admitted(),
            background: self.is_background(),
            entered,
        }
    }

    /// Auto-lock admits protected work in this foreground.
    pub(super) fn admitted(&self) -> bool {
        !self.requested && !self.is_background()
    }

    pub(super) fn is_foreground(&self) -> bool {
        self.presence == Presence::Foreground
    }

    pub(super) fn is_background(&self) -> bool {
        matches!(self.presence, Presence::Background { .. })
    }

    #[cfg(test)]
    pub(super) fn delay_seconds_for_test(&self) -> u64 {
        self.delay_seconds
    }

    /// What is left of the grace period, if one runs.
    pub(super) fn grace_ms(&self, now_ms: u64) -> Option<u64> {
        self.deadline()
            .map(|deadline| deadline.saturating_sub(now_ms).max(1))
    }

    fn deadline(&self) -> Option<u64> {
        match self.presence {
            Presence::Background { deadline_ms } => deadline_ms,
            Presence::Inactive => self.hidden_deadline,
            Presence::Foreground => None,
        }
    }

    /// The deadline is inclusive: reaching it exactly expires grace.
    fn expired(&self, now_ms: u64) -> bool {
        self.deadline().is_some_and(|deadline| now_ms >= deadline)
    }

    fn consume_deadline(&mut self) {
        self.hidden_deadline = None;
        self.external_inactive_since = None;
        if self.is_background() {
            self.presence = Presence::Background { deadline_ms: None };
        }
    }
}

#[cfg(test)]
mod tests;
