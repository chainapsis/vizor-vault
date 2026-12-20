//! Protected account and receive-address reveal coordinator over the single
//! protected slot and existing `export_api` / `pq_transparent_api` /
//! `operation.rs` credential flows.
//!
//! Three intents:
//! - `VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL`: plain shielded-only account QR,
//!   verification-only kind 8 via `vault_credential_*` (kind 5, 32-byte intent).
//!   Output is capped at 1,536 bytes (`MAX_FRAGMENT_DATA_BYTES`).
//! - `VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL`: shielded + Quantum-Safe
//!   receive address from the prepared viewing identity (export kind 2), no
//!   credential or biometric prompt. Output is capped at 96 KiB.
//! - `VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL`: account QR with
//!   Quantum-Safe keys via purpose-6 read (`vault_credential_*` kind 5, 33-byte
//!   intent `[6, ...]`) and `vault_custody_pq_account_qr`, which consumes the
//!   grant once before pointer or length checks. Output is capped at 96 KiB.
//!
//! Every reveal stores its rendered bytes in a zeroizing buffer owned by
//! `ViewingOwner` (never in snapshots, effects, logs, or `Debug`), serves them
//! AT MOST ONCE through `vault_protected_reveal_read`, and zeroizes them on
//! read, cancel, transient inactivity, background, Lock, detach, expiry, or
//! binding change.
//!
//!
//! `vault_protected_reveal_step(AUTHORIZED)` checks the configured proof itself
//! before rendering: the verified account-export lease for plain account
//! reveal, or the unused purpose-6 grant for Quantum-Safe account reveal.
//! Without it the flow ends DENIED and shows no account. While RENDER is held
//! for ACTIVE (transient inactivity), no worker has started; ACTIVE calls
//! `begin_work_locked` and marks release pending. Cancel, background, Lock,
//! detach, ticket end or deadline while held ends at once. The first cancel
//! reason wins; lost native work at the 120-second total limit ends
//! `CLEANUP_UNCERTAIN`, requests Lock and frees the slot.
//!
//! Reuses `LIFECYCLE_EFFECT_CREDENTIAL_CHANGED` (bit 30). No new mutex.

use std::panic::{AssertUnwindSafe, catch_unwind};

use zeroize::Zeroizing;

use super::{
    ViewingOwner,
    auto_lock::AutoLockEvent,
    healthy_lock,
    lifecycle::VaultLifecycleResult,
    network::{activation_epoch, selected_network},
    operation::LIFECYCLE_EFFECT_CREDENTIAL_CHANGED,
    protected::{
        PROTECTED_TIMEOUT_MS, ProtectedSlot, RETRY_FIRST_MS, VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
        VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL,
        VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL, VAULT_PROTECTED_OUTCOME_ABSENT,
        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN, VAULT_PROTECTED_OUTCOME_COMPLETED,
        VAULT_PROTECTED_OUTCOME_DENIED, VAULT_PROTECTED_OUTCOME_FAILED,
        VAULT_PROTECTED_OUTCOME_INACTIVE, VAULT_PROTECTED_OUTCOME_INVALID_REQUEST,
        VAULT_PROTECTED_OUTCOME_NONE, VAULT_PROTECTED_OUTCOME_STORAGE,
        VAULT_PROTECTED_REASON_BACKGROUND, VAULT_PROTECTED_REASON_DETACHED,
        VAULT_PROTECTED_REASON_EXPIRED, VAULT_PROTECTED_REASON_LOCK, VAULT_PROTECTED_REASON_USER,
        VAULT_PROTECTED_RESULT_FAILED, VAULT_PROTECTED_RESULT_OK_PRE_COMMIT,
        VAULT_PROTECTED_RESULT_PANIC, VAULT_PROTECTED_RESULT_UNCERTAIN, next_retry_delay,
        reason_outcome,
    },
};
use crate::{NetworkId, VaultNativeStatus};

pub const VAULT_REVEAL_PHASE_NONE: u32 = 0;
pub const VAULT_REVEAL_PHASE_AUTHORIZING: u32 = 1;
pub const VAULT_REVEAL_PHASE_RENDERING: u32 = 2;
pub const VAULT_REVEAL_PHASE_READY: u32 = 3;
pub const VAULT_REVEAL_PHASE_CANCELLING: u32 = 4;
pub const VAULT_REVEAL_PHASE_TERMINAL: u32 = 5;

pub const VAULT_REVEAL_ACTION_NONE: u32 = 0;
pub const VAULT_REVEAL_ACTION_AUTHORIZE: u32 = 1;
pub const VAULT_REVEAL_ACTION_RENDER: u32 = 1 << 1;
pub const VAULT_REVEAL_ACTION_SHOW: u32 = 1 << 2;
pub const VAULT_REVEAL_ACTION_CANCEL: u32 = 1 << 3;
pub const VAULT_REVEAL_ACTION_RETIRE: u32 = 1 << 4;

pub const VAULT_REVEAL_FLAG_RELEASE_PENDING: u32 = 1;
pub const VAULT_REVEAL_FLAG_READY: u32 = 2;
pub const VAULT_REVEAL_FLAG_CONSUMED: u32 = 4;
pub const VAULT_REVEAL_FLAG_HIDDEN_CLOSING: u32 = 8;
pub const VAULT_REVEAL_FLAG_CLEANUP_UNCERTAIN: u32 = 16;
pub const VAULT_REVEAL_FLAG_SLOT_FREE: u32 = 32;

pub const VAULT_REVEAL_STEP_AUTHORIZED: u32 = 1;
pub const VAULT_REVEAL_STEP_RENDER_FAILED: u32 = 2;
pub const VAULT_REVEAL_STEP_RENDER_UNCERTAIN: u32 = 3;
pub const VAULT_REVEAL_STEP_RENDER_PANIC: u32 = 4;

/// Canonical plain account-QR finish cap shared across platforms.
pub const ACCOUNT_REVEAL_MAX_BYTES: usize = vault_protocol::MAX_FRAGMENT_DATA_BYTES;
/// Cap for receive-address and Quantum-Safe account display JSON payloads.
pub const DISPLAY_REVEAL_MAX_BYTES: usize = 96 * 1024;

/// Public snapshot of a protected reveal flow. Contains only non-secret scalars.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultRevealSnapshot {
    pub ticket: u64,
    pub intent: u32,
    pub phase: u32,
    pub action: u32,
    pub revision: u32,
    pub outcome: u32,
    pub flags: u32,
    pub deadline_ms: u64,
    pub retry_delay_ms: u64,
}

/// Result of a one-time `vault_protected_reveal_read`.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VaultRevealReadResult {
    pub status: VaultNativeStatus,
    pub outcome: u32,
    pub revision: u32,
    pub bytes_written: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum RevealPhase {
    Authorizing,
    Rendering,
    Ready,
    Cancelling,
    Terminal,
}

impl RevealPhase {
    const fn public(self) -> u32 {
        match self {
            Self::Authorizing => VAULT_REVEAL_PHASE_AUTHORIZING,
            Self::Rendering => VAULT_REVEAL_PHASE_RENDERING,
            Self::Ready => VAULT_REVEAL_PHASE_READY,
            Self::Cancelling => VAULT_REVEAL_PHASE_CANCELLING,
            Self::Terminal => VAULT_REVEAL_PHASE_TERMINAL,
        }
    }
}

struct RevealEntry {
    ticket: u64,
    intent: u32,
    network: NetworkId,
    activation_epoch: u64,
    wallet_epoch: u64,
    viewing_generation: u64,
    phase: RevealPhase,
    action: u32,
    revision: u32,
    outcome: u32,
    unacked: bool,
    deadline_ms: u64,
    last_now_ms: u64,
    render_in_flight: bool,
    cancel_reason: Option<u32>,
    cleanup_uncertain: bool,
    hidden_closing: bool,
    awaiting_active: bool,
    consumed: bool,
    /// One-time zeroizing payload buffer; never exposed in snapshots or Debug.
    payload: Option<Zeroizing<Vec<u8>>>,
    retry_delay_ms: u64,
    retry_at_ms: u64,
}

impl Drop for RevealEntry {
    fn drop(&mut self) {
        self.payload = None;
    }
}

impl RevealEntry {
    fn new(
        ticket: u64,
        intent: u32,
        network: NetworkId,
        activation_epoch: u64,
        wallet_epoch: u64,
        viewing_generation: u64,
        now_ms: u64,
    ) -> Self {
        let needs_credential = intent != VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL;
        let (phase, action) = if needs_credential {
            (RevealPhase::Authorizing, VAULT_REVEAL_ACTION_AUTHORIZE)
        } else {
            (RevealPhase::Rendering, VAULT_REVEAL_ACTION_RENDER)
        };
        Self {
            ticket,
            intent,
            network,
            activation_epoch,
            wallet_epoch,
            viewing_generation,
            phase,
            action,
            revision: 1,
            outcome: VAULT_PROTECTED_OUTCOME_NONE,
            unacked: true,
            deadline_ms: now_ms.saturating_add(PROTECTED_TIMEOUT_MS),
            last_now_ms: now_ms,
            render_in_flight: false,
            cancel_reason: None,
            cleanup_uncertain: false,
            hidden_closing: false,
            awaiting_active: false,
            consumed: false,
            payload: None,
            retry_delay_ms: 0,
            retry_at_ms: 0,
        }
    }

    fn max_bytes(&self) -> usize {
        if self.intent == VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL {
            ACCOUNT_REVEAL_MAX_BYTES
        } else {
            DISPLAY_REVEAL_MAX_BYTES
        }
    }

    fn release_pending(&self) -> bool {
        self.render_in_flight
    }

    fn is_busy(&self) -> bool {
        self.phase != RevealPhase::Terminal || self.release_pending()
    }

    fn touch(&mut self, action: u32) {
        self.action = action;
        self.revision = self.revision.saturating_add(1);
        self.unacked = true;
    }

    fn clear_payload(&mut self) {
        // Explicit drop zeroizes the inner `Zeroizing<Vec<u8>>`.
        let _ = self.payload.take();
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
            flags |= VAULT_REVEAL_FLAG_RELEASE_PENDING;
        }
        if self.payload.is_some() && self.phase == RevealPhase::Ready && !self.consumed {
            flags |= VAULT_REVEAL_FLAG_READY;
        }
        if self.consumed {
            flags |= VAULT_REVEAL_FLAG_CONSUMED;
        }
        if self.hidden_closing {
            flags |= VAULT_REVEAL_FLAG_HIDDEN_CLOSING;
        }
        if self.cleanup_uncertain {
            flags |= VAULT_REVEAL_FLAG_CLEANUP_UNCERTAIN;
        }
        if !self.is_busy() {
            flags |= VAULT_REVEAL_FLAG_SLOT_FREE;
        }
        flags
    }

    fn snapshot_delay(&self, now_ms: u64) -> u64 {
        if self.awaiting_active && self.phase == RevealPhase::Rendering && now_ms < self.deadline_ms
        {
            return self.deadline_ms - now_ms;
        }
        if self.action != VAULT_REVEAL_ACTION_NONE {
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

    fn snapshot(&self, now_ms: u64) -> VaultRevealSnapshot {
        VaultRevealSnapshot {
            ticket: self.ticket,
            intent: self.intent,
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
        self.clear_payload();
        self.phase = RevealPhase::Terminal;
        self.render_in_flight = false;
        self.awaiting_active = false;
        self.outcome = outcome;
        self.clear_retry();
        self.touch(VAULT_REVEAL_ACTION_RETIRE);
    }

    fn wake_ms(&self, now_ms: u64) -> Option<u64> {
        if self.phase == RevealPhase::Terminal && !self.release_pending() {
            return None;
        }
        let mut wake: Option<u64> = None;
        if self.phase != RevealPhase::Terminal && now_ms < self.deadline_ms {
            wake = Some(self.deadline_ms - now_ms);
        }
        if self.release_pending() && self.action == VAULT_REVEAL_ACTION_NONE {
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

#[derive(Default)]
pub(crate) struct RevealFlowState {
    entry: Option<RevealEntry>,
}

impl RevealFlowState {
    pub(super) fn pending_effect(&self) -> bool {
        self.entry.as_ref().is_some_and(|e| e.unacked)
    }

    pub(super) fn keeps_on_inactive(&self, ticket: u64) -> bool {
        self.entry.as_ref().is_some_and(|e| {
            e.ticket == ticket
                && (e.phase == RevealPhase::Authorizing
                    || (e.phase == RevealPhase::Rendering && e.awaiting_active))
        })
    }

    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        self.entry.as_ref().and_then(|e| e.wake_ms(now_ms))
    }

    #[cfg(any(test, target_os = "android"))]
    pub(super) fn undelivered(&mut self) {
        if let Some(entry) = self.entry.as_mut()
            && (entry.phase != RevealPhase::Terminal || entry.action != VAULT_REVEAL_ACTION_NONE)
        {
            entry.unacked = true;
        }
    }
}

fn valid_reveal_intent(intent: u32) -> bool {
    matches!(
        intent,
        VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL
            | VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL
            | VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL
    )
}

fn binding_matches(owner: &ViewingOwner, entry: &RevealEntry) -> bool {
    selected_network() == entry.network
        && activation_epoch() == entry.activation_epoch
        && owner.wallet_epoch == entry.wallet_epoch
        && owner.generation == entry.viewing_generation
        && owner.wallet.is_some()
        && super::selected_identity(owner).is_some()
}

fn abort_entry(owner: &mut ViewingOwner, reason: u32, now_ms: u64) -> bool {
    let (ticket, changed) = {
        let Some(entry) = owner.reveal.entry.as_mut() else {
            return false;
        };
        entry.last_now_ms = now_ms;
        if entry.phase == RevealPhase::Terminal && !entry.release_pending() {
            entry.clear_payload();
            return false;
        }
        entry.clear_payload();
        let upgraded = entry.record_reason(reason);
        let changed = if entry.render_in_flight {
            let was_cancelling = entry.phase == RevealPhase::Cancelling;
            entry.phase = RevealPhase::Cancelling;
            if !was_cancelling || upgraded {
                entry.clear_retry();
                entry.touch(VAULT_REVEAL_ACTION_CANCEL);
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
        (entry.ticket, changed)
    };
    let _ = ProtectedSlot::cancel_locked(owner, ticket, reason, now_ms);
    if let Some(entry) = owner.reveal.entry.as_mut()
        && entry.ticket == ticket
        && reason == VAULT_PROTECTED_REASON_EXPIRED
        && owner.protected.snapshot(ticket).flags
            & crate::viewing_api::protected::VAULT_PROTECTED_FLAG_HIDDEN_CLOSING
            != 0
    {
        entry.hidden_closing = true;
    }
    changed
}

fn expire_if_due(owner: &mut ViewingOwner, now_ms: u64) -> bool {
    let (due, lost_work, entry_ticket) =
        owner.reveal.entry.as_ref().map_or((false, false, 0), |e| {
            (
                e.phase != RevealPhase::Terminal && now_ms >= e.deadline_ms,
                e.render_in_flight,
                e.ticket,
            )
        });
    if !due {
        return false;
    }
    if !lost_work {
        return abort_entry(owner, VAULT_PROTECTED_REASON_EXPIRED, now_ms);
    }
    // 120 s total limit with native work lost: CLEANUP_UNCERTAIN, Lock, slot free.
    if let Some(entry) = owner.reveal.entry.as_mut() {
        entry.clear_payload();
        entry.cleanup_uncertain = true;
        entry.finish_terminal(VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN);
        entry.hidden_closing = false;
    }
    let _ = ProtectedSlot::expire_if_due(owner, now_ms);
    if owner.protected.snapshot(entry_ticket).flags
        & crate::viewing_api::protected::VAULT_PROTECTED_FLAG_HIDDEN_CLOSING
        != 0
        && let Some(entry) = owner.reveal.entry.as_mut()
    {
        entry.hidden_closing = true;
    }
    owner.session_control.request_lock();
    crate::viewing_api::protected::request_timeout_lock();
    true
}

pub(super) fn observe(owner: &mut ViewingOwner, event: AutoLockEvent, now_ms: u64, lock: bool) {
    let reason = if lock || event == AutoLockEvent::LockNow {
        Some(VAULT_PROTECTED_REASON_LOCK)
    } else {
        match event {
            // Keep reveal alive while still asking for credential (B1, e.g. Face ID);
            // discard immediately in RENDERING and READY.
            AutoLockEvent::Inactive => {
                let keep = owner.reveal.entry.as_ref().is_some_and(|e| {
                    e.phase == RevealPhase::Authorizing
                        || (e.phase == RevealPhase::Rendering && e.awaiting_active)
                });
                if keep {
                    None
                } else {
                    Some(VAULT_PROTECTED_REASON_BACKGROUND)
                }
            }
            AutoLockEvent::Background => Some(VAULT_PROTECTED_REASON_BACKGROUND),
            AutoLockEvent::LockNow => Some(VAULT_PROTECTED_REASON_LOCK),
            AutoLockEvent::Active => {
                // R1: a held RENDER owns no worker yet; start the protected
                // work and mark render_in_flight only when ACTIVE releases it.
                let release = owner.reveal.entry.as_ref().and_then(|e| {
                    (e.awaiting_active
                        && e.phase == RevealPhase::Rendering
                        && e.cancel_reason.is_none()
                        && now_ms < e.deadline_ms)
                        .then_some(e.ticket)
                });
                if let Some(ticket) = release {
                    match ProtectedSlot::begin_work_locked(owner, ticket, false, now_ms) {
                        Ok(()) => {
                            if let Some(entry) = owner.reveal.entry.as_mut() {
                                entry.last_now_ms = now_ms;
                                entry.awaiting_active = false;
                                entry.render_in_flight = true;
                                entry.touch(VAULT_REVEAL_ACTION_RENDER);
                            }
                        }
                        Err(reply) => {
                            if let Some(entry) = owner.reveal.entry.as_mut() {
                                entry.last_now_ms = now_ms;
                                entry.finish_terminal(reply);
                            }
                        }
                    }
                } else if let Some(entry) = owner.reveal.entry.as_mut() {
                    entry.last_now_ms = now_ms;
                }
                None
            }
            AutoLockEvent::Wake => {
                if let Some(entry) = owner.reveal.entry.as_mut() {
                    entry.last_now_ms = now_ms;
                    if entry.release_pending()
                        && entry.action == VAULT_REVEAL_ACTION_NONE
                        && (entry.retry_at_ms == 0 || now_ms >= entry.retry_at_ms)
                    {
                        entry.schedule_retry(now_ms);
                        entry.unacked = true;
                    }
                }
                None
            }
            AutoLockEvent::Admission => None,
        }
    };
    if let Some(reason) = reason {
        abort_entry(owner, reason, now_ms);
    }
    expire_if_due(owner, now_ms);
}

pub(super) fn detached(owner: &mut ViewingOwner, now_ms: u64) -> bool {
    abort_entry(owner, VAULT_PROTECTED_REASON_DETACHED, now_ms)
}

pub(super) fn revoke_locked(owner: &mut ViewingOwner, reason: u32) {
    if let Some(now_ms) = owner.reveal.entry.as_ref().map(|e| e.last_now_ms) {
        let _ = abort_entry(owner, reason, now_ms);
    }
}

pub(super) fn work_ended(owner: &mut ViewingOwner, ticket: u64) {
    let Some(now_ms) = owner
        .reveal
        .entry
        .as_ref()
        .filter(|e| e.ticket == ticket)
        .map(|e| e.last_now_ms)
    else {
        return;
    };
    let _ = abort_entry(owner, VAULT_PROTECTED_REASON_DETACHED, now_ms);
}

pub(super) fn follow(now_ms: u64, result: &mut VaultLifecycleResult) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    let expired = expire_if_due(&mut owner, now_ms);
    if owner.reveal.pending_effect() || expired {
        result.effects |= LIFECYCLE_EFFECT_CREDENTIAL_CHANGED;
    }
    if let Some(wake) = owner.reveal.wake(now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}

fn maybe_panic_for_test() {
    #[cfg(test)]
    if take_export_panic_for_test() {
        panic!("test-only protected reveal export panic");
    }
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
    if owner.reveal.pending_effect() || owner.protected.pending_effect() {
        result.effects |= LIFECYCLE_EFFECT_CREDENTIAL_CHANGED;
    }
    if let Some(wake) = owner.reveal.wake(now_ms) {
        result.wake_ms = wake;
    }
    result
}

fn merge_result(now_ms: u64, mut result: VaultLifecycleResult) -> VaultLifecycleResult {
    crate::viewing_api::protected::apply_timeout_lock();
    super::lifecycle::merge_credential_result(now_ms, &mut result);
    result
}

/// Begins one protected reveal under the single protected slot, capturing the
/// exact selected wallet, session, network, activation and viewing generation.
#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_reveal_begin(
    ticket: u64,
    intent: u32,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        let _timeout_lock = crate::viewing_api::protected::TimeoutLockGuard::new();
        if crate::round_api::validate_now_ms(now_ms).is_err() || !valid_reveal_intent(intent) {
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
        if owner.wallet.is_none() || super::selected_identity(&owner).is_none() {
            return refused(VAULT_PROTECTED_OUTCOME_DENIED);
        }
        if let Err(reply) =
            ProtectedSlot::try_begin_locked(&mut owner, ticket, intent, now_ms, facts)
        {
            return refused(reply);
        }
        let mut entry = RevealEntry::new(
            ticket,
            intent,
            selected_network(),
            activation_epoch(),
            owner.wallet_epoch,
            owner.generation,
            now_ms,
        );
        if intent == VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL {
            let _ = ProtectedSlot::begin_work_locked(&mut owner, ticket, false, now_ms);
            entry.render_in_flight = true;
        }
        owner.reveal.entry = Some(entry);
        let result = result_for(&owner, ticket, VAULT_PROTECTED_OUTCOME_NONE, now_ms);
        drop(owner);
        merge_result(now_ms, result)
    }))
    .unwrap_or_else(|_| {
        let _ = super::wallet_selection::lock();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_reveal_snapshot(ticket: u64) -> VaultRevealSnapshot {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        let _timeout_lock = crate::viewing_api::protected::TimeoutLockGuard::new();
        if crate::ensure_custody_healthy().is_err() {
            return VaultRevealSnapshot {
                outcome: VAULT_PROTECTED_OUTCOME_STORAGE,
                ..VaultRevealSnapshot::default()
            };
        }
        let Ok(owner) = healthy_lock() else {
            return VaultRevealSnapshot {
                outcome: VAULT_PROTECTED_OUTCOME_STORAGE,
                ..VaultRevealSnapshot::default()
            };
        };
        match owner
            .reveal
            .entry
            .as_ref()
            .filter(|e| e.ticket == ticket && ticket != 0)
        {
            Some(entry) => entry.snapshot(entry.last_now_ms),
            None => VaultRevealSnapshot {
                phase: VAULT_REVEAL_PHASE_NONE,
                flags: if owner.protected.slot_busy() {
                    0
                } else {
                    VAULT_REVEAL_FLAG_SLOT_FREE
                },
                ..VaultRevealSnapshot::default()
            },
        }
    }))
    .unwrap_or_else(|_| {
        let _ = super::wallet_selection::lock();
        VaultRevealSnapshot {
            outcome: VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
            flags: VAULT_REVEAL_FLAG_CLEANUP_UNCERTAIN,
            ..VaultRevealSnapshot::default()
        }
    })
}

/// Advances authorization or reports a render failure/uncertain/panic.
#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_reveal_step(
    ticket: u64,
    step: u32,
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
        let Some(phase) = owner
            .reveal
            .entry
            .as_ref()
            .filter(|e| e.ticket == ticket)
            .map(|e| e.phase)
        else {
            return refused(VAULT_PROTECTED_OUTCOME_ABSENT);
        };
        let mut should_lock = false;
        let reply = match (phase, step) {
            (RevealPhase::Authorizing, VAULT_REVEAL_STEP_AUTHORIZED) => {
                let valid = binding_matches(&owner, owner.reveal.entry.as_ref().unwrap());
                let proof_valid = match owner.reveal.entry.as_ref().unwrap().intent {
                    VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL => {
                        crate::export_api::account_reveal_proof_valid(&owner)
                    }
                    VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL => {
                        crate::pq_transparent_api::reveal_grant_ready(&owner)
                    }
                    _ => false,
                };
                if !valid || !proof_valid {
                    let entry = owner.reveal.entry.as_mut().unwrap();
                    entry.finish_terminal(VAULT_PROTECTED_OUTCOME_DENIED);
                    let _ = ProtectedSlot::cancel_locked(
                        &mut owner,
                        ticket,
                        VAULT_PROTECTED_REASON_USER,
                        now_ms,
                    );
                    VAULT_PROTECTED_OUTCOME_DENIED
                } else {
                    let is_active = owner.auto_lock.is_foreground();
                    let started = !is_active
                        || ProtectedSlot::begin_work_locked(&mut owner, ticket, false, now_ms)
                            .is_ok();
                    if started {
                        let entry = owner.reveal.entry.as_mut().unwrap();
                        entry.last_now_ms = now_ms;
                        // R1: while RENDER is held for ACTIVE no worker owns it.
                        entry.render_in_flight = is_active;
                        entry.awaiting_active = !is_active;
                        entry.phase = RevealPhase::Rendering;
                        entry.touch(VAULT_REVEAL_ACTION_RENDER);
                        VAULT_PROTECTED_OUTCOME_NONE
                    } else {
                        let entry = owner.reveal.entry.as_mut().unwrap();
                        entry.finish_terminal(VAULT_PROTECTED_OUTCOME_DENIED);
                        VAULT_PROTECTED_OUTCOME_DENIED
                    }
                }
            }
            (
                RevealPhase::Rendering | RevealPhase::Cancelling,
                VAULT_REVEAL_STEP_RENDER_FAILED
                | VAULT_REVEAL_STEP_RENDER_UNCERTAIN
                | VAULT_REVEAL_STEP_RENDER_PANIC,
            ) => {
                let code = match step {
                    VAULT_REVEAL_STEP_RENDER_FAILED => VAULT_PROTECTED_RESULT_FAILED,
                    VAULT_REVEAL_STEP_RENDER_UNCERTAIN => VAULT_PROTECTED_RESULT_UNCERTAIN,
                    _ => VAULT_PROTECTED_RESULT_PANIC,
                };
                let (slot_res, slot_lock) =
                    ProtectedSlot::finish_work_locked(&mut owner, ticket, code, now_ms);
                should_lock = slot_lock;
                let entry = owner.reveal.entry.as_mut().unwrap();
                entry.render_in_flight = false;
                let outcome = match step {
                    VAULT_REVEAL_STEP_RENDER_UNCERTAIN | VAULT_REVEAL_STEP_RENDER_PANIC => {
                        entry.cleanup_uncertain = true;
                        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
                    }
                    _ => slot_res.unwrap_or(VAULT_PROTECTED_OUTCOME_FAILED),
                };
                entry.finish_terminal(outcome);
                outcome
            }
            _ => return refused(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST),
        };
        let lifecycle = result_for(&owner, ticket, reply, now_ms);
        drop(owner);
        if should_lock {
            let _ = super::wallet_selection::lock();
        }
        merge_result(now_ms, lifecycle)
    }))
    .unwrap_or_else(|_| {
        let _ = super::wallet_selection::lock();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

/// Publishes the rendered reveal payload into the owner's zeroizing buffer,
/// checking the exact binding, 1,536-byte account-QR cap (or 96 KiB for
/// receive-address / Quantum-Safe display JSON), and original deadline.
/// Never stores bytes if cancelled, inactive, backgrounded, locked, or expired.
///
/// # Safety
/// `bytes` must remain readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_protected_reveal_store(
    ticket: u64,
    bytes: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        let _timeout_lock = crate::viewing_api::protected::TimeoutLockGuard::new();
        if crate::round_api::validate_now_ms(now_ms).is_err() || bytes.is_null() || len == 0 {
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
        let Some(entry_ref) = owner.reveal.entry.as_ref().filter(|e| e.ticket == ticket) else {
            return refused(VAULT_PROTECTED_OUTCOME_ABSENT);
        };
        let max_bytes = entry_ref.max_bytes();
        let phase = entry_ref.phase;
        let cancelled = entry_ref.cancel_reason.is_some();
        let awaiting_active = entry_ref.awaiting_active;
        let binding_ok = binding_matches(&owner, entry_ref);
        let is_active = owner.auto_lock.is_foreground();

        // N5: never overwrite a finished reveal's outcome on a late/second store.
        if phase == RevealPhase::Terminal {
            return refused(VAULT_PROTECTED_OUTCOME_ABSENT);
        }

        if len > max_bytes {
            let _ = ProtectedSlot::finish_work_locked(
                &mut owner,
                ticket,
                VAULT_PROTECTED_RESULT_FAILED,
                now_ms,
            );
            let entry = owner.reveal.entry.as_mut().unwrap();
            entry.finish_terminal(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            let mut lifecycle = result_for(
                &owner,
                ticket,
                VAULT_PROTECTED_OUTCOME_INVALID_REQUEST,
                now_ms,
            );
            lifecycle.status = VaultNativeStatus::ResponseLimit;
            drop(owner);
            return merge_result(now_ms, lifecycle);
        }
        if cancelled
            || !binding_ok
            || !is_active
            || awaiting_active
            || !matches!(phase, RevealPhase::Rendering | RevealPhase::Cancelling)
        {
            let (slot_res, _) = ProtectedSlot::finish_work_locked(
                &mut owner,
                ticket,
                VAULT_PROTECTED_RESULT_OK_PRE_COMMIT,
                now_ms,
            );
            let entry = owner.reveal.entry.as_mut().unwrap();
            let outcome = if (!is_active || awaiting_active) && !cancelled {
                VAULT_PROTECTED_OUTCOME_INACTIVE
            } else if !binding_ok && !cancelled {
                VAULT_PROTECTED_OUTCOME_DENIED
            } else {
                slot_res.unwrap_or_else(|e| e)
            };
            let outcome = if outcome == VAULT_PROTECTED_OUTCOME_COMPLETED {
                VAULT_PROTECTED_OUTCOME_DENIED
            } else {
                outcome
            };
            entry.finish_terminal(outcome);
            let lifecycle = result_for(&owner, ticket, outcome, now_ms);
            drop(owner);
            return merge_result(now_ms, lifecycle);
        }

        // SAFETY: Pointer non-null and length bounded above; caller guarantees
        // readable immutable bytes for the duration of this synchronous call.
        let owned = Zeroizing::new(unsafe { std::slice::from_raw_parts(bytes, len) }.to_vec());
        ProtectedSlot::finish_prepare_locked(&mut owner, ticket, now_ms);
        let entry = owner.reveal.entry.as_mut().unwrap();
        entry.last_now_ms = now_ms;
        entry.render_in_flight = false;
        entry.payload = Some(owned);
        entry.phase = RevealPhase::Ready;
        entry.outcome = VAULT_PROTECTED_OUTCOME_NONE;
        entry.touch(VAULT_REVEAL_ACTION_SHOW);
        let lifecycle = result_for(&owner, ticket, VAULT_PROTECTED_OUTCOME_NONE, now_ms);
        drop(owner);
        merge_result(now_ms, lifecycle)
    }))
    .unwrap_or_else(|_| {
        let _ = super::wallet_selection::lock();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

/// Reads and immediately erases the stored reveal payload exactly once.
/// Returns zero bytes and erases the buffer on expiry, cancel, binding change,
/// or second read.
///
/// # Safety
/// `out` must be writable for `out_cap` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_protected_reveal_read(
    ticket: u64,
    out: *mut u8,
    out_cap: usize,
    out_len: *mut usize,
    now_ms: u64,
) -> VaultRevealReadResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        let _timeout_lock = crate::viewing_api::protected::TimeoutLockGuard::new();
        if crate::round_api::validate_now_ms(now_ms).is_err() || out.is_null() || out_len.is_null()
        {
            return VaultRevealReadResult {
                status: VaultNativeStatus::InvalidInput,
                outcome: VAULT_PROTECTED_OUTCOME_INVALID_REQUEST,
                revision: 0,
                bytes_written: 0,
            };
        }
        // SAFETY: Caller promised writable `out_len`.
        unsafe { *out_len = 0 };
        if crate::ensure_custody_healthy().is_err() {
            return VaultRevealReadResult {
                status: VaultNativeStatus::Internal,
                outcome: VAULT_PROTECTED_OUTCOME_STORAGE,
                revision: 0,
                bytes_written: 0,
            };
        }
        let Ok(mut owner) = healthy_lock() else {
            return VaultRevealReadResult {
                status: VaultNativeStatus::Internal,
                outcome: VAULT_PROTECTED_OUTCOME_STORAGE,
                revision: 0,
                bytes_written: 0,
            };
        };
        let _ = expire_if_due(&mut owner, now_ms);
        let Some(entry_ref) = owner.reveal.entry.as_ref().filter(|e| e.ticket == ticket) else {
            return VaultRevealReadResult {
                status: VaultNativeStatus::InvalidHandle,
                outcome: VAULT_PROTECTED_OUTCOME_ABSENT,
                revision: 0,
                bytes_written: 0,
            };
        };
        let binding_ok = binding_matches(&owner, entry_ref);
        let entry = owner.reveal.entry.as_mut().unwrap();
        // Always consume/erase on every exit from Ready.
        let taken = entry.payload.take();
        entry.last_now_ms = now_ms;
        if entry.phase != RevealPhase::Ready || entry.consumed || entry.cancel_reason.is_some() {
            let outcome = if entry.outcome != VAULT_PROTECTED_OUTCOME_NONE {
                entry.outcome
            } else {
                VAULT_PROTECTED_OUTCOME_ABSENT
            };
            return VaultRevealReadResult {
                status: VaultNativeStatus::InvalidHandle,
                outcome,
                revision: entry.revision,
                bytes_written: 0,
            };
        }
        if !binding_ok {
            entry.consumed = true;
            entry.finish_terminal(VAULT_PROTECTED_OUTCOME_DENIED);
            let rev = entry.revision;
            let _ = ProtectedSlot::cancel_locked(
                &mut owner,
                ticket,
                VAULT_PROTECTED_REASON_DETACHED,
                now_ms,
            );
            return VaultRevealReadResult {
                status: VaultNativeStatus::ViewingStale,
                outcome: VAULT_PROTECTED_OUTCOME_DENIED,
                revision: rev,
                bytes_written: 0,
            };
        }
        let Some(payload) = taken else {
            entry.consumed = true;
            entry.finish_terminal(VAULT_PROTECTED_OUTCOME_ABSENT);
            return VaultRevealReadResult {
                status: VaultNativeStatus::InvalidHandle,
                outcome: VAULT_PROTECTED_OUTCOME_ABSENT,
                revision: entry.revision,
                bytes_written: 0,
            };
        };
        if payload.len() > out_cap {
            entry.consumed = true;
            entry.finish_terminal(VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
            let rev = entry.revision;
            let _ = ProtectedSlot::finish_work_locked(
                &mut owner,
                ticket,
                VAULT_PROTECTED_RESULT_FAILED,
                now_ms,
            );
            return VaultRevealReadResult {
                status: VaultNativeStatus::ResponseLimit,
                outcome: VAULT_PROTECTED_OUTCOME_INVALID_REQUEST,
                revision: rev,
                bytes_written: 0,
            };
        }
        // SAFETY: `out` is non-null and `payload.len() <= out_cap`.
        let dst = unsafe { std::slice::from_raw_parts_mut(out, payload.len()) };
        dst.copy_from_slice(payload.as_slice());
        // SAFETY: `out_len` is non-null and writable.
        unsafe { *out_len = payload.len() };
        let written = payload.len();
        drop(payload); // Zeroizes immediately.
        entry.consumed = true;
        entry.finish_terminal(VAULT_PROTECTED_OUTCOME_COMPLETED);
        let rev = entry.revision;
        let _ = ProtectedSlot::finish_work_locked(
            &mut owner,
            ticket,
            VAULT_PROTECTED_RESULT_OK_PRE_COMMIT,
            now_ms,
        );
        VaultRevealReadResult {
            status: VaultNativeStatus::Ok,
            outcome: VAULT_PROTECTED_OUTCOME_COMPLETED,
            revision: rev,
            bytes_written: written,
        }
    }))
    .unwrap_or_else(|_| {
        let _ = super::wallet_selection::lock();
        VaultRevealReadResult {
            status: VaultNativeStatus::Internal,
            outcome: VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN,
            revision: 0,
            bytes_written: 0,
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_reveal_cancel(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        maybe_panic_for_test();
        let _timeout_lock = crate::viewing_api::protected::TimeoutLockGuard::new();
        if crate::round_api::validate_now_ms(now_ms).is_err()
            || !matches!(
                reason,
                VAULT_PROTECTED_REASON_USER
                    | VAULT_PROTECTED_REASON_BACKGROUND
                    | VAULT_PROTECTED_REASON_LOCK
                    | VAULT_PROTECTED_REASON_EXPIRED
                    | VAULT_PROTECTED_REASON_DETACHED
            )
        {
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
        if !owner
            .reveal
            .entry
            .as_ref()
            .is_some_and(|e| e.ticket == ticket)
        {
            return refused(VAULT_PROTECTED_OUTCOME_ABSENT);
        }
        let _ = expire_if_due(&mut owner, now_ms);
        let _ = abort_entry(&mut owner, reason, now_ms);
        let reply = owner
            .reveal
            .entry
            .as_ref()
            .map_or(VAULT_PROTECTED_OUTCOME_ABSENT, |e| e.outcome);
        let mut lifecycle = result_for(&owner, ticket, reply, now_ms);
        if owner.session_control.next_wake(now_ms).is_some() {
            super::lifecycle::wait(&mut owner, now_ms, &mut lifecycle);
        }
        drop(owner);
        merge_result(now_ms, lifecycle)
    }))
    .unwrap_or_else(|_| {
        let _ = super::wallet_selection::lock();
        VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_protected_reveal_ack(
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
        let Some(entry) = owner.reveal.entry.as_mut().filter(|e| e.ticket == ticket) else {
            return refused(VAULT_PROTECTED_OUTCOME_ABSENT);
        };
        entry.last_now_ms = now_ms;
        if entry.revision == revision {
            entry.unacked = false;
            entry.action = VAULT_REVEAL_ACTION_NONE;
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
        let _ = super::wallet_selection::lock();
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
        owner.reveal = RevealFlowState::default();
    }
}

#[cfg(test)]
mod tests;
