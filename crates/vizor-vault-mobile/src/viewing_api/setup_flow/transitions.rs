use super::*;

pub(super) fn fail(flow: &mut SetupFlow, phase: Phase, outcome: u32, refusal: u32) {
    flow.settle(phase, outcome, refusal, VAULT_SETUP_ACTION_RETIRE);
}

/// Ends the flow at once on user cancel, Lock, background or destroy. An
/// accepted durable save is allowed to answer later; every other step ends
/// synchronously in Rust and asks native to retire its owners.
pub(super) fn revoke(
    flow: &mut SetupFlow,
    words: &mut WordBorrows,
    reason: RevokeReason,
    now_ms: u64,
) {
    flow.now_ms = now_ms;
    flow.input.clear();
    if flow.phase == Phase::Saving
        && let Some(save) = flow.save.as_mut()
    {
        save.cancel_reason.get_or_insert(reason);
        let in_write = match save.step {
            VAULT_SETUP_WORK_SAVE_COMMIT => save.commit_started,
            VAULT_SETUP_WORK_SAVE_ACK => true,
            _ => false,
        };
        if in_write {
            // Keep the in-flight action revision and any pending retry: its
            // worker result can still settle durably and must be accepted.
            return;
        }
    }
    flow.terminal_reason = Some(reason);
    flow.quiz_end = stronger_cause(flow.quiz_end, reason.cause());
    if flow.quiz_protected || flow.quiz_end != SETUP_CAUSE_NONE {
        flow.quiz_cleanup_clean = flow.quiz_cleanup_clean && reason == RevokeReason::User;
    }
    let outcome = if reason == RevokeReason::User && flow.phase == Phase::Exhausted {
        VAULT_SETUP_OUTCOME_BACKUP_EXHAUSTED
    } else {
        reason.outcome()
    };
    let phase = if outcome == VAULT_SETUP_OUTCOME_BACKUP_EXHAUSTED {
        Phase::CancelledAfterBackupExhaustion
    } else if reason == RevokeReason::User {
        Phase::Cancelled
    } else {
        Phase::Failed
    };
    let refusal = reason.refusal();
    if words.view_for(flow.ticket).is_some() {
        // Closing a displayed borrow is the first effect even when main is
        // blocked: wipe the native packet, report the actual result, then
        // retire the rest of the terminal owners.
        words.begin_erase(flow.ticket, reason.cause());
        flow.settle(phase, outcome, refusal, VAULT_SETUP_ACTION_SECRET_ERASE);
        flow.awaiting_erase = true;
        flow.after_erase = AfterErase::Terminal {
            phase,
            outcome,
            refusal,
        };
    } else {
        flow.settle(phase, outcome, refusal, VAULT_SETUP_ACTION_RETIRE);
    }
    flow.cleanup = 0;
}

pub(super) fn terminal_after_deadline(flow: &mut SetupFlow, reason: RevokeReason) {
    flow.terminal_reason = Some(reason);
    flow.quiz_end = stronger_cause(flow.quiz_end, reason.cause());
    flow.settle(
        Phase::Failed,
        reason.outcome(),
        reason.refusal(),
        VAULT_SETUP_ACTION_RETIRE,
    );
    flow.cleanup = 0;
}

pub(super) fn maybe_issue_erase(owner: &mut ViewingOwner, cause: u32, after: AfterErase) -> bool {
    let Some(ticket) = owner.flows.setup.flow.as_ref().map(|flow| flow.ticket) else {
        return false;
    };
    let Some(view) = owner.flows.words.view_for(ticket) else {
        return false;
    };
    if !owner.flows.words.begin_erase(ticket, cause) {
        return false;
    }
    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
    flow.action = VAULT_SETUP_ACTION_SECRET_ERASE;
    flow.awaiting_erase = true;
    flow.after_erase = after;
    flow.pending_work = VAULT_SETUP_WORK_NONE;
    flow.borrow_revision = view.revision;
    flow.bump();
    true
}

/// Reconciles a finished credential child into the parent. The child outcome
/// and grant are read and moved under one Viewing lock; any refused grant is
/// released by the wallet layer after that lock is dropped.
/// Rust decides renew or Lock for a claimed addition after terminal cleanup
/// work has finished, then records the explicit result in the snapshot. Wallet
/// work runs on the shared cleanup worker with no Viewing lock held so a
/// lifecycle event never waits on the wallet gate.
pub(in crate::viewing_api) struct DeferredWork(u64, ([u8; 8], bool, bool));
pub(in crate::viewing_api) fn take_deferred(owner: &mut ViewingOwner) -> Option<DeferredWork> {
    let flow = owner.flows.setup.flow.as_mut()?;
    if !flow.active()
        && flow.terminal_plan.is_empty()
        && (flow.action == VAULT_SETUP_ACTION_RETIRE || flow.action == 0)
        && let Some(next) = flow.addition_pending.take()
    {
        let ticket = flow.ticket;
        owner.flows.setup.addition.start(None);
        owner.flows.setup.addition_ticket = Some(ticket);
        Some(DeferredWork(ticket, next))
    } else {
        None
    }
}

#[cfg(test)]
pub(super) fn finalize_deferred(now_ms: u64) {
    let pending = healthy_lock()
        .ok()
        .and_then(|mut owner| take_deferred(&mut owner));
    if let Some(work) = pending {
        run_deferred(work, now_ms);
    }
}

pub(in crate::viewing_api) fn run_deferred(work: DeferredWork, now_ms: u64) {
    let DeferredWork(ticket, (attempt, allow_renew, lock_reason)) = work;
    let started = crate::wallet_api::spawn_cleanup_worker(
        "vault-setup-addition",
        move || {
            let decision =
                crate::wallet_api::setup_finish_addition(attempt, allow_renew, lock_reason);
            apply_addition_result(ticket, now_ms, decision);
        },
        move || {
            apply_addition_result(
                ticket,
                now_ms,
                crate::wallet_api::WalletSetupAddition::Locked,
            );
        },
    );
    if started.is_err() {
        apply_addition_result(
            ticket,
            now_ms,
            crate::wallet_api::WalletSetupAddition::Locked,
        );
    }
}

pub(super) fn apply_addition_result(
    ticket: u64,
    now_ms: u64,
    decision: crate::wallet_api::WalletSetupAddition,
) {
    let (flag, truth) = match decision {
        crate::wallet_api::WalletSetupAddition::Renewed => {
            (VAULT_SETUP_FLAG_ADDITION_RENEWED, ReleaseTruth::Clean)
        }
        crate::wallet_api::WalletSetupAddition::Locked => {
            (VAULT_SETUP_FLAG_ADDITION_LOCKED, ReleaseTruth::Uncertain)
        }
    };
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    let now_ms = owner.observe_clock(now_ms);
    owner.flows.setup.addition.finish_truth(truth);
    if owner.flows.setup.addition_ticket == Some(ticket) {
        owner.flows.setup.addition_ticket = None;
    }
    if let Some(flow) = owner
        .flows
        .setup
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket)
    {
        flow.addition_result = flag;
        flow.now_ms = now_ms;
        // Always raise a fresh revision and effect, also after native has
        // already retired the action; otherwise the flag change is silent.
        flow.bump();
    }
}

/// Replaces pending terminal cleanup with owned tokens that must be released
/// after the Viewing lock drops. No wallet command runs under the lock.
pub(super) fn take_abandoned_tokens(flow: &mut SetupFlow) -> Vec<Zeroizing<Vec<u8>>> {
    flow.save_claim = None;
    let mut tokens = Vec::new();
    if let Some(token) = flow.terminal_grant.take()
        && token.len() == 32
        && token.iter().any(|byte| *byte != 0)
    {
        tokens.push(token);
    }
    if let Some(token) = flow.terminal_staged.take()
        && token.len() == 32
        && token.iter().any(|byte| *byte != 0)
    {
        tokens.push(token);
    }
    if let Some(mut identity) = flow.terminal_identity.take() {
        identity.zeroize();
    }
    flow.authorization.zeroize();
    if let Some(mut save) = flow.save.take() {
        save.clear_secrets();
    }
    flow.terminal_plan.clear();
    flow.terminal_deadline = None;
    flow.terminal_retry_at_ms = 0;
    flow.action = 0;
    flow.unacked = false;
    flow.pending_work = VAULT_SETUP_WORK_NONE;
    flow.awaiting_erase = false;
    flow.after_erase = AfterErase::None;
    flow.work_issued = None;
    flow.retired = true;
    crate::vault_api::setup_draft_reset();
    tokens
}

/// Every Lock that runs through `lock_once` (wallet command 6, internal
/// selection invalidation and the panic path) ends the active setup flow.
pub(in crate::viewing_api) fn lock_owner(owner: &mut ViewingOwner) {
    let now = owner
        .flows
        .setup
        .flow
        .as_ref()
        .map_or(0, |flow| flow.now_ms);
    let ViewingOwner {
        flows: crate::viewing_api::FlowOwners { setup, words, .. },
        ..
    } = owner;
    if let Some(flow) = setup.flow.as_mut()
        && flow.active()
    {
        revoke(flow, words, RevokeReason::Lock, now);
    }
}

/// Hook from `vault_work_end`: ending the setup work ticket ends its flow at
/// once, returns any wallet grants/staged handles for release after the lock
/// drops, and never touches a newer flow.
pub(in crate::viewing_api) fn work_ended(
    owner: &mut ViewingOwner,
    ticket: u64,
) -> Vec<Zeroizing<Vec<u8>>> {
    let now = {
        let ViewingOwner {
            flows: crate::viewing_api::FlowOwners { setup, .. },
            ..
        } = &*owner;
        let Some(flow) = setup.flow.as_ref() else {
            return Vec::new();
        };
        if flow.ticket != ticket {
            return Vec::new();
        }
        flow.now_ms
    };
    let ViewingOwner {
        flows: crate::viewing_api::FlowOwners { setup, words, .. },
        ..
    } = owner;
    let Some(flow) = setup.flow.as_mut() else {
        return Vec::new();
    };
    if flow.active() {
        revoke(flow, words, RevokeReason::Destroy, now);
    }
    // An in-flight write keeps its late result path; everything else is final.
    if !flow.active() {
        take_abandoned_tokens(flow)
    } else {
        Vec::new()
    }
}

/// Releases tokens left by an ended setup ticket on the shared cleanup
/// worker. Called with no Viewing lock held from the main-thread
/// `vault_work_end`; a failed start or worker panic marks cleanup uncertain.
pub(in crate::viewing_api) fn release_abandoned(ticket: u64, tokens: Vec<Zeroizing<Vec<u8>>>) {
    crate::viewing_api::operation::release_tokens_off_main(
        "vault-setup-release",
        tokens,
        move || report_abandoned_cleanup_uncertain(ticket),
    );
}

pub(super) fn report_abandoned_cleanup_uncertain(ticket: u64) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    if let Some(flow) = owner
        .flows
        .setup
        .flow
        .as_mut()
        .filter(|flow| flow.ticket == ticket)
    {
        flow.cleanup = 2;
        if flow.outcome != VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN {
            flow.outcome = VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN;
        }
    }
    owner.lifecycle.session_control.report_cleanup_fault();
}

pub(super) fn poll_child(now_ms: u64) {
    let Ok(mut owner) = healthy_lock() else {
        return;
    };
    let now_ms = owner.observe_clock(now_ms);
    poll_child_locked(&mut owner, now_ms);
    drop(owner);
    crate::viewing_api::operation::release_pending_grants();
}
pub(super) fn poll_child_locked(owner: &mut ViewingOwner, now_ms: u64) {
    let pending = owner.flows.setup.flow.as_ref().and_then(|flow| {
        if flow.phase != Phase::Credential {
            return None;
        }
        let child = flow.child_ticket?;
        Some((flow.ticket, child, flow.now_ms.max(now_ms)))
    });
    let Some((parent, child, now)) = pending else {
        return;
    };
    let taken = crate::viewing_api::operation::take_setup_child(owner, parent, child, now);
    let (outcome, authorization) = match taken {
        crate::viewing_api::operation::SetupChildTaken::Active => return,
        crate::viewing_api::operation::SetupChildTaken::Foreign => {
            let snapshot = owner.flows.operation.snapshot(child);
            if snapshot.ticket != child || snapshot.outcome == VAULT_CREDENTIAL_OUTCOME_NONE {
                // Native may not have entered the child yet; wait for its report.
                return;
            }
            // The child exists but is not this setup parent's live SETUP child.
            (seam::CHILD_STALE, None)
        }
        crate::viewing_api::operation::SetupChildTaken::Completed { grant } => {
            (seam::CHILD_COMPLETED, Some(grant))
        }
        crate::viewing_api::operation::SetupChildTaken::CompletedWithoutGrant { expired } => (
            if expired {
                seam::CHILD_EXPIRED
            } else {
                seam::CHILD_CANCELLED
            },
            None,
        ),
        crate::viewing_api::operation::SetupChildTaken::Terminal { outcome } => {
            (seam::map_outcome(outcome), None)
        }
    };
    let _ = seam::finished(owner, parent, child, outcome, authorization, now);
}

/// Reports that native retired the setup owners. `facts` carries the known
/// facts, including `VAULT_FACT_CLEANUP_FAULT` when the retire did not confirm.
pub(super) fn setup_effects_done_inner(
    ticket: u64,
    facts: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() || facts & !KNOWN_FACTS != 0 {
        return invalid_input_result();
    }
    let fault = facts & VAULT_FACT_CLEANUP_FAULT != 0;
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_SETUP_OUTCOME_STORAGE);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.flows.setup.flow.as_mut() else {
        return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
    };
    if flow.ticket != ticket {
        return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
    }
    if flow.active() {
        return refused_result(VAULT_SETUP_OUTCOME_INVALID_REQUEST);
    }
    flow.now_ms = now_ms;
    flow.retired = true;
    flow.cleanup = if fault { 2 } else { 1 };
    crate::vault_api::setup_draft_reset();
    if fault {
        flow.quiz_cleanup_clean = false;
        if !matches!(
            flow.outcome,
            VAULT_SETUP_OUTCOME_SCREEN_CAPTURE | VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE
        ) {
            flow.refusal = VAULT_SETUP_REFUSAL_STORAGE;
        }
        if flow.outcome != VAULT_SETUP_OUTCOME_COMPLETED
            && flow.outcome != VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN
            && flow.outcome != VAULT_SETUP_OUTCOME_SCREEN_CAPTURE
            && flow.outcome != VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE
        {
            flow.outcome = VAULT_SETUP_OUTCOME_STORAGE;
            flow.phase = Phase::Failed;
        }
    }
    if flow.action == VAULT_SETUP_ACTION_RETIRE {
        flow.action = 0;
        flow.unacked = false;
    }
    let reply = flow.outcome;
    result_for(flow, reply, now_ms)
}

pub(in crate::viewing_api) fn event_locked(
    owner: Option<&mut ViewingOwner>,
    event: u32,
    now_ms: u64,
    facts: u32,
    ticket: u64,
) -> VaultLifecycleResult {
    match event {
        LIFECYCLE_SETUP_FLOW_END => {
            if facts & !KNOWN_FACTS != 0 {
                return invalid_input_result();
            }
            let Some(owner) = owner else {
                return refused_result(VAULT_SETUP_OUTCOME_STORAGE);
            };
            let ViewingOwner {
                flows: crate::viewing_api::FlowOwners { setup, words, .. },
                ..
            } = owner;
            let Some(flow) = setup.flow.as_mut() else {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            };
            if flow.ticket != ticket {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            }
            flow.now_ms = now_ms;
            if flow.active() {
                revoke(flow, words, RevokeReason::Destroy, now_ms);
            }
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
        LIFECYCLE_SETUP_SUSPEND => {
            if facts & !KNOWN_FACTS != 0 {
                return invalid_input_result();
            }
            let Some(owner) = owner else {
                return refused_result(VAULT_SETUP_OUTCOME_STORAGE);
            };
            let borrow_open = owner.flows.words.view_for(ticket).is_some();
            let Some(flow) = owner.flows.setup.flow.as_mut() else {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            };
            if flow.ticket != ticket {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            }
            flow.now_ms = now_ms;
            if !flow.active() {
                let reply = flow.outcome;
                return result_for(flow, reply, now_ms);
            }
            let phase = flow.phase;
            let awaiting = flow.awaiting_erase;
            let was_covered = flow.covered;
            flow.covered = true;
            match phase {
                // A save worker owns its revision until settlement.
                Phase::Saving => {}
                Phase::RestoreInput => {
                    if flow.suspended_revision.is_none() {
                        flow.suspended_revision = Some(flow.revision);
                        flow.suspended_phase = Some(phase);
                    }
                    // A transient cover denies submission without replacing the input capability or its revision.
                }
                Phase::WordsReady | Phase::QuizReady => {
                    if flow.suspended_revision.is_none() {
                        flow.suspended_revision = Some(flow.revision);
                        flow.suspended_phase = Some(phase);
                    }
                    if borrow_open && !awaiting {
                        let _ = maybe_issue_erase(owner, SETUP_CAUSE_NONE, AfterErase::Suspended);
                    } else if !was_covered {
                        flow.bump();
                    }
                }
                Phase::Confirmed | Phase::Exhausted => {
                    if flow.suspended_revision.is_none() {
                        flow.suspended_revision = Some(flow.revision);
                        flow.suspended_phase = Some(phase);
                    }
                    flow.bump();
                }
                _ => {
                    if !was_covered {
                        flow.bump();
                    }
                }
            }
            let flow = owner.flows.setup.flow.as_mut().expect("checked above");
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
        LIFECYCLE_SETUP_RESUME => {
            if facts & !KNOWN_FACTS != 0 || facts & VAULT_FACT_FOREGROUND == 0 {
                return invalid_input_result();
            }
            let Some(owner) = owner else {
                return refused_result(VAULT_SETUP_OUTCOME_STORAGE);
            };
            let Some(flow) = owner.flows.setup.flow.as_mut() else {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            };
            if flow.ticket != ticket {
                return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
            }
            flow.now_ms = now_ms;
            if flow.active() {
                let was_covered = flow.covered;
                flow.covered = false;
                if flow.suspended_phase == Some(Phase::RestoreInput) {
                    flow.suspended_revision = None;
                    flow.suspended_phase = None;
                } else if was_covered && flow.phase != Phase::Saving {
                    // Keep the suspended display revision range until the
                    // revisioned RESUME_DISPLAY refresh, but announce that the
                    // cover is lowered so actions can run again.
                    flow.bump();
                }
            }
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
        _ => invalid_input_result(),
    }
}

/// Revokes the open setup flow when the screen is replaced or destroyed.
/// Returns whether a setup effect bit is owed.
pub(in crate::viewing_api) fn detached_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
) -> bool {
    let ViewingOwner {
        flows: crate::viewing_api::FlowOwners { setup, words, .. },
        ..
    } = owner;
    let Some(flow) = setup.flow.as_mut() else {
        return false;
    };
    if flow.active() {
        revoke(flow, words, RevokeReason::Destroy, now_ms);
    }
    flow.pending_effect()
}

pub(in crate::viewing_api) fn observe(
    owner: &mut ViewingOwner,
    event: AutoLockEvent,
    now_ms: u64,
    lock: bool,
) {
    let ViewingOwner {
        flows: crate::viewing_api::FlowOwners { setup, words, .. },
        ..
    } = owner;
    setup.observe(words, event, now_ms, lock);
}

pub(in crate::viewing_api) fn follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    poll_child_locked(owner, 0);

    let ViewingOwner {
        lifecycle: crate::viewing_api::SessionLifecycle {
            session_control, ..
        },
        flows: crate::viewing_api::FlowOwners { setup, .. },
        ..
    } = owner;
    let pending = setup.follow(now_ms);
    if pending {
        result.dirty_owners |= crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP;
    }
    if setup.fault_owed {
        setup.fault_owed = false;
        session_control.report_work_fault(1 << VAULT_WORK_SETUP);
    }
    if let Some(wake) = owner.flows.setup.wake(now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}

// ---------------------------------------------------------------------------
// C ABI.
// ---------------------------------------------------------------------------

/// Starts one setup parent on a live, native-registered `VAULT_WORK_SETUP`
/// ticket. `facts` carries the admission facts plus foreground.
pub(super) fn setup_begin_refusal(owner: &ViewingOwner, ticket: u64, facts: u32) -> Option<u32> {
    if facts & VAULT_FACT_CLEANUP_FAULT != 0 || owner.lifecycle.session_control.cleanup_faulted() {
        return Some(VAULT_SETUP_OUTCOME_STORAGE);
    }
    if !owner.lifecycle.auto_lock.admitted() {
        return Some(VAULT_SETUP_OUTCOME_INACTIVE);
    }
    if owner.lifecycle.session_control.admission_blocked()
        || owner.selection.wallet_transition
        || owner.scans.camera_permission.busy()
        || owner.selection.wallet.is_some()
        || owner.selection.base_ready.is_some()
        || owner.selection.pending_hidden.is_some()
        || owner.selection.closing_hidden.is_some()
        || crate::viewing_api::network::mutation_pending(owner)
        || owner.flows.setup.addition.running()
        || owner.flows.protected.slot_busy()
        || owner
            .flows
            .setup
            .flow
            .as_ref()
            .is_some_and(|flow| flow.addition_pending.is_some())
        || owner.lifecycle.private_work.kinds() != 1 << VAULT_WORK_SETUP
        || owner.lifecycle.private_work.kinds_of(&[ticket]) != 1 << VAULT_WORK_SETUP
        || owner.flows.setup.flow.as_ref().is_some_and(|flow| {
            flow.active()
                || (flow.action != 0 && owner.lifecycle.private_work.kinds_of(&[flow.ticket]) != 0)
        })
    {
        return Some(VAULT_SETUP_OUTCOME_BUSY);
    }
    None
}

pub(super) fn setup_begin_inner(
    ticket: u64,
    mode: u32,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    if ticket == 0
        || !matches!(mode, VAULT_SETUP_MODE_CREATE | VAULT_SETUP_MODE_RESTORE)
        || facts & !KNOWN_FACTS != 0
        || facts & VAULT_FACT_FOREGROUND == 0
        || crate::round_api::validate_now_ms(now_ms).is_err()
    {
        return invalid_input_result();
    }
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    // Check all admission rules before touching the wallet entry.
    {
        let Ok(mut owner) = healthy_lock() else {
            let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        owner.observe_clock(now_ms);
        if let Some(reply) = setup_begin_refusal(&owner, ticket, facts) {
            return refused_result(reply);
        }
    }
    let entry = match crate::wallet_api::setup_entry_prepare(ticket) {
        Ok(crate::wallet_api::WalletSetupEntry::EmptyStore) => EntryKind::EmptyStore,
        Ok(crate::wallet_api::WalletSetupEntry::Addition(attempt)) => EntryKind::Addition(attempt),
        Err(error) => {
            let reply = match error {
                vizor_vault_store::multi_wallet::MultiWalletError::AttemptInProgress => {
                    VAULT_SETUP_OUTCOME_BUSY
                }
                vizor_vault_store::multi_wallet::MultiWalletError::StaleSelection
                | vizor_vault_store::multi_wallet::MultiWalletError::InvalidAttempt => {
                    VAULT_SETUP_OUTCOME_STALE
                }
                _ => VAULT_SETUP_OUTCOME_STORAGE,
            };
            return refused_result(reply);
        }
    };
    let Ok(mut owner) = healthy_lock() else {
        if let EntryKind::Addition(attempt) = entry {
            let _ = crate::wallet_api::setup_finish_addition(attempt, false, false);
        }
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let now_ms = owner.observe_clock(now_ms);
    if let Some(reply) = setup_begin_refusal(&owner, ticket, facts) {
        let addition = match entry {
            EntryKind::Addition(attempt) => Some(attempt),
            EntryKind::EmptyStore => None,
        };
        drop(owner);
        if let Some(attempt) = addition {
            let _ = crate::wallet_api::setup_finish_addition(attempt, false, false);
        }
        return refused_result(reply);
    }
    let mut abandoned = Vec::new();
    let mut abandoned_ticket = 0u64;
    {
        let ViewingOwner {
            lifecycle: crate::viewing_api::SessionLifecycle { private_work, .. },
            flows: crate::viewing_api::FlowOwners { setup, words, .. },
            ..
        } = &mut *owner;
        if let Some(old) = setup.flow.as_mut()
            && !old.active()
            && old.ticket != ticket
            && private_work.kinds_of(&[old.ticket]) == 0
        {
            let old_ticket = old.ticket;
            let _ = words.release_owner_gone(old_ticket);
            abandoned = take_abandoned_tokens(old);
            abandoned_ticket = old_ticket;
        }
    }
    owner.flows.setup.generation = owner.flows.setup.generation.wrapping_add(1).max(1);
    let generation = owner.flows.setup.generation;
    let flow = SetupFlow::new(ticket, mode, now_ms, generation, entry);
    let result = result_for(&flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
    owner.flows.setup.flow = Some(flow);
    drop(owner);
    release_abandoned(abandoned_ticket, abandoned);
    result
}

/// One public setup action. `revision` must match the snapshot revision, or
/// the suspended revision range for `RESUME_DISPLAY`.
pub(super) fn setup_action_inner(
    ticket: u64,
    action: u32,
    revision: u32,
    value: u64,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let encoded = facts & !KNOWN_FACTS;
    if action == VAULT_SETUP_COMMAND_CHOOSE_METHOD {
        if encoded & !(0x7 << 17) != 0 {
            return invalid_input_result();
        }
    } else if encoded != 0 {
        return invalid_input_result();
    }
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    poll_child(now_ms);
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let now_ms = owner.observe_clock(now_ms);
    let (active, current_revision, outcome) = {
        let Some(flow) = owner
            .flows
            .setup
            .flow
            .as_mut()
            .filter(|flow| flow.ticket == ticket)
        else {
            return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
        };
        flow.now_ms = now_ms;
        (flow.active(), flow.revision, flow.outcome)
    };
    if !active {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, outcome, now_ms);
    }
    if facts & VAULT_FACT_FOREGROUND == 0 {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INACTIVE, now_ms);
    }
    {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        if flow.covered
            || (flow.suspended_revision.is_some() && action != VAULT_SETUP_COMMAND_RESUME_DISPLAY)
        {
            return result_for(flow, VAULT_SETUP_OUTCOME_INACTIVE, now_ms);
        }
    }
    if action == VAULT_SETUP_COMMAND_RESUME_DISPLAY {
        return resume_display(&mut owner, ticket, revision, now_ms);
    }
    if current_revision != revision {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return with_reply(result_for(flow, outcome, now_ms), VAULT_SETUP_OUTCOME_STALE);
    }
    match action {
        VAULT_SETUP_COMMAND_CHOOSE_METHOD => {
            choose_method(&mut owner, ticket, value, encoded, now_ms)
        }
        VAULT_SETUP_COMMAND_REVEAL_WORDS => reveal_words(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_SHOW_WORDS_AGAIN => show_words_again(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_BEGIN_QUIZ => begin_quiz(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_ADVANCE_WORDS => advance_words(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_CHOOSE_QUIZ => choose_quiz(&mut owner, ticket, value, now_ms),
        VAULT_SETUP_COMMAND_ADVANCE_QUIZ => advance_quiz(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_SAVE => save_action(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_BACK => back_action(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_CANCEL => cancel_action(&mut owner, ticket, now_ms),
        VAULT_SETUP_COMMAND_INPUT_CANCEL => input_cancel(&mut owner, ticket, now_ms),
        _ => invalid_input_result(),
    }
}

pub(super) fn choose_method(
    owner: &mut ViewingOwner,
    ticket: u64,
    child: u64,
    encoded: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _ = ticket;
    if encoded & !(0x7 << 17) != 0 {
        return invalid_input_result();
    }
    let params = (encoded >> 17) & 0x7;
    let method = match (params & 0x3) + 1 {
        1 => VAULT_SETUP_METHOD_PIN,
        2 => VAULT_SETUP_METHOD_PASSWORD,
        _ => return invalid_input_result(),
    };
    let biometrics = params & 0x4 != 0;
    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
    if flow.phase != Phase::Choice && !flow.credential_rewound {
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    if flow.credential_rewound {
        if flow.phase != Phase::Credential
            || flow.credential_choice != Some((method, biometrics))
            || flow.credential_accepted
        {
            return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
        }
        flow.credential_rewound = false;
        flow.phase = Phase::Credential;
        if !seam::start(flow, child, method, biometrics) {
            return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
        }
        flow.advance(Phase::Credential, VAULT_SETUP_ACTION_PROMPT);
        return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
    }
    if child == 0 {
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    flow.credential_choice = Some((method, biometrics));
    flow.chosen_method = method;
    flow.chosen_biometrics = biometrics;
    flow.credential_accepted = false;
    flow.credential_rewound = false;
    flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
    flow.phase = Phase::Credential;
    if !seam::start(flow, child, method, biometrics) {
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    flow.advance(Phase::Credential, VAULT_SETUP_ACTION_PROMPT);
    result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
}

pub(super) fn save_action(
    owner: &mut ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _ = ticket;
    let valid = {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && flow.phase == Phase::Confirmed
            && flow.credential_accepted
    };
    if !valid {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
    let deadline = now_ms.saturating_add(SAVE_TIMEOUT_MS);
    let authorization = std::mem::take(&mut flow.authorization);
    flow.phase = Phase::Saving;
    flow.revision = flow.revision.saturating_add(1).max(1);
    flow.unacked = true;
    flow.saving_revision = flow.revision;
    flow.action = VAULT_SETUP_ACTION_WORK;
    flow.work_issued = None;
    flow.pending_work = VAULT_SETUP_WORK_SAVE_PREPARE;
    flow.save = Some(SaveState::new(deadline, authorization));
    result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
}

pub(super) fn back_action(
    owner: &mut ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _ = ticket;
    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
    if !seam::rewind(flow) {
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    flow.advance(Phase::Credential, VAULT_SETUP_ACTION_PROMPT);
    result_for(flow, VAULT_SETUP_OUTCOME_REWOUND, now_ms)
}

pub(super) fn cancel_action(
    owner: &mut ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _ = ticket;
    let keep_saving = {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        if !flow.active() {
            let reply = flow.outcome;
            return result_for(flow, reply, now_ms);
        }
        let mut keep = false;
        if flow.phase == Phase::Saving
            && let Some(save) = flow.save.as_mut()
        {
            save.cancel_reason.get_or_insert(RevokeReason::User);
            keep = match save.step {
                VAULT_SETUP_WORK_SAVE_COMMIT => save.commit_started,
                VAULT_SETUP_WORK_SAVE_ACK => true,
                _ => false,
            };
        }
        keep
    };
    if keep_saving {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
    }
    let ViewingOwner {
        flows: crate::viewing_api::FlowOwners { setup, words, .. },
        ..
    } = owner;
    let flow = setup.flow.as_mut().expect("flow exists");
    revoke(flow, words, RevokeReason::User, now_ms);
    let reply = flow.outcome;
    result_for(flow, reply, now_ms)
}

pub(super) fn input_cancel(
    owner: &mut ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let _ = ticket;
    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
    if flow.phase != Phase::RestoreInput {
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let closed = flow.input.cancel();
    let reply = if closed {
        VAULT_SETUP_OUTCOME_CLOSED
    } else {
        VAULT_SETUP_OUTCOME_ABSENT
    };
    flow.bump();
    with_reply(result_for(flow, reply, now_ms), reply)
}
