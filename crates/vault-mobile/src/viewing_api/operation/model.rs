use super::*;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultCredentialSnapshot {
    /// Credential flow ticket (native work ticket); zero for an unknown ticket.
    pub ticket: u64,
    /// Ordered `VAULT_CREDENTIAL_ACTION_*` bits. Zero after acknowledgement or
    /// while waiting for the user or a worker result.
    pub action: u32,
    /// Action revision acknowledged by `vault_credential_ack_action`. Older
    /// acknowledgements are ignored.
    pub revision: u32,
    /// `VAULT_CREDENTIAL_OUTCOME_*`: zero while active, then one explicit code.
    pub outcome: u32,
    /// `VAULT_CREDENTIAL_FLAG_*`; RELEASE_PENDING means outcome is not final.
    pub flags: u32,
    /// 0 = run the action now; above 0 = wait this many ms, then send WAKE.
    pub retry_delay_ms: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultCredentialPrompt {
    pub purpose: u32,
    pub method: u32,
    pub feedback: u32,
    pub reserved: u32,
    pub delay_ms: u64,
}

#[repr(C)]
pub struct VaultCredentialWork {
    pub status: VaultNativeStatus,
    pub work: u32,
    pub revision: u32,
    pub reserved: u32,
    pub bytes: VaultMobileBuffer,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(super) enum Phase {
    Policy,
    Root,
    Prompt,
    Probe,
    Biometric,
    RetireBiometric,
    Commit,
    RemoveEnrollment,
    Ack,
    Terminal,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(in crate::viewing_api) struct PolicyState {
    pub(super) enrolled: bool,
    pub(super) signing_policy: u32,
}

impl PolicyState {
    pub(super) fn decode(bytes: &[u8]) -> Option<Self> {
        if bytes.len() != 2 {
            return None;
        }
        let enrolled = match bytes[0] {
            0 => false,
            1 => true,
            _ => return None,
        };
        let policy = u32::from(bytes[1]);
        if !matches!(
            policy,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL
                | VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS
        ) {
            return None;
        }
        // An enrolled second factor cannot be enabled without an enrollment.
        if !enrolled && policy != VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL {
            return None;
        }
        Some(Self {
            enrolled,
            signing_policy: policy,
        })
    }
}

pub(super) fn reauthorize_kind(kind: u32) -> bool {
    matches!(
        kind,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            | VAULT_CREDENTIAL_KIND_PHRASE_VIEW
            | VAULT_CREDENTIAL_KIND_NETWORK_SWITCH
    )
}

pub(super) fn verification_intent_nonempty(intent: &[u8]) -> bool {
    intent.len() == 32 && intent.iter().any(|byte| *byte != 0)
}

/// The factor rule belongs to the protected intent, not to a caller-chosen
/// kind. A phrase intent can never be reduced to the signing policy. The
/// 32-byte verification intents have no tag, so their kind selects the same
/// account/signing policy rule.
pub(super) fn intent_biometric_purpose(kind: u32, intent: &[u8]) -> Option<u32> {
    match kind {
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            if intent.len() == 33 && matches!(intent[0], 1..=3) =>
        {
            Some(VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING)
        }
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            if (intent.len() == 33 && intent[0] == 6) || verification_intent_nonempty(intent) =>
        {
            Some(VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT)
        }
        VAULT_CREDENTIAL_KIND_PHRASE_VIEW if intent.len() == 33 && intent[0] == 4 => {
            Some(VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE)
        }
        VAULT_CREDENTIAL_KIND_NETWORK_SWITCH if verification_intent_nonempty(intent) => {
            Some(VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT)
        }
        _ => None,
    }
}

pub(super) fn simple_biometric_purpose(kind: u32) -> u32 {
    match kind {
        VAULT_CREDENTIAL_KIND_UNLOCK | VAULT_CREDENTIAL_KIND_CHANGE => {
            VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK
        }
        VAULT_CREDENTIAL_KIND_DELETE => VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE,
        _ => VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE,
    }
}

/// The one biometric decision table, matching SECURITY.md.
///
/// - Signing and account reveal follow the per-vault signing policy.
/// - Phrase viewing, deletion and unlock require the enrolled factor whenever
///   one is enrolled, regardless of the signing policy.
/// - Setup has no second factor here; its optional enrollment is a setup step.
pub(in crate::viewing_api) fn requires_biometric(purpose: u32, policy: PolicyState) -> bool {
    if !policy.enrolled {
        return false;
    }
    match purpose {
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING | VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT => {
            policy.signing_policy == VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS
        }
        VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE
        | VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK
        | VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE => true,
        _ => false,
    }
}

pub(super) fn initial_prompt_purpose(kind: u32, purpose: u32) -> Option<u32> {
    match (kind, purpose) {
        (VAULT_CREDENTIAL_KIND_UNLOCK, VAULT_CREDENTIAL_PURPOSE_UNLOCK) => {
            Some(VAULT_CREDENTIAL_PURPOSE_UNLOCK)
        }
        (VAULT_CREDENTIAL_KIND_DELETE, VAULT_CREDENTIAL_PURPOSE_DELETE) => {
            Some(VAULT_CREDENTIAL_PURPOSE_DELETE)
        }
        (VAULT_CREDENTIAL_KIND_SETUP, VAULT_CREDENTIAL_PURPOSE_SET)
        | (VAULT_CREDENTIAL_KIND_SETUP, VAULT_CREDENTIAL_PURPOSE_CONFIRM) => {
            Some(VAULT_CREDENTIAL_PURPOSE_SET)
        }
        (VAULT_CREDENTIAL_KIND_CHANGE, VAULT_CREDENTIAL_PURPOSE_CURRENT)
        | (VAULT_CREDENTIAL_KIND_CHANGE, VAULT_CREDENTIAL_PURPOSE_SET)
        | (VAULT_CREDENTIAL_KIND_CHANGE, VAULT_CREDENTIAL_PURPOSE_CONFIRM) => {
            Some(VAULT_CREDENTIAL_PURPOSE_CURRENT)
        }
        (
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            | VAULT_CREDENTIAL_KIND_PHRASE_VIEW
            | VAULT_CREDENTIAL_KIND_NETWORK_SWITCH,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        ) => Some(VAULT_CREDENTIAL_PURPOSE_AUTHORIZE),
        _ => None,
    }
}

pub(super) fn valid_work_result(status: u32) -> bool {
    matches!(
        status,
        VAULT_CREDENTIAL_WORK_RESULT_OK
            | VAULT_CREDENTIAL_WORK_RESULT_FAILED
            | VAULT_CREDENTIAL_WORK_RESULT_UNREADABLE
            | VAULT_CREDENTIAL_WORK_RESULT_UNCERTAIN
            | VAULT_CREDENTIAL_WORK_RESULT_LOST
            | VAULT_CREDENTIAL_WORK_RESULT_MISMATCH
    )
}

pub(super) fn valid_method(method: u32) -> bool {
    matches!(
        method,
        VAULT_CREDENTIAL_METHOD_PIN | VAULT_CREDENTIAL_METHOD_PASSWORD
    )
}

pub(super) fn valid_kind(kind: u32) -> bool {
    matches!(
        kind,
        VAULT_CREDENTIAL_KIND_UNLOCK
            | VAULT_CREDENTIAL_KIND_DELETE
            | VAULT_CREDENTIAL_KIND_SETUP
            | VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            | VAULT_CREDENTIAL_KIND_PHRASE_VIEW
            | VAULT_CREDENTIAL_KIND_NETWORK_SWITCH
            | VAULT_CREDENTIAL_KIND_CHANGE
    )
}

pub(super) fn kind_needs_policy(kind: u32) -> bool {
    matches!(
        kind,
        VAULT_CREDENTIAL_KIND_UNLOCK
            | VAULT_CREDENTIAL_KIND_DELETE
            | VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            | VAULT_CREDENTIAL_KIND_PHRASE_VIEW
            | VAULT_CREDENTIAL_KIND_NETWORK_SWITCH
            | VAULT_CREDENTIAL_KIND_CHANGE
    )
}

pub(super) fn wallet_kind_field(flow: &CredentialFlow) -> Vec<u8> {
    match flow.kind {
        VAULT_CREDENTIAL_KIND_UNLOCK => vec![1],
        VAULT_CREDENTIAL_KIND_DELETE => vec![5],
        VAULT_CREDENTIAL_KIND_SETUP => vec![6, 1],
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL if flow.verification_only => vec![8],
        VAULT_CREDENTIAL_KIND_NETWORK_SWITCH => vec![9],
        VAULT_CREDENTIAL_KIND_CHANGE if flow.prompt_purpose == VAULT_CREDENTIAL_PURPOSE_CURRENT => {
            vec![crate::wallet_api::ENTRY_OLD_PASSCODE]
        }
        VAULT_CREDENTIAL_KIND_CHANGE => vec![crate::wallet_api::ENTRY_NEW_PASSCODE],
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
        | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
        | VAULT_CREDENTIAL_KIND_PHRASE_VIEW => vec![7],
        _ => Vec::new(),
    }
}

pub(super) struct CredentialFlow {
    pub(super) ticket: u64,
    pub(super) kind: u32,
    pub(super) purpose: u32,
    pub(super) parent: u64,
    pub(super) method: u32,
    pub(super) phase: Phase,
    pub(super) action: u32,
    pub(super) revision: u32,
    pub(super) outcome: u32,
    pub(super) unacked: bool,
    pub(super) prompt_purpose: u32,
    pub(super) feedback: u32,
    pub(super) delay_ms: u64,
    pub(super) delay_until: u64,
    pub(super) deadline_ms: u64,
    pub(super) deadline_started: bool,
    pub(super) now_ms: u64,
    pub(super) policy: Option<PolicyState>,
    pub(super) expected_policy: Option<u32>,
    pub(super) admission_identity: Option<[u8; 17]>,
    pub(super) identity: Option<[u8; 17]>,
    pub(super) clock_boot: [u8; 16],
    pub(super) verification_only: bool,
    pub(super) biometric_purpose: u32,
    pub(super) biometric_required: bool,
    pub(super) biometric_retired: bool,
    pub(super) retire_continue: bool,
    pub(super) prepared_outcome: Option<u32>,
    pub(super) settlement_changed: bool,
    pub(super) commit_sent: bool,
    pub(super) commit_in_flight: bool,
    pub(super) retry_at_ms: u64,
    pub(super) retry_delay_ms: u64,
    pub(super) ack_timeout_dispatched: bool,
    pub(super) root: Option<Arc<Zeroizing<Vec<u8>>>>,
    pub(super) challenge_token: Option<Zeroizing<Vec<u8>>>,
    pub(super) grant: Option<Zeroizing<Vec<u8>>>,
    pub(super) post_grant_read: bool,
    pub(super) consumed_approval: Option<[u8; 33]>,
    pub(super) intent: Zeroizing<Vec<u8>>,
    pub(super) session: Zeroizing<Vec<u8>>,
    pub(super) release: ReleaseState,
    pub(super) generation: u64,
}

impl CredentialFlow {
    #[allow(clippy::too_many_arguments)]
    pub(super) fn new(
        ticket: u64,
        kind: u32,
        purpose: u32,
        parent: u64,
        method: u32,
        intent: &[u8],
        session: &[u8],
        now_ms: u64,
        expected_policy: Option<u32>,
        admission_identity: Option<[u8; 17]>,
        biometric_purpose: u32,
        clock_boot: [u8; 16],
        verification_only: bool,
    ) -> Self {
        let deadline_started = kind != VAULT_CREDENTIAL_KIND_CHANGE;
        let mut flow = Self {
            ticket,
            kind,
            purpose,
            parent,
            method,
            phase: Phase::Terminal,
            action: 0,
            revision: 0,
            outcome: VAULT_CREDENTIAL_OUTCOME_NONE,
            unacked: false,
            prompt_purpose: initial_prompt_purpose(kind, purpose)
                .unwrap_or(VAULT_CREDENTIAL_PURPOSE_UNLOCK),
            feedback: VAULT_CREDENTIAL_FEEDBACK_NONE,
            delay_ms: 0,
            delay_until: 0,
            deadline_ms: now_ms.saturating_add(FLOW_TIMEOUT_MS),
            deadline_started,
            now_ms,
            policy: None,
            expected_policy,
            admission_identity,
            identity: None,
            clock_boot,
            verification_only,
            biometric_purpose,
            biometric_required: false,
            biometric_retired: false,
            retire_continue: false,
            prepared_outcome: None,
            settlement_changed: false,
            commit_sent: false,
            commit_in_flight: false,
            retry_at_ms: 0,
            retry_delay_ms: 0,
            ack_timeout_dispatched: false,
            root: None,
            challenge_token: None,
            grant: None,
            post_grant_read: false,
            consumed_approval: None,
            intent: Zeroizing::new(intent.to_vec()),
            session: Zeroizing::new(session.to_vec()),
            release: ReleaseState::new(),
            generation: 0,
        };
        let purpose =
            initial_prompt_purpose(kind, purpose).unwrap_or(VAULT_CREDENTIAL_PURPOSE_UNLOCK);
        flow.set_prompt(purpose, VAULT_CREDENTIAL_FEEDBACK_NONE);
        flow
    }

    pub(super) fn revoke(&mut self, reason: u32) {
        self.release.remember_reason(reason);
        self.root = None;
        if let Some(previous) = self.challenge_token.as_mut() {
            previous.zeroize();
        }
        self.challenge_token = None;
        self.drop_grant();
        self.intent.zeroize();
        self.session.zeroize();
        // A running release decides the outcome and keeps the flow live; the
        // first reason is remembered and applied when the release ends.
        if self.release.running()
            || !self.active()
            || matches!(self.phase, Phase::RemoveEnrollment | Phase::Ack)
            || (self.phase == Phase::Commit && self.commit_in_flight)
        {
            return;
        }
        if self.action != VAULT_CREDENTIAL_ACTION_CANCEL {
            self.action = VAULT_CREDENTIAL_ACTION_CANCEL;
            self.retry_at_ms = 0;
            self.retry_delay_ms = 0;
            self.bump();
        }
    }

    pub(super) fn drop_grant(&mut self) {
        if let Some(token) = self.grant.take()
            && token.len() == 32
            && token.iter().any(|byte| *byte != 0)
        {
            self.release.push_grant(token);
        }
    }

    pub(super) fn note_dropped_grant(&mut self, token: &[u8]) {
        if token.len() == 32 && token.iter().any(|byte| *byte != 0) {
            self.release.push_grant(Zeroizing::new(token.to_vec()));
        }
    }

    pub(super) fn active(&self) -> bool {
        self.phase != Phase::Terminal
    }

    pub(super) fn kind_needs_identity(&self) -> bool {
        kind_needs_policy(self.kind)
    }

    pub(super) fn identity_or_expected_mismatch(&self, identity: Option<[u8; 17]>) -> bool {
        let Some(identity) = identity else {
            return false;
        };
        self.admission_identity
            .is_some_and(|expected| identity != expected)
    }

    pub(super) fn snapshot(&self) -> VaultCredentialSnapshot {
        VaultCredentialSnapshot {
            ticket: self.ticket,
            action: self.action,
            revision: self.revision,
            outcome: self.outcome,
            flags: if self.release.running() {
                VAULT_CREDENTIAL_FLAG_RELEASE_PENDING
            } else {
                0
            },
            retry_delay_ms: self.retry_remaining(),
        }
    }

    pub(super) fn retry_remaining(&self) -> u64 {
        if self.release.pending() {
            self.release.pending_wait_ms(self.now_ms)
        } else if self.active() && self.action != 0 && self.retry_at_ms > self.now_ms {
            self.retry_at_ms - self.now_ms
        } else {
            0
        }
    }

    pub(super) fn prompt(&self) -> VaultCredentialPrompt {
        VaultCredentialPrompt {
            purpose: self.prompt_purpose,
            method: self.method,
            feedback: self.feedback,
            reserved: 0,
            delay_ms: self.delay_ms,
        }
    }

    pub(in crate::viewing_api) fn pending_effect(&self) -> bool {
        self.action != 0 || self.unacked
    }

    pub(super) fn bump(&mut self) {
        self.revision = self.revision.saturating_add(1).max(1);
        self.unacked = true;
        self.generation = self.generation.wrapping_add(1);
    }

    pub(super) fn advance(&mut self, phase: Phase, action: u32) {
        self.phase = phase;
        self.action = action;
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.bump();
    }

    pub(super) fn repeat_action(&mut self, phase: Phase, action: u32, now_ms: u64) {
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

    pub(super) fn clear_due_retry(&mut self, now_ms: u64) {
        self.now_ms = now_ms;
        if self.retry_at_ms > 0 && now_ms >= self.retry_at_ms {
            self.retry_at_ms = 0;
        }
    }

    pub(super) fn next_wake(&self, now_ms: u64) -> Option<u64> {
        if self.release.running() {
            return Some(self.release.pending_wait_ms(now_ms));
        }
        if !self.active() {
            return None;
        }
        let deadline =
            (self.deadline_started && now_ms < self.deadline_ms).then(|| self.deadline_ms - now_ms);
        let retry = (self.retry_at_ms > now_ms).then(|| self.retry_at_ms - now_ms);
        match (deadline, retry) {
            (Some(left), Some(retry)) => Some(left.min(retry)),
            (Some(left), None) => Some(left),
            (None, Some(retry)) => Some(retry),
            (None, None) => None,
        }
    }

    pub(super) fn after_pin_proof(&mut self) {
        if self.kind == VAULT_CREDENTIAL_KIND_DELETE && self.identity.is_none() {
            self.complete(VAULT_CREDENTIAL_OUTCOME_STORAGE);
        } else {
            self.advance(Phase::Commit, VAULT_CREDENTIAL_ACTION_STEP);
        }
    }

    pub(super) fn set_prompt(&mut self, purpose: u32, feedback: u32) {
        self.prompt_purpose = purpose;
        self.feedback = feedback;
        self.advance(Phase::Prompt, VAULT_CREDENTIAL_ACTION_PROMPT);
    }

    pub(super) fn clear_secrets(&mut self) {
        self.root = None;
        self.release.clear_if_idle();
        self.challenge_token = None;
        self.intent.zeroize();
        self.session.zeroize();
    }

    pub(super) fn complete(&mut self, outcome: u32) -> u32 {
        if self.kind == VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            && matches!(
                outcome,
                VAULT_CREDENTIAL_OUTCOME_COMPLETED
                    | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
                    | VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
                    | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
            )
            && self.intent.len() == 33
        {
            let mut approval = [0u8; 33];
            approval.copy_from_slice(&self.intent);
            self.consumed_approval = Some(approval);
        }
        self.outcome = outcome;
        self.phase = Phase::Terminal;
        self.action = 0;
        self.retry_at_ms = 0;
        self.retry_delay_ms = 0;
        self.ack_timeout_dispatched = false;
        self.bump();
        self.clear_secrets();
        outcome
    }

    pub(super) fn expired(&self, now_ms: u64) -> bool {
        self.deadline_started && now_ms >= self.deadline_ms
    }
}

#[derive(Default)]
pub(crate) struct CredentialOperations {
    pub(super) flow: Option<CredentialFlow>,
    pub(super) resend: bool,
    pub(super) consumed_approvals: Vec<([u8; 33], u64)>,
}

impl CredentialOperations {
    pub(crate) fn biometric_prompt_pending(&self) -> bool {
        self.flow
            .as_ref()
            .is_some_and(|flow| flow.phase == Phase::Biometric)
    }

    pub(crate) fn active(&self) -> bool {
        self.flow.as_ref().is_some_and(CredentialFlow::active)
    }

    pub(crate) fn busy(&self) -> bool {
        self.flow
            .as_ref()
            .is_some_and(|flow| flow.active() || flow.release.running())
    }

    pub(super) fn current(&self, ticket: u64) -> Option<&CredentialFlow> {
        self.flow.as_ref().filter(|flow| flow.ticket == ticket)
    }

    pub(super) fn current_mut(&mut self, ticket: u64) -> Option<&mut CredentialFlow> {
        self.flow.as_mut().filter(|flow| flow.ticket == ticket)
    }

    pub(in crate::viewing_api) fn pending_effect(&self) -> bool {
        self.resend
            || self
                .flow
                .as_ref()
                .is_some_and(CredentialFlow::pending_effect)
    }

    pub(in crate::viewing_api) fn snapshot(&self, ticket: u64) -> VaultCredentialSnapshot {
        self.current(ticket)
            .map_or(VaultCredentialSnapshot::default(), CredentialFlow::snapshot)
    }

    pub(in crate::viewing_api) fn prompt(&self, ticket: u64) -> VaultCredentialPrompt {
        self.current(ticket)
            .map_or(VaultCredentialPrompt::default(), CredentialFlow::prompt)
    }

    pub(in crate::viewing_api) fn wake(&self, now_ms: u64) -> Option<u64> {
        self.flow.as_ref()?.next_wake(now_ms)
    }

    pub(in crate::viewing_api) fn revoke(&mut self, reason: u32) {
        if let Some(flow) = self.flow.as_mut() {
            flow.revoke(reason);
        }
    }

    pub(super) fn remember_approval(&mut self, approval: [u8; 33], parent: u64) {
        const MAX_CONSUMED_APPROVALS: usize = 64;
        if !self
            .consumed_approvals
            .iter()
            .any(|(existing, _)| existing == &approval)
        {
            if self.consumed_approvals.len() >= MAX_CONSUMED_APPROVALS {
                self.consumed_approvals.remove(0);
            }
            self.consumed_approvals.push((approval, parent));
        }
    }

    pub(super) fn approval_consumed(&self, intent: &[u8]) -> bool {
        let Ok(intent) = <[u8; 33]>::try_from(intent) else {
            return false;
        };
        self.consumed_approvals
            .iter()
            .any(|(existing, _)| existing == &intent)
            || self
                .flow
                .as_ref()
                .and_then(|flow| flow.consumed_approval)
                .is_some_and(|existing| existing == intent)
    }

    pub(in crate::viewing_api) fn observe(
        &mut self,
        event: AutoLockEvent,
        now_ms: u64,
        lock: bool,
    ) {
        let Some(flow) = self.flow.as_mut() else {
            return;
        };
        flow.clear_due_retry(now_ms);
        if event == AutoLockEvent::Wake && !lock && flow.release.on_wake(now_ms) {
            flow.unacked = true;
        }
        let revoke = match event {
            AutoLockEvent::Background => Some(if lock {
                VAULT_CREDENTIAL_REASON_LOCK
            } else {
                VAULT_CREDENTIAL_REASON_BACKGROUND
            }),
            AutoLockEvent::Inactive | AutoLockEvent::LockNow => {
                lock.then_some(VAULT_CREDENTIAL_REASON_LOCK)
            }
            AutoLockEvent::Active | AutoLockEvent::Admission | AutoLockEvent::Wake => {
                lock.then_some(VAULT_CREDENTIAL_REASON_LOCK)
            }
        };
        if let Some(reason) = revoke {
            flow.revoke(reason);
        } else if flow.active() && flow.expired(now_ms) {
            if flow.release.running() {
                flow.release
                    .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
            } else if flow.phase == Phase::Ack {
                if !flow.ack_timeout_dispatched {
                    flow.ack_timeout_dispatched = true;
                    flow.release
                        .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
                    flow.advance(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP);
                }
            } else {
                flow.revoke(VAULT_CREDENTIAL_REASON_EXPIRED);
            }
        } else if flow.expired(now_ms) {
            if flow.post_grant_read {
                flow.release
                    .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
            }
            flow.drop_grant();
        }
    }

    pub(in crate::viewing_api) fn follow(&mut self, now_ms: u64) -> bool {
        let resend = std::mem::take(&mut self.resend);
        let Some(flow) = self.flow.as_mut() else {
            return false;
        };
        if flow.expired(now_ms) {
            if flow.post_grant_read {
                flow.release
                    .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
            }
            flow.drop_grant();
        }
        flow.clear_due_retry(now_ms);
        if flow.active() && flow.expired(now_ms) {
            if flow.release.running() {
                flow.release
                    .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
            } else if flow.phase == Phase::Ack {
                if !flow.ack_timeout_dispatched {
                    flow.ack_timeout_dispatched = true;
                    flow.release
                        .remember_reason(VAULT_CREDENTIAL_REASON_EXPIRED);
                    flow.advance(Phase::Ack, VAULT_CREDENTIAL_ACTION_STEP);
                }
            } else {
                flow.revoke(VAULT_CREDENTIAL_REASON_EXPIRED);
            }
        }
        resend || flow.pending_effect()
    }

    #[cfg(any(test, target_os = "android"))]
    pub(in crate::viewing_api) fn undelivered(&mut self) {
        if self.flow.is_some() {
            self.resend = true;
        }
    }
}
