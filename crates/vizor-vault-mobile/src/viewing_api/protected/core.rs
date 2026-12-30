//! Shared action revision, cancellation latch and release backoff. The
//! enclosing owner retains its own phase, binding and payload destruction.
use super::next_retry_delay;

pub(in crate::viewing_api) struct ProtectedFlowCore {
    pub(in crate::viewing_api) action: u32,
    pub(in crate::viewing_api) revision: u32,
    pub(in crate::viewing_api) unacked: bool,
    pub(in crate::viewing_api) cancel_reason: Option<u32>,
    pub(in crate::viewing_api) retry_delay_ms: u64,
    pub(in crate::viewing_api) retry_at_ms: u64,
}

impl ProtectedFlowCore {
    pub(in crate::viewing_api) fn new(action: u32) -> Self {
        Self {
            action,
            revision: 1,
            unacked: true,
            cancel_reason: None,
            retry_delay_ms: 0,
            retry_at_ms: 0,
        }
    }

    pub(in crate::viewing_api) fn ack(
        &mut self,
        revision: u32,
        releasing: bool,
        now_ms: u64,
    ) -> bool {
        if self.revision != revision {
            return false;
        }
        self.unacked = false;
        self.action = 0;
        if releasing && self.retry_at_ms == 0 {
            self.schedule_retry(now_ms);
        }
        true
    }

    pub(in crate::viewing_api) fn touch(&mut self, action: u32) {
        self.action = action;
        self.revision = self.revision.saturating_add(1);
        self.unacked = true;
    }

    pub(in crate::viewing_api) fn clear_retry(&mut self) {
        self.retry_delay_ms = 0;
        self.retry_at_ms = 0;
    }

    pub(in crate::viewing_api) fn schedule_retry(&mut self, now_ms: u64) {
        let next = next_retry_delay(self.retry_delay_ms);
        self.retry_delay_ms = next;
        self.retry_at_ms = now_ms.saturating_add(next);
    }

    pub(in crate::viewing_api) fn record_reason(&mut self, reason: u32) -> bool {
        // First reason wins, matching the shared release state.
        let upgraded = self.cancel_reason.is_none();
        if upgraded {
            self.cancel_reason = Some(reason);
        }
        upgraded
    }
}
