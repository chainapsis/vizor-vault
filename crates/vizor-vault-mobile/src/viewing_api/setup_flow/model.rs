use super::*;

#[derive(Clone, Copy, Debug)]
pub(super) struct CleanupDeadline {
    pub(super) base_ms: u64,
    pub(super) grace_until_ms: Option<u64>,
    pub(super) last_attempt_ms: u64,
}

impl CleanupDeadline {
    pub(super) fn new(now_ms: u64, base_ms: u64) -> Self {
        Self {
            base_ms,
            grace_until_ms: None,
            last_attempt_ms: now_ms,
        }
    }

    pub(super) fn due_ms(&self) -> u64 {
        self.grace_until_ms.unwrap_or(self.base_ms)
    }

    pub(super) fn due(&self, now_ms: u64) -> bool {
        now_ms >= self.due_ms()
    }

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

/// The one setup snapshot. It names only numbers and has no secret field.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultSetupSnapshot {
    pub ticket: u64,
    pub phase: u32,
    pub action: u32,
    pub revision: u32,
    pub outcome: u32,
    pub mode: u32,
    pub method: u32,
    pub feedback: u32,
    pub round: u32,
    pub tries_left: u32,
    pub quiz_end: u32,
    pub cleanup: u32,
    pub refusal: u32,
    pub flags: u32,
    pub saving_revision: u32,
    pub reserved: u32,
    /// 0 = run the action now; above 0 = wait this many ms, then send WAKE.
    pub retry_delay_ms: u64,
    pub public_phase: u32,
    pub public_revision: u32,
    pub permitted_actions: u32,
}

/// One ordered worker step. `bytes` is the bounded input for this step: the
/// forty-eight word indices, the twenty-two quiz packet, or save handles.
/// Native wipes the buffer after it writes its own copy.
#[repr(C)]
pub struct VaultSetupWork {
    pub status: VaultNativeStatus,
    pub work: u32,
    pub revision: u32,
    pub reserved: u32,
    pub bytes: VaultMobileBuffer,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Phase {
    Choice,
    Credential,
    Introduction,
    WordsReady,
    QuizReady,
    Exhausted,
    Confirmed,
    Saving,
    RestoreInput,
    Completed,
    Cancelled,
    CancelledAfterBackupExhaustion,
    Failed,
}

impl Phase {
    pub(super) fn public(self) -> u32 {
        match self {
            Self::Choice => VAULT_SETUP_PHASE_CHOICE,
            Self::Credential => VAULT_SETUP_PHASE_CREDENTIAL,
            Self::Introduction => VAULT_SETUP_PHASE_INTRODUCTION,
            Self::WordsReady => VAULT_SETUP_PHASE_WORDS_READY,
            Self::QuizReady => VAULT_SETUP_PHASE_QUIZ_READY,
            Self::Exhausted => VAULT_SETUP_PHASE_EXHAUSTED,
            Self::Confirmed => VAULT_SETUP_PHASE_CONFIRMED,
            Self::Saving => VAULT_SETUP_PHASE_SAVING,
            Self::RestoreInput => VAULT_SETUP_PHASE_RESTORE_INPUT,
            Self::Completed => VAULT_SETUP_PHASE_COMPLETED,
            Self::Cancelled => VAULT_SETUP_PHASE_CANCELLED,
            Self::CancelledAfterBackupExhaustion => {
                VAULT_SETUP_PHASE_CANCELLED_AFTER_BACKUP_EXHAUSTION
            }
            Self::Failed => VAULT_SETUP_PHASE_FAILED,
        }
    }

    pub(super) fn terminal(self) -> bool {
        matches!(
            self,
            Self::Completed | Self::Cancelled | Self::CancelledAfterBackupExhaustion | Self::Failed
        )
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum RevokeReason {
    User,
    Lock,
    Background,
    Destroy,
    Expired,
    Capture,
    Exposure,
}

impl RevokeReason {
    pub(super) fn cause(self) -> u32 {
        match self {
            Self::User | Self::Destroy => SETUP_CAUSE_CANCELLED,
            Self::Lock | Self::Background | Self::Expired => SETUP_CAUSE_INTERRUPTED,
            Self::Capture => SETUP_CAUSE_CAPTURE,
            Self::Exposure => SETUP_CAUSE_EXPOSURE,
        }
    }

    pub(super) fn refusal(self) -> u32 {
        match self {
            Self::User => VAULT_SETUP_REFUSAL_NONE,
            Self::Expired => VAULT_SETUP_REFUSAL_EXPIRED,
            Self::Lock | Self::Background | Self::Destroy => VAULT_SETUP_REFUSAL_INACTIVE,
            Self::Capture => VAULT_SETUP_REFUSAL_SCREEN_CAPTURE,
            Self::Exposure => VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE,
        }
    }

    pub(super) fn outcome(self) -> u32 {
        match self {
            Self::User => VAULT_SETUP_OUTCOME_CANCELLED,
            Self::Expired => VAULT_SETUP_OUTCOME_EXPIRED,
            Self::Lock | Self::Background | Self::Destroy => VAULT_SETUP_OUTCOME_INTERRUPTED,
            Self::Capture => VAULT_SETUP_OUTCOME_SCREEN_CAPTURE,
            Self::Exposure => VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE,
        }
    }
}

pub(super) struct SaveState {
    pub(super) step: u32,
    pub(super) deadline_ms: u64,
    pub(super) retry_at_ms: u64,
    pub(super) retry_delay_ms: u64,
    pub(super) staged_handle: Zeroizing<Vec<u8>>,
    pub(super) identity: Zeroizing<Vec<u8>>,
    pub(super) authorization: Zeroizing<Vec<u8>>,
    pub(super) cancel_reason: Option<RevokeReason>,
    pub(super) committed: bool,
    pub(super) commit_started: bool,
    pub(super) bound: bool,
    pub(super) bind_attempted: bool,
    pub(super) bound_identity: Zeroizing<Vec<u8>>,
}

impl SaveState {
    pub(super) fn new(deadline_ms: u64, authorization: Zeroizing<Vec<u8>>) -> Self {
        Self {
            step: VAULT_SETUP_WORK_SAVE_PREPARE,
            deadline_ms,
            retry_at_ms: 0,
            retry_delay_ms: RETRY_FIRST_MS,
            staged_handle: Zeroizing::new(Vec::new()),
            identity: Zeroizing::new(Vec::new()),
            authorization,
            cancel_reason: None,
            committed: false,
            commit_started: false,
            bound: false,
            bind_attempted: false,
            bound_identity: Zeroizing::new(Vec::new()),
        }
    }

    pub(super) fn clear_secrets(&mut self) {
        self.staged_handle.zeroize();
        self.authorization.zeroize();
        self.identity.zeroize();
        self.bound_identity.zeroize();
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum TerminalStep {
    ReleaseGrant,
    ReleaseStaged,
    RetireBiometric,
    Retire,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum AfterErase {
    None,
    WordsReleased,
    Suspended,
    QuizAdvance,
    Terminal {
        phase: Phase,
        outcome: u32,
        refusal: u32,
    },
}

#[derive(Clone, PartialEq, Eq)]
pub(super) struct PendingQuiz {
    pub(super) outcome: u32,
    pub(super) index: u32,
    pub(super) remaining: u32,
    pub(super) generation: u64,
    pub(super) packet: Zeroizing<Vec<u8>>,
    pub(super) correct: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum EntryKind {
    EmptyStore,
    Addition([u8; 8]),
}

/// The one setup parent. No token, index or credential value is stored except
/// zeroizing handles for the current work step.
pub(super) struct SetupFlow {
    pub(super) ticket: u64,
    pub(super) mode: u32,
    pub(super) phase: Phase,
    pub(super) revision: u32,
    pub(super) generation: u64,
    pub(super) action: u32,
    pub(super) outcome: u32,
    pub(super) refusal: u32,
    pub(super) unacked: bool,
    pub(super) resend: bool,
    pub(super) now_ms: u64,
    pub(super) method: u32,
    pub(super) use_biometrics: bool,
    pub(super) chosen_method: u32,
    pub(super) chosen_biometrics: bool,
    pub(super) credential_choice: Option<(u32, bool)>,
    pub(super) credential_accepted: bool,
    pub(super) credential_rewound: bool,
    pub(super) authorization: Zeroizing<Vec<u8>>,
    pub(super) child_ticket: Option<u64>,
    pub(super) quiz_round: u32,
    pub(super) quiz_tries_left: u32,
    pub(super) quiz_generation: u64,
    pub(super) quiz_end: u32,
    pub(super) quiz_cleanup_clean: bool,
    pub(super) quiz_protected: bool,
    pub(super) quiz_chosen: bool,
    pub(super) pending_quiz: Option<PendingQuiz>,
    pub(super) covered: bool,
    pub(super) suspended_revision: Option<u32>,
    pub(super) suspended_phase: Option<Phase>,
    pub(super) released_words_revision: Option<u32>,
    pub(super) delivered_words_revision: Option<u32>,
    pub(super) delivered_quiz_revision: Option<u32>,
    pub(super) borrow_generation: u64,
    pub(super) borrow_revision: u32,
    pub(super) pending_work: u32,
    pub(super) quiz_packet: Option<Zeroizing<Vec<u8>>>,
    pub(super) awaiting_erase: bool,
    pub(super) after_erase: AfterErase,
    pub(super) save: Option<SaveState>,
    pub(super) saved_committed: bool,
    /// An in-flight commit or acknowledgement whose reply may still prove a
    /// durable change after the flow already ended uncertain. Only the step
    /// and action revision are kept; it holds no secret.
    pub(super) late_save: Option<(u32, u32)>,
    pub(super) late_stage_revision: Option<u32>,
    pub(super) terminal_plan: VecDeque<TerminalStep>,
    pub(super) terminal_grant: Option<Zeroizing<Vec<u8>>>,
    pub(super) terminal_staged: Option<Zeroizing<Vec<u8>>>,
    pub(super) terminal_identity: Option<Zeroizing<Vec<u8>>>,
    pub(super) terminal_deadline: Option<CleanupDeadline>,
    pub(super) terminal_retry_at_ms: u64,
    pub(super) terminal_retry_delay_ms: u64,
    pub(super) terminal_late_announced: bool,
    pub(super) terminal_final_announced: bool,
    pub(super) terminal_fallback: Option<(Phase, u32, u32)>,
    pub(super) terminal_reason: Option<RevokeReason>,
    pub(super) commit_taken: bool,
    pub(super) work_issued: Option<u32>,
    // The Android worker borrows OS inputs only. Keep the grant and mutation
    // handle here until the exact work claim is consumed or superseded.
    pub(super) save_claim: Option<(u32, Zeroizing<Vec<u8>>)>,
    pub(super) input: RecoveryInput,
    pub(super) feedback: u32,
    pub(super) cleanup: u32,
    pub(super) retired: bool,
    pub(super) saving_revision: u32,
    pub(super) entry: EntryKind,
    pub(super) addition_result: u32,
    pub(super) addition_pending: Option<([u8; 8], bool, bool)>,
}

impl SetupFlow {
    pub(super) fn new(
        ticket: u64,
        mode: u32,
        now_ms: u64,
        generation: u64,
        entry: EntryKind,
    ) -> Self {
        Self {
            ticket,
            mode,
            phase: Phase::Choice,
            revision: 1,
            generation,
            action: VAULT_SETUP_ACTION_PROMPT,
            outcome: VAULT_SETUP_OUTCOME_NONE,
            refusal: VAULT_SETUP_REFUSAL_NONE,
            unacked: true,
            resend: false,
            now_ms,
            method: VAULT_SETUP_METHOD_PIN,
            use_biometrics: false,
            chosen_method: VAULT_SETUP_METHOD_PIN,
            chosen_biometrics: false,
            credential_choice: None,
            credential_accepted: false,
            credential_rewound: false,
            authorization: Zeroizing::new(Vec::new()),
            child_ticket: None,
            quiz_round: 0,
            quiz_tries_left: 0,
            quiz_generation: 0,
            quiz_end: SETUP_CAUSE_NONE,
            quiz_cleanup_clean: true,
            quiz_protected: false,
            quiz_chosen: false,
            pending_quiz: None,
            covered: false,
            suspended_revision: None,
            suspended_phase: None,
            released_words_revision: None,
            delivered_words_revision: None,
            delivered_quiz_revision: None,
            borrow_generation: 0,
            borrow_revision: 0,
            pending_work: VAULT_SETUP_WORK_NONE,
            quiz_packet: None,
            awaiting_erase: false,
            after_erase: AfterErase::None,
            save: None,
            saved_committed: false,
            late_save: None,
            late_stage_revision: None,
            terminal_plan: VecDeque::new(),
            terminal_grant: None,
            terminal_staged: None,
            terminal_identity: None,
            terminal_deadline: None,
            terminal_retry_at_ms: 0,
            terminal_retry_delay_ms: RETRY_FIRST_MS,
            terminal_late_announced: false,
            terminal_final_announced: false,
            terminal_fallback: None,
            terminal_reason: None,
            commit_taken: false,
            work_issued: None,
            save_claim: None,
            input: RecoveryInput::default(),
            feedback: VAULT_SETUP_FEEDBACK_NONE,
            cleanup: 0,
            retired: false,
            saving_revision: 0,
            entry,
            addition_result: 0,
            addition_pending: None,
        }
    }

    pub(super) fn active(&self) -> bool {
        !self.phase.terminal()
    }

    pub(super) fn pending_effect(&self) -> bool {
        self.action != 0 || self.unacked || self.resend
    }

    pub(super) fn bump(&mut self) {
        self.save_claim = None;
        self.revision = self.revision.saturating_add(1).max(1);
        self.unacked = true;
        self.generation = self.generation.wrapping_add(1);
    }

    pub(super) fn advance(&mut self, phase: Phase, action: u32) {
        self.phase = phase;
        self.action = action;
        self.work_issued = None;
        self.bump();
    }

    pub(super) fn capture_terminal_secrets(&mut self, outcome: u32, previous_action: u32) {
        self.save_claim = None;
        self.terminal_plan.clear();
        self.terminal_grant = None;
        self.terminal_staged = None;
        self.terminal_identity = None;
        self.terminal_deadline = None;
        self.terminal_retry_at_ms = 0;
        self.terminal_retry_delay_ms = RETRY_FIRST_MS;
        self.terminal_late_announced = false;
        self.terminal_final_announced = false;
        self.terminal_fallback = None;
        let was_work_issued = self.work_issued;
        self.work_issued = None;
        let saved_reason = self.save.as_ref().and_then(|save| save.cancel_reason);
        if outcome == VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN {
            self.terminal_fallback = Some(match saved_reason {
                Some(RevokeReason::User) => (
                    Phase::Cancelled,
                    VAULT_SETUP_OUTCOME_CANCELLED,
                    VAULT_SETUP_REFUSAL_NONE,
                ),
                Some(reason) => (Phase::Failed, reason.outcome(), reason.refusal()),
                None => (
                    Phase::Failed,
                    VAULT_SETUP_OUTCOME_STORAGE,
                    VAULT_SETUP_REFUSAL_STORAGE,
                ),
            });
        }
        if let EntryKind::Addition(attempt) = self.entry
            && outcome != VAULT_SETUP_OUTCOME_COMPLETED
            && self.addition_result == 0
        {
            let lock_reason = self.terminal_reason == Some(RevokeReason::Lock);
            let allow_renew = !lock_reason
                && outcome == VAULT_SETUP_OUTCOME_CANCELLED
                && self.quiz_cleanup_clean
                && matches!(self.quiz_end, SETUP_CAUSE_NONE | SETUP_CAUSE_CANCELLED);
            self.addition_pending = Some((attempt, allow_renew, lock_reason));
        }
        if outcome == VAULT_SETUP_OUTCOME_COMPLETED {
            self.authorization.zeroize();
            if let Some(mut save) = self.save.take() {
                save.clear_secrets();
            }
            self.terminal_plan.push_back(TerminalStep::Retire);
            return;
        }
        let mut grant = std::mem::take(&mut self.authorization);
        let mut staged = Zeroizing::new(Vec::new());
        let mut bound_identity = Zeroizing::new(Vec::new());
        let retire_bound = outcome != VAULT_SETUP_OUTCOME_COMPLETED;
        let defer_retire_until_proved_not_written =
            outcome == VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN;
        let _ = previous_action;
        if let Some(mut save) = self.save.take() {
            if save.step == VAULT_SETUP_WORK_SAVE_STAGE && was_work_issued.is_some() {
                self.late_stage_revision = Some(self.revision);
            }
            if grant.is_empty() && !save.authorization.is_empty() {
                grant = std::mem::take(&mut save.authorization);
            }
            if !save.staged_handle.is_empty() {
                staged = std::mem::take(&mut save.staged_handle);
            }
            if (save.bound || save.bind_attempted)
                && retire_bound
                && !save.bound_identity.is_empty()
            {
                bound_identity = std::mem::take(&mut save.bound_identity);
            }
            save.clear_secrets();
        }
        if !grant.is_empty() {
            self.terminal_grant = Some(grant);
            self.terminal_plan.push_back(TerminalStep::ReleaseGrant);
        } else {
            grant.zeroize();
        }
        if !staged.is_empty() {
            self.terminal_staged = Some(staged);
            self.terminal_plan.push_back(TerminalStep::ReleaseStaged);
        } else {
            staged.zeroize();
        }
        if !bound_identity.is_empty() {
            self.terminal_identity = Some(bound_identity);
            if !defer_retire_until_proved_not_written {
                self.terminal_plan.push_back(TerminalStep::RetireBiometric);
            }
        } else {
            bound_identity.zeroize();
        }
        self.terminal_plan.push_back(TerminalStep::Retire);
    }

    pub(super) fn issue_next_terminal(&mut self) {
        self.pending_work = VAULT_SETUP_WORK_NONE;
        let Some(step) = self.terminal_plan.pop_front() else {
            self.action = 0;
            self.unacked = false;
            return;
        };
        self.work_issued = None;
        self.terminal_retry_at_ms = 0;
        self.terminal_retry_delay_ms = RETRY_FIRST_MS;
        self.terminal_late_announced = false;
        self.terminal_final_announced = false;
        match step {
            TerminalStep::ReleaseGrant => {
                self.action = VAULT_SETUP_ACTION_WORK;
                self.pending_work = VAULT_SETUP_WORK_RELEASE_GRANT;
                self.terminal_deadline = Some(CleanupDeadline::new(
                    self.now_ms,
                    self.now_ms.saturating_add(CLEANUP_TIMEOUT_MS),
                ));
            }
            TerminalStep::ReleaseStaged => {
                self.action = VAULT_SETUP_ACTION_WORK;
                self.pending_work = VAULT_SETUP_WORK_SAVE_RELEASE;
                self.terminal_deadline = Some(CleanupDeadline::new(
                    self.now_ms,
                    self.now_ms.saturating_add(CLEANUP_TIMEOUT_MS),
                ));
            }
            TerminalStep::RetireBiometric => {
                self.action = VAULT_SETUP_ACTION_WORK;
                self.pending_work = VAULT_SETUP_WORK_BIOMETRIC_RETIRE;
                self.terminal_deadline = Some(CleanupDeadline::new(
                    self.now_ms,
                    self.now_ms.saturating_add(CLEANUP_TIMEOUT_MS),
                ));
            }
            TerminalStep::Retire => {
                if let Some(mut identity) = self.terminal_identity.take() {
                    identity.zeroize();
                }
                self.action = VAULT_SETUP_ACTION_RETIRE;
                self.terminal_deadline = None;
            }
        }
        self.unacked = true;
        self.revision = self.revision.saturating_add(1).max(1);
        self.generation = self.generation.wrapping_add(1);
    }

    pub(super) fn settle(&mut self, phase: Phase, outcome: u32, refusal: u32, action: u32) {
        self.save_claim = None;
        let was_terminal = self.phase.terminal();
        let previous_action = self.action;
        self.phase = phase;
        self.outcome = outcome;
        self.refusal = refusal;
        self.action = 0;
        self.pending_work = VAULT_SETUP_WORK_NONE;
        self.quiz_packet = None;
        self.pending_quiz = None;
        self.awaiting_erase = false;
        self.after_erase = AfterErase::None;
        self.input.clear();
        if phase.terminal() && !was_terminal {
            self.capture_terminal_secrets(outcome, previous_action);
        } else {
            self.authorization.zeroize();
            if let Some(mut save) = self.save.take() {
                save.clear_secrets();
            }
        }
        if phase.terminal() {
            self.suspended_revision = None;
            self.suspended_phase = None;
            self.released_words_revision = None;
            self.quiz_protected = false;
            self.covered = false;
            // Every terminal transition erases the recovery phrase draft.
            crate::vault_api::setup_draft_reset();
            if action == VAULT_SETUP_ACTION_SECRET_ERASE {
                self.action = VAULT_SETUP_ACTION_SECRET_ERASE;
                self.unacked = true;
                self.revision = self.revision.saturating_add(1).max(1);
                self.generation = self.generation.wrapping_add(1);
            } else {
                self.issue_next_terminal();
            }
        } else {
            self.action = action;
            self.unacked = action != 0;
            self.work_issued = None;
            self.revision = self.revision.saturating_add(1).max(1);
            self.generation = self.generation.wrapping_add(1);
        }
    }

    pub(super) fn complete_saved(&mut self) {
        self.save_claim = None;
        if let Some(save) = self.save.as_mut() {
            save.committed = true;
            save.clear_secrets();
        }
        self.save = None;
        self.late_save = None;
        self.late_stage_revision = None;
        self.saved_committed = true;
        self.settle(
            Phase::Completed,
            VAULT_SETUP_OUTCOME_COMPLETED,
            VAULT_SETUP_REFUSAL_NONE,
            VAULT_SETUP_ACTION_RETIRE,
        );
        self.cleanup = 0;
    }

    /// Flutter continuation commands only. Native ACKs, biometric work and
    /// borrowed word/quiz operations always use the exact worker revision.
    fn permitted_actions(&self) -> u32 {
        if self.phase.terminal() || self.retired {
            return 0;
        }
        if self.suspended_revision.is_some() {
            return 1 << VAULT_SETUP_COMMAND_RESUME_DISPLAY;
        }
        let command = match self.phase {
            Phase::Choice => VAULT_SETUP_COMMAND_CHOOSE_METHOD,
            Phase::Introduction => VAULT_SETUP_COMMAND_REVEAL_WORDS,
            Phase::Exhausted => VAULT_SETUP_COMMAND_SHOW_WORDS_AGAIN,
            Phase::WordsReady if self.released_words_revision == Some(self.revision) => {
                VAULT_SETUP_COMMAND_BEGIN_QUIZ
            }
            Phase::Confirmed => VAULT_SETUP_COMMAND_SAVE,
            _ => return 0,
        };
        1 << command
    }

    pub(super) fn snapshot(&self, borrow_open: bool) -> VaultSetupSnapshot {
        let mut flags = 0;
        if self.covered || self.suspended_revision.is_some() {
            flags |= VAULT_SETUP_FLAG_SUSPENDED;
        }
        if self.quiz_protected {
            flags |= VAULT_SETUP_FLAG_QUIZ_PROTECTED;
        }
        if self.released_words_revision == Some(self.revision)
            && self.released_words_revision.is_some()
        {
            flags |= VAULT_SETUP_FLAG_WORDS_RELEASED;
        }
        if self.input.active() {
            flags |= VAULT_SETUP_FLAG_INPUT_ACTIVE;
        }
        if self.use_biometrics {
            flags |= VAULT_SETUP_FLAG_BIOMETRICS;
        }
        if self.credential_accepted {
            flags |= VAULT_SETUP_FLAG_CREDENTIAL_ACCEPTED;
        }
        if self.credential_rewound {
            flags |= VAULT_SETUP_FLAG_CREDENTIAL_REWOUND;
        }
        if borrow_open {
            flags |= VAULT_SETUP_FLAG_BORROW_OPEN;
        }
        if self.saved_committed {
            flags |= VAULT_SETUP_FLAG_SAVE_COMMITTED;
        }
        if self.retired {
            flags |= VAULT_SETUP_FLAG_RETIRED;
        }
        if self.addition_result == VAULT_SETUP_FLAG_ADDITION_RENEWED {
            flags |= VAULT_SETUP_FLAG_ADDITION_RENEWED;
        }
        if self.addition_result == VAULT_SETUP_FLAG_ADDITION_LOCKED {
            flags |= VAULT_SETUP_FLAG_ADDITION_LOCKED;
        }
        VaultSetupSnapshot {
            ticket: self.ticket,
            phase: self.phase.public(),
            action: self.action,
            revision: self.revision,
            outcome: self.outcome,
            mode: self.mode,
            method: if self.phase == Phase::Choice {
                self.chosen_method
            } else {
                self.method
            },
            feedback: self.feedback,
            round: if self.phase == Phase::QuizReady {
                self.quiz_round
            } else {
                0
            },
            tries_left: if self.phase == Phase::QuizReady {
                self.quiz_tries_left
            } else {
                0
            },
            quiz_end: self.quiz_end,
            cleanup: self.cleanup,
            refusal: self.refusal,
            flags,
            saving_revision: self.saving_revision,
            reserved: 0,
            retry_delay_ms: self.retry_remaining(),
            public_phase: self.phase.public(),
            public_revision: self.revision,
            permitted_actions: self.permitted_actions(),
        }
    }

    pub(super) fn retry_remaining(&self) -> u64 {
        let target = if self.active() {
            self.save.as_ref().map_or(0, |save| save.retry_at_ms)
        } else {
            self.terminal_retry_at_ms
        };
        target.saturating_sub(self.now_ms)
    }

    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        if self.active() {
            let save = self.save.as_ref()?;
            if now_ms >= save.deadline_ms {
                return None;
            }
            let deadline = save.deadline_ms - now_ms;
            if save.retry_at_ms > now_ms {
                Some(deadline.min(save.retry_at_ms - now_ms))
            } else {
                Some(deadline)
            }
        } else {
            let deadline = self.terminal_deadline.as_ref()?;
            let due = deadline.due_ms();
            if now_ms >= due {
                return None;
            }
            if self.action == 0 && self.terminal_retry_at_ms > now_ms {
                Some((self.terminal_retry_at_ms - now_ms).min(due - now_ms))
            } else {
                Some(due - now_ms)
            }
        }
    }
}

#[derive(Default)]
pub(crate) struct SetupFlows {
    pub(super) flow: Option<SetupFlow>,
    pub(super) generation: u64,
    pub(super) fault_owed: bool,
    /// Owner-level state for the deferred addition decision. It survives the
    /// flow retiring and ending its ticket, so a successor begin is refused
    /// BUSY until the worker result arrives.
    pub(super) addition: ReleaseState,
    pub(super) addition_ticket: Option<u64>,
}

impl SetupFlows {
    pub(in crate::viewing_api) fn busy(&self) -> bool {
        self.flow.as_ref().is_some_and(SetupFlow::active) || self.addition_running()
    }

    pub(in crate::viewing_api) fn addition_running(&self) -> bool {
        self.addition.running()
    }

    pub(in crate::viewing_api) fn pending_effect(&self) -> bool {
        self.flow.as_ref().is_some_and(SetupFlow::pending_effect)
    }

    pub(in crate::viewing_api) fn wake(&self, now_ms: u64) -> Option<u64> {
        let flow_wake = self.flow.as_ref().and_then(|flow| flow.wake(now_ms));
        let addition_wake = self
            .addition
            .running()
            .then(|| self.addition.pending_wait_ms(now_ms));
        match (flow_wake, addition_wake) {
            (Some(left), Some(right)) => Some(left.min(right)),
            (Some(left), None) => Some(left),
            (None, Some(right)) => Some(right),
            (None, None) => None,
        }
    }

    pub(in crate::viewing_api) fn observe(
        &mut self,
        words: &mut WordBorrows,
        event: AutoLockEvent,
        now_ms: u64,
        lock: bool,
    ) {
        if event == AutoLockEvent::Wake
            && !lock
            && self.addition.on_wake(now_ms)
            && let Some(flow) = self.flow.as_mut()
        {
            flow.unacked = true;
        }
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        if !flow.active() {
            return;
        }
        flow.now_ms = now_ms;
        let reason = match event {
            AutoLockEvent::Background => Some(if lock {
                RevokeReason::Lock
            } else {
                RevokeReason::Background
            }),
            AutoLockEvent::Inactive | AutoLockEvent::LockNow => lock.then_some(RevokeReason::Lock),
            AutoLockEvent::Active | AutoLockEvent::Admission | AutoLockEvent::Wake => {
                lock.then_some(RevokeReason::Lock)
            }
        };
        if let Some(reason) = reason {
            revoke(flow, words, reason, now_ms);
        }
    }

    #[cfg(any(test, target_os = "android"))]
    pub(in crate::viewing_api) fn undelivered(&mut self) {
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        if flow.active() || flow.action != 0 {
            flow.resend = true;
        }
    }

    pub(in crate::viewing_api) fn follow(&mut self, now_ms: u64) -> bool {
        let Some(flow) = self.flow.as_mut() else {
            return false;
        };
        flow.now_ms = now_ms;
        if !flow.active() {
            let deadline_due = flow
                .terminal_deadline
                .as_ref()
                .is_some_and(|deadline| deadline.due(now_ms));
            if flow.action == 0
                && flow.pending_work != VAULT_SETUP_WORK_NONE
                && flow.terminal_retry_at_ms > 0
                && (now_ms >= flow.terminal_retry_at_ms || deadline_due)
            {
                if deadline_due && flow.terminal_late_announced && flow.terminal_final_announced {
                    terminal_uncertain_flow(flow, now_ms);
                    self.fault_owed = true;
                } else if deadline_due {
                    flow.terminal_retry_at_ms = 0;
                    flow.action = VAULT_SETUP_ACTION_WORK;
                    flow.unacked = true;
                    flow.work_issued = None;
                    if flow.terminal_late_announced {
                        // One final attempt when the grace budget ends.
                        flow.terminal_final_announced = true;
                    } else {
                        // One late attempt after a deadline that passed while
                        // the process slept keeps the same action revision.
                        flow.terminal_late_announced = true;
                    }
                } else {
                    flow.terminal_retry_at_ms = 0;
                    flow.action = VAULT_SETUP_ACTION_WORK;
                    flow.unacked = true;
                    flow.work_issued = None;
                    flow.revision = flow.revision.saturating_add(1).max(1);
                    flow.generation = flow.generation.wrapping_add(1);
                }
            }
            let resend = std::mem::take(&mut flow.resend);
            return resend || flow.pending_effect();
        }
        flow.now_ms = now_ms;
        let mut terminal_reason = None;
        let mut retired_late = None;
        let mut complete_now = false;
        if let Some(save) = flow.save.as_mut() {
            let deadline_passed = now_ms >= save.deadline_ms;
            if deadline_passed && save.committed {
                complete_now = true;
            } else if deadline_passed {
                let reason = *save.cancel_reason.get_or_insert(RevokeReason::Expired);
                save.retry_at_ms = 0;
                if save.step < VAULT_SETUP_WORK_SAVE_COMMIT
                    || (save.step == VAULT_SETUP_WORK_SAVE_COMMIT && !save.commit_started)
                {
                    terminal_reason = Some(reason);
                } else {
                    retired_late = Some((save.step, flow.revision));
                }
            } else if save.retry_at_ms > 0 && now_ms >= save.retry_at_ms && flow.action == 0 {
                save.retry_at_ms = 0;
                if save.committed && save.cancel_reason.is_some() {
                    // Never send an acknowledged durable write through SAVE_RELEASE.
                    complete_now = true;
                } else if let Some(reason) = save.cancel_reason {
                    terminal_reason = Some(reason);
                } else {
                    flow.action = VAULT_SETUP_ACTION_WORK;
                    flow.pending_work = save.step;
                    flow.work_issued = None;
                    flow.bump();
                }
            }
        }
        if complete_now {
            flow.complete_saved();
        } else if let Some(reason) = terminal_reason {
            terminal_after_deadline(flow, reason);
        } else if let Some(late) = retired_late {
            flow.settle(
                Phase::Failed,
                VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
                VAULT_SETUP_REFUSAL_STORAGE,
                VAULT_SETUP_ACTION_RETIRE,
            );
            flow.cleanup = 2;
            flow.late_save = Some(late);
        }
        flow.resend || flow.pending_effect()
    }
}
