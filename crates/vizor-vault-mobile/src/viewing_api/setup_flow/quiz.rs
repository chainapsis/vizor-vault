use super::*;

pub(super) fn fail_borrow(flow: &mut SetupFlow, refusal: BorrowRefusal) {
    flow.quiz_cleanup_clean = false;
    match refusal {
        BorrowRefusal::Fenced => {
            fail(
                flow,
                Phase::Failed,
                VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                VAULT_SETUP_REFUSAL_STORAGE,
            );
            flow.cleanup = 2;
        }
        BorrowRefusal::Busy | BorrowRefusal::Stale => {
            fail(
                flow,
                Phase::Failed,
                VAULT_SETUP_OUTCOME_STORAGE,
                VAULT_SETUP_REFUSAL_STORAGE,
            );
        }
    }
}

pub(super) fn set_work(flow: &mut SetupFlow, phase: Phase, work: u32) {
    flow.phase = phase;
    flow.pending_work = work;
    flow.action = VAULT_SETUP_ACTION_WORK;
    flow.work_issued = None;
}

pub(super) fn reveal_words(
    owner: &mut ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && flow.phase == Phase::Introduction
            && owner.flows.words.view_for(ticket).is_none()
    };
    if !valid {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let opened = {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        flow.revision = flow.revision.saturating_add(1).max(1);
        flow.unacked = true;
        set_work(flow, Phase::WordsReady, VAULT_SETUP_WORK_DRAFT_WORDS);
        owner
            .flows
            .words
            .open(ticket, flow.revision, SETUP_BORROW_KIND_WORDS, 0)
    };
    match opened {
        Ok(generation) => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            flow.borrow_revision = flow.revision;
            flow.borrow_generation = generation;
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        Err(refusal) => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            fail_borrow(flow, refusal);
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
    }
}

// Delivery and release receipts belong to a single display pass.
fn clear_display_revisions(flow: &mut SetupFlow) {
    flow.delivered_words_revision = None;
    flow.delivered_quiz_revision = None;
    flow.released_words_revision = None;
}

pub(super) fn show_words_again(
    owner: &mut ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && flow.phase == Phase::Exhausted
            && owner.flows.words.view_for(ticket).is_none()
    };
    if !valid {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    if crate::vault_api::setup_draft_quiz_return().is_err() {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        fail(
            flow,
            Phase::Failed,
            VAULT_SETUP_OUTCOME_STORAGE,
            VAULT_SETUP_REFUSAL_STORAGE,
        );
        return result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms);
    }
    let opened = {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        clear_display_revisions(flow);
        flow.revision = flow.revision.saturating_add(1).max(1);
        flow.unacked = true;
        flow.quiz_protected = true;
        flow.quiz_chosen = false;
        set_work(flow, Phase::WordsReady, VAULT_SETUP_WORK_DRAFT_WORDS);
        owner
            .flows
            .words
            .open(ticket, flow.revision, SETUP_BORROW_KIND_WORDS, 0)
    };
    match opened {
        Ok(generation) => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            flow.borrow_revision = flow.revision;
            flow.borrow_generation = generation;
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        Err(refusal) => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            fail_borrow(flow, refusal);
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
    }
}

pub(super) fn apply_quiz_issue(
    owner: &mut ViewingOwner,
    ticket: u64,
    issue: crate::vault_api::SetupQuiz,
    now_ms: u64,
) -> VaultLifecycleResult {
    let phase = match issue.outcome {
        0 | 1 | 2 | 5 => Phase::QuizReady,
        3 => Phase::Exhausted,
        4 => Phase::Confirmed,
        _ => Phase::Failed,
    };
    if phase == Phase::Failed {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        fail(
            flow,
            Phase::Failed,
            VAULT_SETUP_OUTCOME_STORAGE,
            VAULT_SETUP_REFUSAL_STORAGE,
        );
        return result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms);
    }
    if phase != Phase::QuizReady {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        flow.phase = phase;
        flow.quiz_protected = false;
        flow.quiz_chosen = false;
        flow.quiz_packet = None;
        flow.pending_work = VAULT_SETUP_WORK_NONE;
        flow.action = VAULT_SETUP_ACTION_PROMPT;
        flow.revision = flow.revision.saturating_add(1).max(1);
        flow.unacked = true;
        return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
    }
    let opened = {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        flow.phase = Phase::QuizReady;
        flow.quiz_round = issue.index + 1;
        flow.quiz_tries_left = issue.remaining;
        flow.quiz_generation = issue.generation;
        flow.quiz_chosen = false;
        flow.quiz_packet = Some(issue.packet);
        flow.pending_work = VAULT_SETUP_WORK_QUIZ_CHOICES;
        flow.action = VAULT_SETUP_ACTION_WORK;
        flow.work_issued = None;
        flow.revision = flow.revision.saturating_add(1).max(1);
        flow.unacked = true;
        owner.flows.words.open(
            ticket,
            flow.revision,
            SETUP_BORROW_KIND_QUIZ,
            issue.index + 1,
        )
    };
    match opened {
        Ok(generation) => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            flow.borrow_revision = flow.revision;
            flow.borrow_generation = generation;
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        Err(refusal) => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            flow.quiz_packet = None;
            fail_borrow(flow, refusal);
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
    }
}

pub(super) fn begin_quiz(
    owner: &mut ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && flow.phase == Phase::WordsReady
            && flow.released_words_revision == Some(flow.revision)
            && flow.quiz_protected
            && owner.flows.words.view_for(ticket).is_none()
    };
    if !valid {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    match crate::vault_api::setup_draft_quiz_begin() {
        Ok(issue) => {
            clear_display_revisions(owner.flows.setup.flow.as_mut().expect("flow exists"));
            apply_quiz_issue(owner, ticket, issue, now_ms)
        }
        Err(_) => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            fail(
                flow,
                Phase::Failed,
                VAULT_SETUP_OUTCOME_STORAGE,
                VAULT_SETUP_REFUSAL_STORAGE,
            );
            result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms)
        }
    }
}

pub(super) fn advance_words(
    owner: &mut ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && flow.phase == Phase::WordsReady
            && flow.delivered_words_revision == Some(flow.revision)
            && flow.released_words_revision.is_none()
            && owner
                .flows
                .words
                .open_at(ticket, flow.revision, SETUP_BORROW_KIND_WORDS)
    };
    if !valid {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        flow.quiz_protected = true;
    }
    if !maybe_issue_erase(owner, SETUP_CAUSE_NONE, AfterErase::WordsReleased) {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
    result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
}

pub(super) fn choose_quiz(
    owner: &mut ViewingOwner,
    ticket: u64,
    position: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        flow.phase == Phase::QuizReady
            && flow.delivered_quiz_revision == Some(flow.revision)
            && !flow.quiz_chosen
            && flow.pending_quiz.is_none()
            && position < 5
            && owner.flows.words.view_for(ticket).is_some_and(|view| {
                view.kind == SETUP_BORROW_KIND_QUIZ
                    && view.round == flow.quiz_round
                    && view.revision == flow.revision
            })
    };
    if !valid {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let generation = owner
        .flows
        .setup
        .flow
        .as_ref()
        .expect("flow exists")
        .quiz_generation;
    match crate::vault_api::setup_draft_quiz_choose(generation, position as u8) {
        Ok(issue) => {
            let correct = !matches!(issue.outcome, 2 | 3);
            let pending = PendingQuiz {
                outcome: issue.outcome,
                index: issue.index,
                remaining: issue.remaining,
                generation: issue.generation,
                packet: issue.packet,
                correct,
            };
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            // Feedback keeps the displayed choices, borrow and public revision
            // until the separate advance action closes the read.
            flow.quiz_chosen = true;
            flow.pending_quiz = Some(pending);
            flow.quiz_generation = issue.generation;
            flow.quiz_tries_left = issue.remaining;
            flow.feedback = if correct {
                VAULT_SETUP_FEEDBACK_QUIZ_CORRECT
            } else {
                VAULT_SETUP_FEEDBACK_QUIZ_WRONG
            };
            let reply = if correct {
                VAULT_SETUP_OUTCOME_CHOICE_CORRECT
            } else {
                VAULT_SETUP_OUTCOME_CHOICE_WRONG
            };
            result_for(flow, reply, now_ms)
        }
        Err(VaultNativeStatus::BindingMismatch) => {
            let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
            result_for(flow, VAULT_SETUP_OUTCOME_STALE, now_ms)
        }
        Err(_) => {
            let ticket_for_erase = {
                let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                flow.now_ms = now_ms;
                flow.quiz_packet = None;
                flow.pending_quiz = None;
                flow.settle(
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                    VAULT_SETUP_ACTION_SECRET_ERASE,
                );
                flow.awaiting_erase = true;
                flow.after_erase = AfterErase::Terminal {
                    phase: Phase::Failed,
                    outcome: VAULT_SETUP_OUTCOME_STORAGE,
                    refusal: VAULT_SETUP_REFUSAL_STORAGE,
                };
                flow.ticket
            };
            let _ = owner
                .flows
                .words
                .begin_erase(ticket_for_erase, SETUP_CAUSE_INTERRUPTED);
            let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
            result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms)
        }
    }
}

pub(super) fn advance_quiz(
    owner: &mut ViewingOwner,
    ticket: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        flow.phase == Phase::QuizReady
            && flow.pending_quiz.is_some()
            && owner.flows.words.view_for(ticket).is_some_and(|view| {
                view.kind == SETUP_BORROW_KIND_QUIZ
                    && view.round == flow.quiz_round
                    && view.revision == flow.revision
            })
    };
    if !valid {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    if !maybe_issue_erase(owner, SETUP_CAUSE_NONE, AfterErase::QuizAdvance) {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
    result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
}

pub(super) fn resume_display(
    owner: &mut ViewingOwner,
    ticket: u64,
    requested: u32,
    now_ms: u64,
) -> VaultLifecycleResult {
    let valid = {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        flow.mode == VAULT_SETUP_MODE_CREATE
            && matches!(
                flow.phase,
                Phase::WordsReady | Phase::QuizReady | Phase::Confirmed | Phase::Exhausted
            )
            && !flow.awaiting_erase
            && owner.flows.words.view_for(ticket).is_none()
            && !owner.flows.words.is_fenced()
    };
    if !valid {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    }
    let (suspended, current, phase) = {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        (flow.suspended_revision, flow.revision, flow.phase)
    };
    let Some(suspended) = suspended else {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms);
    };
    if requested == 0 || requested < suspended || requested > current {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        return result_for(flow, VAULT_SETUP_OUTCOME_STALE, now_ms);
    }
    {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        flow.now_ms = now_ms;
        flow.suspended_revision = None;
        flow.suspended_phase = None;
        flow.quiz_chosen = false;
    }
    match phase {
        Phase::WordsReady => {
            let opened = {
                let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                flow.phase = Phase::WordsReady;
                clear_display_revisions(flow);
                flow.pending_work = VAULT_SETUP_WORK_DRAFT_WORDS;
                flow.action = VAULT_SETUP_ACTION_WORK;
                flow.work_issued = None;
                flow.revision = flow.revision.saturating_add(1).max(1);
                flow.unacked = true;
                owner
                    .flows
                    .words
                    .open(ticket, flow.revision, SETUP_BORROW_KIND_WORDS, 0)
            };
            match opened {
                Ok(generation) => {
                    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                    flow.borrow_revision = flow.revision;
                    flow.borrow_generation = generation;
                    result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
                }
                Err(refusal) => {
                    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                    fail_borrow(flow, refusal);
                    let reply = flow.outcome;
                    result_for(flow, reply, now_ms)
                }
            }
        }
        Phase::QuizReady => {
            let pending = owner
                .flows
                .setup
                .flow
                .as_ref()
                .expect("flow exists")
                .pending_quiz
                .clone();
            if let Some(pending) = pending {
                if !matches!(pending.outcome, 0 | 1 | 2 | 5) {
                    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                    flow.pending_quiz = None;
                    flow.phase = if pending.outcome == 4 {
                        Phase::Confirmed
                    } else {
                        Phase::Exhausted
                    };
                    flow.quiz_protected = false;
                    flow.quiz_chosen = false;
                    flow.quiz_packet = None;
                    flow.pending_work = VAULT_SETUP_WORK_NONE;
                    flow.action = VAULT_SETUP_ACTION_PROMPT;
                    flow.quiz_generation = pending.generation;
                    flow.quiz_round = pending.index + 1;
                    flow.quiz_tries_left = pending.remaining;
                    flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                    flow.bump();
                    return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
                }
                // The accepted answer already advanced the draft; resume
                // issues the fresh one-use challenge packet without replaying choose.
                match crate::vault_api::setup_draft_quiz_resume(pending.generation) {
                    Ok(issue) => {
                        let opened = {
                            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                            flow.pending_quiz = None;
                            flow.phase = Phase::QuizReady;
                            flow.quiz_packet = Some(issue.packet);
                            flow.quiz_generation = issue.generation;
                            flow.quiz_round = issue.index + 1;
                            flow.quiz_tries_left = issue.remaining;
                            flow.quiz_chosen = false;
                            flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                            flow.pending_work = VAULT_SETUP_WORK_QUIZ_CHOICES;
                            flow.action = VAULT_SETUP_ACTION_WORK;
                            flow.work_issued = None;
                            flow.revision = flow.revision.saturating_add(1).max(1);
                            flow.unacked = true;
                            owner.flows.words.open(
                                ticket,
                                flow.revision,
                                SETUP_BORROW_KIND_QUIZ,
                                issue.index + 1,
                            )
                        };
                        return match opened {
                            Ok(generation) => {
                                let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                                flow.borrow_revision = flow.revision;
                                flow.borrow_generation = generation;
                                result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
                            }
                            Err(refusal) => {
                                let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                                flow.quiz_packet = None;
                                fail_borrow(flow, refusal);
                                let reply = flow.outcome;
                                result_for(flow, reply, now_ms)
                            }
                        };
                    }
                    Err(VaultNativeStatus::BindingMismatch) => {
                        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
                        return result_for(flow, VAULT_SETUP_OUTCOME_STALE, now_ms);
                    }
                    Err(_) => {
                        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                        flow.pending_quiz = None;
                        fail(
                            flow,
                            Phase::Failed,
                            VAULT_SETUP_OUTCOME_STORAGE,
                            VAULT_SETUP_REFUSAL_STORAGE,
                        );
                        return result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms);
                    }
                }
            }
            let generation = owner
                .flows
                .setup
                .flow
                .as_ref()
                .expect("flow exists")
                .quiz_generation;
            match crate::vault_api::setup_draft_quiz_resume(generation) {
                Ok(issue) => {
                    let opened = {
                        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                        flow.quiz_packet = Some(issue.packet);
                        flow.quiz_generation = issue.generation;
                        flow.quiz_round = issue.index + 1;
                        flow.quiz_tries_left = issue.remaining;
                        flow.pending_work = VAULT_SETUP_WORK_QUIZ_CHOICES;
                        flow.action = VAULT_SETUP_ACTION_WORK;
                        flow.work_issued = None;
                        flow.revision = flow.revision.saturating_add(1).max(1);
                        flow.unacked = true;
                        owner.flows.words.open(
                            ticket,
                            flow.revision,
                            SETUP_BORROW_KIND_QUIZ,
                            issue.index + 1,
                        )
                    };
                    match opened {
                        Ok(generation) => {
                            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                            flow.borrow_revision = flow.revision;
                            flow.borrow_generation = generation;
                            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
                        }
                        Err(refusal) => {
                            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                            flow.quiz_packet = None;
                            fail_borrow(flow, refusal);
                            let reply = flow.outcome;
                            result_for(flow, reply, now_ms)
                        }
                    }
                }
                Err(VaultNativeStatus::BindingMismatch) => {
                    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                    result_for(flow, VAULT_SETUP_OUTCOME_STALE, now_ms)
                }
                Err(_) => {
                    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                    fail(
                        flow,
                        Phase::Failed,
                        VAULT_SETUP_OUTCOME_STORAGE,
                        VAULT_SETUP_REFUSAL_STORAGE,
                    );
                    result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms)
                }
            }
        }
        Phase::Confirmed | Phase::Exhausted => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            flow.phase = phase;
            flow.action = VAULT_SETUP_ACTION_PROMPT;
            flow.pending_work = VAULT_SETUP_WORK_NONE;
            flow.quiz_protected = false;
            flow.revision = flow.revision.saturating_add(1).max(1);
            flow.unacked = true;
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        _ => {
            let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
            result_for(flow, VAULT_SETUP_OUTCOME_INVALID_REQUEST, now_ms)
        }
    }
}

pub(super) fn setup_submit_inner(
    ticket: u64,
    token: *const u8,
    token_len: usize,
    indices: *const u8,
    indices_len: usize,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() {
        return invalid_input_result();
    }
    let supplied = match copy_bounded(token, token_len, RECOVERY_INPUT_TOKEN_BYTES) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    let input = match copy_bounded(indices, indices_len, RECOVERY_INPUT_INDEX_BYTES) {
        Ok(value) => value,
        Err(_) => return invalid_input_result(),
    };
    if supplied.len() != RECOVERY_INPUT_TOKEN_BYTES {
        return invalid_input_result();
    }
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let now_ms = owner.observe_clock(now_ms);
    let phase_ok = {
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
        if !flow.active() || flow.phase != Phase::RestoreInput {
            let reply = if flow.active() {
                VAULT_SETUP_OUTCOME_STALE
            } else {
                flow.outcome
            };
            return result_for(flow, reply, now_ms);
        }
        if flow.suspended_revision.is_some() || flow.covered {
            return result_for(flow, VAULT_SETUP_OUTCOME_INACTIVE, now_ms);
        }
        true
    };
    let _ = phase_ok;
    let verdict = {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        flow.input.submit(supplied.as_slice(), input.as_slice())
    };
    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
    match verdict {
        RecoverySubmit::Accepted => {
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
            flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        RecoverySubmit::InvalidWords => {
            flow.feedback = VAULT_SETUP_FEEDBACK_INVALID_WORDS;
            flow.action = VAULT_SETUP_ACTION_PROMPT;
            flow.bump();
            result_for(flow, VAULT_SETUP_OUTCOME_INVALID_WORDS, now_ms)
        }
        RecoverySubmit::OutOfRange => {
            let reply = flow.outcome;
            with_reply(
                result_for(flow, reply, now_ms),
                VAULT_SETUP_OUTCOME_INVALID_REQUEST,
            )
        }
        RecoverySubmit::Stale => {
            let reply = flow.outcome;
            with_reply(result_for(flow, reply, now_ms), VAULT_SETUP_OUTCOME_STALE)
        }
        RecoverySubmit::Failed => {
            fail(
                flow,
                Phase::Failed,
                VAULT_SETUP_OUTCOME_STORAGE,
                VAULT_SETUP_REFUSAL_STORAGE,
            );
            result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms)
        }
    }
}

/// Reports the actual erasure of a word or quiz display. A clean report opens
/// the pending next borrow or terminal continuation; an unclean one latches
/// the process fence and ends storage-uncertain with the cause preserved.
pub(super) fn setup_erased_inner(
    ticket: u64,
    revision: u32,
    cause: u32,
    clean: u8,
    now_ms: u64,
) -> VaultLifecycleResult {
    if crate::round_api::validate_now_ms(now_ms).is_err() || !valid_cause(cause) || clean > 1 {
        return invalid_input_result();
    }
    let clean = clean == 1;
    if crate::ensure_custody_healthy().is_err() {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        let mut result = refused_result(VAULT_SETUP_OUTCOME_STORAGE);
        result.status = VaultNativeStatus::Internal;
        return result;
    };
    let now_ms = owner.observe_clock(now_ms);
    let flow_matches = owner
        .flows
        .setup
        .flow
        .as_ref()
        .is_some_and(|flow| flow.ticket == ticket);
    if !flow_matches {
        // A late report for an older ticket still settles its orphaned word
        // borrow even after the flow is gone or replaced. Native reports the
        // SECRET_ERASE action revision, not the borrow's opening revision.
        if let Some(report) = owner.flows.words.report_erase_orphan(ticket, cause, clean)
            && !report.clean
        {
            owner
                .lifecycle
                .session_control
                .report_work_fault(1 << VAULT_WORK_SETUP);
        }
        return refused_result(VAULT_SETUP_OUTCOME_ABSENT);
    }
    let (active, awaiting, current_revision, outcome, borrow_revision, after) = {
        let flow = owner.flows.setup.flow.as_mut().expect("checked above");
        flow.now_ms = now_ms;
        (
            flow.active(),
            flow.awaiting_erase,
            flow.revision,
            flow.outcome,
            flow.borrow_revision,
            flow.after_erase,
        )
    };
    let capture = matches!(cause, SETUP_CAUSE_CAPTURE | SETUP_CAUSE_EXPOSURE);
    if capture {
        let (outcome_code, refusal) = if cause == SETUP_CAUSE_CAPTURE {
            (
                VAULT_SETUP_OUTCOME_SCREEN_CAPTURE,
                VAULT_SETUP_REFUSAL_SCREEN_CAPTURE,
            )
        } else {
            (
                VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE,
                VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE,
            )
        };
        let already = matches!(
            outcome,
            VAULT_SETUP_OUTCOME_SCREEN_CAPTURE | VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE
        );
        if active && !awaiting {
            let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
            let saving = flow.phase == Phase::Saving;
            let in_write = flow.save.as_ref().is_some_and(|save| match save.step {
                VAULT_SETUP_WORK_SAVE_COMMIT => save.commit_started,
                VAULT_SETUP_WORK_SAVE_ACK => true,
                _ => false,
            });
            if saving && in_write {
                let reason = if cause == SETUP_CAUSE_CAPTURE {
                    RevokeReason::Capture
                } else {
                    RevokeReason::Exposure
                };
                let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                if let Some(save) = flow.save.as_mut() {
                    save.cancel_reason.get_or_insert(reason);
                }
                return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
            }
        }
        if !active && !awaiting && already {
            let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
            return with_reply(result_for(flow, outcome, now_ms), VAULT_SETUP_OUTCOME_STALE);
        }
        if current_revision != revision || (!active && !awaiting) {
            let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
            return with_reply(result_for(flow, outcome, now_ms), VAULT_SETUP_OUTCOME_STALE);
        }
        let report = if owner.flows.words.view_for(ticket).is_some() {
            owner
                .flows
                .words
                .report_erase(ticket, borrow_revision, cause, clean)
        } else {
            Ok(EraseReport {
                kind: 0,
                round: 0,
                cause,
                clean,
            })
        };
        let Ok(report) = report else {
            let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
            return with_reply(
                result_for(flow, flow.outcome, now_ms),
                VAULT_SETUP_OUTCOME_STALE,
            );
        };
        if !report.clean {
            owner
                .lifecycle
                .session_control
                .report_work_fault(1 << VAULT_WORK_SETUP);
        }
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        let was_active = flow.active();
        flow.awaiting_erase = false;
        flow.after_erase = AfterErase::None;
        flow.quiz_packet = None;
        flow.pending_quiz = None;
        if flow.quiz_protected || flow.quiz_end != SETUP_CAUSE_NONE {
            flow.quiz_end = stronger_cause(flow.quiz_end, report.cause);
        }
        flow.quiz_cleanup_clean = flow.quiz_cleanup_clean && report.clean;
        if was_active {
            flow.settle(
                Phase::Failed,
                outcome_code,
                refusal,
                VAULT_SETUP_ACTION_RETIRE,
            );
        } else {
            flow.phase = Phase::Failed;
            flow.outcome = outcome_code;
            flow.refusal = refusal;
            if flow.action == VAULT_SETUP_ACTION_SECRET_ERASE || flow.action == 0 {
                flow.issue_next_terminal();
            }
        }
        flow.cleanup = if report.clean { 1 } else { 2 };
        if !report.clean {
            flow.quiz_cleanup_clean = false;
            flow.quiz_protected = false;
        }
        let reply = flow.outcome;
        return result_for(flow, reply, now_ms);
    }
    if !active && !awaiting {
        if let Some(report) = owner.flows.words.report_erase_orphan(ticket, cause, clean)
            && !report.clean
        {
            owner
                .lifecycle
                .session_control
                .report_work_fault(1 << VAULT_WORK_SETUP);
        }
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return result_for(flow, outcome, now_ms);
    }
    if !awaiting || current_revision != revision {
        let flow = owner.flows.setup.flow.as_ref().expect("flow exists");
        return with_reply(result_for(flow, outcome, now_ms), VAULT_SETUP_OUTCOME_STALE);
    }
    let report = owner
        .flows
        .words
        .report_erase(ticket, borrow_revision, cause, clean);
    let Ok(report) = report else {
        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
        flow.awaiting_erase = false;
        flow.action = 0;
        flow.unacked = false;
        return with_reply(
            result_for(flow, flow.outcome, now_ms),
            VAULT_SETUP_OUTCOME_STALE,
        );
    };
    if !report.clean {
        owner
            .lifecycle
            .session_control
            .report_work_fault(1 << VAULT_WORK_SETUP);
    }
    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
    flow.awaiting_erase = false;
    flow.action = 0;
    flow.unacked = false;
    if flow.quiz_protected || flow.quiz_end != SETUP_CAUSE_NONE {
        flow.quiz_end = stronger_cause(flow.quiz_end, report.cause);
        if !report.clean {
            flow.quiz_cleanup_clean = false;
        }
    }
    if !report.clean {
        let was_active = flow.active();
        flow.quiz_cleanup_clean = false;
        flow.quiz_protected = false;
        if was_active {
            flow.settle(
                Phase::Failed,
                VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                VAULT_SETUP_REFUSAL_STORAGE,
                VAULT_SETUP_ACTION_RETIRE,
            );
        } else if !matches!(
            flow.outcome,
            VAULT_SETUP_OUTCOME_COMPLETED | VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN
        ) {
            flow.phase = Phase::Failed;
            flow.outcome = VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN;
            flow.refusal = VAULT_SETUP_REFUSAL_STORAGE;
            flow.action = 0;
            flow.unacked = false;
            flow.pending_work = VAULT_SETUP_WORK_NONE;
            flow.after_erase = AfterErase::None;
            crate::vault_api::setup_draft_reset();
            flow.issue_next_terminal();
        } else {
            flow.issue_next_terminal();
        }
        flow.cleanup = 2;
        flow.quiz_cleanup_clean = false;
        flow.quiz_protected = false;
        return result_for(flow, flow.outcome, now_ms);
    }
    match after {
        AfterErase::None => {
            flow.bump();
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        AfterErase::Suspended => {
            flow.after_erase = AfterErase::None;
            flow.bump();
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        AfterErase::WordsReleased => {
            flow.after_erase = AfterErase::None;
            flow.phase = Phase::WordsReady;
            flow.released_words_revision = None;
            let covered = flow.covered || flow.suspended_revision.is_some();
            flow.action = if covered {
                0
            } else {
                VAULT_SETUP_ACTION_PROMPT
            };
            flow.pending_work = VAULT_SETUP_WORK_NONE;
            flow.bump();
            flow.released_words_revision = Some(flow.revision);
            if covered {
                flow.quiz_protected = true;
            }
            result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
        }
        AfterErase::QuizAdvance => {
            flow.after_erase = AfterErase::None;
            let Some(pending) = flow.pending_quiz.take() else {
                fail(
                    flow,
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                );
                return result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms);
            };
            let covered = flow.covered || flow.suspended_revision.is_some();
            if matches!(pending.outcome, 0 | 1 | 2 | 5) {
                if covered {
                    // The cover stays up: apply the next challenge state but
                    // install no borrow or work until RESUME_DISPLAY.
                    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                    flow.phase = Phase::QuizReady;
                    flow.quiz_packet = None;
                    flow.pending_work = VAULT_SETUP_WORK_NONE;
                    flow.action = 0;
                    flow.quiz_chosen = false;
                    flow.quiz_generation = pending.generation;
                    flow.quiz_round = pending.index + 1;
                    flow.quiz_tries_left = pending.remaining;
                    flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                    flow.bump();
                    flow.unacked = true;
                    return result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms);
                }
                let revision = {
                    let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                    flow.phase = Phase::QuizReady;
                    flow.quiz_packet = Some(pending.packet);
                    flow.pending_work = VAULT_SETUP_WORK_QUIZ_CHOICES;
                    flow.action = VAULT_SETUP_ACTION_WORK;
                    flow.work_issued = None;
                    flow.quiz_chosen = false;
                    flow.quiz_generation = pending.generation;
                    flow.quiz_round = pending.index + 1;
                    flow.quiz_tries_left = pending.remaining;
                    flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                    flow.bump();
                    flow.revision
                };
                let opened = owner
                    .flows
                    .words
                    .open(ticket, revision, SETUP_BORROW_KIND_QUIZ, pending.index + 1)
                    .map(|borrow_generation| (revision, borrow_generation));
                match opened {
                    Ok((revision, borrow_generation)) => {
                        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                        flow.borrow_revision = revision;
                        flow.borrow_generation = borrow_generation;
                        result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
                    }
                    Err(refusal) => {
                        let flow = owner.flows.setup.flow.as_mut().expect("flow exists");
                        flow.quiz_packet = None;
                        fail_borrow(flow, refusal);
                        let reply = flow.outcome;
                        result_for(flow, reply, now_ms)
                    }
                }
            } else if matches!(pending.outcome, 3 | 4) {
                flow.phase = if pending.outcome == 4 {
                    Phase::Confirmed
                } else {
                    Phase::Exhausted
                };
                flow.quiz_protected = false;
                flow.quiz_chosen = false;
                flow.quiz_packet = None;
                flow.pending_work = VAULT_SETUP_WORK_NONE;
                flow.quiz_generation = pending.generation;
                flow.quiz_round = pending.index + 1;
                flow.quiz_tries_left = pending.remaining;
                flow.feedback = VAULT_SETUP_FEEDBACK_NONE;
                flow.action = if covered {
                    0
                } else {
                    VAULT_SETUP_ACTION_PROMPT
                };
                flow.bump();
                result_for(flow, VAULT_SETUP_OUTCOME_NONE, now_ms)
            } else {
                fail(
                    flow,
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                );
                result_for(flow, VAULT_SETUP_OUTCOME_STORAGE, now_ms)
            }
        }
        AfterErase::Terminal { .. } => {
            flow.after_erase = AfterErase::None;
            flow.quiz_cleanup_clean = flow.quiz_cleanup_clean && report.clean;
            flow.issue_next_terminal();
            let reply = flow.outcome;
            result_for(flow, reply, now_ms)
        }
    }
}
