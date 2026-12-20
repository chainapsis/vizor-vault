//! The Lock attempt native waits for: who asked, what it joins, when it
//! retries and the one answer. Native holds only the replies it owes.

use super::super::{
    admission::{
        VAULT_FACT_CLEANUP_FAULT, VAULT_FACT_EXCLUSIVE, VAULT_FACT_FOREGROUND,
        VAULT_FACT_OPERATION, VAULT_FACT_PRESENTATION, VAULT_FACT_ROOT, VAULT_FACT_ROOT_REGISTERED,
        VAULT_FACT_UNCOVERED, VAULT_FACT_UNREGISTERED,
    },
    lifecycle::*,
};
use super::*;

/// How soon to look again at a drain or a native cleanup that is not done.
const POLL_MS: u64 = 10;
const HOLD_POLL_MS: u64 = 50;
/// iOS grants a background task about this long. A cleanup that outlives it
/// finishes when the process runs again.
const HOLD_BUDGET_MS: u64 = 30_000;
const SCANS: u32 = 1 << private_work::VAULT_WORK_ADDRESS_SCAN
    | 1 << private_work::VAULT_WORK_SIGNING_ROUND
    | 1 << private_work::VAULT_WORK_UNIFIED_SCAN;

struct Attempt {
    id: u64,
    deadline: u64,
    /// A user asked. Only this answer waits for native cleanup, and only a
    /// user may retry its failure.
    user: bool,
    /// The public frame is already painted, so the Lock needs no cover.
    keep_frame: bool,
    /// Registered work whose exact cleanup the answer waits for.
    joined: Vec<u64>,
    /// How the Rust drain ended.
    drained: Option<VaultNativeStatus>,
    reply: Option<u32>,
}

#[derive(Default)]
pub(in crate::viewing_api) struct LockPolicy {
    attempt: Option<Attempt>,
    /// A lifecycle Lock waits for the worker to claim it.
    due: bool,
    /// A failed user Lock needs another deliberate request.
    user_retry: bool,
    /// One foreground return waits behind the running attempt.
    foreground_retry: bool,
    /// The worker owes one `DRAIN`.
    drain_queued: bool,
    /// An attempt hit its deadline without a worker step; the worker still
    /// owes the failed-Lock retirement under GATE.
    failed_retire: Option<u64>,
    /// The last ticket that waits for every drain instead of one answer.
    settling: Option<u64>,
    /// A hidden close whose answer native has not collected. Native is busy
    /// until then, even when nothing was open and the close ended at once.
    owed_close: Option<u64>,
    /// When to give up the running process hold.
    hold: Option<u64>,
}

impl LockPolicy {
    fn running(&self) -> Option<&Attempt> {
        self.attempt.as_ref().filter(|value| value.reply.is_none())
    }
}

impl SessionControl {
    /// Auto-lock fences for a new Lock. Any earlier user Lock has drained.
    pub(in crate::viewing_api) fn request_lock(&mut self) {
        self.fence();
        self.policy.user_retry = false;
        self.policy.due = true;
    }

    /// Retries a lifecycle Lock that failed. A user keeps their own retry.
    pub(in crate::viewing_api) fn retry_idle_lock(&mut self) {
        if self.lock_pending && !self.policy.user_retry && self.policy.running().is_none() {
            self.policy.due = true;
        }
    }

    /// A safe foreground return retries a lifecycle Lock once.
    pub(in crate::viewing_api) fn foreground_returned(&mut self) {
        self.retry_idle_lock();
        self.policy.foreground_retry =
            self.lock_pending && !self.policy.user_retry && self.policy.running().is_some();
    }

    pub(in crate::viewing_api) fn foreground_left(&mut self) {
        self.policy.foreground_retry = false;
    }

    /// Queues at most one drain step. A step that already runs needs no second.
    pub(in crate::viewing_api) fn queue_drain(&mut self) -> bool {
        let queue = self.drain_needed() && !self.policy.drain_queued;
        self.policy.drain_queued |= queue;
        queue
    }

    /// Starts the process hold when the background owes something, and ends it
    /// once nothing is owed, the budget is spent or the app returned.
    pub(in crate::viewing_api) fn hold(&mut self, now: u64, owes: bool) -> u32 {
        match self.policy.hold {
            None if owes => {
                self.policy.hold = Some(now.saturating_add(HOLD_BUDGET_MS));
                LIFECYCLE_EFFECT_HOLD
            }
            Some(deadline) if !owes || now >= deadline => {
                self.policy.hold = None;
                LIFECYCLE_EFFECT_RELEASE
            }
            _ => 0,
        }
    }

    pub(in crate::viewing_api) fn hold_wake(&self) -> Option<u64> {
        self.policy.hold.map(|_| HOLD_POLL_MS)
    }

    /// Whether the running user Lock leaves the painted public frame uncovered.
    pub(in crate::viewing_api) fn keeps_frame(&self) -> bool {
        self.policy
            .running()
            .is_some_and(|attempt| attempt.keep_frame)
    }

    #[cfg(any(test, target_os = "android"))]
    pub(in crate::viewing_api) fn drain_undelivered(&mut self) {
        self.policy.drain_queued = false;
    }

    fn drain_needed(&self) -> bool {
        self.policy.due && self.lock_pending
            || self.close.is_some()
            || self.policy.failed_retire.is_some()
            || self
                .policy
                .running()
                .is_some_and(|attempt| attempt.drained.is_none())
    }

    pub(in crate::viewing_api) fn close_granted(&mut self, ticket: u64) {
        self.policy.owed_close = Some(ticket);
    }

    /// Native has the answer for `ticket`.
    pub(in crate::viewing_api) fn answered(&mut self, ticket: u64) {
        self.policy.owed_close.take_if(|owed| *owed == ticket);
    }

    fn unsettled(&self) -> bool {
        self.drain_needed() || self.policy.owed_close.is_some()
    }

    /// A ticket for the end of every running drain, or `None` with none left.
    /// It never waits for a Lock's answer, because that answer may itself wait
    /// for the caller's cleanup.
    pub(in crate::viewing_api) fn await_settled(
        &mut self,
    ) -> Result<Option<u64>, VaultNativeStatus> {
        if !self.unsettled() {
            return Ok(None);
        }
        let id = self.next_id()?;
        self.policy.settling = Some(id);
        Ok(Some(id))
    }

    /// When to look again, or `None` with nothing to wait for. While the
    /// worker owes a step only the deadline can need an earlier answer.
    pub(in crate::viewing_api) fn next_wake(&self, now: u64) -> Option<u64> {
        let running = self.policy.running();
        if !self.drain_needed() && running.is_none() {
            return None;
        }
        if self.policy.drain_queued {
            let deadline = running
                .map(|attempt| attempt.deadline)
                .into_iter()
                .chain(self.close.as_ref().map(|close| close.deadline))
                .min()
                .map_or(DRAIN_BUDGET_MS, |deadline| deadline.saturating_sub(now));
            return Some(deadline.max(POLL_MS));
        }
        Some(POLL_MS)
    }

    /// The answer native still owes for `ticket`, or zero while it waits.
    pub(in crate::viewing_api) fn reply(&self, ticket: u64, generation: u64) -> u32 {
        if let Some(attempt) = self.policy.attempt.as_ref().filter(|a| a.id == ticket) {
            return attempt.reply.unwrap_or(0);
        }
        if self.policy.settling == Some(ticket) {
            return if self.unsettled() {
                0
            } else {
                LIFECYCLE_REPLY_SETTLED
            };
        }
        if self.owns_close(ticket) {
            return 0;
        }
        match self.close_receipt.as_ref().filter(|r| r.id == ticket) {
            // A failed close also retires its owner, which starts a generation.
            Some(receipt) if receipt.status != VaultNativeStatus::Ok => LIFECYCLE_REPLY_STORAGE,
            Some(receipt) if receipt.generation != generation => LIFECYCLE_REPLY_INTERRUPTED,
            Some(receipt) if receipt.changed => LIFECYCLE_REPLY_CLOSED,
            Some(_) => LIFECYCLE_REPLY_NOT_OPEN,
            None => LIFECYCLE_REPLY_INTERRUPTED,
        }
    }
}

/// Whether the exact resources native reports may be joined by a user Lock.
fn user_lock_refused(facts: u32, kinds: u32) -> bool {
    let unrooted = facts & (VAULT_FACT_ROOT | VAULT_FACT_OPERATION) != 0
        || facts & VAULT_FACT_PRESENTATION != 0
        || kinds & SCANS != 0;
    facts & VAULT_FACT_FOREGROUND == 0
        || facts & (VAULT_FACT_EXCLUSIVE | VAULT_FACT_UNREGISTERED) != 0
        || unrooted && facts & VAULT_FACT_ROOT_REGISTERED == 0
}

fn claim(
    owner: &mut ViewingOwner,
    now: u64,
    user: bool,
    keep_frame: bool,
) -> Result<u64, VaultNativeStatus> {
    owner
        .lifecycle
        .private_work
        .retire_all(private_work::VAULT_WORK_RETIRE_LOCK);
    owner
        .flows
        .operation
        .revoke(operation::VAULT_CREDENTIAL_REASON_LOCK);
    let id = owner.lifecycle.session_control.claim(Some(now))?;
    owner.lifecycle.session_control.policy.attempt = Some(Attempt {
        id,
        deadline: now.saturating_add(DRAIN_BUDGET_MS),
        user,
        keep_frame,
        joined: if user {
            owner.lifecycle.private_work.tickets()
        } else {
            Vec::new()
        },
        drained: None,
        reply: None,
    });
    Ok(id)
}

/// A user Lock: its ticket, or the refusal. It joins the running attempt unless
/// live work was admitted since, which needs a fresh fence. `painted` says the
/// public frame already replaced the wallet on screen.
#[cfg(test)]
pub(in crate::viewing_api) fn user_lock(now: u64, facts: u32, painted: bool) -> Result<u64, u32> {
    let mut owner = healthy_lock().map_err(|_| LIFECYCLE_REPLY_STORAGE)?;
    let mut post = PostLockActions::default();
    let result = user_lock_locked(&mut owner, &mut post, now, facts, painted);
    drop(owner);
    post.run(now, &mut VaultLifecycleResult::new(0, 0));
    result
}

pub(in crate::viewing_api) fn user_lock_locked(
    owner: &mut ViewingOwner,
    post: &mut PostLockActions,
    now: u64,
    facts: u32,
    painted: bool,
) -> Result<u64, u32> {
    let begun = (|| -> Result<Result<u64, u32>, VaultNativeStatus> {
        // Publish the fence under Viewing only. The worker's lock step takes
        // Gate when it drains, so a USER_LOCK during a durable commit returns
        // without waiting on the main thread. No new secret use can start
        // after the fence; a read already past its last check can still return
        // its record, as with automatic Lock. The worker locks behind the commit.

        if user_lock_refused(facts, owner.lifecycle.private_work.kinds())
            || owner.scans.camera_permission.busy()
        {
            let fault = facts & VAULT_FACT_CLEANUP_FAULT != 0
                || owner.lifecycle.session_control.cleanup_faulted();
            return Ok(Err(if fault && facts & VAULT_FACT_FOREGROUND != 0 {
                LIFECYCLE_REPLY_STORAGE
            } else {
                LIFECYCLE_REPLY_BUSY
            }));
        }
        let keep_frame = painted
            && facts & VAULT_FACT_UNCOVERED != 0
            && owner.lifecycle.private_work.kinds() == 0;
        let live = owner.lifecycle.private_work.any_live();
        let tickets = owner.lifecycle.private_work.tickets();
        let policy = &mut owner.lifecycle.session_control.policy;
        let joined = policy
            .attempt
            .as_mut()
            .filter(|attempt| attempt.reply.is_none() && !live)
            .map(|attempt| {
                attempt.user = true;
                attempt.keep_frame = keep_frame;
                attempt.joined.extend(tickets);
                attempt.id
            });
        let id = match joined {
            Some(id) => id,
            None => claim(owner, now, true, keep_frame)?,
        };
        let policy = &mut owner.lifecycle.session_control.policy;
        policy.due = false;
        policy.user_retry = true;
        policy.foreground_retry = false;
        Ok(Ok(id))
    })();
    begun.unwrap_or_else(|status| {
        Err(if status == VaultNativeStatus::Pending {
            LIFECYCLE_REPLY_BUSY
        } else {
            post.failed_lock = true;
            LIFECYCLE_REPLY_STORAGE
        })
    })
}

/// One bounded step on the native worker: claims a due lifecycle Lock, steps
/// the running attempt and the hidden close. False after a refused claim.
pub(in crate::viewing_api) fn drain(now: u64) -> bool {
    let claimed = (|| {
        let _gate = crate::wallet_api::transition_gate()?;
        let mut owner = healthy_lock()?;
        let failed_retire = owner.lifecycle.session_control.policy.failed_retire.take();
        // Without the fence a trusted Lock already drained, and `settle` says so.
        if failed_retire.is_none()
            && owner.lifecycle.session_control.lock_pending
            && std::mem::take(&mut owner.lifecycle.session_control.policy.due)
        {
            match claim(&mut owner, now, false, false) {
                Ok(_) => {}
                // A trusted caller drains this fence now. Look again after it.
                Err(VaultNativeStatus::Pending) => {
                    owner.lifecycle.session_control.policy.due = true
                }
                Err(status) => return Err(status),
            }
        }
        let control = &owner.lifecycle.session_control;
        let running = control.policy.running();
        Ok((
            running.filter(|a| a.drained.is_none()).map(|a| a.id),
            control.close.as_ref().map(|close| close.id),
            failed_retire,
        ))
    })();
    let (lock, close, failed_retire) = match claimed {
        Ok(work) => work,
        Err(_) => {
            retire_failed_lock(None);
            (None, None, None)
        }
    };
    if let Some(id) = failed_retire {
        retire_failed_lock(Some(id));
    }
    if let Some(id) = lock {
        let status = lock_step(id, Some(now));
        if status != VaultNativeStatus::Pending
            && let Ok(mut owner) = healthy_lock()
            && let Some(attempt) = owner.lifecycle.session_control.policy.attempt.as_mut()
            && attempt.id == id
        {
            attempt.drained = Some(status);
        }
    }
    if let Some(id) = close
        && close_step(id, now) == VaultNativeStatus::Internal
    {
        // A standalone close has no later Lock to retire the hidden owner.
        let _ = super::super::vault_viewing_invalidate();
    }
    if let Ok(mut owner) = healthy_lock() {
        owner.lifecycle.session_control.policy.drain_queued = false;
    }
    claimed.is_ok()
}

/// Settles the running attempt if its answer is known, and returns the effects
/// of that answer. The deadline faults cleanup that is still owed; it never
/// attests it.
pub(in crate::viewing_api) fn settle(owner: &mut ViewingOwner, now: u64, facts: u32) -> u32 {
    {
        let receipt = (owner.selection.generation, owner.selection.wallet_epoch);
        let foreground = owner.lifecycle.auto_lock.is_foreground();
        let Some((id, user, keep_frame, drained, expired, owed)) = owner
            .lifecycle
            .session_control
            .policy
            .running()
            .map(|attempt| {
                (
                    attempt.id,
                    attempt.user,
                    attempt.keep_frame,
                    attempt.drained,
                    now >= attempt.deadline,
                    owner.lifecycle.private_work.kinds_of(&attempt.joined),
                )
            })
        else {
            let control = &mut owner.lifecycle.session_control;
            if control.lock_pending || !std::mem::take(&mut control.policy.due) {
                return 0;
            }
            return LIFECYCLE_EFFECT_RESUME | LIFECYCLE_EFFECT_REFRESH_COVER;
        };
        let current =
            owner.lifecycle.session_control.lock_receipt == Some((id, receipt.0, receipt.1));
        let drained = match drained {
            Some(status) => status,
            None if expired => VaultNativeStatus::Expired,
            None => return 0,
        };
        let interrupted = drained == VaultNativeStatus::ViewingStale
            || drained == VaultNativeStatus::Ok && !current;
        let control = &mut owner.lifecycle.session_control;
        let faulted = facts & VAULT_FACT_CLEANUP_FAULT != 0 || control.cleanup_faulted();
        let cleaning = owed != 0 && drained == VaultNativeStatus::Ok && !interrupted && !expired;
        // After a fault no cleanup can change the answer, so nothing waits.
        if cleaning && !faulted {
            return 0;
        }
        if owed != 0 && !interrupted && !cleaning {
            control.report_work_fault(owed);
        }
        let fault = user && (faulted || owed != 0);
        let reply = match drained {
            _ if interrupted => LIFECYCLE_REPLY_INTERRUPTED,
            _ if fault => LIFECYCLE_REPLY_STORAGE,
            VaultNativeStatus::Ok => LIFECYCLE_REPLY_LOCKED,
            VaultNativeStatus::Expired => LIFECYCLE_REPLY_BUSY,
            _ => LIFECYCLE_REPLY_STORAGE,
        };
        let failed = drained == VaultNativeStatus::Expired && control.owns_executor(id);
        let policy = &mut control.policy;
        if let Some(attempt) = policy.attempt.as_mut() {
            attempt.reply = Some(reply);
        }
        if std::mem::take(&mut policy.foreground_retry)
            && foreground
            && !user
            && drained == VaultNativeStatus::Expired
        {
            policy.due = true;
        }
        // The worker never finished this attempt. Its failed-Lock retirement
        // takes GATE, so hand it to the worker instead of blocking this wake.
        if failed {
            policy.failed_retire = Some(id);
        }
        match reply {
            LIFECYCLE_REPLY_INTERRUPTED => 0,
            LIFECYCLE_REPLY_LOCKED if keep_frame && facts & VAULT_FACT_UNCOVERED != 0 => {
                LIFECYCLE_EFFECT_RESUME | LIFECYCLE_EFFECT_KEEP_FRAME
            }
            LIFECYCLE_REPLY_LOCKED => LIFECYCLE_EFFECT_RESUME | LIFECYCLE_EFFECT_REFRESH_COVER,
            _ => LIFECYCLE_EFFECT_LOCK_FAILED,
        }
    }
}
