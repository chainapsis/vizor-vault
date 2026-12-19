//! Protected network-switch coordinator over the single protected slot and
//! existing `network::switch` + `operation.rs` kind-7 verification flow.
//!
//! Order: bind -> (Testnet) fresh purpose-9 verification-only credential proof
//! -> begin (consumes proof even for a cached target) -> prepare (if uncached)
//! -> commit / cancel -> SETTLE.
//!
//! Mainnet return needs no credential or biometric prompt. Hidden wallet and
//! network switch refuse each other in both directions. Transient `Inactive`
//! waits inside the original 120-second sleep-inclusive deadline; `Background`,
//! `Lock`, expiry and replacement cancel and keep the former network selected
//! unless commit already switched it.
//!
//! AUTHORIZED verifies the bound fresh proof before staging. BEGIN waits for
//! ACTIVE and starts no worker while held. A cancel, Lock, background, deadline
//! or ticket end while a worker runs reports CANCEL and sets the pending switch
//! cancelled; `network::switch::commit` rechecks the exact pending switch and
//! Lock fence after the retirement window before activation. The first cancel
//! reason wins. Lost native work at the 120-second total limit ends
//! `CLEANUP_UNCERTAIN`, requests Lock and frees the slot; a durable commit
//! settles honestly as COMPLETED.
//!
//! State lives inside `ViewingNetworkState` (under `ViewingOwner`, no new
//! mutex). Reuses `LIFECYCLE_EFFECT_CREDENTIAL_CHANGED` (bit 30).

use std::panic::{AssertUnwindSafe, catch_unwind};

use super::*;
use crate::viewing_api::{
    auto_lock::AutoLockEvent,
    lifecycle::VaultLifecycleResult,
    operation::LIFECYCLE_EFFECT_CREDENTIAL_CHANGED,
    protected::{
        ProtectedSlot, RETRY_FIRST_MS, VAULT_PROTECTED_INTENT_NETWORK_SWITCH,
        VAULT_PROTECTED_OUTCOME_ABSENT, VAULT_PROTECTED_OUTCOME_BUSY,
        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN, VAULT_PROTECTED_OUTCOME_COMPLETED,
        VAULT_PROTECTED_OUTCOME_DENIED, VAULT_PROTECTED_OUTCOME_FAILED,
        VAULT_PROTECTED_OUTCOME_INVALID_REQUEST, VAULT_PROTECTED_OUTCOME_NONE,
        VAULT_PROTECTED_OUTCOME_STORAGE, VAULT_PROTECTED_REASON_BACKGROUND,
        VAULT_PROTECTED_REASON_DETACHED, VAULT_PROTECTED_REASON_EXPIRED,
        VAULT_PROTECTED_REASON_LOCK, VAULT_PROTECTED_REASON_USER, VAULT_PROTECTED_RESULT_FAILED,
        VAULT_PROTECTED_RESULT_OK_COMMITTED, VAULT_PROTECTED_RESULT_OK_PRE_COMMIT,
        VAULT_PROTECTED_RESULT_PANIC, VAULT_PROTECTED_RESULT_UNCERTAIN, next_retry_delay,
        reason_outcome,
    },
};

pub const VAULT_SWITCH_PHASE_NONE: u32 = 0;
pub const VAULT_SWITCH_PHASE_AUTHORIZING: u32 = 1;
pub const VAULT_SWITCH_PHASE_STAGING: u32 = 2;
pub const VAULT_SWITCH_PHASE_PREPARING: u32 = 3;
pub const VAULT_SWITCH_PHASE_COMMITTING: u32 = 4;
pub const VAULT_SWITCH_PHASE_SETTLING: u32 = 5;
pub const VAULT_SWITCH_PHASE_CANCELLING: u32 = 6;
pub const VAULT_SWITCH_PHASE_TERMINAL: u32 = 7;

pub const VAULT_SWITCH_ACTION_NONE: u32 = 0;
pub const VAULT_SWITCH_ACTION_AUTHORIZE: u32 = 1;
pub const VAULT_SWITCH_ACTION_BEGIN: u32 = 1 << 1;
pub const VAULT_SWITCH_ACTION_PREPARE: u32 = 1 << 2;
pub const VAULT_SWITCH_ACTION_COMMIT: u32 = 1 << 3;
pub const VAULT_SWITCH_ACTION_SETTLE: u32 = 1 << 4;
pub const VAULT_SWITCH_ACTION_CANCEL: u32 = 1 << 5;
pub const VAULT_SWITCH_ACTION_RETIRE: u32 = 1 << 6;

pub const VAULT_SWITCH_STEP_AUTHORIZED: u32 = 1;
pub const VAULT_SWITCH_STEP_STAGED_CACHED: u32 = 2;
pub const VAULT_SWITCH_STEP_STAGED_READ: u32 = 3;
pub const VAULT_SWITCH_STEP_PREPARED: u32 = 4;
pub const VAULT_SWITCH_STEP_COMMIT_BEGIN: u32 = 5;
pub const VAULT_SWITCH_STEP_COMMITTED: u32 = 6;
pub const VAULT_SWITCH_STEP_SETTLED: u32 = 7;

pub const VAULT_SWITCH_STEP_STATUS_OK: u32 = 1;
pub const VAULT_SWITCH_STEP_STATUS_FAILED: u32 = 2;
pub const VAULT_SWITCH_STEP_STATUS_UNCERTAIN: u32 = 3;
pub const VAULT_SWITCH_STEP_STATUS_PANIC: u32 = 4;

pub const VAULT_SWITCH_FLAG_RELEASE_PENDING: u32 = 1;
pub const VAULT_SWITCH_FLAG_REQUIRES_READ: u32 = 2;
pub const VAULT_SWITCH_FLAG_HIDDEN_CLOSING: u32 = 4;
pub const VAULT_SWITCH_FLAG_CLEANUP_UNCERTAIN: u32 = 8;
pub const VAULT_SWITCH_FLAG_SLOT_FREE: u32 = 16;

/// Public snapshot of a protected network switch. Contains only non-secret scalars.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultSwitchSnapshot {
    pub ticket: u64,
    pub target: u32,
    pub phase: u32,
    pub action: u32,
    pub revision: u32,
    pub outcome: u32,
    pub flags: u32,
    pub deadline_ms: u64,
    pub retry_delay_ms: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SwitchPhase {
    Authorizing,
    Staging,
    Preparing,
    Committing,
    Settling,
    Cancelling,
    Terminal,
}

impl SwitchPhase {
    const fn public(self) -> u32 {
        match self {
            Self::Authorizing => VAULT_SWITCH_PHASE_AUTHORIZING,
            Self::Staging => VAULT_SWITCH_PHASE_STAGING,
            Self::Preparing => VAULT_SWITCH_PHASE_PREPARING,
            Self::Committing => VAULT_SWITCH_PHASE_COMMITTING,
            Self::Settling => VAULT_SWITCH_PHASE_SETTLING,
            Self::Cancelling => VAULT_SWITCH_PHASE_CANCELLING,
            Self::Terminal => VAULT_SWITCH_PHASE_TERMINAL,
        }
    }
}

#[derive(Default)]
pub(in crate::viewing_api) struct SwitchFlowState {
    entry: Option<SwitchEntry>,
}

struct SwitchEntry {
    ticket: u64,
    target: NetworkId,
    source_network: NetworkId,
    source_epoch: u64,
    source_generation: u64,
    source_wallet_epoch: u64,
    custody_generation: [u8; 32],
    phase: SwitchPhase,
    action: u32,
    revision: u32,
    outcome: u32,
    unacked: bool,
    deadline_ms: u64,
    last_now_ms: u64,
    requires_read: bool,
    proof_required: bool,
    proof_verified: bool,
    prepare_in_flight: bool,
    commit_in_flight: bool,
    commit_completed: bool,
    cancel_reason: Option<u32>,
    cleanup_uncertain: bool,
    hidden_closing: bool,
    awaiting_active: bool,
    retry_delay_ms: u64,
    retry_at_ms: u64,
}

struct SwitchBinding {
    source_network: NetworkId,
    source_epoch: u64,
    source_generation: u64,
    source_wallet_epoch: u64,
    custody_generation: [u8; 32],
}

impl SwitchEntry {
    fn new(ticket: u64, target: NetworkId, binding: SwitchBinding, now_ms: u64) -> Self {
        let proof_required = target == NetworkId::Testnet;
        let (phase, action) = if proof_required {
            (SwitchPhase::Authorizing, VAULT_SWITCH_ACTION_AUTHORIZE)
        } else {
            (SwitchPhase::Staging, VAULT_SWITCH_ACTION_BEGIN)
        };
        Self {
            ticket,
            target,
            source_network: binding.source_network,
            source_epoch: binding.source_epoch,
            source_generation: binding.source_generation,
            source_wallet_epoch: binding.source_wallet_epoch,
            custody_generation: binding.custody_generation,
            phase,
            action,
            revision: 1,
            outcome: VAULT_PROTECTED_OUTCOME_NONE,
            unacked: true,
            deadline_ms: now_ms.saturating_add(crate::viewing_api::protected::PROTECTED_TIMEOUT_MS),
            last_now_ms: now_ms,
            requires_read: false,
            proof_required,
            proof_verified: false,
            prepare_in_flight: false,
            commit_in_flight: false,
            commit_completed: false,
            cancel_reason: None,
            cleanup_uncertain: false,
            hidden_closing: false,
            awaiting_active: false,
            retry_delay_ms: 0,
            retry_at_ms: 0,
        }
    }

    fn release_pending(&self) -> bool {
        self.prepare_in_flight || self.commit_in_flight
    }

    fn is_busy(&self) -> bool {
        self.phase != SwitchPhase::Terminal || self.release_pending()
    }

    fn touch(&mut self, action: u32) {
        self.action = action;
        self.revision = self.revision.saturating_add(1);
        self.unacked = true;
    }

    fn clear_retry(&mut self) {
        self.retry_delay_ms = 0;
        self.retry_at_ms = 0;
    }

    fn schedule_retry(&mut self, now_ms: u64) {
        let next = next_retry_delay(self.retry_delay_ms);
        self.retry_delay_ms = next;
        self.retry_at_ms = now_ms.saturating_add(next);
    }

    fn record_reason(&mut self, reason: u32) -> bool {
        // First reason wins, matching the shared release state.
        let upgraded = self.cancel_reason.is_none();
        if upgraded {
            self.cancel_reason = Some(reason);
        }
        upgraded
    }

    fn flags(&self) -> u32 {
        let mut flags = 0;
        if self.release_pending() {
            flags |= VAULT_SWITCH_FLAG_RELEASE_PENDING;
        }
        if self.requires_read {
            flags |= VAULT_SWITCH_FLAG_REQUIRES_READ;
        }
        if self.hidden_closing {
            flags |= VAULT_SWITCH_FLAG_HIDDEN_CLOSING;
        }
        if self.cleanup_uncertain {
            flags |= VAULT_SWITCH_FLAG_CLEANUP_UNCERTAIN;
        }
        if !self.is_busy() {
            flags |= VAULT_SWITCH_FLAG_SLOT_FREE;
        }
        flags
    }

    fn snapshot_delay(&self, now_ms: u64) -> u64 {
        if self.awaiting_active && self.phase == SwitchPhase::Staging && now_ms < self.deadline_ms {
            return self.deadline_ms - now_ms;
        }
        if self.phase == SwitchPhase::Settling && self.retry_at_ms > now_ms {
            return self.retry_at_ms - now_ms;
        }
        if self.action != VAULT_SWITCH_ACTION_NONE {
            return 0;
        }
        if self.release_pending() {
            if self.retry_at_ms == 0 {
                return RETRY_FIRST_MS;
            }
            return self.retry_at_ms.saturating_sub(now_ms).max(1);
        }
        0
    }

    fn snapshot(&self, now_ms: u64) -> VaultSwitchSnapshot {
        VaultSwitchSnapshot {
            ticket: self.ticket,
            target: self.target as u32,
            phase: self.phase.public(),
            action: self.action,
            revision: self.revision,
            outcome: self.outcome,
            flags: self.flags(),
            deadline_ms: self.deadline_ms,
            retry_delay_ms: self.snapshot_delay(now_ms),
        }
    }

    fn finish_terminal(&mut self, outcome: u32) {
        self.phase = SwitchPhase::Terminal;
        self.prepare_in_flight = false;
        self.commit_in_flight = false;
        self.awaiting_active = false;
        self.outcome = outcome;
        self.clear_retry();
        self.touch(VAULT_SWITCH_ACTION_RETIRE);
    }

    fn wake_ms(&self, now_ms: u64) -> Option<u64> {
        if self.phase == SwitchPhase::Terminal && !self.release_pending() {
            return None;
        }
        let mut wake: Option<u64> = None;
        if !self.commit_completed
            && self.phase != SwitchPhase::Terminal
            && now_ms < self.deadline_ms
        {
            wake = Some(self.deadline_ms - now_ms);
        }
        if self.phase == SwitchPhase::Settling && self.retry_at_ms > now_ms {
            let settle_wait = self.retry_at_ms - now_ms;
            wake = Some(wake.map_or(settle_wait, |cur| cur.min(settle_wait)));
        }
        if self.release_pending() && self.action == VAULT_SWITCH_ACTION_NONE {
            let retry_wait = if self.retry_at_ms == 0 {
                RETRY_FIRST_MS
            } else {
                self.retry_at_ms.saturating_sub(now_ms).max(1)
            };
            wake = Some(wake.map_or(retry_wait, |cur| cur.min(retry_wait)));
        }
        wake
    }
}

impl SwitchFlowState {
    pub(in crate::viewing_api) fn pending_effect(&self) -> bool {
        self.entry.as_ref().is_some_and(|e| e.unacked)
    }

    pub(in crate::viewing_api) fn wake(&self, now_ms: u64) -> Option<u64> {
        self.entry.as_ref().and_then(|e| e.wake_ms(now_ms))
    }

    #[cfg(any(test, target_os = "android"))]
    pub(in crate::viewing_api) fn undelivered(&mut self) {
        if let Some(entry) = self.entry.as_mut()
            && (entry.phase != SwitchPhase::Terminal || entry.action != VAULT_SWITCH_ACTION_NONE)
        {
            entry.unacked = true;
        }
    }
}

fn drop_unused_network_state(owner: &mut ViewingOwner, source_epoch: u64) {
    if owner
        .network
        .authorization
        .as_ref()
        .is_some_and(|auth| auth.source_epoch == source_epoch)
    {
        owner.network.authorization = None;
    }
    if owner
        .network
        .pending
        .as_ref()
        .is_some_and(|p| p.source_epoch == source_epoch && !p.preparing)
    {
        owner.network.pending = None;
    }
}

fn abort_entry(owner: &mut ViewingOwner, reason: u32, now_ms: u64) -> bool {
    let (ticket, in_flight, commit_completed, changed) = {
        let Some(entry) = owner.network.switch_flow.entry.as_mut() else {
            return false;
        };
        entry.last_now_ms = now_ms;
        if entry.phase == SwitchPhase::Terminal && !entry.release_pending() {
            return false;
        }
        if entry.commit_completed {
            // Once committed, settle honestly as COMPLETED.
            return false;
        }
        let upgraded = entry.record_reason(reason);
        let in_flight = entry.release_pending();
        let changed = if in_flight {
            let was_cancelling = entry.phase == SwitchPhase::Cancelling;
            entry.phase = SwitchPhase::Cancelling;
            if !was_cancelling || upgraded {
                entry.clear_retry();
                entry.touch(VAULT_SWITCH_ACTION_CANCEL);
                true
            } else {
                false
            }
        } else {
            let outcome = if entry.cleanup_uncertain {
                VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
            } else {
                reason_outcome(entry.cancel_reason.unwrap_or(reason))
            };
            entry.finish_terminal(outcome);
            true
        };
        (entry.ticket, in_flight, entry.commit_completed, changed)
    };
    if !commit_completed {
        if let Some(entry_snapshot) = owner.network.switch_flow.entry.as_ref()
            && entry_snapshot.ticket == ticket
        {
            let source_epoch = entry_snapshot.source_epoch;
            if in_flight {
                // B2: cancel pending switch in flight (COMMIT_BEGIN or PREPARING)
                // so real commit / command-5 seed read are refused immediately.
                if let Some(pending) = owner.network.pending.as_mut()
                    && pending.source_epoch == source_epoch
                {
                    pending.cancelled = true;
                }
            } else {
                if owner
                    .network
                    .authorization
                    .as_ref()
                    .is_some_and(|auth| auth.source_epoch == source_epoch)
                {
                    owner.network.authorization = None;
                }
                if owner
                    .network
                    .pending
                    .as_ref()
                    .is_some_and(|p| p.source_epoch == source_epoch && !p.preparing)
                {
                    owner.network.pending = None;
                } else if let Some(pending) = owner.network.pending.as_mut()
                    && pending.source_epoch == source_epoch
                {
                    pending.cancelled = true;
                }
            }
        }
        let _ = ProtectedSlot::cancel_locked(owner, ticket, reason, now_ms);
        if let Some(entry) = owner.network.switch_flow.entry.as_mut()
            && entry.ticket == ticket
            && reason == VAULT_PROTECTED_REASON_EXPIRED
        {
            let hidden_closing = owner.protected.snapshot(ticket).flags
                & crate::viewing_api::protected::VAULT_PROTECTED_FLAG_HIDDEN_CLOSING
                != 0;
            if hidden_closing {
                entry.hidden_closing = true;
            }
        }
    }
    changed
}

pub(in crate::viewing_api) fn observe(
    owner: &mut ViewingOwner,
    event: AutoLockEvent,
    now_ms: u64,
    lock: bool,
) {
    let reason = if lock || event == AutoLockEvent::LockNow {
        Some(VAULT_PROTECTED_REASON_LOCK)
    } else {
        match event {
            AutoLockEvent::LockNow => Some(VAULT_PROTECTED_REASON_LOCK),
            AutoLockEvent::Background => Some(VAULT_PROTECTED_REASON_BACKGROUND),
            // Transient inactivity (OS prompt) waits inside the original deadline.
            AutoLockEvent::Inactive | AutoLockEvent::Admission => None,
            AutoLockEvent::Active => {
                if let Some(entry) = owner.network.switch_flow.entry.as_mut() {
                    entry.last_now_ms = now_ms;
                    if entry.awaiting_active
                        && entry.phase == SwitchPhase::Staging
                        && entry.cancel_reason.is_none()
                        && now_ms < entry.deadline_ms
                    {
                        entry.awaiting_active = false;
                        entry.touch(VAULT_SWITCH_ACTION_BEGIN);
                    }
                }
                None
            }
            AutoLockEvent::Wake => {
                if let Some(entry) = owner.network.switch_flow.entry.as_mut() {
                    entry.last_now_ms = now_ms;
                    if entry.phase == SwitchPhase::Settling
                        && entry.retry_at_ms != 0
                        && now_ms >= entry.retry_at_ms
                    {
                        // F4: an early ACK clears a held SETTLE action; raise
                        // it again when its delay is over.
                        if entry.action == VAULT_SWITCH_ACTION_NONE {
                            entry.touch(VAULT_SWITCH_ACTION_SETTLE);
                        } else {
                            entry.unacked = true;
                        }
                    } else if entry.release_pending()
                        && entry.action == VAULT_SWITCH_ACTION_NONE
                        && (entry.retry_at_ms == 0 || now_ms >= entry.retry_at_ms)
                    {
                        entry.schedule_retry(now_ms);
                        entry.unacked = true;
                    }
                }
                None
            }
        }
    };
    if let Some(reason) = reason {
        abort_entry(owner, reason, now_ms);
    }
    expire_if_due(owner, now_ms);
}

pub(in crate::viewing_api) fn detached(owner: &mut ViewingOwner, now_ms: u64) -> bool {
    abort_entry(owner, VAULT_PROTECTED_REASON_DETACHED, now_ms)
}

pub(in crate::viewing_api) fn revoke_locked(owner: &mut ViewingOwner, reason: u32) {
    if let Some(now_ms) = owner
        .network
        .switch_flow
        .entry
        .as_ref()
        .map(|e| e.last_now_ms)
    {
        let _ = abort_entry(owner, reason, now_ms);
    }
}

pub(in crate::viewing_api) fn work_ended(owner: &mut ViewingOwner, ticket: u64) {
    let Some(now_ms) = owner
        .network
        .switch_flow
        .entry
        .as_ref()
        .filter(|e| e.ticket == ticket)
        .map(|e| e.last_now_ms)
    else {
        return;
    };
    let _ = abort_entry(owner, VAULT_PROTECTED_REASON_DETACHED, now_ms);
}

pub(in crate::viewing_api) fn follow(now_ms: u64, result: &mut VaultLifecycleResult) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    let expired = expire_if_due(&mut owner, now_ms);
    if owner.network.switch_flow.pending_effect() || expired {
        result.effects |= LIFECYCLE_EFFECT_CREDENTIAL_CHANGED;
    }
    if let Some(wake) = owner.network.switch_flow.wake(now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}

fn expire_if_due(owner: &mut ViewingOwner, now_ms: u64) -> bool {
    let due = owner.network.switch_flow.entry.as_ref().is_some_and(|e| {
        e.phase != SwitchPhase::Terminal && !e.commit_completed && now_ms >= e.deadline_ms
    });
    if !due {
        return false;
    }
    let lost_work = owner
        .network
        .switch_flow
        .entry
        .as_ref()
        .is_some_and(SwitchEntry::release_pending);
    if !lost_work {
        return abort_entry(owner, VAULT_PROTECTED_REASON_EXPIRED, now_ms);
    }
    // 120 s total limit with native work lost: CLEANUP_UNCERTAIN, Lock, slot free.
    let (source_epoch, ticket) = {
        let Some(entry) = owner.network.switch_flow.entry.as_mut() else {
            return false;
        };
        let source_epoch = entry.source_epoch;
        entry.cleanup_uncertain = true;
        entry.finish_terminal(VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN);
        (source_epoch, entry.ticket)
    };
    if let Some(pending) = owner.network.pending.as_ref()
        && pending.source_epoch == source_epoch
    {
        owner.network.pending = None;
    }
    drop_unused_network_state(owner, source_epoch);
    let _ = ProtectedSlot::expire_if_due(owner, now_ms);
    if owner.protected.snapshot(ticket).flags
        & crate::viewing_api::protected::VAULT_PROTECTED_FLAG_HIDDEN_CLOSING
        != 0
        && let Some(entry) = owner.network.switch_flow.entry.as_mut()
    {
        entry.hidden_closing = true;
    }
    owner.session_control.request_lock();
    crate::viewing_api::protected::request_timeout_lock();
    true
}

fn binding_matches_source(owner: &ViewingOwner, entry: &SwitchEntry) -> bool {
    selected_network() == entry.source_network
        && activation_epoch() == entry.source_epoch
        && owner.generation == entry.source_generation
        && owner.wallet_epoch == entry.source_wallet_epoch
        && owner.network.active_custody_generation == Some(entry.custody_generation)
}

fn maybe_panic_for_test() {
    #[cfg(test)]
    if take_export_panic_for_test() {
        panic!("test-only protected switch export panic");
    }
}

fn merge_result(now_ms: u64, mut result: VaultLifecycleResult) -> VaultLifecycleResult {
    crate::viewing_api::protected::apply_timeout_lock();
    crate::viewing_api::lifecycle::merge_credential_result(now_ms, &mut result);
    result
}

fn refused(reply: u32) -> VaultLifecycleResult {
    VaultLifecycleResult {
        reply,
        ..VaultLifecycleResult::new(0, 0)
    }
}

fn result_for(owner: &ViewingOwner, ticket: u64, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult {
        reply,
        ticket,
        ..VaultLifecycleResult::new(0, 0)
    };
    if owner.network.switch_flow.pending_effect() || owner.protected.pending_effect() {
        result.effects |= LIFECYCLE_EFFECT_CREDENTIAL_CHANGED;
    }
    if let Some(wake) = owner.network.switch_flow.wake(now_ms) {
        result.wake_ms = wake;
    }
    result
}

/// Begins a protected network switch under the single protected slot.
/// Refuses empty store, hidden wallet (open/pending/closing), active slot or
/// other flow, non-quiescent session, or unchanged target.
#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_switch_begin(
    ticket: u64,
    target: u32,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        let _timeout_lock = crate::viewing_api::protected::TimeoutLockGuard::new();
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            result.status = VaultNativeStatus::InvalidInput;
            return result;
        }
        let Ok(target) = decode_network(target) else {
            return refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
        };
        if crate::ensure_custody_healthy().is_err() {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        }
        let Ok(mut owner) = healthy_lock() else {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        let source_network = selected_network();
        if target == source_network {
            return refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
        }
        if owner.active_hidden.is_some()
            || owner.pending_hidden.is_some()
            || owner.closing_hidden.is_some()
        {
            return refused(VAULT_PROTECTED_OUTCOME_DENIED);
        }
        if owner.wallet.is_none() || owner.base_ready.is_none() {
            return refused(VAULT_PROTECTED_OUTCOME_DENIED);
        }
        let Some(custody_generation) = owner.network.active_custody_generation else {
            return refused(VAULT_PROTECTED_OUTCOME_DENIED);
        };
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let Ok(session) = session.lock() else {
            return refused(VAULT_PROTECTED_OUTCOME_STORAGE);
        };
        if let Err(status) = quiescent(&owner, &session) {
            drop(session);
            return refused(if status == VaultNativeStatus::Internal {
                VAULT_PROTECTED_OUTCOME_STORAGE
            } else {
                VAULT_PROTECTED_OUTCOME_BUSY
            });
        }
        drop(session);
        if mutation_pending(&owner) || owner.network.authorization.is_some() {
            return refused(VAULT_PROTECTED_OUTCOME_BUSY);
        }
        if let Err(reply) = ProtectedSlot::try_begin_locked(
            &mut owner,
            ticket,
            VAULT_PROTECTED_INTENT_NETWORK_SWITCH,
            now_ms,
            facts,
        ) {
            return refused(reply);
        }
        let entry = SwitchEntry::new(
            ticket,
            target,
            SwitchBinding {
                source_network,
                source_epoch: activation_epoch(),
                source_generation: owner.generation,
                source_wallet_epoch: owner.wallet_epoch,
                custody_generation,
            },
            now_ms,
        );
        owner.network.switch_flow.entry = Some(entry);
        let result = result_for(&owner, ticket, VAULT_PROTECTED_OUTCOME_NONE, now_ms);
        drop(owner);
        merge_result(now_ms, result)
    }))
    .unwrap_or_else(|_| {
        let _ = crate::viewing_api::wallet_selection::lock();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_switch_snapshot(ticket: u64) -> VaultSwitchSnapshot {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        let _timeout_lock = crate::viewing_api::protected::TimeoutLockGuard::new();
        if crate::ensure_custody_healthy().is_err() {
            return VaultSwitchSnapshot {
                outcome: VAULT_PROTECTED_OUTCOME_STORAGE,
                ..VaultSwitchSnapshot::default()
            };
        }
        let Ok(owner) = healthy_lock() else {
            return VaultSwitchSnapshot {
                outcome: VAULT_PROTECTED_OUTCOME_STORAGE,
                ..VaultSwitchSnapshot::default()
            };
        };
        match owner
            .network
            .switch_flow
            .entry
            .as_ref()
            .filter(|e| e.ticket == ticket && ticket != 0)
        {
            Some(entry) => entry.snapshot(entry.last_now_ms),
            None => VaultSwitchSnapshot {
                phase: VAULT_SWITCH_PHASE_NONE,
                flags: if owner.protected.slot_busy() {
                    0
                } else {
                    VAULT_SWITCH_FLAG_SLOT_FREE
                },
                ..VaultSwitchSnapshot::default()
            },
        }
    }))
    .unwrap_or_else(|_| {
        let _ = crate::viewing_api::wallet_selection::lock();
        VaultSwitchSnapshot {
            outcome: VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
            flags: VAULT_SWITCH_FLAG_CLEANUP_UNCERTAIN,
            ..VaultSwitchSnapshot::default()
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_switch_step(
    ticket: u64,
    step: u32,
    status: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        let _timeout_lock = crate::viewing_api::protected::TimeoutLockGuard::new();
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            result.status = VaultNativeStatus::InvalidInput;
            return result;
        }
        if !matches!(
            status,
            VAULT_SWITCH_STEP_STATUS_OK
                | VAULT_SWITCH_STEP_STATUS_FAILED
                | VAULT_SWITCH_STEP_STATUS_UNCERTAIN
                | VAULT_SWITCH_STEP_STATUS_PANIC
        ) {
            return refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
        }
        if crate::ensure_custody_healthy().is_err() {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        }
        let Ok(mut owner) = healthy_lock() else {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        let _ = expire_if_due(&mut owner, now_ms);
        let Some(phase) = owner
            .network
            .switch_flow
            .entry
            .as_ref()
            .filter(|e| e.ticket == ticket)
            .map(|e| e.phase)
        else {
            return refused(VAULT_PROTECTED_OUTCOME_ABSENT);
        };
        let mut should_lock = status == VAULT_SWITCH_STEP_STATUS_PANIC;
        let reply = match (phase, step) {
            (SwitchPhase::Authorizing, VAULT_SWITCH_STEP_AUTHORIZED) => {
                if status == VAULT_SWITCH_STEP_STATUS_PANIC
                    || status == VAULT_SWITCH_STEP_STATUS_UNCERTAIN
                {
                    let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                    let source_epoch = entry.source_epoch;
                    entry.cleanup_uncertain = true;
                    entry.finish_terminal(VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN);
                    drop_unused_network_state(&mut owner, source_epoch);
                    let _ = ProtectedSlot::finish_work_locked(
                        &mut owner,
                        ticket,
                        if status == VAULT_SWITCH_STEP_STATUS_PANIC {
                            VAULT_PROTECTED_RESULT_PANIC
                        } else {
                            VAULT_PROTECTED_RESULT_UNCERTAIN
                        },
                        now_ms,
                    );
                    VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
                } else if status != VAULT_SWITCH_STEP_STATUS_OK {
                    let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                    let source_epoch = entry.source_epoch;
                    entry.finish_terminal(VAULT_PROTECTED_OUTCOME_FAILED);
                    drop_unused_network_state(&mut owner, source_epoch);
                    let _ = ProtectedSlot::finish_work_locked(
                        &mut owner,
                        ticket,
                        VAULT_PROTECTED_RESULT_FAILED,
                        now_ms,
                    );
                    VAULT_PROTECTED_OUTCOME_FAILED
                } else {
                    let entry_ref = owner.network.switch_flow.entry.as_ref().unwrap();
                    let proof_valid = binding_matches_source(&owner, entry_ref)
                        && owner.active_hidden.is_none()
                        && owner.network.authorization.as_ref().is_some_and(|auth| {
                            auth.verified
                                && auth.custody_generation == entry_ref.custody_generation
                                && auth.source_epoch == entry_ref.source_epoch
                                && auth.source_generation == entry_ref.source_generation
                                && auth.source_wallet_epoch == entry_ref.source_wallet_epoch
                        });
                    if !proof_valid {
                        let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                        let source_epoch = entry.source_epoch;
                        entry.finish_terminal(VAULT_PROTECTED_OUTCOME_DENIED);
                        // N3: release unused authorization so next switch is not BUSY.
                        drop_unused_network_state(&mut owner, source_epoch);
                        let _ = ProtectedSlot::cancel_locked(
                            &mut owner,
                            ticket,
                            VAULT_PROTECTED_REASON_USER,
                            now_ms,
                        );
                        VAULT_PROTECTED_OUTCOME_DENIED
                    } else {
                        let is_active = owner.auto_lock.is_foreground();
                        let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                        entry.last_now_ms = now_ms;
                        entry.proof_verified = true;
                        entry.awaiting_active = !is_active;
                        entry.phase = SwitchPhase::Staging;
                        entry.touch(VAULT_SWITCH_ACTION_BEGIN);
                        VAULT_PROTECTED_OUTCOME_NONE
                    }
                }
            }
            (
                SwitchPhase::Staging,
                VAULT_SWITCH_STEP_STAGED_CACHED | VAULT_SWITCH_STEP_STAGED_READ,
            ) => {
                if status != VAULT_SWITCH_STEP_STATUS_OK {
                    let (outcome, slot_code) = if matches!(
                        status,
                        VAULT_SWITCH_STEP_STATUS_PANIC | VAULT_SWITCH_STEP_STATUS_UNCERTAIN
                    ) {
                        (
                            VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
                            if status == VAULT_SWITCH_STEP_STATUS_PANIC {
                                VAULT_PROTECTED_RESULT_PANIC
                            } else {
                                VAULT_PROTECTED_RESULT_UNCERTAIN
                            },
                        )
                    } else {
                        (
                            VAULT_PROTECTED_OUTCOME_FAILED,
                            VAULT_PROTECTED_RESULT_FAILED,
                        )
                    };
                    let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                    let source_epoch = entry.source_epoch;
                    if outcome == VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN {
                        entry.cleanup_uncertain = true;
                    }
                    entry.finish_terminal(outcome);
                    if owner
                        .network
                        .pending
                        .as_ref()
                        .is_some_and(|p| p.source_epoch == source_epoch && !p.preparing)
                    {
                        owner.network.pending = None;
                    }
                    let _ =
                        ProtectedSlot::finish_work_locked(&mut owner, ticket, slot_code, now_ms);
                    outcome
                } else {
                    // Enforce that the Testnet proof was actually consumed by begin.
                    let proof_consumed = owner.network.authorization.is_none();
                    let entry_ref = owner.network.switch_flow.entry.as_ref().unwrap();
                    let needs_proof = entry_ref.proof_required && !entry_ref.proof_verified;
                    let pending_matches = owner.network.pending.as_ref().is_some_and(|p| {
                        p.target == entry_ref.target
                            && p.custody_generation == entry_ref.custody_generation
                            && p.source_epoch == entry_ref.source_epoch
                            && p.source_generation == entry_ref.source_generation
                            && p.source_wallet_epoch == entry_ref.source_wallet_epoch
                    });
                    if needs_proof || !proof_consumed || !pending_matches {
                        let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                        entry.finish_terminal(VAULT_PROTECTED_OUTCOME_DENIED);
                        owner.network.pending = None;
                        let _ = ProtectedSlot::cancel_locked(
                            &mut owner,
                            ticket,
                            VAULT_PROTECTED_REASON_USER,
                            now_ms,
                        );
                        VAULT_PROTECTED_OUTCOME_DENIED
                    } else if step == VAULT_SWITCH_STEP_STAGED_READ {
                        let _ = ProtectedSlot::begin_work_locked(&mut owner, ticket, false, now_ms);
                        let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                        entry.last_now_ms = now_ms;
                        entry.requires_read = true;
                        entry.prepare_in_flight = true;
                        entry.phase = SwitchPhase::Preparing;
                        entry.touch(VAULT_SWITCH_ACTION_PREPARE);
                        VAULT_PROTECTED_OUTCOME_NONE
                    } else {
                        let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                        entry.last_now_ms = now_ms;
                        entry.requires_read = false;
                        entry.phase = SwitchPhase::Committing;
                        entry.touch(VAULT_SWITCH_ACTION_COMMIT);
                        VAULT_PROTECTED_OUTCOME_NONE
                    }
                }
            }
            (SwitchPhase::Preparing | SwitchPhase::Cancelling, VAULT_SWITCH_STEP_PREPARED) => {
                let entry_is_preparing = owner
                    .network
                    .switch_flow
                    .entry
                    .as_ref()
                    .is_some_and(|e| e.prepare_in_flight);
                if !entry_is_preparing {
                    return refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
                }
                let result_code = match status {
                    VAULT_SWITCH_STEP_STATUS_OK => VAULT_PROTECTED_RESULT_OK_PRE_COMMIT,
                    VAULT_SWITCH_STEP_STATUS_FAILED => VAULT_PROTECTED_RESULT_FAILED,
                    VAULT_SWITCH_STEP_STATUS_UNCERTAIN => VAULT_PROTECTED_RESULT_UNCERTAIN,
                    _ => VAULT_PROTECTED_RESULT_PANIC,
                };
                if status == VAULT_SWITCH_STEP_STATUS_OK
                    && phase == SwitchPhase::Preparing
                    && owner
                        .network
                        .switch_flow
                        .entry
                        .as_ref()
                        .is_some_and(|e| e.cancel_reason.is_none())
                    && owner
                        .network
                        .pending
                        .as_ref()
                        .is_some_and(|p| p.identity.is_some() && !p.cancelled)
                {
                    ProtectedSlot::finish_prepare_locked(&mut owner, ticket, now_ms);
                    let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                    entry.last_now_ms = now_ms;
                    entry.prepare_in_flight = false;
                    entry.clear_retry();
                    entry.phase = SwitchPhase::Committing;
                    entry.touch(VAULT_SWITCH_ACTION_COMMIT);
                    VAULT_PROTECTED_OUTCOME_NONE
                } else {
                    owner.network.pending = None;
                    let (slot_res, slot_lock) =
                        ProtectedSlot::finish_work_locked(&mut owner, ticket, result_code, now_ms);
                    should_lock |= slot_lock;
                    let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                    entry.prepare_in_flight = false;
                    let outcome = match status {
                        VAULT_SWITCH_STEP_STATUS_PANIC | VAULT_SWITCH_STEP_STATUS_UNCERTAIN => {
                            entry.cleanup_uncertain = true;
                            VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
                        }
                        VAULT_SWITCH_STEP_STATUS_FAILED => VAULT_PROTECTED_OUTCOME_FAILED,
                        _ => slot_res.unwrap_or_else(|e| e),
                    };
                    let outcome = if outcome == VAULT_PROTECTED_OUTCOME_COMPLETED {
                        // A pre-commit prepare without ready identity/current state
                        // cannot claim completion.
                        VAULT_PROTECTED_OUTCOME_FAILED
                    } else {
                        outcome
                    };
                    entry.finish_terminal(outcome);
                    outcome
                }
            }
            (SwitchPhase::Committing, VAULT_SWITCH_STEP_COMMIT_BEGIN) => {
                if let Err(reply) =
                    ProtectedSlot::begin_work_locked(&mut owner, ticket, true, now_ms)
                {
                    let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                    if !entry.prepare_in_flight {
                        entry.finish_terminal(reply);
                    }
                    reply
                } else {
                    let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                    entry.last_now_ms = now_ms;
                    entry.commit_in_flight = true;
                    entry.touch(VAULT_SWITCH_ACTION_NONE);
                    VAULT_PROTECTED_OUTCOME_NONE
                }
            }
            (SwitchPhase::Committing | SwitchPhase::Cancelling, VAULT_SWITCH_STEP_COMMITTED) => {
                let entry_ref = owner.network.switch_flow.entry.as_ref().unwrap();
                let actually_switched = selected_network() == entry_ref.target
                    && activation_epoch() != entry_ref.source_epoch;
                let result_code = if actually_switched {
                    VAULT_PROTECTED_RESULT_OK_COMMITTED
                } else {
                    match status {
                        VAULT_SWITCH_STEP_STATUS_FAILED => VAULT_PROTECTED_RESULT_FAILED,
                        VAULT_SWITCH_STEP_STATUS_UNCERTAIN => VAULT_PROTECTED_RESULT_UNCERTAIN,
                        VAULT_SWITCH_STEP_STATUS_PANIC => VAULT_PROTECTED_RESULT_PANIC,
                        _ => VAULT_PROTECTED_RESULT_FAILED,
                    }
                };
                if !actually_switched {
                    owner.network.pending = None;
                }
                let (slot_res, slot_lock) =
                    ProtectedSlot::finish_work_locked(&mut owner, ticket, result_code, now_ms);
                should_lock |= slot_lock;
                let settle_needed = owner.session_control.presentation_flags().1
                    || owner.session_control.lock_pending();
                let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                entry.prepare_in_flight = false;
                entry.commit_in_flight = false;
                if actually_switched {
                    entry.commit_completed = true;
                    entry.outcome = VAULT_PROTECTED_OUTCOME_COMPLETED;
                    entry.clear_retry();
                    if settle_needed {
                        entry.phase = SwitchPhase::Settling;
                        entry.touch(VAULT_SWITCH_ACTION_SETTLE);
                        VAULT_PROTECTED_OUTCOME_NONE
                    } else {
                        entry.finish_terminal(VAULT_PROTECTED_OUTCOME_COMPLETED);
                        VAULT_PROTECTED_OUTCOME_COMPLETED
                    }
                } else {
                    let outcome = match status {
                        VAULT_SWITCH_STEP_STATUS_PANIC | VAULT_SWITCH_STEP_STATUS_UNCERTAIN => {
                            entry.cleanup_uncertain = true;
                            VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
                        }
                        _ => slot_res.unwrap_or(VAULT_PROTECTED_OUTCOME_FAILED),
                    };
                    let outcome = if matches!(
                        outcome,
                        VAULT_PROTECTED_OUTCOME_NONE | VAULT_PROTECTED_OUTCOME_COMPLETED
                    ) {
                        VAULT_PROTECTED_OUTCOME_FAILED
                    } else {
                        outcome
                    };
                    entry.finish_terminal(outcome);
                    outcome
                }
            }
            (SwitchPhase::Settling, VAULT_SWITCH_STEP_SETTLED) => {
                if owner.session_control.presentation_flags().1
                    || owner.session_control.lock_pending()
                {
                    let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                    entry.schedule_retry(now_ms);
                    entry.touch(VAULT_SWITCH_ACTION_SETTLE);
                    VAULT_PROTECTED_OUTCOME_NONE
                } else {
                    let entry = owner.network.switch_flow.entry.as_mut().unwrap();
                    entry.finish_terminal(VAULT_PROTECTED_OUTCOME_COMPLETED);
                    VAULT_PROTECTED_OUTCOME_COMPLETED
                }
            }
            _ => {
                return refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            }
        };
        let lifecycle = result_for(&owner, ticket, reply, now_ms);
        drop(owner);
        if should_lock {
            let _ = crate::viewing_api::wallet_selection::lock();
        }
        merge_result(now_ms, lifecycle)
    }))
    .unwrap_or_else(|_| {
        let _ = crate::viewing_api::wallet_selection::lock();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_switch_cancel(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        let _timeout_lock = crate::viewing_api::protected::TimeoutLockGuard::new();
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            result.status = VaultNativeStatus::InvalidInput;
            return result;
        }
        if !matches!(
            reason,
            VAULT_PROTECTED_REASON_USER
                | VAULT_PROTECTED_REASON_BACKGROUND
                | VAULT_PROTECTED_REASON_LOCK
                | VAULT_PROTECTED_REASON_EXPIRED
                | VAULT_PROTECTED_REASON_DETACHED
        ) {
            return refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
        }
        if crate::ensure_custody_healthy().is_err() {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        }
        let Ok(mut owner) = healthy_lock() else {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        if !owner
            .network
            .switch_flow
            .entry
            .as_ref()
            .is_some_and(|e| e.ticket == ticket)
        {
            return refused(VAULT_PROTECTED_OUTCOME_ABSENT);
        }
        let _ = expire_if_due(&mut owner, now_ms);
        let _ = abort_entry(&mut owner, reason, now_ms);
        let reply = owner
            .network
            .switch_flow
            .entry
            .as_ref()
            .map_or(VAULT_PROTECTED_OUTCOME_ABSENT, |e| e.outcome);
        let mut lifecycle = result_for(&owner, ticket, reply, now_ms);
        if owner.session_control.next_wake(now_ms).is_some() {
            crate::viewing_api::lifecycle::wait(&mut owner, now_ms, &mut lifecycle);
        }
        drop(owner);
        merge_result(now_ms, lifecycle)
    }))
    .unwrap_or_else(|_| {
        let _ = crate::viewing_api::wallet_selection::lock();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_switch_ack(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        let _timeout_lock = crate::viewing_api::protected::TimeoutLockGuard::new();
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            result.status = VaultNativeStatus::InvalidInput;
            return result;
        }
        if crate::ensure_custody_healthy().is_err() {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        }
        let Ok(mut owner) = healthy_lock() else {
            let mut result = refused(VAULT_PROTECTED_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        let _ = expire_if_due(&mut owner, now_ms);
        let Some(entry) = owner
            .network
            .switch_flow
            .entry
            .as_mut()
            .filter(|e| e.ticket == ticket)
        else {
            return refused(VAULT_PROTECTED_OUTCOME_ABSENT);
        };
        entry.last_now_ms = now_ms;
        if entry.revision == revision {
            entry.unacked = false;
            entry.action = VAULT_SWITCH_ACTION_NONE;
            if entry.release_pending() && entry.retry_at_ms == 0 {
                entry.schedule_retry(now_ms);
            }
            ProtectedSlot::ack_for_flow_locked(&mut owner, ticket, now_ms);
        }
        let lifecycle = result_for(&owner, ticket, VAULT_PROTECTED_OUTCOME_NONE, now_ms);
        drop(owner);
        merge_result(now_ms, lifecycle)
    }))
    .unwrap_or_else(|_| {
        let _ = crate::viewing_api::wallet_selection::lock();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

#[cfg(test)]
thread_local! {
    static PANIC_NEXT_EXPORT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

#[cfg(test)]
pub(crate) fn arm_export_panic_for_test() {
    PANIC_NEXT_EXPORT.with(|flag| flag.set(true));
}

#[cfg(test)]
fn take_export_panic_for_test() -> bool {
    PANIC_NEXT_EXPORT.with(|flag| flag.replace(false))
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    if let Ok(mut owner) = healthy_lock() {
        owner.network.switch_flow = SwitchFlowState::default();
    }
}

#[cfg(test)]
mod tests;
