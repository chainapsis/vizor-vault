use super::*;

pub(super) fn work_done_root(
    ticket: u64,
    status: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let now_ms = owner.observe_clock(now_ms);
    let live = owner.lifecycle.private_work.live(ticket);
    let Some(flow) = owner.flows.operation.current_mut(ticket) else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    };
    flow.now_ms = now_ms;
    if flow.revision != revision {
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
    }
    if !flow.active() {
        let outcome = flow.outcome;
        return result_for(flow, outcome, now_ms);
    }
    if flow.phase != Phase::Root {
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
    }
    if flow.release.reason().is_some() {
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CANCELLED, now_ms);
    }
    if !live {
        flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    }
    if flow.expired(now_ms) {
        flow.complete(VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_EXPIRED, now_ms);
    }
    if status != VAULT_CREDENTIAL_WORK_RESULT_OK {
        let outcome = match status {
            VAULT_CREDENTIAL_WORK_RESULT_UNREADABLE | VAULT_CREDENTIAL_WORK_RESULT_MISMATCH => {
                VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT
            }
            VAULT_CREDENTIAL_WORK_RESULT_LOST => VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING,
            VAULT_CREDENTIAL_WORK_RESULT_UNCERTAIN => VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
            _ => VAULT_CREDENTIAL_OUTCOME_STORAGE,
        };
        flow.complete(outcome);
        return result_for(flow, outcome, now_ms);
    }
    if bytes.len() != vizor_vault_store::multi_wallet::ROOT_RECORD_BYTES
        || RootRecord::from_protected_record(bytes).is_err()
    {
        flow.complete(VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT);
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT, now_ms);
    }
    flow.root = Some(Arc::new(Zeroizing::new(bytes.to_vec())));
    flow.feedback = VAULT_CREDENTIAL_FEEDBACK_NONE;
    flow.delay_ms = 0;
    flow.delay_until = 0;
    flow.advance(Phase::Probe, VAULT_CREDENTIAL_ACTION_PROBE);
    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
}

/// Borrows the credential and optional setup candidate exactly once. A setup
/// confirmation mismatch is decided before reserve; the matching call reserves,
/// probes, and reports the identity from command 3.
/// # Safety
/// Both pointers must be null or readable for their stated bounded lengths
/// during this call.
pub(super) unsafe fn credential_probe_impl(
    ticket: u64,
    credential: *const u8,
    credential_len: usize,
    candidate: *const u8,
    candidate_len: usize,
    mut now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err()
        || credential_len == 0
        || credential_len > MAX_SECRET_BYTES
        || candidate_len > MAX_SECRET_BYTES
    {
        return invalid_input_result();
    }
    let credential = match copy_bounded(credential, credential_len, MAX_SECRET_BYTES) {
        Ok(value) if !value.is_empty() => value,
        _ => return invalid_input_result(),
    };
    let candidate = match copy_bounded(candidate, candidate_len, MAX_SECRET_BYTES) {
        Ok(value) => value,
        _ => return invalid_input_result(),
    };
    let (root, intent, token_for_probe, generation, clock_boot) = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        now_ms = owner.observe_clock(now_ms);
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        flow.now_ms = now_ms;
        if !flow.active() || flow.phase != Phase::Probe {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        if flow.release.reason().is_some() {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CANCELLED, now_ms);
        }
        if !live {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        if flow.expired(now_ms) {
            drop(owner);
            return cancel_flow_inner(ticket, VAULT_CREDENTIAL_REASON_EXPIRED, now_ms);
        }
        let Some(root) = flow.root.clone() else {
            drop(owner);
            return finish_storage_with_cleanup(ticket, now_ms, VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let confirm = if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE {
            flow.method == VAULT_CREDENTIAL_METHOD_PIN
                && flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CONFIRM
        } else {
            flow.kind == VAULT_CREDENTIAL_KIND_SETUP
                && matches!(
                    flow.prompt_purpose,
                    VAULT_CREDENTIAL_PURPOSE_CONFIRM | VAULT_CREDENTIAL_PURPOSE_SET
                )
        };
        let candidate_invalid = if confirm {
            candidate.is_empty()
        } else {
            !candidate.is_empty()
        };
        if candidate_invalid {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        }
        if confirm && !constant_time_equal(credential.as_slice(), candidate.as_slice()) {
            // A typo at Confirm returns to Set without reserving an attempt.
            flow.root = None;
            flow.delay_ms = 0;
            flow.delay_until = 0;
            flow.set_prompt(
                VAULT_CREDENTIAL_PURPOSE_SET,
                VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH,
            );
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        let kind_field = wallet_kind_field(flow);
        if kind_field.is_empty() {
            flow.complete(VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
        }
        flow.generation = flow.generation.wrapping_add(1);
        let generation = flow.generation;
        let change_new = flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
            && flow.prompt_purpose != VAULT_CREDENTIAL_PURPOSE_CURRENT;
        let session = if change_new {
            Zeroizing::new(
                flow.grant
                    .as_ref()
                    .map(|grant| grant.to_vec())
                    .unwrap_or_default(),
            )
        } else {
            Zeroizing::new(flow.session.to_vec())
        };
        (
            root,
            Zeroizing::new(flow.intent.to_vec()),
            (kind_field, session, change_new),
            generation,
            flow.clock_boot,
        )
    };
    let (kind_field, session, change_new) = token_for_probe;
    let reserved = steps::reserve(
        root.as_slice(),
        intent.as_slice(),
        session.as_slice(),
        &kind_field,
        now_ms,
        &clock_boot,
    );
    #[cfg(test)]
    test_hooks::pause_after_reserve();
    let reserved_token = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            drop(owner);
            if reserved.code == steps::STEP_OK
                && reserved.token.len() == 32
                && !reserved.token_is_empty()
            {
                let token = Some(Arc::new(Zeroizing::new(reserved.token.to_vec())));
                let _ = cancel_wallet(token);
            }
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        if !flow.active() || flow.generation != generation || flow.phase != Phase::Probe {
            let late = (reserved.code == steps::STEP_OK
                && reserved.token.len() == 32
                && !reserved.token_is_empty())
            .then(|| Arc::new(Zeroizing::new(reserved.token.to_vec())));
            let outcome = flow.outcome;
            let active = flow.active();
            let result = result_for(
                flow,
                if active {
                    VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION
                } else {
                    outcome
                },
                now_ms,
            );
            drop(owner);
            if late.is_some() {
                let _ = cancel_wallet(late);
            }
            return result;
        }
        match reserved.code {
            steps::STEP_OK
                if reserved.token.len() == 32
                    && !reserved.token_is_empty()
                    && reserved.counter.len() == 128 =>
            {
                let token = Arc::new(Zeroizing::new(reserved.token.to_vec()));
                flow.release.set_token(Some(Arc::clone(&token)));
                flow.root = None;
                if change_new {
                    // The new-passcode reservation consumed the continuation.
                    flow.grant = None;
                }
                let generation = flow.generation;
                (token, generation)
            }
            steps::STEP_OK => {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, now_ms);
            }
            steps::STEP_DELAYED => {
                flow.root = None;
                flow.delay_ms = reserved.wait.min(3_600_000);
                flow.delay_until = now_ms.saturating_add(flow.delay_ms);
                let purpose = flow.prompt_purpose;
                flow.set_prompt(purpose, VAULT_CREDENTIAL_FEEDBACK_MISMATCH);
                return attempt_result(&mut owner, ticket, now_ms);
            }
            steps::STEP_PENDING => {
                flow.repeat_action(Phase::Probe, VAULT_CREDENTIAL_ACTION_PROBE, now_ms);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            steps::STEP_STALE => {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_STALE);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE, now_ms);
            }
            steps::STEP_INVALID => {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
            }
            steps::STEP_CORRUPT => {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT, now_ms);
            }
            _ => {
                flow.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, now_ms);
            }
        }
    };
    let (reserved_handle, generation) = reserved_token;
    let reply = steps::probe(
        root.as_slice(),
        credential.as_slice(),
        intent.as_slice(),
        reserved_handle.as_slice(),
        now_ms,
        &clock_boot,
    );
    drop(root);
    #[cfg(test)]
    test_hooks::pause_after_probe();
    let Ok(mut owner) = healthy_lock() else {
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
    };
    let now_ms = owner.observe_clock(now_ms);
    let Some(flow) = owner.flows.operation.current_mut(ticket) else {
        drop(owner);
        if reply.code == steps::STEP_PENDING && reply.token.len() == 32 {
            let token = Some(Arc::new(Zeroizing::new(reply.token.to_vec())));
            let _ = cancel_wallet(token);
        }
        return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    };
    if !flow.active() {
        let outcome = flow.outcome;
        let cleanup = (reply.code == steps::STEP_PENDING && reply.token.len() == 32)
            .then(|| Arc::new(Zeroizing::new(reply.token.to_vec())));
        let result = result_for(flow, outcome, now_ms);
        drop(owner);
        if cleanup.is_some() {
            let _ = cancel_wallet(cleanup);
        }
        return result;
    }
    if flow.generation != generation {
        let cleanup = (reply.code == steps::STEP_PENDING && reply.token.len() == 32)
            .then(|| Arc::new(Zeroizing::new(reply.token.to_vec())));
        let result = result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        drop(owner);
        if cleanup.is_some() {
            let _ = cancel_wallet(cleanup);
        }
        return result;
    }
    if reply.code == steps::STEP_PENDING {
        if reply.token.len() != 32
            || reply.token_is_empty()
            || reply.counter.len() != 128
            || reply.document.len() != 1652
            || !matches!(reply.extra.len(), 0 | 17)
        {
            // A malformed probe must not replace the reservation. A distinct
            // returned handle is also ours to release, outside the owner lock.
            if !flow.release.start(None) {
                return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
            }
            flow.generation = flow.generation.wrapping_add(1);
            let reserved = flow.release.take_token();
            let extra =
                reply_grant_token(&reply.token).filter(|token| reserved.as_ref() != Some(token));
            drop(owner);
            let cancel = cancel_wallet(reserved);
            let extra_failed = extra.is_some()
                && !matches!(
                    ReleaseTruth::from_cancel(cancel_wallet(extra), false),
                    ReleaseTruth::Clean
                );
            let Ok(mut owner) = healthy_lock() else {
                return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            };
            let now_ms = owner.observe_clock(now_ms);
            let Some(flow) = owner.flows.operation.current_mut(ticket) else {
                return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
            };
            let truth = if extra_failed {
                flow.release.fail()
            } else {
                flow.release.complete_cancel(cancel, false)
            };
            set_ended_outcome(flow, VAULT_CREDENTIAL_OUTCOME_STORAGE, truth);
            return result_for(flow, flow.outcome, now_ms);
        }
        let identity = if reply.extra.len() == 17 {
            let mut value = [0u8; 17];
            value.copy_from_slice(&reply.extra);
            Some(value)
        } else {
            None
        };
        let identity_mismatch =
            flow.kind_needs_identity() && flow.identity_or_expected_mismatch(identity);
        if identity_mismatch {
            let cleanup = Some(Arc::new(Zeroizing::new(reply.token.to_vec())));
            flow.release.set_token(cleanup.clone());
            let outcome = if flow.admission_identity.is_some() {
                VAULT_CREDENTIAL_OUTCOME_DENIED
            } else {
                VAULT_CREDENTIAL_OUTCOME_STORAGE
            };
            flow.complete(outcome);
            let result = result_for(flow, outcome, now_ms);
            drop(owner);
            if cleanup.is_some() {
                let _ = cancel_wallet(cleanup);
            }
            return result;
        }
        flow.release
            .set_token(Some(Arc::new(Zeroizing::new(reply.token.to_vec()))));
        flow.identity = identity;
        if flow.identity.is_some() && kind_needs_policy(flow.kind) {
            flow.advance(Phase::Policy, VAULT_CREDENTIAL_ACTION_POLICY_READ);
        } else {
            // A failed credential probe has no identity. Let commit and ACK
            // report the mismatch and remaining wait so the user can retry;
            // policy and biometrics require a matched identity first.
            flow.advance(Phase::Commit, VAULT_CREDENTIAL_ACTION_STEP);
        }
        return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
    }
    let outcome = match reply.code {
        steps::STEP_STALE => VAULT_CREDENTIAL_OUTCOME_STALE,
        steps::STEP_INVALID => VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST,
        steps::STEP_CORRUPT => VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT,
        _ => VAULT_CREDENTIAL_OUTCOME_STORAGE,
    };
    drop(owner);
    finish_storage_with_cleanup(ticket, now_ms, outcome)
}

/// Runs the native work result. The bytes are bounded before any copy and are
/// zeroized on every return; a root record is kept only in a zeroizing buffer
/// for this flow and cleared when the flow settles or cancels.
/// # Safety
/// `bytes` must be readable and unchanged for `len` bytes during this call.
/// Reports the result of the current worker step.
/// # Safety
/// `bytes` must be null or readable for `len` bytes during this call.
pub(super) unsafe fn credential_work_done_impl(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: *const u8,
    len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() || !valid_work_result(status) {
        return invalid_input_result();
    }
    let bytes = match copy_bounded(
        bytes,
        len,
        crate::storage::wallet_files::ROOT_RECORD_BYTES.max(128),
    ) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    let root_phase = healthy_lock().ok().is_some_and(|owner| {
        owner
            .flows
            .operation
            .current(ticket)
            .is_some_and(|flow| flow.revision == revision && flow.phase == Phase::Root)
    });
    if root_phase {
        return work_done_root(ticket, status, revision, bytes.as_slice(), now_ms);
    }
    let mut cleanup_requested = false;
    let mut cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
    let mut lock_after_cleanup = false;
    let result = {
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        flow.now_ms = now_ms;
        if flow.revision != revision {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION, now_ms);
        }
        if !flow.active() {
            let outcome = flow.outcome;
            return result_for(flow, outcome, now_ms);
        }
        if flow.release.reason().is_some() && flow.phase != Phase::RemoveEnrollment {
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_CANCELLED, now_ms);
        }
        if !live && flow.phase != Phase::RemoveEnrollment {
            flow.revoke(VAULT_CREDENTIAL_REASON_LOCK);
            return result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms);
        }
        match flow.phase {
            Phase::Policy => {
                if work != VAULT_CREDENTIAL_WORK_POLICY_READ {
                    return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
                }
                if status != VAULT_CREDENTIAL_WORK_RESULT_OK {
                    cleanup_requested = true;
                    cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                } else if let Some(policy) = PolicyState::decode(bytes.as_slice()) {
                    if flow.expired(now_ms) {
                        cleanup_requested = true;
                        cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_EXPIRED;
                        result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                    } else if flow
                        .expected_policy
                        .is_some_and(|expected| expected != policy.signing_policy)
                    {
                        cleanup_requested = true;
                        cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_DENIED;
                        result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                    } else {
                        flow.policy = Some(policy);
                        flow.biometric_required =
                            requires_biometric(flow.biometric_purpose, policy);
                        if flow.biometric_required {
                            if flow.identity.is_none() {
                                cleanup_requested = true;
                                cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
                                result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                            } else {
                                flow.advance(Phase::Biometric, VAULT_CREDENTIAL_ACTION_BIOMETRIC);
                                result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                            }
                        } else {
                            flow.after_pin_proof();
                            result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                        }
                    }
                } else {
                    cleanup_requested = true;
                    cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_STORAGE;
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                }
            }
            Phase::RemoveEnrollment => {
                if work != VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE {
                    return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
                }
                if status == VAULT_CREDENTIAL_WORK_RESULT_OK {
                    flow.advance(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP);
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                } else {
                    let outcome = VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN;
                    flow.complete(outcome);
                    lock_after_cleanup = true;
                    result_for(flow, outcome, now_ms)
                }
            }
            Phase::RetireBiometric => {
                if work != VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE {
                    return result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms);
                }
                if status != VAULT_CREDENTIAL_WORK_RESULT_OK {
                    drop(owner);
                    let result = finish_storage_with_cleanup(
                        ticket,
                        now_ms,
                        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
                    );
                    let _ = lock_wallet();
                    return result;
                }
                let allows_credential = matches!(
                    flow.biometric_purpose,
                    VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK
                        | VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE
                );
                if allows_credential && flow.uninterrupted_credential {
                    flow.biometric_retired = true;
                    if flow.expired(now_ms) {
                        cleanup_requested = true;
                        cleanup_outcome = VAULT_CREDENTIAL_OUTCOME_EXPIRED;
                        result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                    } else {
                        flow.after_pin_proof();
                        result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                    }
                } else {
                    cleanup_requested = true;
                    // Cancel the interrupted attempt before commit. In particular,
                    // removal needs an exact cancellation to allow a fresh attempt.
                    cleanup_outcome = if allows_credential {
                        VAULT_CREDENTIAL_OUTCOME_CANCELLED
                    } else {
                        VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED
                    };
                    result_for(flow, VAULT_CREDENTIAL_OUTCOME_NONE, now_ms)
                }
            }
            _ => result_for(flow, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, now_ms),
        }
    };
    if cleanup_requested {
        // The caller's drive of the wallet entry happens without the Viewing
        // lock, so a cleanup that needs selection cannot deadlock.
        let (token, commit_sent) = {
            let Ok(mut owner) = healthy_lock() else {
                return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
            };
            let now_ms = owner.observe_clock(now_ms);
            let Some(flow) = owner.flows.operation.current_mut(ticket) else {
                return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
            };
            if !flow.active() {
                let outcome = flow.outcome;
                return result_for(flow, outcome, now_ms);
            }
            flow.generation = flow.generation.wrapping_add(1);
            flow.release.start(None);
            (flow.release.take_token(), flow.commit_sent)
        };
        let canceled = cancel_wallet(token);
        let Ok(mut owner) = healthy_lock() else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        };
        let now_ms = owner.observe_clock(now_ms);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
            return refused_result(VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
        };
        let truth = flow.release.complete_cancel(canceled, commit_sent);
        let outcome = outcome_for_truth(truth, cleanup_outcome);
        if !flow.active() {
            set_ended_outcome(flow, cleanup_outcome, truth);
            return result_for(flow, flow.outcome, now_ms);
        }
        flow.release
            .remember_reason(if outcome == VAULT_CREDENTIAL_OUTCOME_EXPIRED {
                VAULT_CREDENTIAL_REASON_EXPIRED
            } else {
                VAULT_CREDENTIAL_REASON_USER
            });
        flow.complete(outcome);
        result_for(flow, outcome, now_ms)
    } else {
        if lock_after_cleanup {
            let _ = lock_wallet();
        }
        result
    }
}
