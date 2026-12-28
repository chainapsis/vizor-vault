//! Wallet presentation writes, the app-appearance ticket and the unified
//! wallet-retirement result mapping.
//!
//! A presentation write names the exact selected session, reads the protected
//! root through a native work action, prepares the rewrite with command 12,
//! commits with command 33, acknowledges with command 4 and only succeeds after
//! command 11 readback matches the requested name/avatar and exact session.
//! Lock, background, expiry and selection replacement cancel before commit; a
//! verified commit continues to ACK and readback rather than being reported as
//! undone. If the session is gone before a verified readback, outcome CHANGED
//! says the change is durable, not a failure: do not repeat the write and read
//! the name and picture again after unlock. Outcome numbers are decoded per
//! surface and never shared across surfaces.
//!
//! Appearance changes have no vault authority. Rust issues a 1500 ms request
//! ticket, accepts a result only from that current request inside the budget,
//! and decides whether native may apply the observed palette. The retirement
//! result mapping makes late durable deletion and cancellation answers equal on
//! both platforms; native never reconstructs them.

use super::release::{ReleaseState, ReleaseTruth};
use super::{CancelOutcome, steps};
use crate::viewing_api::lifecycle::VaultLifecycleResult;

use crate::viewing_api::{WalletSettingsBinding, healthy_lock};
#[cfg(test)]
use crate::wallet_api::flow_test_hooks::{self, Point};
use crate::{VaultMobileBuffer, VaultNativeStatus};
use std::sync::Arc;
use vizor_vault_store::multi_wallet::{RootRecord, WALLET_NAME_MAX_BYTES, is_valid_wallet_name};
use zeroize::Zeroizing;

/// Presentation write work kinds.
pub const VAULT_PRESENTATION_WRITE_WORK_NONE: u32 = 0;
pub const VAULT_PRESENTATION_WRITE_WORK_ROOT_READ: u32 = 1;

/// Presentation write actions.
pub const VAULT_PRESENTATION_WRITE_ACTION_ROOT_READ: u32 = 1;
pub const VAULT_PRESENTATION_WRITE_ACTION_STEP: u32 = 1 << 1;
pub const VAULT_PRESENTATION_WRITE_ACTION_CANCEL: u32 = 1 << 2;

/// Presentation write work results.
pub const VAULT_PRESENTATION_WRITE_WORK_RESULT_OK: u32 = 0;
pub const VAULT_PRESENTATION_WRITE_WORK_RESULT_FAILED: u32 = 1;
pub const VAULT_PRESENTATION_WRITE_WORK_RESULT_UNREADABLE: u32 = 2;
pub const VAULT_PRESENTATION_WRITE_WORK_RESULT_UNCERTAIN: u32 = 3;
pub const VAULT_PRESENTATION_WRITE_WORK_RESULT_MISSING: u32 = 4;
pub const VAULT_PRESENTATION_WRITE_WORK_RESULT_LOST: u32 = 5;

/// Presentation write outcomes.
pub const VAULT_PRESENTATION_WRITE_OUTCOME_NONE: u32 = 0;
pub const VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED: u32 = 1;
pub const VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED: u32 = 2;
pub const VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT: u32 = 3;
pub const VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE: u32 = 4;
pub const VAULT_PRESENTATION_WRITE_OUTCOME_STALE: u32 = 5;
pub const VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST: u32 = 6;
pub const VAULT_PRESENTATION_WRITE_OUTCOME_BUSY: u32 = 7;
pub const VAULT_PRESENTATION_WRITE_OUTCOME_INACTIVE: u32 = 8;
pub const VAULT_PRESENTATION_WRITE_OUTCOME_EXPIRED: u32 = 9;
pub const VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN: u32 = 10;
/// Commit settlement proved the wallet document changed, but authoritative
/// readback could not verify the new presentation. This is durable, not a
/// failure: do not show failure, do not repeat the write, and read the name
/// and picture again after unlock. Surface-local number 11 is INVALID_REQUEST
/// in settings and CLEANUP_UNCERTAIN in retirement.
pub const VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED: u32 = 11;

/// Presentation write cancellation reasons.
pub const VAULT_PRESENTATION_WRITE_REASON_USER: u32 = 1;
pub const VAULT_PRESENTATION_WRITE_REASON_BACKGROUND: u32 = 2;
pub const VAULT_PRESENTATION_WRITE_REASON_LOCK: u32 = 3;
pub const VAULT_PRESENTATION_WRITE_REASON_EXPIRED: u32 = 4;
pub const VAULT_PRESENTATION_WRITE_REASON_SELECTION_REPLACED: u32 = 5;
pub const VAULT_PRESENTATION_WRITE_REASON_DETACHED: u32 = 6;
pub const VAULT_PRESENTATION_WRITE_REASON_CAPTURE: u32 = 7;

/// Appearance ticket work results and explicit outcomes.
pub const VAULT_APPEARANCE_WORK_OK: u32 = 0;
pub const VAULT_APPEARANCE_WORK_FAILED: u32 = 1;
pub const VAULT_APPEARANCE_WORK_UNAVAILABLE: u32 = 2;
pub const VAULT_APPEARANCE_OUTCOME_COMPLETED: u32 = 1;
pub const VAULT_APPEARANCE_OUTCOME_UNAVAILABLE: u32 = 2;
pub const VAULT_APPEARANCE_OUTCOME_STALE: u32 = 3;
pub const VAULT_APPEARANCE_THEME_SYSTEM: u32 = 0;
pub const VAULT_APPEARANCE_THEME_LIGHT: u32 = 1;
pub const VAULT_APPEARANCE_THEME_DARK: u32 = 2;
const APPEARANCE_BUDGET_MS: u64 = 1_500;

/// Explicit retirement outcomes shared by deletion and its cancellation.
pub const VAULT_RETIREMENT_OUTCOME_REMOVED: u32 = 1;
pub const VAULT_RETIREMENT_OUTCOME_CANCELLED: u32 = 2;
pub const VAULT_RETIREMENT_OUTCOME_ABSENT: u32 = 3;
pub const VAULT_RETIREMENT_OUTCOME_BUSY: u32 = 4;
pub const VAULT_RETIREMENT_OUTCOME_INACTIVE: u32 = 5;
pub const VAULT_RETIREMENT_OUTCOME_STORAGE: u32 = 6;
pub const VAULT_RETIREMENT_OUTCOME_STALE: u32 = 7;
pub const VAULT_RETIREMENT_OUTCOME_INVALID_REQUEST: u32 = 8;
pub const VAULT_RETIREMENT_OUTCOME_EXPIRED: u32 = 9;
pub const VAULT_RETIREMENT_OUTCOME_DENIED: u32 = 10;
pub const VAULT_RETIREMENT_OUTCOME_CLEANUP_UNCERTAIN: u32 = 11;
pub const VAULT_RETIREMENT_OUTCOME_CONSUMED: u32 = 12;
pub const VAULT_RETIREMENT_OUTCOME_UNAVAILABLE: u32 = 13;

/// Set while an off-main cleanup worker still owns a release and `outcome` is
/// not final. Native latches a cleanup fault only when this bit is clear.
pub const VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING: u32 = 1;

const PRESENTATION_TIMEOUT_MS: u64 = 120_000;
const ROOT_RECORD_BYTES: usize = vizor_vault_store::multi_wallet::ROOT_RECORD_BYTES;
const WALLET_COUNTER_BYTES: usize = vizor_vault_store::multi_wallet::COUNTER_BYTES;
const WALLET_DOCUMENT_BYTES: usize = vizor_vault_store::multi_wallet::DOCUMENT_BYTES;
const PRESENTATION_BYTES: usize = 149;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultPresentationWriteSnapshot {
    pub ticket: u64,
    pub action: u32,
    pub revision: u32,
    pub outcome: u32,
    /// `VAULT_PRESENTATION_WRITE_FLAG_*`; RELEASE_PENDING means not final.
    pub flags: u32,
    /// 0 = run the action now; above 0 = wait this many ms, then send WAKE.
    pub retry_delay_ms: u64,
}

#[repr(C)]
pub struct VaultPresentationWriteWork {
    pub status: VaultNativeStatus,
    pub work: u32,
    pub revision: u32,
    pub reserved: u32,
    pub bytes: VaultMobileBuffer,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VaultAppearanceTicket {
    pub status: VaultNativeStatus,
    pub ticket: u64,
    pub deadline_ms: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VaultAppearanceResult {
    pub status: VaultNativeStatus,
    pub outcome: u32,
    pub theme: u32,
    pub apply: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VaultRetirementResult {
    pub status: VaultNativeStatus,
    pub outcome: u32,
    pub reserved: u32,
}

#[derive(Default)]
pub(crate) struct AppearanceTickets {
    next: u64,
    current: Option<(u64, u64)>,
}

impl AppearanceTickets {
    fn begin(&mut self, now_ms: u64) -> VaultAppearanceTicket {
        let Some(ticket) = self.next.checked_add(1).filter(|ticket| *ticket > 0) else {
            return VaultAppearanceTicket {
                status: VaultNativeStatus::ResourceLimit,
                ticket: 0,
                deadline_ms: 0,
            };
        };
        self.next = ticket;
        let deadline_ms = now_ms.saturating_add(APPEARANCE_BUDGET_MS);
        self.current = Some((ticket, deadline_ms));
        VaultAppearanceTicket {
            status: VaultNativeStatus::Ok,
            ticket,
            deadline_ms,
        }
    }

    fn finish(
        &mut self,
        ticket: u64,
        now_ms: u64,
        work_status: u32,
        theme: u32,
    ) -> VaultAppearanceResult {
        let current = self.current;
        match current {
            Some((active, deadline)) if active == ticket && now_ms < deadline => {
                self.current = None;
                if work_status != VAULT_APPEARANCE_WORK_OK
                    || !matches!(
                        theme,
                        VAULT_APPEARANCE_THEME_SYSTEM
                            | VAULT_APPEARANCE_THEME_LIGHT
                            | VAULT_APPEARANCE_THEME_DARK
                    )
                {
                    VaultAppearanceResult {
                        status: VaultNativeStatus::Ok,
                        outcome: VAULT_APPEARANCE_OUTCOME_UNAVAILABLE,
                        theme: 0,
                        apply: 0,
                    }
                } else {
                    VaultAppearanceResult {
                        status: VaultNativeStatus::Ok,
                        outcome: VAULT_APPEARANCE_OUTCOME_COMPLETED,
                        theme,
                        apply: 1,
                    }
                }
            }
            Some((active, _)) if active != ticket => VaultAppearanceResult {
                status: VaultNativeStatus::Ok,
                outcome: VAULT_APPEARANCE_OUTCOME_STALE,
                theme: 0,
                apply: 0,
            },
            Some(_) => {
                self.current = None;
                VaultAppearanceResult {
                    status: VaultNativeStatus::Ok,
                    outcome: VAULT_APPEARANCE_OUTCOME_STALE,
                    theme: 0,
                    apply: 0,
                }
            }
            None => VaultAppearanceResult {
                status: VaultNativeStatus::Ok,
                outcome: VAULT_APPEARANCE_OUTCOME_STALE,
                theme: 0,
                apply: 0,
            },
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Phase {
    RootRead,
    Prepare,
    Commit,
    Ack,
    Readback,
    Cancel,
    Terminal,
}

struct PresentationFlow {
    ticket: u64,
    identity: [u8; 17],
    session_epoch: u64,
    session: [u8; 8],
    name: Zeroizing<Vec<u8>>,
    avatar: u8,
    clock_boot: [u8; 16],
    phase: Phase,
    action: u32,
    revision: u32,
    outcome: u32,
    unacked: bool,
    retry_at_ms: u64,
    retry_delay_ms: u64,
    deadline_ms: u64,
    now_ms: u64,
    root: Option<Arc<Zeroizing<Vec<u8>>>>,
    commit_sent: bool,
    step_in_flight: bool,
    commit_in_flight: bool,
    commit_changed: bool,
    release: ReleaseState,
    generation: u64,
}

impl PresentationFlow {
    #[allow(clippy::too_many_arguments)]
    fn new(
        ticket: u64,
        binding: WalletSettingsBinding,
        session: [u8; 8],
        name: &[u8],
        avatar: u8,
        clock_boot: [u8; 16],
        now_ms: u64,
    ) -> Self {
        let mut flow = Self {
            ticket,
            identity: binding.identity,
            session_epoch: binding.epoch,
            session,
            name: Zeroizing::new(name.to_vec()),
            avatar,
            clock_boot,
            phase: Phase::RootRead,
            action: VAULT_PRESENTATION_WRITE_ACTION_ROOT_READ,
            revision: 0,
            outcome: VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
            unacked: false,
            retry_at_ms: 0,
            retry_delay_ms: 0,
            deadline_ms: now_ms.saturating_add(PRESENTATION_TIMEOUT_MS),
            now_ms,
            root: None,
            commit_sent: false,
            step_in_flight: false,
            commit_in_flight: false,
            commit_changed: false,
            release: ReleaseState::new(),
            generation: 0,
        };
        flow.bump();
        flow
    }

    fn active(&self) -> bool {
        self.phase != Phase::Terminal
    }

    fn expired(&self, now_ms: u64) -> bool {
        now_ms >= self.deadline_ms
    }

    fn bump(&mut self) {
        self.revision = self.revision.saturating_add(1).max(1);
        self.unacked = true;
        self.generation = self.generation.wrapping_add(1);
    }

    fn advance(&mut self, phase: Phase, action: u32) {
        self.phase = phase;
        self.action = action;
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.bump();
    }

    fn repeat(&mut self, phase: Phase, action: u32, now_ms: u64) {
        self.phase = phase;
        self.action = action;
        self.retry_delay_ms = if self.retry_delay_ms == 0 {
            10
        } else {
            (self.retry_delay_ms * 2).min(1_000)
        };
        self.now_ms = now_ms;
        self.retry_at_ms = now_ms.saturating_add(self.retry_delay_ms);
        self.bump();
    }

    fn clear_due_retry(&mut self, now_ms: u64) {
        self.now_ms = now_ms;
        if self.retry_at_ms > 0 && now_ms >= self.retry_at_ms {
            self.retry_at_ms = 0;
        }
    }

    fn next_wake(&self, now_ms: u64) -> Option<u64> {
        if self.release.running() {
            return Some(self.release.pending_wait_ms(now_ms));
        }
        if !self.active() || now_ms >= self.deadline_ms {
            return None;
        }
        let deadline = self.deadline_ms - now_ms;
        if self.retry_at_ms > now_ms {
            Some(deadline.min(self.retry_at_ms - now_ms))
        } else {
            Some(deadline)
        }
    }

    fn pending_effect(&self) -> bool {
        self.action != 0 || self.unacked
    }

    fn snapshot(&self) -> VaultPresentationWriteSnapshot {
        VaultPresentationWriteSnapshot {
            ticket: self.ticket,
            action: self.action,
            revision: self.revision,
            outcome: self.outcome,
            flags: if self.release.running() {
                VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING
            } else {
                0
            },
            retry_delay_ms: self.retry_remaining(),
        }
    }

    fn retry_remaining(&self) -> u64 {
        if self.release.pending() {
            self.release.pending_wait_ms(self.now_ms)
        } else if self.active() && self.action != 0 && self.retry_at_ms > self.now_ms {
            self.retry_at_ms - self.now_ms
        } else {
            0
        }
    }

    fn work(&self) -> u32 {
        if self.phase == Phase::RootRead {
            VAULT_PRESENTATION_WRITE_WORK_ROOT_READ
        } else {
            VAULT_PRESENTATION_WRITE_WORK_NONE
        }
    }

    fn revoke(&mut self, reason: u32) {
        self.release.remember_reason(reason);
        self.root = None;
        if self.release.running() || !self.active() || self.commit_changed {
            return;
        }
        if self.step_in_flight || (self.phase == Phase::Commit && self.commit_in_flight) {
            return;
        }
        if self.phase == Phase::Cancel && self.action == VAULT_PRESENTATION_WRITE_ACTION_CANCEL {
            return;
        }
        self.phase = Phase::Cancel;
        self.action = VAULT_PRESENTATION_WRITE_ACTION_CANCEL;
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.bump();
    }

    fn complete(&mut self, outcome: u32) -> u32 {
        self.outcome = outcome;
        self.phase = Phase::Terminal;
        self.action = 0;
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.step_in_flight = false;
        self.commit_in_flight = false;
        self.bump();
        self.root = None;
        self.release.clear_if_idle();
        outcome
    }
}

#[derive(Default)]
pub(crate) struct PresentationWrite {
    flow: Option<PresentationFlow>,
    resend: bool,
}

impl PresentationWrite {
    pub(crate) fn active(&self) -> bool {
        self.flow.as_ref().is_some_and(PresentationFlow::active)
    }

    pub(crate) fn busy(&self) -> bool {
        self.flow
            .as_ref()
            .is_some_and(|flow| flow.active() || flow.release.running())
    }

    fn current(&self, ticket: u64) -> Option<&PresentationFlow> {
        self.flow.as_ref().filter(|flow| flow.ticket == ticket)
    }

    fn current_mut(&mut self, ticket: u64) -> Option<&mut PresentationFlow> {
        self.flow.as_mut().filter(|flow| flow.ticket == ticket)
    }

    pub(crate) fn snapshot(&self, ticket: u64) -> VaultPresentationWriteSnapshot {
        self.current(ticket).map_or(
            VaultPresentationWriteSnapshot::default(),
            PresentationFlow::snapshot,
        )
    }

    pub(crate) fn pending_effect(&self) -> bool {
        self.resend
            || self
                .flow
                .as_ref()
                .is_some_and(PresentationFlow::pending_effect)
    }

    pub(crate) fn wake(&self, now_ms: u64) -> Option<u64> {
        self.flow.as_ref()?.next_wake(now_ms)
    }

    pub(crate) fn follow(&mut self, now_ms: u64) -> bool {
        let resend = std::mem::take(&mut self.resend);
        let Some(flow) = self.flow.as_mut() else {
            return false;
        };
        flow.clear_due_retry(now_ms);
        if flow.active() && flow.expired(now_ms) && !flow.commit_changed {
            flow.revoke(VAULT_PRESENTATION_WRITE_REASON_EXPIRED);
        }
        resend || flow.pending_effect()
    }

    pub(crate) fn revoke(&mut self, reason: u32) {
        if let Some(flow) = self.flow.as_mut() {
            flow.revoke(reason);
        }
    }

    pub(crate) fn observe(
        &mut self,
        event: crate::viewing_api::auto_lock::AutoLockEvent,
        now_ms: u64,
        lock: bool,
    ) {
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        flow.clear_due_retry(now_ms);
        if event == crate::viewing_api::auto_lock::AutoLockEvent::Wake
            && !lock
            && flow.release.on_wake(now_ms)
        {
            flow.unacked = true;
        }
        let reason = match event {
            crate::viewing_api::auto_lock::AutoLockEvent::Background => Some(if lock {
                VAULT_PRESENTATION_WRITE_REASON_LOCK
            } else {
                VAULT_PRESENTATION_WRITE_REASON_BACKGROUND
            }),
            crate::viewing_api::auto_lock::AutoLockEvent::Inactive
            | crate::viewing_api::auto_lock::AutoLockEvent::LockNow => {
                lock.then_some(VAULT_PRESENTATION_WRITE_REASON_LOCK)
            }
            crate::viewing_api::auto_lock::AutoLockEvent::Active
            | crate::viewing_api::auto_lock::AutoLockEvent::Admission
            | crate::viewing_api::auto_lock::AutoLockEvent::Wake => {
                lock.then_some(VAULT_PRESENTATION_WRITE_REASON_LOCK)
            }
        };
        if let Some(reason) = reason {
            flow.revoke(reason);
        } else if flow.active() && flow.expired(now_ms) && !flow.commit_changed {
            flow.revoke(VAULT_PRESENTATION_WRITE_REASON_EXPIRED);
        }
    }

    #[cfg(any(test, target_os = "android"))]
    pub(crate) fn undelivered(&mut self) {
        if self.flow.is_some() {
            self.resend = true;
        }
    }

    pub(crate) fn identity_for(&self, ticket: u64) -> Option<[u8; 17]> {
        self.current(ticket).map(|flow| flow.identity)
    }

    fn resolve_ended_after_cancel(&mut self, ticket: u64, cancel: CancelOutcome) {
        if let Some(flow) = self.current_mut(ticket) {
            resolve_ended_flow(flow, cancel);
        }
    }

    fn resolve_ended_proof(&mut self, ticket: u64, outcome: u32) {
        if let Some(flow) = self.current_mut(ticket) {
            resolve_ended_proof_flow(flow, outcome);
        }
    }

    pub(crate) fn ticket_ended(
        &mut self,
        ticket: u64,
        session_current: bool,
    ) -> Option<EndedPresentationRelease> {
        let flow = self.flow.as_mut()?;
        if flow.ticket != ticket || !flow.active() {
            return None;
        }
        let fixed_changed = flow.commit_changed;
        let worker_owns_release = flow.step_in_flight;
        let phase = flow.phase;
        let proof = if fixed_changed && session_current && !worker_owns_release {
            Some(EndedPresentationProof::from_flow(flow))
        } else {
            None
        };
        let token = if worker_owns_release {
            None
        } else if fixed_changed {
            if proof.is_some() {
                flow.release.take_token()
            } else {
                None
            }
        } else {
            flow.release.take_token()
        };
        let base_outcome = ended_reason_outcome(flow.release.reason());
        let pending = if fixed_changed {
            flow.release.running() || (session_current && (worker_owns_release || proof.is_some()))
        } else {
            token.is_some() || flow.release.running() || (worker_owns_release && flow.commit_sent)
        };
        let outcome = if fixed_changed {
            VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED
        } else if worker_owns_release && phase == Phase::Commit {
            VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN
        } else {
            base_outcome
        };
        if pending && !flow.release.running() {
            flow.release.start(None);
        }
        flow.complete(outcome);
        if token.is_some() || proof.is_some() {
            Some(EndedPresentationRelease {
                ticket,
                token,
                proof,
            })
        } else {
            None
        }
    }
}

fn ended_reason_outcome(reason: Option<u32>) -> u32 {
    if reason == Some(VAULT_PRESENTATION_WRITE_REASON_EXPIRED) {
        VAULT_PRESENTATION_WRITE_OUTCOME_EXPIRED
    } else {
        VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED
    }
}

/// Final outcome for an ended presentation flow.  A durable commit changed
/// stays CHANGED unless cleanup uncertainty is worse; NONE never replaces an
/// existing terminal outcome.
fn presentation_final_outcome(flow: &PresentationFlow, truth: ReleaseTruth, base: u32) -> u32 {
    let base = if flow.commit_changed {
        VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED
    } else {
        base
    };
    let candidate = match truth {
        ReleaseTruth::Clean => base,
        ReleaseTruth::Changed => VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED,
        ReleaseTruth::Uncertain => VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
    };
    if candidate == VAULT_PRESENTATION_WRITE_OUTCOME_NONE
        && flow.outcome != VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    {
        flow.outcome
    } else {
        candidate
    }
}

fn resolve_ended_flow(flow: &mut PresentationFlow, cancel: CancelOutcome) {
    if flow.active() || !flow.release.running() {
        return;
    }
    let truth = ReleaseTruth::from_cancel(cancel, flow.commit_sent);
    flow.release.finish_truth(truth);
    let base = ended_reason_outcome(flow.release.reason());
    let outcome = presentation_final_outcome(flow, truth, base);
    flow.complete(outcome);
}

fn settle_ended_cancel_result(
    ticket: u64,
    cancel: CancelOutcome,
    now_ms: u64,
) -> Option<VaultLifecycleResult> {
    let Ok(mut owner) = healthy_lock() else {
        return None;
    };
    let now_ms = owner.observe_clock(now_ms);
    let flow = owner.settings.presentation_write.current_mut(ticket)?;
    if flow.active() {
        return None;
    }
    resolve_ended_flow(flow, cancel);
    Some(result_for(flow, flow.outcome, now_ms))
}

struct EndedPresentationProof {
    name: Zeroizing<Vec<u8>>,
    avatar: u8,
    identity: [u8; 17],
}

impl EndedPresentationProof {
    fn from_flow(flow: &PresentationFlow) -> Self {
        Self {
            name: Zeroizing::new(flow.name.to_vec()),
            avatar: flow.avatar,
            identity: flow.identity,
        }
    }
}

fn readback_ended_proof(proof: &EndedPresentationProof) -> u32 {
    let expected_session = healthy_lock()
        .ok()
        .and_then(|owner| crate::viewing_api::wallet_settings_current_session(&owner));
    let Some(session) = expected_session else {
        return VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED;
    };
    let reply = wallet_call(11, [&[]; 8]);
    if reply.code != steps::STEP_OK {
        return VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED;
    }
    if parse_presentation(&reply.extra, &session, &proof.name, proof.avatar) {
        VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED
    } else {
        VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE
    }
}

fn complete_ended_proof(
    token: Option<Arc<Zeroizing<Vec<u8>>>>,
    proof: &EndedPresentationProof,
) -> u32 {
    if let Some(token) = token {
        let reply = steps::acknowledge(token.as_slice());
        if reply.code != steps::STEP_OK {
            let _ = release_presentation_token(Some(token), true);
            return VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED;
        }
        drop(token);
    }
    readback_ended_proof(proof)
}

fn resolve_ended_proof_flow(flow: &mut PresentationFlow, outcome: u32) {
    if flow.active() || !flow.release.running() {
        return;
    }
    let truth = if outcome == VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN {
        ReleaseTruth::Uncertain
    } else if flow.commit_changed {
        ReleaseTruth::Changed
    } else {
        ReleaseTruth::Clean
    };
    flow.release.finish_truth(truth);
    let outcome = if outcome == VAULT_PRESENTATION_WRITE_OUTCOME_NONE
        && flow.outcome != VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    {
        flow.outcome
    } else {
        outcome
    };
    flow.complete(outcome);
}

fn settle_ended_proof_result(
    ticket: u64,
    outcome: u32,
    now_ms: u64,
) -> Option<VaultLifecycleResult> {
    let Ok(mut owner) = healthy_lock() else {
        return None;
    };
    let now_ms = owner.observe_clock(now_ms);
    let flow = owner.settings.presentation_write.current_mut(ticket)?;
    if flow.active() {
        return None;
    }
    resolve_ended_proof_flow(flow, outcome);
    Some(result_for(flow, flow.outcome, now_ms))
}

pub(crate) struct EndedPresentationRelease {
    ticket: u64,
    token: Option<Arc<Zeroizing<Vec<u8>>>>,
    proof: Option<EndedPresentationProof>,
}

fn resolve_ended_cancel(ticket: u64, cancel: CancelOutcome) {
    if let Ok(mut owner) = healthy_lock() {
        owner
            .settings
            .presentation_write
            .resolve_ended_after_cancel(ticket, cancel);
    }
}

fn resolve_ended_proof_outcome(ticket: u64, outcome: u32) {
    if let Ok(mut owner) = healthy_lock() {
        owner
            .settings
            .presentation_write
            .resolve_ended_proof(ticket, outcome);
    }
}

fn resolve_ended_proof_uncertain(ticket: u64) {
    resolve_ended_proof_outcome(ticket, VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN);
}

pub(crate) fn release_ended_token(release: Option<EndedPresentationRelease>) {
    let Some(EndedPresentationRelease {
        ticket,
        token,
        proof,
    }) = release
    else {
        return;
    };
    if let Some(proof) = proof {
        let worker_token = token.clone();
        let started = super::spawn_cleanup_worker(
            "vault-presentation-proof",
            move || {
                let outcome = complete_ended_proof(worker_token, &proof);
                resolve_ended_proof_outcome(ticket, outcome);
            },
            move || resolve_ended_proof_uncertain(ticket),
        );
        if started.is_err() {
            resolve_ended_proof_uncertain(ticket);
        }
        drop(token);
        return;
    }
    let Some(token) = token else {
        return;
    };
    let worker_token = Arc::clone(&token);
    let started = super::spawn_cleanup_worker(
        "vault-presentation-release",
        move || {
            let cancel = release_presentation_token(Some(worker_token), true);
            resolve_ended_cancel(ticket, cancel);
        },
        move || resolve_ended_cancel(ticket, CancelOutcome::Uncertain),
    );
    if started.is_err() {
        resolve_ended_cancel(ticket, CancelOutcome::Uncertain);
    }
    drop(token);
}

fn lock_after_panic() {
    crate::wallet_api::invalidate_pending();
    let _ = crate::wallet_selection::lock();
}

fn abort_active_on_panic() {
    let (token, commit_sent) = {
        let Ok(mut owner) = healthy_lock() else {
            return;
        };
        let Some(flow) = owner.settings.presentation_write.flow.as_mut() else {
            return;
        };
        let running = flow.release.running();
        let held = flow.release.token().is_some();
        let active = flow.active();
        if !active && !running && !held {
            return;
        }
        flow.release
            .remember_reason(VAULT_PRESENTATION_WRITE_REASON_LOCK);
        let truth = flow.release.fail();
        let token = flow.release.take_token();
        let commit_sent = flow.commit_sent;
        if active {
            flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN);
        } else if running {
            let base = ended_reason_outcome(flow.release.reason());
            let outcome = presentation_final_outcome(flow, truth, base);
            flow.complete(outcome);
        }
        (token, commit_sent)
    };
    let _ = release_presentation_token(token, commit_sent);
}

fn guarded(now_ms: u64, call: impl FnOnce() -> VaultLifecycleResult) -> VaultLifecycleResult {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let mut result = call();
        crate::viewing_api::lifecycle::merge_credential_result(now_ms, &mut result);
        result
    })) {
        Ok(result) => result,
        Err(_) => {
            lock_after_panic();
            abort_active_on_panic();
            refused(
                VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
                VaultNativeStatus::Internal,
            )
        }
    }
}

fn result_for(flow: &PresentationFlow, reply: u32, now_ms: u64) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    if flow.pending_effect() {
        result.dirty_owners = crate::viewing_api::lifecycle::VAULT_DIRTY_PRESENTATION;
    }
    result.ticket = flow.ticket;
    result.reply = reply;
    result.wake_ms = flow.next_wake(now_ms).unwrap_or(0);
    result
}

fn refused(reply: u32, status: VaultNativeStatus) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    result.status = status;
    result.reply = reply;
    result
}

fn invalid_result() -> VaultLifecycleResult {
    refused(
        VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST,
        VaultNativeStatus::InvalidInput,
    )
}

fn copy_bounded(
    bytes: *const u8,
    len: usize,
    limit: usize,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    if len > limit || (len != 0 && bytes.is_null()) {
        return Err(VaultNativeStatus::InvalidInput);
    }
    if len == 0 {
        return Ok(Zeroizing::new(Vec::new()));
    }
    // SAFETY: the caller keeps `len` readable bytes alive for this call and the
    // bound is checked before forming the slice.
    let source = unsafe { std::slice::from_raw_parts(bytes, len) };
    Ok(Zeroizing::new(source.to_vec()))
}

fn valid_work_result(status: u32) -> bool {
    matches!(
        status,
        VAULT_PRESENTATION_WRITE_WORK_RESULT_OK
            | VAULT_PRESENTATION_WRITE_WORK_RESULT_FAILED
            | VAULT_PRESENTATION_WRITE_WORK_RESULT_UNREADABLE
            | VAULT_PRESENTATION_WRITE_WORK_RESULT_UNCERTAIN
            | VAULT_PRESENTATION_WRITE_WORK_RESULT_MISSING
            | VAULT_PRESENTATION_WRITE_WORK_RESULT_LOST
    )
}

fn cancel_reason_valid(reason: u32) -> bool {
    matches!(
        reason,
        VAULT_PRESENTATION_WRITE_REASON_USER
            | VAULT_PRESENTATION_WRITE_REASON_BACKGROUND
            | VAULT_PRESENTATION_WRITE_REASON_LOCK
            | VAULT_PRESENTATION_WRITE_REASON_EXPIRED
            | VAULT_PRESENTATION_WRITE_REASON_SELECTION_REPLACED
            | VAULT_PRESENTATION_WRITE_REASON_DETACHED
            | VAULT_PRESENTATION_WRITE_REASON_CAPTURE
    )
}

#[derive(Default)]
struct WalletReply {
    code: u32,
    token: Zeroizing<Vec<u8>>,
    counter: Zeroizing<Vec<u8>>,
    document: Zeroizing<Vec<u8>>,
    extra: Zeroizing<Vec<u8>>,
}

impl WalletReply {
    fn token_is_empty(&self) -> bool {
        self.token.iter().all(|byte| *byte == 0)
    }

    fn refused(error: super::MultiWalletError) -> Self {
        let (code, _wait) = super::outcome(&error);
        Self {
            code,
            ..Self::default()
        }
    }
}

impl From<steps::StepReply> for WalletReply {
    fn from(reply: steps::StepReply) -> Self {
        Self {
            code: reply.code,
            token: reply.token,
            counter: reply.counter,
            document: reply.document,
            extra: reply.extra,
        }
    }
}

fn parse_wallet_reply(bytes: &[u8]) -> Option<WalletReply> {
    if !(56..=4096).contains(&bytes.len()) {
        return None;
    }
    let code = u32::from_be_bytes(bytes[..4].try_into().ok()?);
    let _wait = u64::from_be_bytes(bytes[4..12].try_into().ok()?);
    let token = Zeroizing::new(bytes[12..44].to_vec());
    let mut cursor = 44;
    let mut field = || -> Option<Zeroizing<Vec<u8>>> {
        let length = u32::from_be_bytes(bytes.get(cursor..cursor + 4)?.try_into().ok()?) as usize;
        cursor += 4;
        let value = bytes.get(cursor..cursor.checked_add(length)?)?.to_vec();
        cursor += length;
        Some(Zeroizing::new(value))
    };
    let counter = field()?;
    let document = field()?;
    let extra = field()?;
    if cursor != bytes.len() {
        return None;
    }
    Some(WalletReply {
        code,
        token,
        counter,
        document,
        extra,
    })
}

fn wallet_call(command: u32, fields: [&[u8]; 8]) -> WalletReply {
    match super::execute(command, fields) {
        Ok(bytes) => {
            let bytes = Zeroizing::new(bytes);
            parse_wallet_reply(&bytes)
                .unwrap_or_else(|| WalletReply::refused(super::MultiWalletError::InvalidDocument))
        }
        Err(error) => WalletReply::refused(error),
    }
}

#[cfg(test)]
thread_local! {
    static NEXT_PREPARE: std::cell::RefCell<Option<WalletReply>> =
        const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
fn take_prepare_override() -> Option<WalletReply> {
    NEXT_PREPARE.with(|slot| slot.borrow_mut().take())
}

#[cfg(test)]
pub(crate) fn set_next_prepare_reply(code: u32, extra: &[u8]) {
    NEXT_PREPARE.with(|slot| {
        *slot.borrow_mut() = Some(WalletReply {
            code,
            extra: Zeroizing::new(extra.to_vec()),
            ..WalletReply::default()
        });
    });
}

fn release_presentation_token(
    token: Option<Arc<Zeroizing<Vec<u8>>>>,
    _commit_sent: bool,
) -> CancelOutcome {
    super::cancel_wallet_with_retry(token)
}

fn release_presentation_token_opt(token: Option<Arc<Zeroizing<Vec<u8>>>>) -> Option<CancelOutcome> {
    token.map(|token| release_presentation_token(Some(token), true))
}

fn finish_presentation_with_cancel(
    ticket: u64,
    token: Option<Arc<Zeroizing<Vec<u8>>>>,
    commit_sent: bool,
    desired: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let canceled = release_presentation_token(token, commit_sent);
    let Ok(mut owner) = healthy_lock() else {
        return refused(
            VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
            VaultNativeStatus::Internal,
        );
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.settings.presentation_write.current_mut(ticket) else {
        return refused(
            VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT,
            VaultNativeStatus::Ok,
        );
    };
    let was_running = flow.release.running();
    if !flow.active() {
        flow.step_in_flight = false;
        if was_running {
            let truth = flow
                .release
                .finish_truth(ReleaseTruth::from_cancel(canceled, commit_sent));
            let base = ended_reason_outcome(flow.release.reason());
            let outcome = presentation_final_outcome(flow, truth, base);
            flow.complete(outcome);
            return result_for(flow, outcome, now_ms);
        }
        let outcome = flow.outcome;
        return result_for(flow, outcome, now_ms);
    }
    flow.step_in_flight = false;
    let truth = if was_running {
        flow.release
            .finish_truth(ReleaseTruth::from_cancel(canceled, commit_sent))
    } else {
        ReleaseTruth::from_cancel(canceled, commit_sent)
    };
    if truth == ReleaseTruth::Changed && !flow.commit_changed {
        flow.commit_changed = true;
        flow.advance(Phase::Readback, VAULT_PRESENTATION_WRITE_ACTION_STEP);
        return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
    }
    let outcome = match truth {
        ReleaseTruth::Uncertain => VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
        ReleaseTruth::Changed => VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED,
        ReleaseTruth::Clean => desired,
    };
    flow.complete(outcome);
    result_for(flow, outcome, now_ms)
}

fn clock_bytes(boot: &[u8; 16], now_ms: u64) -> [u8; 24] {
    let mut bytes = [0u8; 24];
    bytes[..16].copy_from_slice(boot);
    bytes[16..].copy_from_slice(&now_ms.to_be_bytes());
    bytes
}

fn parse_presentation(extra: &[u8], session: &[u8; 8], name: &[u8], avatar: u8) -> bool {
    if extra.len() != PRESENTATION_BYTES || &extra[141..149] != session {
        return false;
    }
    let name_len = usize::from(u16::from_be_bytes([extra[0], extra[1]]));
    if name_len != name.len() || name_len > WALLET_NAME_MAX_BYTES || extra[130] != avatar {
        return false;
    }
    if &extra[2..2 + name_len] != name {
        return false;
    }
    extra[2 + name_len..130].iter().all(|byte| *byte == 0)
}

fn presentation_commit_cleanup_base(
    canceled: CancelOutcome,
    commit_sent: bool,
    reply_code: u32,
    settlement: Option<u8>,
) -> u32 {
    if matches!(canceled, CancelOutcome::NoToken | CancelOutcome::Unchanged) {
        match (reply_code, settlement) {
            (_, Some(1)) => VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
            (steps::STEP_STALE, _) => VAULT_PRESENTATION_WRITE_OUTCOME_STALE,
            (steps::STEP_INVALID, _) => VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST,
            (_, Some(2)) => VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
            _ => VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
        }
    } else if canceled == CancelOutcome::Unknown && !commit_sent {
        match reply_code {
            steps::STEP_STALE => VAULT_PRESENTATION_WRITE_OUTCOME_STALE,
            steps::STEP_INVALID => VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST,
            _ => VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED,
        }
    } else {
        VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN
    }
}

fn begin_inner(
    ticket: u64,
    session: &[u8],
    name: &[u8],
    avatar: u8,
    now_ms: u64,
    facts: u32,
    clock_boot: [u8; 16],
) -> VaultLifecycleResult {
    if ticket == 0
        || crate::round_api::validate_now_ms(now_ms).is_err()
        || !crate::viewing_api::wallet_settings_facts_known(facts)
        || clock_boot.iter().all(|byte| *byte == 0)
        || avatar > 15
    {
        return invalid_result();
    }
    let Ok(name_text) = std::str::from_utf8(name) else {
        return invalid_result();
    };
    if !is_valid_wallet_name(name_text) {
        return invalid_result();
    }
    if crate::ensure_custody_healthy().is_err() {
        return refused(
            VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
            VaultNativeStatus::Internal,
        );
    }
    let Ok(mut owner) = healthy_lock() else {
        return refused(
            VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
            VaultNativeStatus::Internal,
        );
    };
    let now_ms = owner.observe_clock(now_ms);
    if owner.settings.presentation_write.active()
        || owner.flows.operation.active()
        || owner.settings.biometric_settings.active()
        || owner.flows.passphrase_account.active()
        || owner.flows.addition.active()
        || owner.flows.protected.slot_busy()
    {
        return refused(VAULT_PRESENTATION_WRITE_OUTCOME_BUSY, VaultNativeStatus::Ok);
    }
    let admission = crate::viewing_api::wallet_settings_start_admission(&owner, facts);
    if admission != crate::viewing_api::admission::VAULT_ADMISSION_OK {
        let reply = if admission == crate::viewing_api::admission::VAULT_ADMISSION_STORAGE {
            VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE
        } else if admission == crate::viewing_api::admission::VAULT_ADMISSION_INACTIVE {
            VAULT_PRESENTATION_WRITE_OUTCOME_INACTIVE
        } else {
            VAULT_PRESENTATION_WRITE_OUTCOME_BUSY
        };
        return refused(reply, VaultNativeStatus::Ok);
    }
    if !crate::viewing_api::wallet_settings_work_live(&owner, ticket) {
        return invalid_result();
    }
    let Some(binding) = crate::viewing_api::wallet_settings_binding(&owner, session) else {
        return refused(
            VAULT_PRESENTATION_WRITE_OUTCOME_STALE,
            VaultNativeStatus::Ok,
        );
    };
    let mut session_bytes = [0u8; 8];
    session_bytes.copy_from_slice(session);
    let flow = PresentationFlow::new(
        ticket,
        binding,
        session_bytes,
        name,
        avatar,
        clock_boot,
        now_ms,
    );
    let result = result_for(&flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
    owner.settings.presentation_write.flow = Some(flow);
    result
}

/// Starts a presentation write on a live registered credential-kind ticket.
/// # Safety
/// `session` is 8 bytes, `clock` is 24 bytes and `name` is bounded UTF-8 for the
/// duration of this call.
#[allow(clippy::too_many_arguments)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_presentation_write_begin(
    ticket: u64,
    session: *const u8,
    session_len: usize,
    name: *const u8,
    name_len: usize,
    avatar: u32,
    now_ms: u64,
    facts: u32,
    clock: *const u8,
    clock_len: usize,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if session_len != 8 || clock_len != 24 || avatar > u32::from(u8::MAX) {
            return invalid_result();
        }
        let session = match copy_bounded(session, session_len, 8) {
            Ok(value) => value,
            Err(_) => return invalid_result(),
        };
        let clock = match copy_bounded(clock, clock_len, 24) {
            Ok(value) => value,
            Err(_) => return invalid_result(),
        };
        let name = match copy_bounded(name, name_len, WALLET_NAME_MAX_BYTES) {
            Ok(value) => value,
            Err(_) => return invalid_result(),
        };
        let mut clock_boot = [0u8; 16];
        clock_boot.copy_from_slice(&clock[..16]);
        begin_inner(
            ticket,
            &session,
            &name,
            avatar as u8,
            now_ms,
            facts,
            clock_boot,
        )
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_presentation_write_snapshot(ticket: u64) -> VaultPresentationWriteSnapshot {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        healthy_lock()
            .map(|owner| owner.settings.presentation_write.snapshot(ticket))
            .unwrap_or_default()
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultPresentationWriteSnapshot::default()
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_presentation_write_work(ticket: u64) -> VaultPresentationWriteWork {
    let empty = || VaultPresentationWriteWork {
        status: VaultNativeStatus::InvalidHandle,
        work: VAULT_PRESENTATION_WRITE_WORK_NONE,
        revision: 0,
        reserved: 0,
        bytes: VaultMobileBuffer::empty(),
    };
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Ok(owner) = healthy_lock() else {
            let mut value = empty();
            value.status = VaultNativeStatus::Internal;
            return value;
        };
        let Some(flow) = owner.settings.presentation_write.current(ticket) else {
            return empty();
        };
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        if !flow.active() || !live {
            return empty();
        }
        let work = flow.work();
        if work == VAULT_PRESENTATION_WRITE_WORK_NONE {
            return empty();
        }
        VaultPresentationWriteWork {
            status: VaultNativeStatus::Ok,
            work,
            revision: flow.revision,
            reserved: 0,
            bytes: VaultMobileBuffer::empty(),
        }
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        let mut value = empty();
        value.status = VaultNativeStatus::Internal;
        value
    })
}

/// Reports the protected-root read result for the current revision.
/// # Safety
/// `bytes` must be null or readable for `len` bytes during this call.
#[allow(clippy::too_many_arguments)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_presentation_write_work_done(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err() || !valid_work_result(status) {
            return invalid_result();
        }
        let bytes = match copy_bounded(bytes, len, 128) {
            Ok(value) => value,
            Err(_) => return invalid_result(),
        };
        let Ok(mut owner) = healthy_lock() else {
            return refused(
                VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
                VaultNativeStatus::Internal,
            );
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let binding_current = owner
            .settings
            .presentation_write
            .current(ticket)
            .is_some_and(|flow| {
                crate::viewing_api::wallet_settings_binding_current(
                    &owner,
                    &flow.identity,
                    flow.session_epoch,
                )
            });
        let Some(flow) = owner.settings.presentation_write.current_mut(ticket) else {
            return refused(
                VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT,
                VaultNativeStatus::Ok,
            );
        };
        flow.now_ms = now_ms;
        if flow.revision != revision {
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_STALE, now_ms);
        }
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if work != VAULT_PRESENTATION_WRITE_WORK_ROOT_READ || flow.phase != Phase::RootRead {
            return result_for(
                flow,
                VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST,
                now_ms,
            );
        }
        if flow.release.reason().is_some() {
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED, now_ms);
        }
        if !live {
            flow.revoke(VAULT_PRESENTATION_WRITE_REASON_LOCK);
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) {
            flow.revoke(VAULT_PRESENTATION_WRITE_REASON_EXPIRED);
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
        }
        if !binding_current {
            flow.revoke(VAULT_PRESENTATION_WRITE_REASON_SELECTION_REPLACED);
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
        }
        if status != VAULT_PRESENTATION_WRITE_WORK_RESULT_OK
            || bytes.len() != ROOT_RECORD_BYTES
            || RootRecord::from_protected_record(&bytes).is_err()
        {
            flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE);
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE, now_ms);
        }
        flow.root = Some(Arc::new(Zeroizing::new(bytes.to_vec())));
        flow.advance(Phase::Prepare, VAULT_PRESENTATION_WRITE_ACTION_STEP);
        result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
    })
}

fn step_inner(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let (phase, generation, root, token, clock, name, avatar, session, boot, identity) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused(
                VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
                VaultNativeStatus::Internal,
            );
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = crate::viewing_api::wallet_settings_work_live(&owner, ticket);
        let binding_current = owner
            .settings
            .presentation_write
            .current(ticket)
            .is_some_and(|flow| {
                if flow.commit_changed {
                    crate::viewing_api::wallet_settings_identity_current(&owner, &flow.identity)
                } else {
                    crate::viewing_api::wallet_settings_binding_current(
                        &owner,
                        &flow.identity,
                        flow.session_epoch,
                    )
                }
            });
        let current_session = crate::viewing_api::wallet_settings_current_session(&owner);
        let Some(flow) = owner.settings.presentation_write.current_mut(ticket) else {
            return refused(
                VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT,
                VaultNativeStatus::Ok,
            );
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if flow.step_in_flight {
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
        }
        if !live {
            if flow.commit_changed {
                if !binding_current {
                    let token = flow.release.take_token();
                    let result = {
                        flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED);
                        result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED, now_ms)
                    };
                    drop(owner);
                    drop(token);
                    return result;
                }
                // Same wallet open and no Lock pending: a retired ticket does
                // not stop the worker from finishing ACK and readback.
            } else {
                flow.revoke(VAULT_PRESENTATION_WRITE_REASON_LOCK);
                return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
            }
        }
        if flow.release.reason().is_some() && !flow.commit_changed {
            flow.revoke(
                flow.release
                    .reason()
                    .unwrap_or(VAULT_PRESENTATION_WRITE_REASON_USER),
            );
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) && !flow.commit_changed {
            flow.revoke(VAULT_PRESENTATION_WRITE_REASON_EXPIRED);
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
        }
        if !binding_current {
            if flow.commit_changed {
                let token = flow.release.take_token();
                let result = {
                    flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED);
                    result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED, now_ms)
                };
                drop(owner);
                drop(token);
                return result;
            }
            flow.revoke(VAULT_PRESENTATION_WRITE_REASON_SELECTION_REPLACED);
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
        }
        let identity = flow.identity;
        match flow.phase {
            Phase::Prepare => {
                let Some(root) = flow.root.clone() else {
                    flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE);
                    return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE, now_ms);
                };
                flow.generation = flow.generation.wrapping_add(1);
                flow.step_in_flight = true;
                let boot = flow.clock_boot;
                (
                    Phase::Prepare,
                    flow.generation,
                    Some(root),
                    None,
                    clock_bytes(&boot, now_ms),
                    Zeroizing::new(flow.name.to_vec()),
                    flow.avatar,
                    flow.session,
                    boot,
                    identity,
                )
            }
            Phase::Commit => {
                let Some(token) = flow.release.token_cloned() else {
                    flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE);
                    return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE, now_ms);
                };
                flow.commit_sent = true;
                flow.commit_in_flight = true;
                flow.step_in_flight = true;
                flow.generation = flow.generation.wrapping_add(1);
                let boot = flow.clock_boot;
                (
                    Phase::Commit,
                    flow.generation,
                    None,
                    Some(token),
                    [0u8; 24],
                    Zeroizing::new(flow.name.to_vec()),
                    flow.avatar,
                    flow.session,
                    boot,
                    identity,
                )
            }
            Phase::Ack => {
                let Some(token) = flow.release.token_cloned() else {
                    flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE);
                    return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE, now_ms);
                };
                flow.generation = flow.generation.wrapping_add(1);
                flow.step_in_flight = true;
                let boot = flow.clock_boot;
                (
                    Phase::Ack,
                    flow.generation,
                    None,
                    Some(token),
                    [0u8; 24],
                    Zeroizing::new(flow.name.to_vec()),
                    flow.avatar,
                    flow.session,
                    boot,
                    identity,
                )
            }
            Phase::Readback => {
                let Some(expected_session) = current_session else {
                    flow.revoke(VAULT_PRESENTATION_WRITE_REASON_SELECTION_REPLACED);
                    return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
                };
                flow.generation = flow.generation.wrapping_add(1);
                flow.step_in_flight = true;
                let boot = flow.clock_boot;
                (
                    Phase::Readback,
                    flow.generation,
                    None,
                    None,
                    [0u8; 24],
                    Zeroizing::new(flow.name.to_vec()),
                    flow.avatar,
                    expected_session,
                    boot,
                    identity,
                )
            }
            _ => {
                return result_for(
                    flow,
                    VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST,
                    now_ms,
                );
            }
        }
    };
    let reply = match phase {
        Phase::Prepare => {
            let root = root.expect("prepare carries the protected root");
            let avatar = [avatar];
            let fields = [
                root.as_slice(),
                &[],
                &[],
                &[],
                name.as_slice(),
                &clock,
                &session,
                &avatar,
            ];
            #[cfg(test)]
            let reply = take_prepare_override().unwrap_or_else(|| wallet_call(12, fields));
            #[cfg(not(test))]
            let reply = wallet_call(12, fields);
            #[cfg(test)]
            flow_test_hooks::pause(Point::Prepare);
            reply
        }
        Phase::Commit => {
            let token = token.as_ref().expect("commit carries the staged token");
            let reply: WalletReply = steps::commit(token.as_slice()).into();
            #[cfg(test)]
            flow_test_hooks::pause(Point::Commit);
            reply
        }
        Phase::Ack => {
            let token = token.as_ref().expect("ack carries the staged token");
            let reply: WalletReply = steps::acknowledge(token.as_slice()).into();
            #[cfg(test)]
            flow_test_hooks::pause(Point::Ack);
            reply
        }
        Phase::Readback => wallet_call(11, [&[]; 8]),
        _ => unreachable!(),
    };
    let _ = boot;
    let mut late_token = match phase {
        Phase::Prepare => (matches!(reply.code, steps::STEP_PENDING | steps::STEP_OK)
            && reply.token.len() == 32
            && !reply.token_is_empty()
            && reply.counter.len() == WALLET_COUNTER_BYTES
            && reply.document.len() == WALLET_DOCUMENT_BYTES)
            .then(|| Arc::new(Zeroizing::new(reply.token.to_vec()))),
        Phase::Commit | Phase::Ack => token,
        _ => None,
    };
    let commit_settled_changed =
        phase == Phase::Commit && reply.extra.len() == 1 && reply.extra[0] == 1;
    let Ok(mut owner) = healthy_lock() else {
        if !commit_settled_changed
            && let Some(cancel) = release_presentation_token_opt(late_token.take())
            && let Some(updated) = settle_ended_cancel_result(ticket, cancel, now_ms)
        {
            return updated;
        }
        drop(late_token.take());
        return refused(
            VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
            VaultNativeStatus::Internal,
        );
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.settings.presentation_write.current_mut(ticket) else {
        let result = refused(
            VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT,
            VaultNativeStatus::Ok,
        );
        let proof = EndedPresentationProof {
            name: Zeroizing::new(name.to_vec()),
            avatar,
            identity,
        };
        let session_open = crate::viewing_api::wallet_settings_identity_current(&owner, &identity);
        drop(owner);
        if commit_settled_changed {
            if session_open {
                let _ = complete_ended_proof(late_token.take(), &proof);
            } else {
                drop(late_token.take());
            }
            return result;
        }
        if phase == Phase::Ack {
            if reply.code == steps::STEP_OK {
                drop(late_token.take());
                if session_open {
                    let _ = readback_ended_proof(&proof);
                }
            } else if session_open {
                let _ = release_presentation_token(late_token.take(), true);
            } else {
                drop(late_token.take());
            }
            return result;
        }
        if let Some(cancel) = release_presentation_token_opt(late_token.take())
            && let Some(updated) = settle_ended_cancel_result(ticket, cancel, now_ms)
        {
            return updated;
        }
        drop(late_token.take());
        return result;
    };
    if !flow.active() {
        let outcome = flow.outcome;
        let result = result_for(flow, outcome, now_ms);
        let proof = EndedPresentationProof::from_flow(flow);
        let commit_changed = flow.commit_changed;
        let session_open =
            crate::viewing_api::wallet_settings_identity_current(&owner, &proof.identity);
        drop(owner);
        if commit_settled_changed {
            if session_open {
                let proof_outcome = complete_ended_proof(late_token.take(), &proof);
                drop(late_token.take());
                if let Some(updated) = settle_ended_proof_result(ticket, proof_outcome, now_ms) {
                    return updated;
                }
                return result;
            }
            drop(late_token.take());
            if let Some(updated) =
                settle_ended_cancel_result(ticket, CancelOutcome::Changed, now_ms)
            {
                return updated;
            }
            return result;
        }
        if phase == Phase::Ack {
            let proof_outcome = if reply.code == steps::STEP_OK {
                drop(late_token.take());
                if session_open {
                    readback_ended_proof(&proof)
                } else {
                    VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED
                }
            } else {
                if session_open {
                    let _ = release_presentation_token(late_token.take(), true);
                } else {
                    drop(late_token.take());
                }
                VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED
            };
            if let Some(updated) = settle_ended_proof_result(ticket, proof_outcome, now_ms) {
                return updated;
            }
            return result;
        }
        if phase == Phase::Readback {
            drop(late_token.take());
            let proof_outcome = if reply.code == steps::STEP_OK {
                if parse_presentation(&reply.extra, &session, &name, avatar) {
                    VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED
                } else {
                    VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE
                }
            } else if commit_changed {
                VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED
            } else {
                VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE
            };
            if let Some(updated) = settle_ended_proof_result(ticket, proof_outcome, now_ms) {
                return updated;
            }
            return result;
        }
        if let Some(cancel) = release_presentation_token_opt(late_token.take())
            && let Some(updated) = settle_ended_cancel_result(ticket, cancel, now_ms)
        {
            return updated;
        }
        return result;
    }
    flow.step_in_flight = false;
    if flow.generation != generation {
        let result = result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
        drop(owner);
        if let Some(cancel) = release_presentation_token_opt(late_token.take())
            && let Some(updated) = settle_ended_cancel_result(ticket, cancel, now_ms)
        {
            return updated;
        }
        return result;
    }
    if flow.release.reason().is_some()
        && !flow.commit_changed
        && !commit_settled_changed
        && phase != Phase::Commit
    {
        let late_token = (phase == Phase::Prepare
            && matches!(reply.code, steps::STEP_PENDING | steps::STEP_OK)
            && reply.token.len() == 32
            && !reply.token_is_empty()
            && reply.counter.len() == WALLET_COUNTER_BYTES
            && reply.document.len() == WALLET_DOCUMENT_BYTES)
            .then(|| Arc::new(Zeroizing::new(reply.token.to_vec())));
        let token = late_token.or_else(|| flow.release.take_token());
        let reason = flow
            .release
            .reason()
            .unwrap_or(VAULT_PRESENTATION_WRITE_REASON_USER);
        let desired = if reason == VAULT_PRESENTATION_WRITE_REASON_EXPIRED {
            VAULT_PRESENTATION_WRITE_OUTCOME_EXPIRED
        } else {
            VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED
        };
        let commit_sent = flow.commit_sent;
        flow.step_in_flight = true;
        flow.release.start(Some(reason));
        drop(owner);
        return finish_presentation_with_cancel(ticket, token, commit_sent, desired, now_ms);
    }
    match phase {
        Phase::Prepare => {
            let valid_prepare = reply.token.len() == 32
                && !reply.token_is_empty()
                && reply.counter.len() == WALLET_COUNTER_BYTES
                && reply.document.len() == WALLET_DOCUMENT_BYTES;
            if matches!(reply.code, steps::STEP_PENDING | steps::STEP_OK) && valid_prepare {
                flow.release
                    .set_token(Some(Arc::new(Zeroizing::new(reply.token.to_vec()))));
                flow.root = None;
                flow.advance(Phase::Commit, VAULT_PRESENTATION_WRITE_ACTION_STEP);
                result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
            } else if reply.code == steps::STEP_PENDING && reply.token_is_empty() {
                flow.repeat(Phase::Prepare, VAULT_PRESENTATION_WRITE_ACTION_STEP, now_ms);
                result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
            } else if matches!(reply.code, steps::STEP_PENDING | steps::STEP_OK) {
                let token = (reply.token.len() == 32 && !reply.token_is_empty())
                    .then(|| Arc::new(Zeroizing::new(reply.token.to_vec())));
                let result = {
                    flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE);
                    result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE, now_ms)
                };
                drop(owner);
                let _ = release_presentation_token(token, false);
                result
            } else {
                let outcome = match reply.code {
                    steps::STEP_INVALID => VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST,
                    steps::STEP_STALE => {
                        if flow.release.reason().is_some() {
                            VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED
                        } else {
                            VAULT_PRESENTATION_WRITE_OUTCOME_STALE
                        }
                    }
                    steps::STEP_PENDING => {
                        flow.repeat(Phase::Prepare, VAULT_PRESENTATION_WRITE_ACTION_STEP, now_ms);
                        return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
                    }
                    _ => VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
                };
                flow.complete(outcome);
                result_for(flow, outcome, now_ms)
            }
        }
        Phase::Commit => {
            flow.commit_in_flight = false;
            let settlement = reply
                .extra
                .first()
                .copied()
                .filter(|_| reply.extra.len() == 1);
            match settlement {
                Some(1) => {
                    flow.commit_changed = true;
                    flow.advance(Phase::Ack, VAULT_PRESENTATION_WRITE_ACTION_STEP);
                    result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
                }
                Some(0)
                    if matches!(reply.code, steps::STEP_OK | steps::STEP_PENDING)
                        && flow.release.reason().is_none() =>
                {
                    flow.advance(Phase::Ack, VAULT_PRESENTATION_WRITE_ACTION_STEP);
                    result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
                }
                Some(0)
                    if matches!(reply.code, steps::STEP_STORAGE | steps::STEP_PENDING)
                        && flow.release.reason().is_none() =>
                {
                    flow.repeat(Phase::Commit, VAULT_PRESENTATION_WRITE_ACTION_STEP, now_ms);
                    result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
                }
                _ if reply.code == steps::STEP_PENDING
                    && flow.release.reason().is_none()
                    && settlement.is_none() =>
                {
                    flow.repeat(Phase::Commit, VAULT_PRESENTATION_WRITE_ACTION_STEP, now_ms);
                    result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
                }
                _ => {
                    let token = flow.release.take_token();
                    let commit_sent = flow.commit_sent;
                    let expired = flow.expired(now_ms);
                    let cancelled = flow.release.reason().is_some() || expired;
                    let reason = if cancelled {
                        let reason = flow.release.reason().unwrap_or(if expired {
                            VAULT_PRESENTATION_WRITE_REASON_EXPIRED
                        } else {
                            VAULT_PRESENTATION_WRITE_REASON_USER
                        });
                        flow.release.remember_reason(reason)
                    } else {
                        VAULT_PRESENTATION_WRITE_REASON_USER
                    };
                    let desired = if reason == VAULT_PRESENTATION_WRITE_REASON_EXPIRED {
                        VAULT_PRESENTATION_WRITE_OUTCOME_EXPIRED
                    } else {
                        VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED
                    };
                    let reply_code = reply.code;
                    flow.step_in_flight = true;
                    flow.release
                        .start(if cancelled { Some(reason) } else { None });
                    drop(owner);
                    let canceled = release_presentation_token(token, commit_sent);
                    let Ok(mut owner) = healthy_lock() else {
                        return refused(
                            VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
                            VaultNativeStatus::Internal,
                        );
                    };
                    let now_ms = owner.observe_clock(now_ms);
                    let Some(flow) = owner.settings.presentation_write.current_mut(ticket) else {
                        return refused(
                            VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT,
                            VaultNativeStatus::Ok,
                        );
                    };
                    let was_running = flow.release.running();
                    if !flow.active() {
                        flow.step_in_flight = false;
                        if !was_running {
                            let outcome = flow.outcome;
                            return result_for(flow, outcome, now_ms);
                        }
                        let truth = flow
                            .release
                            .finish_truth(ReleaseTruth::from_cancel(canceled, commit_sent));
                        let base = if cancelled {
                            desired
                        } else {
                            presentation_commit_cleanup_base(
                                canceled,
                                commit_sent,
                                reply_code,
                                settlement,
                            )
                        };
                        let outcome = presentation_final_outcome(flow, truth, base);
                        flow.complete(outcome);
                        return result_for(flow, outcome, now_ms);
                    }
                    flow.step_in_flight = false;
                    let truth = if was_running {
                        flow.release
                            .finish_truth(ReleaseTruth::from_cancel(canceled, commit_sent))
                    } else {
                        ReleaseTruth::from_cancel(canceled, commit_sent)
                    };
                    if cancelled {
                        match truth {
                            ReleaseTruth::Clean => {
                                flow.complete(desired);
                                result_for(flow, desired, now_ms)
                            }
                            ReleaseTruth::Changed => {
                                flow.commit_changed = true;
                                flow.advance(Phase::Readback, VAULT_PRESENTATION_WRITE_ACTION_STEP);
                                result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
                            }
                            ReleaseTruth::Uncertain => {
                                flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN);
                                result_for(
                                    flow,
                                    VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
                                    now_ms,
                                )
                            }
                        }
                    } else {
                        match truth {
                            ReleaseTruth::Clean => {
                                let outcome = presentation_commit_cleanup_base(
                                    canceled,
                                    commit_sent,
                                    reply_code,
                                    settlement,
                                );
                                flow.complete(outcome);
                                result_for(flow, outcome, now_ms)
                            }
                            ReleaseTruth::Changed => {
                                flow.commit_changed = true;
                                flow.advance(Phase::Readback, VAULT_PRESENTATION_WRITE_ACTION_STEP);
                                result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
                            }
                            ReleaseTruth::Uncertain => {
                                flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN);
                                result_for(
                                    flow,
                                    VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
                                    now_ms,
                                )
                            }
                        }
                    }
                }
            }
        }
        Phase::Ack => match reply.code {
            steps::STEP_OK => {
                flow.release.clear_token();
                flow.advance(Phase::Readback, VAULT_PRESENTATION_WRITE_ACTION_STEP);
                result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
            }
            steps::STEP_PENDING if !(flow.commit_changed && flow.expired(now_ms)) => {
                flow.repeat(Phase::Ack, VAULT_PRESENTATION_WRITE_ACTION_STEP, now_ms);
                result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms)
            }
            _ => {
                let token = flow.release.take_token();
                let commit_sent = flow.commit_sent;
                if flow.commit_changed {
                    flow.step_in_flight = true;
                    flow.release.start(None);
                    drop(owner);
                    let canceled = release_presentation_token(token, commit_sent);
                    let Ok(mut owner) = healthy_lock() else {
                        return refused(
                            VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
                            VaultNativeStatus::Internal,
                        );
                    };
                    let now_ms = owner.observe_clock(now_ms);
                    let Some(flow) = owner.settings.presentation_write.current_mut(ticket) else {
                        return refused(
                            VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT,
                            VaultNativeStatus::Ok,
                        );
                    };
                    let was_running = flow.release.running();
                    if !flow.active() {
                        flow.step_in_flight = false;
                        if !was_running {
                            let outcome = flow.outcome;
                            return result_for(flow, outcome, now_ms);
                        }
                        let truth = flow
                            .release
                            .finish_truth(ReleaseTruth::from_cancel(canceled, commit_sent));
                        let outcome = presentation_final_outcome(
                            flow,
                            truth,
                            VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED,
                        );
                        flow.complete(outcome);
                        return result_for(flow, outcome, now_ms);
                    }
                    flow.step_in_flight = false;
                    let truth = if was_running {
                        flow.release
                            .finish_truth(ReleaseTruth::from_cancel(canceled, commit_sent))
                    } else {
                        ReleaseTruth::from_cancel(canceled, commit_sent)
                    };
                    if truth == ReleaseTruth::Uncertain {
                        flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN);
                        return result_for(
                            flow,
                            VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
                            now_ms,
                        );
                    }
                    if flow.phase != Phase::Readback {
                        flow.advance(Phase::Readback, VAULT_PRESENTATION_WRITE_ACTION_STEP);
                    } else {
                        // The release ended while the same readback is due; raise
                        // a fresh revision/effect for the cleared flag.
                        flow.bump();
                    }
                    return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
                }
                let outcome = VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE;
                flow.step_in_flight = true;
                flow.release.start(None);
                flow.complete(outcome);
                let result = result_for(flow, outcome, now_ms);
                drop(owner);
                let canceled = release_presentation_token(token, commit_sent);
                let Ok(mut owner) = healthy_lock() else {
                    return refused(
                        VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
                        VaultNativeStatus::Internal,
                    );
                };
                let now_ms = owner.observe_clock(now_ms);
                let Some(flow) = owner.settings.presentation_write.current_mut(ticket) else {
                    return result;
                };
                flow.step_in_flight = false;
                if flow.release.running() {
                    let truth = flow
                        .release
                        .finish_truth(ReleaseTruth::from_cancel(canceled, commit_sent));
                    let outcome = presentation_final_outcome(flow, truth, outcome);
                    flow.complete(outcome);
                    return result_for(flow, outcome, now_ms);
                }
                let outcome = flow.outcome;
                result_for(flow, outcome, now_ms)
            }
        },
        Phase::Readback => {
            if reply.code == steps::STEP_OK {
                if parse_presentation(&reply.extra, &session, &name, avatar) {
                    flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED);
                    result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED, now_ms)
                } else {
                    flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE);
                    result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE, now_ms)
                }
            } else if flow.commit_changed {
                flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED);
                result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED, now_ms)
            } else {
                flow.complete(VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE);
                result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE, now_ms)
            }
        }
        _ => result_for(
            flow,
            VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST,
            now_ms,
        ),
    }
}

/// Runs one worker step: command 12 prepare, command 33 commit, command 4 ACK
/// or command 11 readback, according to the current Rust phase.
#[unsafe(no_mangle)]
pub extern "C" fn vault_presentation_write_step(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        step_inner(ticket, now_ms)
    })
}

fn cancel_inner(ticket: u64, reason: u32, now_ms: u64) -> VaultLifecycleResult {
    enum Start {
        Result(VaultLifecycleResult),
        Release {
            token: Option<Arc<Zeroizing<Vec<u8>>>>,
            commit_sent: bool,
            desired: u32,
        },
    }
    let start = {
        let Ok(mut owner) = healthy_lock() else {
            return refused(
                VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
                VaultNativeStatus::Internal,
            );
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.settings.presentation_write.current_mut(ticket) else {
            return refused(
                VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT,
                VaultNativeStatus::Ok,
            );
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        let stored_reason = flow.release.remember_reason(reason);
        flow.root = None;
        if flow.release.running() || flow.step_in_flight {
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
        }
        if flow.commit_changed {
            return result_for(flow, VAULT_PRESENTATION_WRITE_OUTCOME_NONE, now_ms);
        } else {
            let desired = if stored_reason == VAULT_PRESENTATION_WRITE_REASON_EXPIRED {
                VAULT_PRESENTATION_WRITE_OUTCOME_EXPIRED
            } else {
                VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED
            };
            if let Some(token) = flow.release.take_token() {
                let commit_sent = flow.commit_sent;
                flow.step_in_flight = true;
                flow.release.start(Some(stored_reason));
                Start::Release {
                    token: Some(token),
                    commit_sent,
                    desired,
                }
            } else {
                flow.complete(desired);
                Start::Result(result_for(flow, desired, now_ms))
            }
        }
    };
    match start {
        Start::Result(result) => result,
        Start::Release {
            token,
            commit_sent,
            desired,
        } => finish_presentation_with_cancel(ticket, token, commit_sent, desired, now_ms),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_presentation_write_cancel(
    ticket: u64,
    reason: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err() || !cancel_reason_valid(reason) {
            return invalid_result();
        }
        cancel_inner(ticket, reason, now_ms)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_presentation_write_ack_action(
    ticket: u64,
    revision: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    guarded(now_ms, || {
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            return invalid_result();
        }
        let Ok(mut owner) = healthy_lock() else {
            return refused(
                VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
                VaultNativeStatus::Internal,
            );
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.settings.presentation_write.current_mut(ticket) else {
            return refused(
                VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT,
                VaultNativeStatus::Ok,
            );
        };
        if revision != 0 && flow.revision == revision {
            flow.action = 0;
            flow.unacked = false;
        }
        let reply = if flow.active() {
            VAULT_PRESENTATION_WRITE_OUTCOME_NONE
        } else {
            flow.outcome
        };
        result_for(flow, reply, now_ms.max(flow.now_ms))
    })
}

pub(crate) fn presentation_follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    if owner.settings.presentation_write.follow(now_ms) {
        result.dirty_owners |= crate::viewing_api::lifecycle::VAULT_DIRTY_PRESENTATION;
    }
    if let Some(wake) = owner.settings.presentation_write.wake(now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}

/// Issues a new app-appearance request ticket with the 1500 ms budget.
#[unsafe(no_mangle)]
pub extern "C" fn vault_appearance_begin(now_ms: u64) -> VaultAppearanceTicket {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            return VaultAppearanceTicket {
                status: VaultNativeStatus::InvalidInput,
                ticket: 0,
                deadline_ms: 0,
            };
        }
        healthy_lock().map_or(
            VaultAppearanceTicket {
                status: VaultNativeStatus::Internal,
                ticket: 0,
                deadline_ms: 0,
            },
            |mut owner| {
                let now_ms = owner.observe_clock(now_ms);
                owner.settings.appearance_tickets.begin(now_ms)
            },
        )
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultAppearanceTicket {
            status: VaultNativeStatus::Internal,
            ticket: 0,
            deadline_ms: 0,
        }
    })
}

/// Accepts an observed palette only from the current ticket inside its budget.
#[unsafe(no_mangle)]
pub extern "C" fn vault_appearance_finish(
    ticket: u64,
    work_status: u32,
    theme: u32,
    now_ms: u64,
) -> VaultAppearanceResult {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if ticket == 0
            || crate::round_api::validate_now_ms(now_ms).is_err()
            || !matches!(
                work_status,
                VAULT_APPEARANCE_WORK_OK
                    | VAULT_APPEARANCE_WORK_FAILED
                    | VAULT_APPEARANCE_WORK_UNAVAILABLE
            )
        {
            return VaultAppearanceResult {
                status: VaultNativeStatus::InvalidInput,
                outcome: VAULT_APPEARANCE_OUTCOME_STALE,
                theme: 0,
                apply: 0,
            };
        }
        healthy_lock().map_or(
            VaultAppearanceResult {
                status: VaultNativeStatus::Internal,
                outcome: VAULT_APPEARANCE_OUTCOME_STALE,
                theme: 0,
                apply: 0,
            },
            |mut owner| {
                let now_ms = owner.observe_clock(now_ms);
                owner
                    .settings
                    .appearance_tickets
                    .finish(ticket, now_ms, work_status, theme)
            },
        )
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultAppearanceResult {
            status: VaultNativeStatus::Internal,
            outcome: VAULT_APPEARANCE_OUTCOME_STALE,
            theme: 0,
            apply: 0,
        }
    })
}

/// Maps S6a's explicit credential outcome into the shared retirement answer.
/// Durable deletion wins over cancellation; a current cancellation is not
/// absent; unknown or uncertain storage never becomes removed.
#[unsafe(no_mangle)]
pub extern "C" fn vault_retirement_result(
    outcome: u32,
    target_current: u32,
) -> VaultRetirementResult {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        use crate::viewing_api::operation::*;
        let mapped = match outcome {
            VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
            | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED => {
                VAULT_RETIREMENT_OUTCOME_REMOVED
            }
            VAULT_CREDENTIAL_OUTCOME_CANCELLED | VAULT_CREDENTIAL_OUTCOME_EXPIRED => {
                if target_current != 0 {
                    if outcome == VAULT_CREDENTIAL_OUTCOME_EXPIRED {
                        VAULT_RETIREMENT_OUTCOME_EXPIRED
                    } else {
                        VAULT_RETIREMENT_OUTCOME_CANCELLED
                    }
                } else {
                    VAULT_RETIREMENT_OUTCOME_ABSENT
                }
            }
            VAULT_CREDENTIAL_OUTCOME_ABSENT => VAULT_RETIREMENT_OUTCOME_ABSENT,
            VAULT_CREDENTIAL_OUTCOME_BUSY => VAULT_RETIREMENT_OUTCOME_BUSY,
            VAULT_CREDENTIAL_OUTCOME_INACTIVE => VAULT_RETIREMENT_OUTCOME_INACTIVE,
            VAULT_CREDENTIAL_OUTCOME_STORAGE => VAULT_RETIREMENT_OUTCOME_STORAGE,
            VAULT_CREDENTIAL_OUTCOME_STALE | VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION => {
                VAULT_RETIREMENT_OUTCOME_STALE
            }
            VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST => VAULT_RETIREMENT_OUTCOME_INVALID_REQUEST,
            VAULT_CREDENTIAL_OUTCOME_DENIED => VAULT_RETIREMENT_OUTCOME_DENIED,
            VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN => {
                VAULT_RETIREMENT_OUTCOME_CLEANUP_UNCERTAIN
            }
            VAULT_CREDENTIAL_OUTCOME_CONSUMED => VAULT_RETIREMENT_OUTCOME_CONSUMED,
            VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE | VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED => {
                VAULT_RETIREMENT_OUTCOME_UNAVAILABLE
            }
            _ => VAULT_RETIREMENT_OUTCOME_STORAGE,
        };
        VaultRetirementResult {
            status: VaultNativeStatus::Ok,
            outcome: mapped,
            reserved: 0,
        }
    }))
    .unwrap_or_else(|_| {
        lock_after_panic();
        VaultRetirementResult {
            status: VaultNativeStatus::Internal,
            outcome: VAULT_RETIREMENT_OUTCOME_STORAGE,
            reserved: 0,
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn appearance_ticket_rejects_old_and_expired_results() {
        let mut tickets = AppearanceTickets::default();
        let first = tickets.begin(100);
        assert_eq!(first.status, VaultNativeStatus::Ok);
        let second = tickets.begin(101);
        assert!(second.ticket > first.ticket);
        let old = tickets.finish(
            first.ticket,
            102,
            VAULT_APPEARANCE_WORK_OK,
            VAULT_APPEARANCE_THEME_DARK,
        );
        assert_eq!(old.outcome, VAULT_APPEARANCE_OUTCOME_STALE);
        assert_eq!(old.apply, 0);
        let late = tickets.finish(
            second.ticket,
            second.deadline_ms,
            VAULT_APPEARANCE_WORK_OK,
            VAULT_APPEARANCE_THEME_DARK,
        );
        assert_eq!(late.outcome, VAULT_APPEARANCE_OUTCOME_STALE);
        assert_eq!(late.apply, 0);
    }
}

#[cfg(test)]
mod exhaustive_tests;
