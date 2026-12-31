use super::*;
use crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
use crate::viewing_api::lifecycle::{LIFECYCLE_LOCK_NOW, LIFECYCLE_WAKE};

use crate::wallet_api::biometric_settings::*;
use crate::wallet_api::tests::{call, open_seeded_wallet};
use vizor_vault_protocol::NetworkId;

const NOW: u64 = 1_000_000;
const DEADLINE: u64 = NOW + 300_000;
const PIN: &[u8] = b"012345";
const FOREGROUND: u32 = crate::viewing_api::admission::VAULT_FACT_FOREGROUND;

fn new_ticket() -> u64 {
    let ticket = crate::vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0, "registered credential-kind settings ticket");
    ticket
}

fn selected_session() -> Vec<u8> {
    let reply = call(15, [&[]; 8]);
    assert_eq!(reply.code, OK);
    assert_eq!(reply.extra.len(), 8);
    reply.extra.to_vec()
}

fn begin_settings(
    ticket: u64,
    operation: u32,
    target: u32,
    session: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let mut boot = [1u8; 24];
    boot[16..].copy_from_slice(&now_ms.to_be_bytes());
    unsafe {
        crate::vault_settings_begin(
            ticket,
            operation,
            target,
            session.as_ptr(),
            session.len(),
            now_ms,
            FOREGROUND,
            boot.as_ptr(),
            boot.len(),
        )
    }
}

fn snapshot(ticket: u64) -> VaultSettingsSnapshot {
    crate::vault_settings_snapshot(ticket)
}

fn prompt(ticket: u64) -> VaultSettingsPrompt {
    crate::vault_settings_prompt(ticket)
}

fn work_bytes(ticket: u64) -> (u32, u32, Vec<u8>) {
    let work = crate::vault_settings_work(ticket);
    assert_eq!(work.status, VaultNativeStatus::Ok);
    let mut bytes = Vec::new();
    if !work.bytes.data.is_null() {
        // SAFETY: the ABI returned this owned allocation for len bytes.
        bytes = unsafe { std::slice::from_raw_parts(work.bytes.data, work.bytes.len) }.to_vec();
        // SAFETY: free this exact allocation once.
        unsafe { crate::vault_mobile_free(work.bytes) };
    }
    (work.work, work.revision, bytes)
}

fn submit(ticket: u64, token: &[u8], now_ms: u64) -> VaultLifecycleResult {
    unsafe { crate::vault_settings_submit(ticket, token.as_ptr(), token.len(), now_ms) }
}

fn probe(ticket: u64, credential: &[u8], now_ms: u64) -> VaultLifecycleResult {
    unsafe { crate::vault_settings_probe(ticket, credential.as_ptr(), credential.len(), now_ms) }
}

fn biometric_done(ticket: u64, revision: u32, outcome: u32, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_settings_biometric_done(ticket, revision, outcome, now_ms)
}

fn work_done(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    unsafe {
        crate::vault_settings_work_done(
            ticket,
            work,
            status,
            revision,
            if bytes.is_empty() {
                std::ptr::null()
            } else {
                bytes.as_ptr()
            },
            bytes.len(),
            now_ms,
        )
    }
}

fn step(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_settings_step(ticket, now_ms)
}

fn cancel(ticket: u64, reason: u32, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_settings_cancel(ticket, reason, now_ms)
}

fn token(ticket: u64) -> [u8; 32] {
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_settings_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    assert!(out.iter().any(|byte| *byte != 0));
    out
}

fn lock_now(now_ms: u64) -> VaultLifecycleResult {
    crate::vault_lifecycle_event(
        LIFECYCLE_LOCK_NOW,
        now_ms,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        0,
    )
}

fn background_now(now_ms: u64) -> VaultLifecycleResult {
    crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_BACKGROUND,
        now_ms,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        0,
    )
}

fn wake_now(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_lifecycle_event(
        LIFECYCLE_WAKE,
        now_ms,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        ticket,
    )
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SettingsInterruption {
    Lock,
    Cancel,
    Background,
    Expire,
}

fn interrupt_settings(
    ticket: u64,
    interruption: SettingsInterruption,
    now_ms: u64,
) -> VaultLifecycleResult {
    match interruption {
        SettingsInterruption::Lock => lock_now(now_ms),
        SettingsInterruption::Cancel => cancel(ticket, VAULT_SETTINGS_REASON_USER, now_ms),
        SettingsInterruption::Background => background_now(now_ms),
        SettingsInterruption::Expire => wake_now(ticket, now_ms),
    }
}

fn drive_to_policy_write(h: &mut NativeHarness, ticket: u64) -> VaultSettingsSnapshot {
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let ready = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_POLICY_WRITE, NOW);
    assert_eq!(ready.action, VAULT_SETTINGS_ACTION_POLICY_WRITE);
    ready
}

fn drive_to_removal(h: &mut NativeHarness, ticket: u64) -> VaultSettingsSnapshot {
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_DISABLE, 0, &h.session, NOW);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let ready = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT, NOW);
    assert_eq!(ready.action, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT);
    ready
}

#[derive(Clone)]
struct NativeHarness {
    root: Vec<u8>,
    session: Vec<u8>,
    record: Option<(bool, u32)>,
    actions: Vec<u32>,
    prompts: usize,
    retires: usize,
    policy_reads: usize,
    policy_writes: usize,
    bio_outcomes: std::collections::VecDeque<u32>,
    wrong_pin: bool,
    write_fails: bool,
    initial_read_status: Option<u32>,
    initial_read_bytes: Option<Vec<u8>>,
    readback_status: Option<u32>,
    readback_bytes: Option<Vec<u8>>,
    readback_mismatch: bool,
    pre_write_record: Option<(bool, u32)>,
    readback_pending: bool,
    bind_fails: bool,
    retire_fails: bool,
    cancel_reason: u32,
}

impl NativeHarness {
    fn new(record: Option<(bool, u32)>) -> Self {
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let session = selected_session();
        Self {
            root,
            session,
            record,
            actions: Vec::new(),
            prompts: 0,
            retires: 0,
            policy_reads: 0,
            policy_writes: 0,
            bio_outcomes: std::collections::VecDeque::new(),
            wrong_pin: false,
            write_fails: false,
            initial_read_status: None,
            initial_read_bytes: None,
            readback_status: None,
            readback_bytes: None,
            readback_mismatch: false,
            pre_write_record: None,
            readback_pending: false,
            bind_fails: false,
            retire_fails: false,
            cancel_reason: VAULT_SETTINGS_REASON_USER,
        }
    }

    fn record_bytes(&self) -> Vec<u8> {
        match self.record {
            Some((enrolled, policy)) => vec![u8::from(enrolled), policy as u8],
            None => vec![0, VAULT_SETTINGS_POLICY_CREDENTIAL as u8],
        }
    }

    fn perform_action(&mut self, ticket: u64, now_ms: u64) -> VaultSettingsSnapshot {
        let snap = snapshot(ticket);
        if snap.action == 0 {
            return snap;
        }
        self.actions.push(snap.action);
        let result = match snap.action {
            VAULT_SETTINGS_ACTION_POLICY_READ => {
                let (work, revision, bytes) = work_bytes(ticket);
                assert_eq!(work, VAULT_SETTINGS_WORK_POLICY_READ);
                assert_eq!(revision, snap.revision);
                assert_eq!(bytes.len(), 17, "policy work names the exact identity");
                let (status, data) = if self.readback_pending {
                    self.readback_pending = false;
                    self.policy_reads += 1;
                    let status = self
                        .readback_status
                        .unwrap_or(VAULT_SETTINGS_WORK_RESULT_OK);
                    let data = if let Some(bytes) = self.readback_bytes.take() {
                        bytes
                    } else if self.readback_mismatch {
                        match self.pre_write_record {
                            Some((enrolled, policy)) => vec![u8::from(enrolled), policy as u8],
                            None => vec![0, 1],
                        }
                    } else {
                        self.record_bytes()
                    };
                    (status, data)
                } else {
                    self.policy_reads += 1;
                    let status = self
                        .initial_read_status
                        .take()
                        .unwrap_or(VAULT_SETTINGS_WORK_RESULT_OK);
                    let data = if let Some(bytes) = self.initial_read_bytes.take() {
                        bytes
                    } else {
                        self.record_bytes()
                    };
                    (status, data)
                };
                work_done(ticket, work, status, snap.revision, &data, now_ms)
            }
            VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT => {
                let outcome = self
                    .bio_outcomes
                    .pop_front()
                    .unwrap_or(VAULT_SETTINGS_BIOMETRIC_SUCCESS);
                self.prompts += 1;
                biometric_done(ticket, snap.revision, outcome, now_ms)
            }
            VAULT_SETTINGS_ACTION_BIOMETRIC_BIND => {
                let (work, revision, bytes) = work_bytes(ticket);
                assert_eq!(work, VAULT_SETTINGS_WORK_BIOMETRIC_BIND);
                assert_eq!(revision, snap.revision);
                assert_eq!(bytes.len(), 17);
                if self.bind_fails {
                    work_done(
                        ticket,
                        work,
                        VAULT_SETTINGS_WORK_RESULT_FAILED,
                        snap.revision,
                        &[],
                        now_ms,
                    )
                } else {
                    self.record = Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL));
                    self.pre_write_record = Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL));
                    self.readback_pending = true;
                    work_done(
                        ticket,
                        work,
                        VAULT_SETTINGS_WORK_RESULT_OK,
                        snap.revision,
                        &[],
                        now_ms,
                    )
                }
            }
            VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT => {
                let issued = token(ticket);
                self.prompts += 1;
                submit(ticket, &issued, now_ms)
            }
            VAULT_SETTINGS_ACTION_ROOT_READ => {
                let (work, revision, _) = work_bytes(ticket);
                assert_eq!(work, VAULT_SETTINGS_WORK_ROOT_READ);
                assert_eq!(revision, snap.revision);
                work_done(
                    ticket,
                    work,
                    VAULT_SETTINGS_WORK_RESULT_OK,
                    snap.revision,
                    &self.root,
                    now_ms,
                )
            }
            VAULT_SETTINGS_ACTION_PROBE => {
                let pin = if self.wrong_pin { b"999999" } else { PIN };
                probe(ticket, pin, now_ms)
            }
            VAULT_SETTINGS_ACTION_STEP => step(ticket, now_ms),
            VAULT_SETTINGS_ACTION_POLICY_WRITE => {
                let (work, revision, bytes) = work_bytes(ticket);
                assert_eq!(work, VAULT_SETTINGS_WORK_POLICY_WRITE);
                assert_eq!(revision, snap.revision);
                assert_eq!(bytes.len(), 18);
                self.policy_writes += 1;
                self.pre_write_record = self.record;
                self.readback_pending = true;
                if self.write_fails {
                    work_done(
                        ticket,
                        work,
                        VAULT_SETTINGS_WORK_RESULT_FAILED,
                        snap.revision,
                        &[],
                        now_ms,
                    )
                } else {
                    let target = u32::from(bytes[17]);
                    if let Some((_enrolled, _)) = self.record {
                        self.record = Some((true, target));
                    }
                    work_done(
                        ticket,
                        work,
                        VAULT_SETTINGS_WORK_RESULT_OK,
                        snap.revision,
                        &[],
                        now_ms,
                    )
                }
            }
            VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT => {
                let (work, revision, bytes) = work_bytes(ticket);
                assert_eq!(work, VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE);
                assert_eq!(revision, snap.revision);
                assert_eq!(bytes.len(), 17);
                self.retires += 1;
                if self.retire_fails {
                    work_done(
                        ticket,
                        work,
                        VAULT_SETTINGS_WORK_RESULT_UNCERTAIN,
                        snap.revision,
                        &[],
                        now_ms,
                    )
                } else {
                    self.record = None;
                    work_done(
                        ticket,
                        work,
                        VAULT_SETTINGS_WORK_RESULT_OK,
                        snap.revision,
                        &[],
                        now_ms,
                    )
                }
            }
            VAULT_SETTINGS_ACTION_CANCEL => cancel(ticket, self.cancel_reason, now_ms),
            _ => panic!("unknown settings action {}", snap.action),
        };
        let _ = result;
        snapshot(ticket)
    }

    fn drive_until_action(
        &mut self,
        ticket: u64,
        target: u32,
        now_ms: u64,
    ) -> VaultSettingsSnapshot {
        for _ in 0..24 {
            let snap = snapshot(ticket);
            if snap.action == target {
                return snap;
            }
            if snap.action == 0 {
                return snap;
            }
            self.perform_action(ticket, now_ms);
        }
        panic!("settings flow never reached action {target}");
    }

    fn drive_to_terminal(&mut self, ticket: u64, now_ms: u64) -> VaultSettingsSnapshot {
        for _ in 0..32 {
            let snap = self.perform_action(ticket, now_ms);
            if snap.action == 0 {
                return snap;
            }
        }
        panic!("settings flow did not settle");
    }
}

fn record_true(enrolled: bool, policy: u32) -> Option<(bool, u32)> {
    Some((enrolled, policy))
}

#[test]
fn enable_uses_only_the_os_prompt_and_reads_back_the_new_enrollment() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(None);
    let ticket = new_ticket();
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    assert_eq!(
        started.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS
    );
    let terminal = h.drive_to_terminal(ticket, NOW);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED);
    assert_eq!(h.record, Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL)));
    assert_eq!(h.prompts, 1);
    assert_eq!(h.policy_reads, 2, "initial read and mandatory readback");
    assert_eq!(h.policy_writes, 0);
    assert!(
        !h.actions.contains(&VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT),
        "enable must not ask for the vault credential"
    );
    assert!(
        !h.actions.contains(&VAULT_SETTINGS_ACTION_PROBE)
            && !h.actions.contains(&VAULT_SETTINGS_ACTION_STEP),
        "enable must not run a wallet credential command"
    );
    assert_eq!(
        h.actions,
        vec![
            VAULT_SETTINGS_ACTION_POLICY_READ,
            VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT,
            VAULT_SETTINGS_ACTION_BIOMETRIC_BIND,
            VAULT_SETTINGS_ACTION_POLICY_READ,
        ]
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn disable_removal_requires_existing_factor_and_only_confirmed_unavailability_falls_back() {
    let _guard = crate::lock_process_owner_for_test();
    for outcome in [
        VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE,
        VAULT_SETTINGS_BIOMETRIC_INVALIDATED,
        VAULT_SETTINGS_BIOMETRIC_LOCKOUT,
    ] {
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        h.bio_outcomes.push_back(outcome);
        let ticket = new_ticket();
        let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_DISABLE, 0, &h.session, NOW);
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let terminal = h.drive_to_terminal(ticket, NOW);
        assert_eq!(
            terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED,
            "outcome {outcome}"
        );
        assert_eq!(h.record, None, "retired after fallback proof for {outcome}");
        assert_eq!(h.retires, 1);
        assert_eq!(h.policy_writes, 0);
        assert!(
            h.actions.contains(&VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT)
                && h.actions.contains(&VAULT_SETTINGS_ACTION_PROBE)
                && h.actions.contains(&VAULT_SETTINGS_ACTION_STEP),
            "fallback must run the real credential proof for {outcome}"
        );
        assert!(
            !crate::wallet_api::gate_entry_present_for_test(),
            "continuation released before removal for {outcome}"
        );
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
    for outcome in [
        VAULT_SETTINGS_BIOMETRIC_CANCELLED,
        VAULT_SETTINGS_BIOMETRIC_MISMATCH,
        VAULT_SETTINGS_BIOMETRIC_NONINTERACTIVE,
        VAULT_SETTINGS_BIOMETRIC_ERROR,
        VAULT_SETTINGS_BIOMETRIC_STORAGE,
    ] {
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        h.bio_outcomes.push_back(outcome);
        let ticket = new_ticket();
        let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_DISABLE, 0, &h.session, NOW);
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let terminal = h.drive_to_terminal(ticket, NOW);
        assert_ne!(
            terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED,
            "outcome {outcome} must not lower"
        );
        assert_eq!(
            h.record,
            Some((true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS)),
            "outcome {outcome} preserved the factor and policy"
        );
        assert!(
            !h.actions.contains(&VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT)
                && !h.actions.contains(&VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT)
                && h.retires == 0
                && h.policy_writes == 0,
            "outcome {outcome} must not fall back or mutate"
        );
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn disable_existing_factor_success_retires_and_reads_back_without_credential() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_DISABLE, 0, &h.session, NOW);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let terminal = h.drive_to_terminal(ticket, NOW);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED);
    assert_eq!(h.record, None);
    assert_eq!(h.prompts, 1);
    assert_eq!(h.retires, 1);
    assert_eq!(h.policy_reads, 2);
    assert!(!h.actions.contains(&VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT));
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn policy_change_runs_real_wallet_proof_and_enrolled_factor_before_write_and_readback() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let terminal = h.drive_to_terminal(ticket, NOW);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED);
    assert_eq!(h.record, Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL)));
    assert_eq!(h.policy_writes, 1);
    assert_eq!(h.prompt_count_credential_plus_factor(), 2);
    let order = h.actions.clone();
    let credential = order
        .iter()
        .position(|action| *action == VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT)
        .unwrap();
    let biometric = order
        .iter()
        .position(|action| *action == VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT)
        .unwrap();
    let write = order
        .iter()
        .position(|action| *action == VAULT_SETTINGS_ACTION_POLICY_WRITE)
        .unwrap();
    let readback = order[write + 1..]
        .iter()
        .position(|action| *action == VAULT_SETTINGS_ACTION_POLICY_READ)
        .unwrap()
        + write
        + 1;
    assert!(credential < biometric && biometric < write && write < readback);
    assert!(order.contains(&VAULT_SETTINGS_ACTION_PROBE));
    assert!(order.contains(&VAULT_SETTINGS_ACTION_STEP));
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

impl NativeHarness {
    fn prompt_count_credential_plus_factor(&self) -> usize {
        self.prompts
    }
}

#[test]
fn policy_change_to_biometrics_requires_enrollment_before_credential_attempt() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(None);
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_THEN_BIOMETRICS,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let terminal = h.drive_to_terminal(ticket, NOW);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_UNAVAILABLE);
    assert_eq!(h.policy_writes, 0);
    assert_eq!(h.policy_reads, 1);
    assert!(h.prompts == 0);
    assert!(
        !h.actions.contains(&VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT),
        "unavailable enrollment refuses before the credential attempt"
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn wrong_pin_policy_proof_reports_wait_and_never_writes_the_policy() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    h.wrong_pin = true;
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let mut returned_to_prompt = false;
    for _ in 0..32 {
        let snap = snapshot(ticket);
        if snap.action == VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT
            && prompt(ticket).feedback == VAULT_SETTINGS_FEEDBACK_MISMATCH
        {
            returned_to_prompt = true;
            break;
        }
        if snap.action == 0 {
            break;
        }
        h.perform_action(ticket, NOW);
    }
    assert!(
        returned_to_prompt,
        "wrong PIN returns to the credential prompt"
    );
    assert_eq!(h.policy_writes, 0);
    assert_eq!(
        h.record,
        Some((true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS))
    );
    let snap = crate::vault_settings_snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_SETTINGS_OUTCOME_NONE);
    assert_eq!(snap.action, VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT);
    let current_prompt = prompt(ticket);
    assert_eq!(current_prompt.feedback, VAULT_SETTINGS_FEEDBACK_MISMATCH);
    h.wrong_pin = false;
    let retry_at = NOW
        .saturating_add(current_prompt.delay_ms)
        .max(DEADLINE + 1);
    wake_now(ticket, retry_at);
    assert_eq!(
        snapshot(ticket).action,
        VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT
    );
    let terminal = h.drive_to_terminal(ticket, retry_at);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED);
    assert_eq!(h.record, Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL)));
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn policy_write_readback_mismatch_never_reports_success() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    h.readback_mismatch = true;
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let terminal = h.drive_to_terminal(ticket, NOW);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_STORAGE);
    assert_eq!(h.policy_writes, 1);
    assert_eq!(h.policy_reads, 2, "a hidden readback followed the write");
    assert_ne!(terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn policy_readback_missing_or_unreadable_never_reports_success() {
    let _guard = crate::lock_process_owner_for_test();
    for status in [
        VAULT_SETTINGS_WORK_RESULT_FAILED,
        VAULT_SETTINGS_WORK_RESULT_UNREADABLE,
        VAULT_SETTINGS_WORK_RESULT_UNCERTAIN,
        VAULT_SETTINGS_WORK_RESULT_MISSING,
        VAULT_SETTINGS_WORK_RESULT_LOST,
    ] {
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        h.readback_status = Some(status);
        let ticket = new_ticket();
        let started = begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let terminal = h.drive_to_terminal(ticket, NOW);
        assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_STORAGE, "{status}");
        assert_eq!(h.policy_reads, 2, "{status}");
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn unreadable_or_missing_initial_policy_fails_closed_without_mutation() {
    let _guard = crate::lock_process_owner_for_test();
    for (status, bytes) in [
        (VAULT_SETTINGS_WORK_RESULT_UNREADABLE, Vec::new()),
        (VAULT_SETTINGS_WORK_RESULT_MISSING, Vec::new()),
        (VAULT_SETTINGS_WORK_RESULT_UNCERTAIN, vec![0, 1]),
        (VAULT_SETTINGS_WORK_RESULT_OK, vec![0]),
        (VAULT_SETTINGS_WORK_RESULT_OK, vec![2, 1]),
        (VAULT_SETTINGS_WORK_RESULT_OK, vec![0, 2]),
        (VAULT_SETTINGS_WORK_RESULT_OK, vec![1, 9]),
    ] {
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        h.initial_read_status = Some(status);
        h.initial_read_bytes = Some(bytes.clone());
        let ticket = new_ticket();
        let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_DISABLE, 0, &h.session, NOW);
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let terminal = h.drive_to_terminal(ticket, NOW);
        assert_eq!(
            terminal.outcome, VAULT_SETTINGS_OUTCOME_STORAGE,
            "status {status} bytes {bytes:?}"
        );
        assert_eq!(h.policy_writes, 0);
        assert_eq!(h.retires, 0);
        assert_eq!(
            h.record,
            Some((true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS))
        );
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn late_enable_bind_after_lock_is_retired_and_never_completes() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(None);
    let ticket = new_ticket();
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let bind_snap = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND, NOW);
    assert_eq!(bind_snap.action, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND);
    let bind_revision = bind_snap.revision;
    let (bind_work, bind_work_revision, bind_bytes) = work_bytes(ticket);
    assert_eq!(bind_work, VAULT_SETTINGS_WORK_BIOMETRIC_BIND);
    assert_eq!(bind_work_revision, bind_revision);
    assert_eq!(bind_bytes.len(), 17);
    let locked = lock_now(NOW);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0,
        "Lock ends the Rust flow at once"
    );
    let cancelled = snapshot(ticket);
    assert_eq!(cancelled.action, VAULT_SETTINGS_ACTION_CANCEL);
    assert_eq!(cancelled.outcome, VAULT_SETTINGS_OUTCOME_NONE);
    h.record = Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL));
    let late = work_done(
        ticket,
        VAULT_SETTINGS_WORK_BIOMETRIC_BIND,
        VAULT_SETTINGS_WORK_RESULT_OK,
        bind_revision,
        &[],
        NOW + 1,
    );
    assert_ne!(
        late.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0,
        "the late successful bind asks for retirement"
    );
    let after_bind = snapshot(ticket);
    assert_eq!(after_bind.action, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT);
    assert_ne!(after_bind.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED);
    let (retire_work, retirement_revision, retire_bytes) = work_bytes(ticket);
    assert_eq!(retire_work, VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE);
    assert_eq!(retire_bytes.len(), 17);
    assert_eq!(retirement_revision, after_bind.revision);
    h.record = None;
    let retired = work_done(
        ticket,
        VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE,
        VAULT_SETTINGS_WORK_RESULT_OK,
        retirement_revision,
        &[],
        NOW + 2,
    );
    assert_eq!(retired.reply, VAULT_SETTINGS_OUTCOME_CANCELLED);
    assert_eq!(snapshot(ticket).action, 0);
    assert_eq!(snapshot(ticket).outcome, VAULT_SETTINGS_OUTCOME_CANCELLED);
    assert_eq!(h.record, None);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn expired_late_bind_retirement_finishes_and_never_stays_busy() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(None);
    let ticket = new_ticket();
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let bind_snap = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND, NOW);
    let bind_revision = bind_snap.revision;
    let (work, work_revision, bytes) = work_bytes(ticket);
    assert_eq!(work, VAULT_SETTINGS_WORK_BIOMETRIC_BIND);
    assert_eq!(work_revision, bind_revision);
    assert_eq!(bytes.len(), 17);
    let expired = crate::vault_lifecycle_event(
        LIFECYCLE_WAKE,
        DEADLINE,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_ne!(
        expired.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0,
        "expiry ends the bind wait at the deadline"
    );
    let late = work_done(
        ticket,
        VAULT_SETTINGS_WORK_BIOMETRIC_BIND,
        VAULT_SETTINGS_WORK_RESULT_OK,
        bind_revision,
        &[],
        DEADLINE,
    );
    assert_eq!(late.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let retiring = snapshot(ticket);
    assert_eq!(retiring.action, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT);
    assert_eq!(retiring.outcome, VAULT_SETTINGS_OUTCOME_NONE);
    // The deadline has already passed while the accepted retirement is
    // outstanding; it must still finish and report the prepared expiry.
    let after_deadline = crate::vault_lifecycle_event(
        LIFECYCLE_WAKE,
        DEADLINE.saturating_add(1),
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_eq!(after_deadline.status, VaultNativeStatus::Ok);
    let still_retiring = snapshot(ticket);
    assert_eq!(
        still_retiring.action, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT,
        "expiry never turns an issued retirement back into cancel"
    );
    let retired = work_done(
        ticket,
        VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE,
        VAULT_SETTINGS_WORK_RESULT_OK,
        still_retiring.revision,
        &[],
        DEADLINE.saturating_add(2),
    );
    assert_eq!(retired.reply, VAULT_SETTINGS_OUTCOME_EXPIRED);
    let terminal = snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_EXPIRED);
    h.record = None;
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let next = new_ticket();
    let next_started = begin_settings(
        next,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(
        next_started.reply, VAULT_SETTINGS_OUTCOME_NONE,
        "the finished retirement no longer leaves settings busy"
    );
    assert_eq!(
        cancel(next, VAULT_SETTINGS_REASON_USER, NOW).reply,
        VAULT_SETTINGS_OUTCOME_CANCELLED
    );
    assert_eq!(crate::vault_work_end(next), VaultNativeStatus::Ok);
}

#[test]
fn policy_write_taken_waits_for_lock_and_readback_completes() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let ready = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_POLICY_WRITE, NOW);
    assert_eq!(ready.action, VAULT_SETTINGS_ACTION_POLICY_WRITE);
    let (work, revision, bytes) = work_bytes(ticket);
    assert_eq!(work, VAULT_SETTINGS_WORK_POLICY_WRITE);
    assert_eq!(revision, ready.revision);
    assert_eq!(bytes.len(), 18);
    let locked = lock_now(NOW + 1);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0,
        "Lock records cancellation without undoing a taken policy write"
    );
    let after_lock = snapshot(ticket);
    assert_eq!(after_lock.action, VAULT_SETTINGS_ACTION_POLICY_WRITE);
    assert_eq!(after_lock.revision, ready.revision);
    let cancelled = cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 2);
    assert_eq!(cancelled.reply, VAULT_SETTINGS_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_SETTINGS_ACTION_POLICY_WRITE);
    let writing = h.perform_action(ticket, NOW + 3);
    assert_eq!(writing.action, VAULT_SETTINGS_ACTION_POLICY_READ);
    let terminal = h.perform_action(ticket, NOW + 4);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED);
    assert_eq!(h.record, Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL)));
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn policy_write_and_removal_not_taken_are_stopped_by_interruptions() {
    for interruption in [
        SettingsInterruption::Lock,
        SettingsInterruption::Cancel,
        SettingsInterruption::Background,
        SettingsInterruption::Expire,
    ] {
        for removal in [false, true] {
            let _guard = crate::lock_process_owner_for_test();
            let mut h =
                NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
            let ticket = new_ticket();
            let ready = if removal {
                drive_to_removal(&mut h, ticket)
            } else {
                drive_to_policy_write(&mut h, ticket)
            };
            let at = if interruption == SettingsInterruption::Expire {
                DEADLINE
            } else {
                NOW + 1
            };
            let _ = interrupt_settings(ticket, interruption, at);
            let expected = if interruption == SettingsInterruption::Expire {
                VAULT_SETTINGS_OUTCOME_EXPIRED
            } else {
                VAULT_SETTINGS_OUTCOME_CANCELLED
            };
            if interruption != SettingsInterruption::Cancel {
                let interrupted = snapshot(ticket);
                assert_eq!(
                    interrupted.action, VAULT_SETTINGS_ACTION_CANCEL,
                    "{interruption:?} removal={removal} must revoke an untaken action"
                );
                assert_eq!(interrupted.outcome, VAULT_SETTINGS_OUTCOME_NONE);
            }
            let leaked = crate::vault_settings_work(ticket);
            if leaked.status == VaultNativeStatus::Ok {
                // SAFETY: free the returned owned buffer before failing.
                unsafe { crate::vault_mobile_free(leaked.bytes) };
                panic!(
                    "{interruption:?} removal={removal} still handed out work {}",
                    leaked.work
                );
            }
            let finished = cancel(
                ticket,
                if interruption == SettingsInterruption::Expire {
                    VAULT_SETTINGS_REASON_EXPIRED
                } else {
                    VAULT_SETTINGS_REASON_USER
                },
                if interruption == SettingsInterruption::Expire {
                    DEADLINE + 1
                } else {
                    NOW + 2
                },
            );
            assert_eq!(
                finished.reply, expected,
                "{interruption:?} removal={removal}"
            );
            let terminal = snapshot(ticket);
            assert_eq!(terminal.action, 0, "{interruption:?} removal={removal}");
            assert_eq!(
                terminal.outcome, expected,
                "{interruption:?} removal={removal}"
            );
            if removal {
                assert_eq!(h.retires, 0, "{interruption:?} must not retire");
            } else {
                assert_eq!(h.policy_writes, 0, "{interruption:?} must not write");
            }
            assert_eq!(
                h.record,
                Some((true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS)),
                "{interruption:?} removal={removal} preserved the policy"
            );
            assert_ne!(ready.action, 0);
            assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        }
    }
}

#[test]
fn policy_write_and_removal_taken_wait_for_interruptions_then_complete() {
    for interruption in [
        SettingsInterruption::Lock,
        SettingsInterruption::Cancel,
        SettingsInterruption::Background,
        SettingsInterruption::Expire,
    ] {
        for removal in [false, true] {
            let _guard = crate::lock_process_owner_for_test();
            let mut h =
                NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
            let ticket = new_ticket();
            let ready = if removal {
                drive_to_removal(&mut h, ticket)
            } else {
                drive_to_policy_write(&mut h, ticket)
            };
            let (work, revision, bytes) = work_bytes(ticket);
            assert_eq!(
                work,
                if removal {
                    VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE
                } else {
                    VAULT_SETTINGS_WORK_POLICY_WRITE
                },
                "{interruption:?} removal={removal}"
            );
            assert_eq!(revision, ready.revision);
            assert_eq!(bytes.len(), 17 + usize::from(!removal));
            let at = if interruption == SettingsInterruption::Expire {
                DEADLINE
            } else {
                NOW + 1
            };
            let interrupted = interrupt_settings(ticket, interruption, at);
            if interruption == SettingsInterruption::Cancel {
                assert_eq!(
                    interrupted.reply, VAULT_SETTINGS_OUTCOME_NONE,
                    "cancellation waits for a taken removal/write"
                );
            } else if interruption == SettingsInterruption::Lock {
                assert_ne!(
                    interrupted.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
                    0,
                    "Lock records cancellation while the taken work settles"
                );
            }
            let after = snapshot(ticket);
            assert_eq!(
                after.action, ready.action,
                "{interruption:?} removal={removal} keeps the taken action"
            );
            assert_eq!(after.revision, ready.revision);
            assert_eq!(after.outcome, VAULT_SETTINGS_OUTCOME_NONE);
            let action_now = if interruption == SettingsInterruption::Expire {
                DEADLINE + 1
            } else {
                NOW + 2
            };
            let writing = h.perform_action(ticket, action_now);
            assert_eq!(
                writing.action, VAULT_SETTINGS_ACTION_POLICY_READ,
                "{interruption:?} removal={removal}"
            );
            let terminal = h.perform_action(ticket, action_now + 1);
            assert_eq!(terminal.action, 0, "{interruption:?} removal={removal}");
            assert_eq!(
                terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED,
                "{interruption:?} removal={removal}"
            );
            if removal {
                assert_eq!(h.retires, 1, "{interruption:?}");
                assert_eq!(h.record, None, "{interruption:?}");
            } else {
                assert_eq!(h.policy_writes, 1, "{interruption:?}");
                assert_eq!(h.record, Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL)));
            }
            assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        }
    }
}

#[test]
fn late_policy_write_failure_keeps_the_storage_doubt_not_cancellation() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    // A late failed or uncertain write must keep the storage doubt instead of
    // reporting the remembered cancellation.
    for (status, expected) in [
        (
            VAULT_SETTINGS_WORK_RESULT_UNCERTAIN,
            VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN,
        ),
        (
            VAULT_SETTINGS_WORK_RESULT_LOST,
            VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN,
        ),
        (
            VAULT_SETTINGS_WORK_RESULT_FAILED,
            VAULT_SETTINGS_OUTCOME_STORAGE,
        ),
    ] {
        let late_ticket = new_ticket();
        let started = begin_settings(
            late_ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_THEN_BIOMETRICS,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let ready = h.drive_until_action(late_ticket, VAULT_SETTINGS_ACTION_POLICY_WRITE, NOW);
        assert_eq!(ready.action, VAULT_SETTINGS_ACTION_POLICY_WRITE);
        let (work, work_revision, work_bytes_for_write) = work_bytes(late_ticket);
        assert_eq!(work, VAULT_SETTINGS_WORK_POLICY_WRITE);
        assert_eq!(work_revision, ready.revision);
        assert_eq!(work_bytes_for_write.len(), 18);
        let cancelled = cancel(late_ticket, VAULT_SETTINGS_REASON_USER, NOW + 1);
        assert_eq!(cancelled.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let failed = work_done(
            late_ticket,
            VAULT_SETTINGS_WORK_POLICY_WRITE,
            status,
            ready.revision,
            &[],
            NOW + 2,
        );
        assert_eq!(failed.reply, expected, "status {status}");
        let terminal = snapshot(late_ticket);
        assert_eq!(terminal.action, 0, "status {status}");
        assert_eq!(terminal.outcome, expected, "status {status}");
        assert_eq!(crate::vault_work_end(late_ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn ending_ticket_during_ack_releases_late_grant_for_live_and_replaced_flows() {
    for replaced in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        let ticket = new_ticket();
        let started = begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let _commit = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
        assert_eq!(snapshot(ticket).action, VAULT_SETTINGS_ACTION_STEP);
        // Perform commit command 33; the next STEP is ACK command 4.
        let ack = h.perform_action(ticket, NOW);
        assert_eq!(ack.action, VAULT_SETTINGS_ACTION_STEP);
        crate::wallet_api::steps::reset_cancel_records();
        crate::wallet_api::flow_test_hooks::arm(crate::wallet_api::flow_test_hooks::Point::Ack);
        let worker = std::thread::spawn(move || step(ticket, NOW + 1));
        crate::wallet_api::flow_test_hooks::wait_reached(
            crate::wallet_api::flow_test_hooks::Point::Ack,
        );
        let grant = crate::wallet_api::change_grant_token_for_test()
            .expect("command 4 published a live continuation grant");
        assert!(grant.iter().any(|byte| *byte != 0));
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let ended = snapshot(ticket);
        assert_eq!(ended.action, 0, "replaced={replaced}");
        let replacement = if replaced {
            let next = new_ticket();
            let started = begin_settings(
                next,
                VAULT_SETTINGS_OPERATION_POLICY,
                VAULT_SETTINGS_POLICY_CREDENTIAL,
                &h.session,
                NOW,
            );
            assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
            Some(next)
        } else {
            None
        };
        crate::wallet_api::flow_test_hooks::release(crate::wallet_api::flow_test_hooks::Point::Ack);
        let finished = worker.join().unwrap();
        let _ = finished;
        let records = crate::wallet_api::steps::cancel_records_for_test();
        assert!(
            records
                .iter()
                .any(|(token, free)| *free && token.as_slice() == grant.as_slice()),
            "replaced={replaced}: the late continuation grant is released off the Viewing lock"
        );
        assert!(
            crate::wallet_api::change_grant_token_for_test().is_none(),
            "replaced={replaced}: the live continuation grant is gone from the gate"
        );
        if let Some(next) = replacement {
            let _ = cancel(next, VAULT_SETTINGS_REASON_USER, NOW + 2);
            assert_eq!(crate::vault_work_end(next), VaultNativeStatus::Ok);
        }
    }
}

#[test]
fn ending_ticket_never_waits_for_wallet_gate() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let ready = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    assert_eq!(ready.action, VAULT_SETTINGS_ACTION_STEP);
    assert!(crate::wallet_api::gate_entry_present_for_test());
    let gate = crate::wallet_api::transition_gate().unwrap();
    let (sender, receiver) = std::sync::mpsc::channel();
    let worker = std::thread::spawn(move || {
        let _ = sender.send(crate::vault_work_end(ticket));
    });
    let fast = receiver
        .recv_timeout(std::time::Duration::from_millis(300))
        .ok();
    let during = snapshot(ticket);
    assert_ne!(
        during.flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING,
        0,
        "the ended ticket reports that its release is still running"
    );
    let slot_ticket = crate::vault_work_begin(crate::VAULT_WORK_CREDENTIAL);
    assert_ne!(slot_ticket, 0);
    let refused = crate::viewing_api::protected::vault_protected_begin(
        slot_ticket,
        crate::viewing_api::protected::VAULT_PROTECTED_INTENT_INSPECT,
        NOW + 1,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
    );
    assert_eq!(
        refused.reply,
        crate::viewing_api::protected::VAULT_PROTECTED_OUTCOME_BUSY,
        "slot must refuse while an ended settings release is still running"
    );
    let _ = crate::vault_work_end(slot_ticket);
    drop(gate);
    worker.join().unwrap();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while (crate::wallet_api::gate_entry_present_for_test()
        || snapshot(ticket).flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING != 0)
        && std::time::Instant::now() < deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    std::thread::sleep(std::time::Duration::from_millis(20));
    assert_eq!(
        fast,
        Some(VaultNativeStatus::Ok),
        "vault_work_end waited on the wallet gate instead of returning at once"
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert_eq!(
        snapshot(ticket).flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING,
        0
    );
}

#[test]
fn invalidated_retirement_waits_for_lock_and_reports_unavailable() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    h.bio_outcomes
        .push_back(VAULT_SETTINGS_BIOMETRIC_INVALIDATED);
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let ready = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT, NOW);
    assert_eq!(ready.action, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT);
    let locked = lock_now(NOW + 1);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0
    );
    let waiting = snapshot(ticket);
    assert_eq!(waiting.action, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT);
    assert_eq!(waiting.revision, ready.revision);
    let retired = work_done(
        ticket,
        VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE,
        VAULT_SETTINGS_WORK_RESULT_OK,
        ready.revision,
        &[],
        NOW + 2,
    );
    assert_eq!(retired.reply, VAULT_SETTINGS_OUTCOME_UNAVAILABLE);
    let terminal = snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_UNAVAILABLE);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn stale_action_revision_results_change_nothing() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(None);
    let ticket = new_ticket();
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let first = snapshot(ticket);
    assert_eq!(first.action, VAULT_SETTINGS_ACTION_POLICY_READ);
    let stale_revision = first.revision.wrapping_sub(1);
    let stale = work_done(
        ticket,
        VAULT_SETTINGS_WORK_POLICY_READ,
        VAULT_SETTINGS_WORK_RESULT_OK,
        stale_revision,
        &[0, 1],
        NOW,
    );
    assert_eq!(stale.reply, VAULT_SETTINGS_OUTCOME_STALE_OPERATION);
    assert_eq!(snapshot(ticket), first);

    let prompt_snap = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT, NOW);
    let stale_bio = biometric_done(
        ticket,
        prompt_snap.revision.wrapping_sub(1),
        VAULT_SETTINGS_BIOMETRIC_SUCCESS,
        NOW,
    );
    assert_eq!(stale_bio.reply, VAULT_SETTINGS_OUTCOME_STALE_OPERATION);
    assert_eq!(snapshot(ticket), prompt_snap);
    assert_eq!(h.record, None);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn background_and_user_lock_revoke_idle_settings_prompts() {
    for event in [
        crate::viewing_api::lifecycle::LIFECYCLE_BACKGROUND,
        crate::viewing_api::lifecycle::LIFECYCLE_USER_LOCK,
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        let ticket = new_ticket();
        begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT, NOW);
        let issued = token(ticket);
        crate::vault_lifecycle_event(event, DEADLINE + 1, FOREGROUND | VAULT_FACT_DEVICE_SAFE, 0);
        assert_eq!(snapshot(ticket).action, VAULT_SETTINGS_ACTION_CANCEL);
        assert_eq!(
            submit(ticket, &issued, DEADLINE + 2).reply,
            VAULT_SETTINGS_OUTCOME_CANCELLED
        );
        assert_eq!(
            cancel(ticket, VAULT_SETTINGS_REASON_USER, DEADLINE + 2).reply,
            VAULT_SETTINGS_OUTCOME_CANCELLED
        );
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn lock_ends_flow_inside_rust_and_late_token_is_refused() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    h.bio_outcomes
        .push_back(VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE);
    let ticket = new_ticket();
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_DISABLE, 0, &h.session, NOW);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT, NOW);
    let issued = token(ticket);
    let locked = lock_now(NOW);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0
    );
    let after_lock = snapshot(ticket);
    assert_eq!(after_lock.action, VAULT_SETTINGS_ACTION_CANCEL);
    assert_eq!(after_lock.outcome, VAULT_SETTINGS_OUTCOME_NONE);
    let submitted = submit(ticket, &issued, NOW + 1);
    assert_eq!(submitted.reply, VAULT_SETTINGS_OUTCOME_CANCELLED);
    assert_eq!(snapshot(ticket).action, VAULT_SETTINGS_ACTION_CANCEL);
    assert_eq!(
        unsafe { crate::vault_settings_token(ticket, [0u8; 32].as_mut_ptr()) },
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        cancel(ticket, VAULT_SETTINGS_REASON_LOCK, NOW + 2).reply,
        VAULT_SETTINGS_OUTCOME_CANCELLED
    );
    assert_eq!(snapshot(ticket).action, 0);
    assert_eq!(snapshot(ticket).outcome, VAULT_SETTINGS_OUTCOME_CANCELLED);
    assert_eq!(
        h.record,
        Some((true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS))
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn user_cancel_during_proof_never_lowers_policy_or_factor() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let prompt = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT, NOW);
    assert_eq!(prompt.action, VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT);
    let cancelled = cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 1);
    assert_eq!(cancelled.reply, VAULT_SETTINGS_OUTCOME_CANCELLED);
    assert_eq!(snapshot(ticket).outcome, VAULT_SETTINGS_OUTCOME_CANCELLED);
    assert_eq!(snapshot(ticket).action, 0);
    assert_eq!(h.policy_writes, 0);
    assert_eq!(h.retires, 0);
    assert_eq!(
        h.record,
        Some((true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS))
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn lock_before_policy_write_ends_flow_and_preserves_the_policy() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(false, VAULT_SETTINGS_POLICY_CREDENTIAL));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let _prompt = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT, NOW);
    let _ = h.perform_action(ticket, NOW);
    let _commit = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    let _ = h.perform_action(ticket, NOW);
    assert_eq!(snapshot(ticket).action, VAULT_SETTINGS_ACTION_STEP);
    let inactive = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_INACTIVE,
        NOW + 1,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_eq!(inactive.status, VaultNativeStatus::Ok);
    let _ = h.perform_action(ticket, NOW + 1);
    let waiting = snapshot(ticket);
    assert_eq!(
        waiting.action, 0,
        "the accepted proof waits for foreground before the policy write"
    );
    assert_eq!(waiting.outcome, VAULT_SETTINGS_OUTCOME_NONE);
    assert_eq!(h.policy_writes, 0);
    let locked = lock_now(NOW + 2);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0
    );
    assert_eq!(snapshot(ticket).action, VAULT_SETTINGS_ACTION_CANCEL);
    assert_eq!(
        cancel(ticket, VAULT_SETTINGS_REASON_LOCK, NOW + 3).reply,
        VAULT_SETTINGS_OUTCOME_CANCELLED
    );
    assert_eq!(snapshot(ticket).outcome, VAULT_SETTINGS_OUTCOME_CANCELLED);
    assert_eq!(h.policy_writes, 0);
    assert_eq!(h.policy_reads, 1);
    assert_eq!(h.record, Some((false, VAULT_SETTINGS_POLICY_CREDENTIAL)));
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn idle_fallback_prompt_starts_a_single_deadline_on_submission() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    h.bio_outcomes
        .push_back(VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE);
    let ticket = new_ticket();
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_DISABLE, 0, &h.session, NOW);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT, NOW);
    let issued = token(ticket);
    let now = DEADLINE + 1;
    wake_now(ticket, now);
    assert_eq!(
        snapshot(ticket).action,
        VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT
    );
    let submitted = submit(ticket, &issued, now);
    assert_eq!(submitted.wake_ms, 300_000);
    wake_now(ticket, now + 299_999);
    assert_eq!(snapshot(ticket).action, VAULT_SETTINGS_ACTION_ROOT_READ);
    wake_now(ticket, now + 300_000);
    assert_eq!(snapshot(ticket).action, VAULT_SETTINGS_ACTION_CANCEL);
    assert_eq!(
        cancel(ticket, VAULT_SETTINGS_REASON_USER, now + 300_000).reply,
        VAULT_SETTINGS_OUTCOME_EXPIRED
    );
    assert_eq!(
        h.record,
        Some((true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS))
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn enable_failed_readback_retires_new_enrollment_before_storage_failure() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(None);
    h.readback_bytes = Some(vec![0, 1]);
    let ticket = new_ticket();
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let terminal = h.drive_to_terminal(ticket, NOW);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_STORAGE);
    assert_eq!(
        h.retires, 1,
        "failed enable readback retires the new enrollment"
    );
    assert_eq!(h.record, None);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn settings_surface_is_neutral_without_a_flow_and_exports_have_geometry() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(std::mem::size_of::<VaultSettingsSnapshot>(), 40);
    assert_eq!(std::mem::offset_of!(VaultSettingsSnapshot, ticket), 0);
    assert_eq!(std::mem::offset_of!(VaultSettingsSnapshot, action), 12);
    assert_eq!(std::mem::offset_of!(VaultSettingsSnapshot, revision), 20);
    assert_eq!(std::mem::offset_of!(VaultSettingsSnapshot, outcome), 24);
    assert_eq!(std::mem::offset_of!(VaultSettingsSnapshot, flags), 28);
    assert_eq!(
        std::mem::offset_of!(VaultSettingsSnapshot, retry_delay_ms),
        32
    );
    assert_eq!(std::mem::size_of::<VaultSettingsPrompt>(), 24);
    assert_eq!(std::mem::size_of::<VaultSettingsWork>(), 32);
    let unknown = snapshot(0xDEAD_BEEF);
    assert_eq!(unknown, VaultSettingsSnapshot::default());
    let neutral =
        crate::vault_lifecycle_event(crate::viewing_api::lifecycle::LIFECYCLE_DETACHED, NOW, 0, 0);
    assert_eq!(neutral.status, VaultNativeStatus::Ok);
    assert_eq!(
        neutral.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0,
        "no settings flow means no new effect"
    );
    let absent = cancel(0xDEAD_BEEF, VAULT_SETTINGS_REASON_USER, NOW);
    assert_eq!(absent.reply, VAULT_SETTINGS_OUTCOME_ABSENT);
    assert_eq!(absent.effects, 0);
}

#[test]
fn settings_continuation_release_runs_off_the_viewing_lock() {
    let _guard = crate::lock_process_owner_for_test();
    crate::wallet_api::steps::reset_cancel_records();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let terminal = h.drive_to_terminal(ticket, NOW);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED);
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(records.len(), 1, "proof releases its one-use continuation");
    assert!(
        records
            .iter()
            .all(|(token, free)| token.iter().any(|byte| *byte != 0) && *free),
        "command 10 runs outside the Viewing lock"
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn cancel_during_ack_releases_the_continuation_grant_off_the_viewing_lock() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let commit = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    assert_eq!(commit.action, VAULT_SETTINGS_ACTION_STEP);
    // Perform commit command 33; the next STEP is ACK command 4.
    let ack = h.perform_action(ticket, NOW);
    assert_eq!(ack.action, VAULT_SETTINGS_ACTION_STEP);
    crate::wallet_api::steps::reset_cancel_records();
    crate::wallet_api::flow_test_hooks::arm(crate::wallet_api::flow_test_hooks::Point::Ack);
    let worker = std::thread::spawn(move || step(ticket, NOW + 1));
    crate::wallet_api::flow_test_hooks::wait_reached(
        crate::wallet_api::flow_test_hooks::Point::Ack,
    );
    let locked = lock_now(NOW + 2);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0
    );
    crate::wallet_api::flow_test_hooks::release(crate::wallet_api::flow_test_hooks::Point::Ack);
    let finished = worker.join().unwrap();
    assert_eq!(finished.reply, VAULT_SETTINGS_OUTCOME_CANCELLED);
    let terminal = snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_CANCELLED);
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(
        records.len(),
        1,
        "the live reauthorization continuation grant is released once"
    );
    assert!(
        records[0].0.iter().any(|byte| *byte != 0) && records[0].1,
        "command 10 releases the exact grant outside the Viewing lock"
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn cancel_unknown_handle_is_clean_only_before_commit_and_missing_byte_is_doubt() {
    let _guard = crate::lock_process_owner_for_test();
    for (extra, expected) in [
        (Vec::new(), VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN),
        (vec![3], VAULT_SETTINGS_OUTCOME_CANCELLED),
    ] {
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        let ticket = new_ticket();
        let started = begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let reserved = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
        assert_eq!(reserved.action, VAULT_SETTINGS_ACTION_STEP);
        // Command 3 has reserved a staged wallet token, but command 33 has
        // not been sent yet in this flow: commit_sent is still false.
        crate::wallet_api::steps::set_next_reply(
            crate::wallet_api::steps::TestStep::Cancel,
            OK,
            0,
            &extra,
        );
        let canceled = cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 1);
        assert_eq!(
            canceled.reply, expected,
            "cancel settlement extra {extra:?}"
        );
        let terminal = snapshot(ticket);
        assert_eq!(terminal.action, 0);
        assert_eq!(terminal.outcome, expected);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn settings_require_foreground_admission_and_are_exclusive_with_other_flows() {
    let _guard = crate::lock_process_owner_for_test();
    let h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let mut boot = [1u8; 24];
    boot[16..].copy_from_slice(&NOW.to_be_bytes());
    let inactive = unsafe {
        crate::vault_settings_begin(
            ticket,
            VAULT_SETTINGS_OPERATION_ENABLE,
            1,
            h.session.as_ptr(),
            h.session.len(),
            NOW,
            0,
            boot.as_ptr(),
            boot.len(),
        )
    };
    assert_eq!(inactive.status, VaultNativeStatus::Ok);
    assert_eq!(inactive.reply, VAULT_SETTINGS_OUTCOME_INACTIVE);
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let s5b_facts =
        FOREGROUND | VAULT_FACT_DEVICE_SAFE | crate::viewing_api::admission::VAULT_FACT_UNCOVERED;
    assert_eq!(
        crate::vault_passphrase_account_begin(ticket, NOW, s5b_facts).reply,
        crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY
    );
    assert_eq!(
        crate::vault_addition_begin(ticket, 0, NOW, s5b_facts).reply,
        crate::viewing_api::addition_flow::VAULT_ADDITION_OUTCOME_BUSY
    );
    let session: [u8; 8] = h.session.as_slice().try_into().unwrap();
    let presentation = unsafe {
        crate::vault_presentation_write_begin(
            ticket,
            session.as_ptr(),
            8,
            b"Name".as_ptr(),
            4,
            1,
            NOW,
            FOREGROUND,
            boot.as_ptr(),
            24,
        )
    };
    assert_eq!(
        presentation.reply,
        crate::wallet_api::presentation::VAULT_PRESENTATION_WRITE_OUTCOME_BUSY
    );
    let credential = unsafe {
        crate::vault_credential_begin(
            ticket,
            crate::viewing_api::operation::VAULT_CREDENTIAL_KIND_UNLOCK,
            crate::viewing_api::operation::VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            crate::viewing_api::operation::VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            NOW,
            FOREGROUND,
            0,
            boot.as_ptr(),
            boot.len(),
        )
    };
    assert_eq!(
        credential.reply,
        crate::viewing_api::operation::VAULT_CREDENTIAL_OUTCOME_BUSY
    );
    assert_eq!(
        cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 1).reply,
        VAULT_SETTINGS_OUTCOME_CANCELLED
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);

    let other = new_ticket();
    let credential = unsafe {
        crate::vault_credential_begin(
            other,
            crate::viewing_api::operation::VAULT_CREDENTIAL_KIND_UNLOCK,
            crate::viewing_api::operation::VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            crate::viewing_api::operation::VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            NOW,
            FOREGROUND,
            0,
            boot.as_ptr(),
            boot.len(),
        )
    };
    assert_eq!(
        credential.reply,
        crate::viewing_api::operation::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let blocked = begin_settings(
        other,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(blocked.reply, VAULT_SETTINGS_OUTCOME_BUSY);
    let blocked_presentation = unsafe {
        crate::vault_presentation_write_begin(
            other,
            session.as_ptr(),
            8,
            b"Name".as_ptr(),
            4,
            1,
            NOW,
            FOREGROUND,
            boot.as_ptr(),
            24,
        )
    };
    assert_eq!(
        blocked_presentation.reply,
        crate::wallet_api::presentation::VAULT_PRESENTATION_WRITE_OUTCOME_BUSY
    );
    assert_eq!(
        crate::vault_credential_cancel(
            other,
            crate::viewing_api::operation::VAULT_CREDENTIAL_REASON_USER,
            NOW + 1
        )
        .reply,
        crate::viewing_api::operation::VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    assert_eq!(crate::vault_work_end(other), VaultNativeStatus::Ok);

    let addition_ticket = new_ticket();
    assert_eq!(
        crate::vault_addition_begin(addition_ticket, 0, NOW, s5b_facts).reply,
        0
    );
    let blocked_settings = begin_settings(
        addition_ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(blocked_settings.reply, VAULT_SETTINGS_OUTCOME_BUSY);
    let blocked_presentation = unsafe {
        crate::vault_presentation_write_begin(
            addition_ticket,
            session.as_ptr(),
            8,
            b"Name".as_ptr(),
            4,
            1,
            NOW,
            FOREGROUND,
            boot.as_ptr(),
            24,
        )
    };
    assert_eq!(
        blocked_presentation.reply,
        crate::wallet_api::presentation::VAULT_PRESENTATION_WRITE_OUTCOME_BUSY
    );
    assert_eq!(
        crate::vault_addition_cancel(addition_ticket, NOW + 1).reply,
        crate::viewing_api::addition_flow::VAULT_ADDITION_OUTCOME_CANCELLED
    );
    let addition_revision = crate::vault_addition_snapshot(addition_ticket).revision;
    assert_eq!(
        crate::vault_addition_effects_done(addition_ticket, addition_revision, 0, NOW + 2).reply,
        crate::viewing_api::addition_flow::VAULT_ADDITION_OUTCOME_CANCELLED
    );
    assert_eq!(
        crate::vault_work_end(addition_ticket),
        VaultNativeStatus::Ok
    );
}

#[test]
fn cleanup_worker_start_failure_and_panic_report_cleanup_uncertain() {
    for panic in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        let ticket = new_ticket();
        let started = begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let ready = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
        assert_eq!(ready.action, VAULT_SETTINGS_ACTION_STEP);
        crate::wallet_api::steps::reset_cancel_records();
        if panic {
            crate::wallet_api::panic_next_cleanup_worker();
        } else {
            crate::wallet_api::fail_next_cleanup_spawn();
        }
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        if panic {
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
            while snapshot(ticket).outcome != VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
                && std::time::Instant::now() < deadline
            {
                std::thread::sleep(std::time::Duration::from_millis(1));
            }
        }
        let terminal = snapshot(ticket);
        assert_eq!(terminal.action, 0, "panic={panic}");
        assert_eq!(
            terminal.outcome, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN,
            "panic={panic}: a failed start or worker panic is cleanup uncertainty"
        );
        assert!(
            crate::wallet_api::steps::cancel_records_for_test().is_empty(),
            "panic={panic}: no command 10 ran on a failed or panicked worker"
        );
    }
}

#[test]
fn policy_retry_keeps_the_original_deadline_and_requires_biometrics() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    let first = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT, NOW);
    for outcome in [
        VAULT_SETTINGS_BIOMETRIC_CANCELLED,
        VAULT_SETTINGS_BIOMETRIC_LOCKOUT,
        VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE,
    ] {
        let revision = snapshot(ticket).revision;
        biometric_done(ticket, revision, outcome, NOW + 10);
        assert_eq!(
            snapshot(ticket).action,
            VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT
        );
        let issued = token(ticket);
        submit(ticket, &issued, NOW + 11);
        assert_eq!(
            snapshot(ticket).action,
            VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT
        );
        assert_eq!(
            biometric_done(
                ticket,
                first.revision,
                VAULT_SETTINGS_BIOMETRIC_SUCCESS,
                NOW + 12
            )
            .reply,
            VAULT_SETTINGS_OUTCOME_STALE_OPERATION
        );
    }
    let last = snapshot(ticket);
    biometric_done(
        ticket,
        last.revision,
        VAULT_SETTINGS_BIOMETRIC_SUCCESS,
        NOW + 300_000,
    );
    assert_eq!(
        h.drive_to_terminal(ticket, NOW + 300_000).outcome,
        VAULT_SETTINGS_OUTCOME_EXPIRED
    );
    assert_eq!(h.policy_writes, 0);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn settings_wait_for_foreground_before_issuing_the_policy_write() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let prompt = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT, NOW);
    assert_eq!(prompt.action, VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT);
    let inactive = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_INACTIVE,
        NOW + 1,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_eq!(inactive.status, VaultNativeStatus::Ok);
    let passing = biometric_done(
        ticket,
        prompt.revision,
        VAULT_SETTINGS_BIOMETRIC_SUCCESS,
        NOW + 2,
    );
    assert_eq!(passing.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let waiting = snapshot(ticket);
    assert_eq!(
        waiting.action, 0,
        "foreground loss holds the policy write without issuing it"
    );
    assert_eq!(waiting.outcome, VAULT_SETTINGS_OUTCOME_NONE);
    assert_eq!(h.policy_writes, 0);
    assert_eq!(
        crate::vault_settings_work(ticket).status,
        VaultNativeStatus::InvalidHandle,
        "no policy write work is exposed while waiting for foreground"
    );
    let active = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_ACTIVE,
        NOW + 3,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_eq!(active.status, VaultNativeStatus::Ok);
    assert_ne!(
        active.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0,
        "foreground return publishes the waiting policy write"
    );
    assert_eq!(snapshot(ticket).action, VAULT_SETTINGS_ACTION_POLICY_WRITE);
    let terminal = h.drive_to_terminal(ticket, NOW + 4);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED);
    assert_eq!(h.policy_writes, 1);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn ending_the_work_ticket_finishes_a_taken_bind_wait() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(None);
    let ticket = new_ticket();
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let bind = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND, NOW);
    assert_eq!(bind.action, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND);
    let (work, work_revision, bytes) = work_bytes(ticket);
    assert_eq!(work, VAULT_SETTINGS_WORK_BIOMETRIC_BIND);
    assert_eq!(work_revision, bind.revision);
    assert_eq!(bytes.len(), 17);
    let canceled = cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 1);
    assert_eq!(
        canceled.reply, VAULT_SETTINGS_OUTCOME_NONE,
        "cancellation waits for the accepted bind result"
    );
    // Repeated delivery must park until the OS result or explicit work end.
    assert_eq!(
        cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 1).reply,
        VAULT_SETTINGS_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, 0);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let ended = snapshot(ticket);
    assert_eq!(ended.action, 0);
    assert_eq!(ended.outcome, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(
        cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 2).reply,
        VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
    );
    let next = new_ticket();
    let next_started = begin_settings(
        next,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(
        next_started.reply, VAULT_SETTINGS_OUTCOME_NONE,
        "an ended ticket never leaves settings busy"
    );
    assert_eq!(
        cancel(next, VAULT_SETTINGS_REASON_USER, NOW + 3).reply,
        VAULT_SETTINGS_OUTCOME_CANCELLED
    );
    assert_eq!(crate::vault_work_end(next), VaultNativeStatus::Ok);
}

#[test]
fn panic_inside_commit_clears_in_flight_state_and_releases_the_token() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let commit = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    assert_eq!(commit.action, VAULT_SETTINGS_ACTION_STEP);
    crate::wallet_api::steps::reset_cancel_records();
    crate::wallet_api::steps::panic_next_commit();
    let panicked = step(ticket, NOW + 1);
    assert_eq!(panicked.status, VaultNativeStatus::Internal);
    assert_eq!(panicked.reply, VAULT_SETTINGS_OUTCOME_STORAGE);
    let terminal = snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN);
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert!(
        !records.is_empty()
            && records
                .iter()
                .all(|(token, free)| token.iter().any(|byte| *byte != 0) && *free),
        "panic recovery releases the owned token outside the Viewing lock"
    );
    assert_eq!(
        cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 2).reply,
        VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN,
        "the panicked flow is no longer busy"
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn cancel_reports_the_stored_expiry_reason_not_the_later_caller_reason() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT, NOW);
    assert_eq!(submit(ticket, &token(ticket), NOW).wake_ms, 300_000);
    let expired = crate::vault_lifecycle_event(
        LIFECYCLE_WAKE,
        DEADLINE,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_ne!(
        expired.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0
    );
    let canceled = cancel(ticket, VAULT_SETTINGS_REASON_USER, DEADLINE + 1);
    assert_eq!(canceled.reply, VAULT_SETTINGS_OUTCOME_EXPIRED);
    assert_eq!(snapshot(ticket).outcome, VAULT_SETTINGS_OUTCOME_EXPIRED);
    assert_eq!(snapshot(ticket).action, 0);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn settings_policy_flow_completes_twice_in_one_process() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    for run in 0..2 {
        let ticket = new_ticket();
        let started = begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE, "run {run}");
        let terminal = h.drive_to_terminal(ticket, NOW);
        assert_eq!(
            terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED,
            "run {run}"
        );
        assert_eq!(terminal.action, 0, "run {run}");
        assert_eq!(
            h.record,
            Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL)),
            "run {run}"
        );
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
    assert_eq!(
        h.policy_writes, 2,
        "each completed run performs its policy write"
    );
}

#[test]
fn commit_and_ack_require_the_current_wallet_binding_session() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let commit = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    assert_eq!(commit.action, VAULT_SETTINGS_ACTION_STEP);
    assert!(crate::viewing_api::bump_wallet_session_for_test());
    let refused = step(ticket, NOW + 1);
    assert_eq!(refused.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let waiting = snapshot(ticket);
    assert_eq!(
        waiting.action, VAULT_SETTINGS_ACTION_CANCEL,
        "a replaced wallet binding cancels instead of committing"
    );
    assert_eq!(waiting.outcome, VAULT_SETTINGS_OUTCOME_NONE);
    assert_eq!(
        h.record,
        Some((true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS)),
        "the stale binding never committed the proof"
    );
    assert_eq!(
        cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 2).reply,
        VAULT_SETTINGS_OUTCOME_CANCELLED
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn settings_exports_are_panic_wrapped_by_behavior_on_invalid_inputs() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = new_ticket();
    let invalid = unsafe {
        crate::vault_settings_begin(
            ticket,
            VAULT_SETTINGS_OPERATION_ENABLE,
            1,
            std::ptr::null(),
            8,
            NOW,
            FOREGROUND,
            std::ptr::null(),
            24,
        )
    };
    assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
    assert_eq!(invalid.reply, VAULT_SETTINGS_OUTCOME_INVALID_REQUEST);
    let null_probe = unsafe { crate::vault_settings_probe(ticket, std::ptr::null(), 0, NOW) };
    assert_eq!(null_probe.status, VaultNativeStatus::InvalidInput);
    let null_submit = unsafe { crate::vault_settings_submit(ticket, std::ptr::null(), 0, NOW) };
    assert_eq!(null_submit.status, VaultNativeStatus::InvalidInput);
    let null_work = unsafe {
        crate::vault_settings_work_done(
            ticket,
            VAULT_SETTINGS_WORK_POLICY_READ,
            VAULT_SETTINGS_WORK_RESULT_OK,
            1,
            std::ptr::null(),
            10,
            NOW,
        )
    };
    assert_eq!(null_work.status, VaultNativeStatus::InvalidInput);
    assert_eq!(
        crate::vault_settings_biometric_done(ticket, 1, u32::MAX, NOW).status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        crate::vault_settings_ack_action(ticket, 1, NOW).reply,
        VAULT_SETTINGS_OUTCOME_ABSENT
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn ending_ticket_after_enable_bind_during_readback_is_cleanup_uncertain() {
    for interruption in [
        SettingsInterruption::Cancel,
        SettingsInterruption::Lock,
        SettingsInterruption::Background,
        SettingsInterruption::Expire,
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(None);
        let ticket = new_ticket();
        let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let _ = h.perform_action(ticket, NOW);
        assert_eq!(
            snapshot(ticket).action,
            VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT
        );
        let _ = h.perform_action(ticket, NOW);
        assert_eq!(
            snapshot(ticket).action,
            VAULT_SETTINGS_ACTION_BIOMETRIC_BIND
        );
        let readback = h.perform_action(ticket, NOW);
        assert_eq!(readback.action, VAULT_SETTINGS_ACTION_POLICY_READ);
        assert_eq!(h.record, Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL)));
        let at = if interruption == SettingsInterruption::Expire {
            DEADLINE
        } else {
            NOW + 1
        };
        let _ = interrupt_settings(ticket, interruption, at);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let ended = snapshot(ticket);
        assert_eq!(ended.action, 0, "{interruption:?}");
        assert_eq!(
            ended.outcome, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN,
            "{interruption:?}: a newly enrolled factor was not retired before the ticket ended"
        );
        assert_eq!(
            h.record,
            Some((true, VAULT_SETTINGS_POLICY_CREDENTIAL)),
            "{interruption:?}: the test fixture never retired the new factor"
        );
    }
}

#[test]
fn ending_ticket_without_sent_work_reports_cancelled_and_untaken_removal_cancelled() {
    enum Case {
        InitialRead,
        Prompt,
        UntakenWrite,
        UntakenRemoval,
    }
    for case in [
        Case::InitialRead,
        Case::Prompt,
        Case::UntakenWrite,
        Case::UntakenRemoval,
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        let ticket = new_ticket();
        match case {
            Case::InitialRead => {
                let started =
                    begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
                assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
                assert_eq!(snapshot(ticket).action, VAULT_SETTINGS_ACTION_POLICY_READ);
            }
            Case::Prompt => {
                let started = begin_settings(
                    ticket,
                    VAULT_SETTINGS_OPERATION_POLICY,
                    VAULT_SETTINGS_POLICY_CREDENTIAL,
                    &h.session,
                    NOW,
                );
                assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
                let _ = h.perform_action(ticket, NOW);
                assert_eq!(
                    snapshot(ticket).action,
                    VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT
                );
            }
            Case::UntakenWrite => {
                let ready = drive_to_policy_write(&mut h, ticket);
                assert_eq!(ready.action, VAULT_SETTINGS_ACTION_POLICY_WRITE);
            }
            Case::UntakenRemoval => {
                let ready = drive_to_removal(&mut h, ticket);
                assert_eq!(ready.action, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT);
            }
        }
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let ended = snapshot(ticket);
        assert_eq!(ended.action, 0);
        assert_eq!(
            ended.outcome,
            VAULT_SETTINGS_OUTCOME_CANCELLED,
            "case {} must not report storage doubt or cleanup uncertainty",
            match case {
                Case::InitialRead => "initial read",
                Case::Prompt => "prompt",
                Case::UntakenWrite => "untaken write",
                Case::UntakenRemoval => "untaken removal",
            }
        );
        assert_eq!(h.policy_writes, 0);
        assert_eq!(h.retires, 0);
    }
}

#[test]
fn ending_ticket_uses_command10_result_for_settings_commit_handle() {
    for (extra, expected) in [
        (vec![0], VAULT_SETTINGS_OUTCOME_CANCELLED),
        (vec![2], VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN),
        (vec![3], VAULT_SETTINGS_OUTCOME_CANCELLED),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        let ticket = new_ticket();
        let started = begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let ready = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
        assert_eq!(ready.action, VAULT_SETTINGS_ACTION_STEP);
        assert!(crate::wallet_api::gate_entry_present_for_test());
        crate::wallet_api::steps::reset_cancel_records();
        crate::wallet_api::steps::set_next_cleanup_cancel_reply(OK, 0, &extra);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        while (snapshot(ticket).outcome != expected
            || crate::wallet_api::steps::cancel_records_for_test().is_empty())
            && std::time::Instant::now() < deadline
        {
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
        let ended = snapshot(ticket);
        assert_eq!(ended.action, 0);
        assert_eq!(
            ended.outcome, expected,
            "command 10 settlement {extra:?} must decide the ended handle"
        );
        let records = crate::wallet_api::steps::cancel_records_for_test();
        assert!(
            records.len() == 1 && records[0].1 && records[0].0.iter().any(|b| *b != 0),
            "the ended handle is released once off the Viewing lock"
        );
    }
}

#[test]
fn cancelled_commit_without_byte_uses_command10_unchanged_and_does_not_block_storage() {
    for code in [PENDING, STALE] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        let ticket = new_ticket();
        let started = begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let ready = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
        assert_eq!(ready.action, VAULT_SETTINGS_ACTION_STEP);
        assert!(crate::wallet_api::gate_entry_present_for_test());
        crate::wallet_api::steps::reset_cancel_records();
        crate::wallet_api::flow_test_hooks::arm(crate::wallet_api::flow_test_hooks::Point::Commit);
        let worker = std::thread::spawn(move || {
            crate::wallet_api::steps::set_next_reply(
                crate::wallet_api::steps::TestStep::Commit,
                code,
                0,
                &[],
            );
            step(ticket, NOW + 1)
        });
        crate::wallet_api::flow_test_hooks::wait_reached(
            crate::wallet_api::flow_test_hooks::Point::Commit,
        );
        let cancelled = cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 2);
        assert_eq!(cancelled.reply, VAULT_SETTINGS_OUTCOME_NONE);
        crate::wallet_api::flow_test_hooks::release(
            crate::wallet_api::flow_test_hooks::Point::Commit,
        );
        let finished = worker.join().unwrap();
        assert_eq!(
            finished.reply, VAULT_SETTINGS_OUTCOME_CANCELLED,
            "reply code {code}: command 10 unchanged settles the cancelled commit"
        );
        let terminal = snapshot(ticket);
        assert_eq!(terminal.action, 0);
        assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_CANCELLED);
        assert!(
            !crate::wallet_api::gate_entry_present_for_test(),
            "command 10 unchanged routed the cancelled commit entry honestly"
        );
        let records = crate::wallet_api::steps::cancel_records_for_test();
        assert!(
            records.len() == 1 && records[0].1 && records[0].0.iter().any(|b| *b != 0),
            "command 10 runs once off the Viewing lock"
        );
    }
}

#[test]
fn lock_between_ack_and_grant_release_treats_unknown_grant_as_released() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let _ = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    let ack = h.perform_action(ticket, NOW);
    assert_eq!(ack.action, VAULT_SETTINGS_ACTION_STEP);
    crate::wallet_api::steps::reset_cancel_records();
    crate::wallet_api::flow_test_hooks::arm(crate::wallet_api::flow_test_hooks::Point::Ack);
    let worker = std::thread::spawn(move || step(ticket, NOW + 1));
    crate::wallet_api::flow_test_hooks::wait_reached(
        crate::wallet_api::flow_test_hooks::Point::Ack,
    );
    assert!(crate::wallet_api::change_grant_token_for_test().is_some());
    let locked = lock_now(NOW + 2);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0
    );
    // The real Lock executor's invalidation drops the grant, not just entries.
    crate::wallet_api::invalidate_pending();
    assert!(crate::wallet_api::change_grant_token_for_test().is_none());
    crate::wallet_api::flow_test_hooks::release(crate::wallet_api::flow_test_hooks::Point::Ack);
    let finished = worker.join().unwrap();
    assert_eq!(
        finished.reply, VAULT_SETTINGS_OUTCOME_CANCELLED,
        "an unknown grant is released, not cleanup doubt"
    );
    let terminal = snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_CANCELLED);
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(
        records.len(),
        1,
        "the lost grant release was attempted once"
    );
    assert!(
        records[0].1 && records[0].0.iter().any(|byte| *byte != 0),
        "command 10 ran off the Viewing lock with the exact grant"
    );
}

#[test]
fn ack_requires_current_wallet_binding_before_policy_write() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let _ = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    let ack = h.perform_action(ticket, NOW);
    assert_eq!(ack.action, VAULT_SETTINGS_ACTION_STEP);
    assert!(crate::viewing_api::bump_wallet_session_for_test());
    let refused = step(ticket, NOW + 1);
    assert_eq!(refused.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let revoked = snapshot(ticket);
    assert_eq!(
        revoked.action, VAULT_SETTINGS_ACTION_CANCEL,
        "a replaced binding cancels before the ACK can grant a policy write or removal"
    );
    assert_eq!(revoked.outcome, VAULT_SETTINGS_OUTCOME_NONE);
    assert_eq!(h.policy_writes, 0);
    assert_eq!(h.retires, 0);
    assert_eq!(
        h.record,
        Some((true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS))
    );
    assert_eq!(
        cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 2).reply,
        VAULT_SETTINGS_OUTCOME_CANCELLED
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn late_uncertain_enable_bind_then_lock_still_retires_before_storage() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(None);
    let ticket = new_ticket();
    let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let bind = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND, NOW);
    assert_eq!(bind.action, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND);
    let bind_revision = bind.revision;
    let (work, work_revision, bind_bytes) = work_bytes(ticket);
    assert_eq!(work, VAULT_SETTINGS_WORK_BIOMETRIC_BIND);
    assert_eq!(work_revision, bind_revision);
    assert_eq!(bind_bytes.len(), 17);
    let locked = lock_now(NOW + 1);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0
    );
    let late = work_done(
        ticket,
        VAULT_SETTINGS_WORK_BIOMETRIC_BIND,
        VAULT_SETTINGS_WORK_RESULT_UNCERTAIN,
        bind_revision,
        &[],
        NOW + 2,
    );
    assert_eq!(late.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let retiring = snapshot(ticket);
    assert_eq!(
        retiring.action, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT,
        "an uncertain late bind still owns the new enrollment"
    );
    assert_eq!(retiring.outcome, VAULT_SETTINGS_OUTCOME_NONE);
    let retiring_revision = retiring.revision;
    let locked_again = lock_now(NOW + 3);
    assert_eq!(locked_again.status, VaultNativeStatus::Ok);
    let still_retiring = snapshot(ticket);
    assert_eq!(
        still_retiring.action, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT,
        "Lock waits for the issued cleanup retirement"
    );
    assert_eq!(still_retiring.revision, retiring_revision);
    assert_eq!(still_retiring.outcome, VAULT_SETTINGS_OUTCOME_NONE);
    let (retire, retire_revision, retire_bytes) = work_bytes(ticket);
    assert_eq!(retire, VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE);
    assert_eq!(retire_revision, retiring_revision);
    assert_eq!(retire_bytes.len(), 17);
    let retired = work_done(
        ticket,
        VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE,
        VAULT_SETTINGS_WORK_RESULT_OK,
        retiring_revision,
        &[],
        NOW + 4,
    );
    assert_eq!(retired.reply, VAULT_SETTINGS_OUTCOME_STORAGE);
    let terminal = snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_STORAGE);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn settings_commit_and_ack_errors_release_owned_handles() {
    for ack_case in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        let ticket = new_ticket();
        let started = begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let _ = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
        crate::wallet_api::steps::reset_cancel_records();
        let (finished, expected) = if ack_case {
            let ack = h.perform_action(ticket, NOW);
            assert_eq!(ack.action, VAULT_SETTINGS_ACTION_STEP);
            crate::wallet_api::steps::set_next_reply(
                crate::wallet_api::steps::TestStep::Acknowledge,
                STORAGE,
                0,
                &[],
            );
            (step(ticket, NOW + 1), VAULT_SETTINGS_OUTCOME_STORAGE)
        } else {
            crate::wallet_api::steps::set_next_reply(
                crate::wallet_api::steps::TestStep::Commit,
                INVALID,
                0,
                &[],
            );
            (
                step(ticket, NOW + 1),
                VAULT_SETTINGS_OUTCOME_INVALID_REQUEST,
            )
        };
        assert_eq!(finished.reply, expected, "ack_case={ack_case}");
        let terminal = snapshot(ticket);
        assert_eq!(terminal.action, 0);
        assert_eq!(terminal.outcome, expected);
        assert!(
            !crate::wallet_api::gate_entry_present_for_test(),
            "ack_case={ack_case}: the owned handle is released on commit/ACK error"
        );
        let records = crate::wallet_api::steps::cancel_records_for_test();
        assert!(
            records.len() == 1 && records[0].1 && records[0].0.iter().any(|b| *b != 0),
            "ack_case={ack_case}: command 10 runs once off the Viewing lock"
        );
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn settings_starts_a_second_flow_after_cancel_expiry_and_ended_ticket() {
    #[derive(Clone, Copy, Debug)]
    enum Ending {
        Cancel,
        Expiry,
        TicketEnd,
    }
    for ending in [Ending::Cancel, Ending::Expiry, Ending::TicketEnd] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        let first = new_ticket();
        let started = begin_settings(
            first,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let ended_ticket = match ending {
            Ending::Cancel => {
                h.drive_until_action(first, VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT, NOW);
                assert_eq!(
                    cancel(first, VAULT_SETTINGS_REASON_USER, NOW + 1).reply,
                    VAULT_SETTINGS_OUTCOME_CANCELLED
                );
                false
            }
            Ending::Expiry => {
                h.drive_until_action(first, VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT, NOW);
                assert_eq!(submit(first, &token(first), NOW).wake_ms, 300_000);
                let _ = wake_now(first, DEADLINE);
                assert_eq!(
                    cancel(first, VAULT_SETTINGS_REASON_EXPIRED, DEADLINE + 1).reply,
                    VAULT_SETTINGS_OUTCOME_EXPIRED
                );
                false
            }
            Ending::TicketEnd => {
                let _ = h.drive_until_action(first, VAULT_SETTINGS_ACTION_STEP, NOW);
                assert!(crate::wallet_api::gate_entry_present_for_test());
                assert_eq!(crate::vault_work_end(first), VaultNativeStatus::Ok);
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
                while crate::wallet_api::gate_entry_present_for_test()
                    && std::time::Instant::now() < deadline
                {
                    std::thread::sleep(std::time::Duration::from_millis(1));
                }
                let ended = snapshot(first);
                assert_eq!(ended.action, 0);
                assert_eq!(ended.outcome, VAULT_SETTINGS_OUTCOME_CANCELLED);
                assert!(!crate::wallet_api::gate_entry_present_for_test());
                true
            }
        };
        if !ended_ticket {
            assert_eq!(crate::vault_work_end(first), VaultNativeStatus::Ok);
        }
        let second = new_ticket();
        let restarted = begin_settings(
            second,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(
            restarted.reply, VAULT_SETTINGS_OUTCOME_NONE,
            "ending {ending:?} must not leave settings busy"
        );
        let terminal = h.drive_to_terminal(second, NOW);
        assert_eq!(terminal.action, 0);
        assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_COMPLETED);
        assert_eq!(crate::vault_work_end(second), VaultNativeStatus::Ok);
    }
}

#[test]
fn wake_at_or_after_deadline_with_retry_ahead_ends_expired_without_waiting_for_retry() {
    for wake_at in [DEADLINE, DEADLINE + 3, DEADLINE + 10_000] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
        let ticket = new_ticket();
        let started = begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let _ = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
        crate::wallet_api::steps::set_next_reply(
            crate::wallet_api::steps::TestStep::Commit,
            PENDING,
            0,
            &[],
        );
        let pending = step(ticket, DEADLINE - 5);
        assert_eq!(pending.reply, VAULT_SETTINGS_OUTCOME_NONE);
        assert_eq!(pending.wake_ms, 5);
        assert_eq!(snapshot(ticket).retry_delay_ms, 10);
        let action = crate::vault_settings_ack_action(ticket, 0, wake_at);
        assert_eq!(
            action.wake_ms, 0,
            "wake_at {wake_at}: no wake is scheduled after the passed deadline"
        );
        let wake = wake_now(ticket, wake_at);
        assert_eq!(wake.status, VaultNativeStatus::Ok);
        let revoked = snapshot(ticket);
        assert_eq!(
            revoked.action, VAULT_SETTINGS_ACTION_CANCEL,
            "wake_at {wake_at}: the deadline acts even while the retry is ahead"
        );
        assert_eq!(revoked.outcome, VAULT_SETTINGS_OUTCOME_NONE);
        assert_eq!(
            cancel(ticket, VAULT_SETTINGS_REASON_USER, wake_at + 1).reply,
            VAULT_SETTINGS_OUTCOME_EXPIRED
        );
        let terminal = snapshot(ticket);
        assert_eq!(terminal.action, 0);
        assert_eq!(terminal.outcome, VAULT_SETTINGS_OUTCOME_EXPIRED);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn enable_bind_not_taken_is_cancelled_or_expired_by_interruptions_and_ticket_end() {
    for interruption in [
        SettingsInterruption::Lock,
        SettingsInterruption::Cancel,
        SettingsInterruption::Background,
        SettingsInterruption::Expire,
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(None);
        let ticket = new_ticket();
        let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let bind = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND, NOW);
        assert_eq!(bind.action, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND);
        // Do not call vault_settings_work: native never took the bind.
        let at = if interruption == SettingsInterruption::Expire {
            DEADLINE
        } else {
            NOW + 1
        };
        let interrupted = interrupt_settings(ticket, interruption, at);
        let expected = if interruption == SettingsInterruption::Expire {
            VAULT_SETTINGS_OUTCOME_EXPIRED
        } else {
            VAULT_SETTINGS_OUTCOME_CANCELLED
        };
        if interruption == SettingsInterruption::Cancel {
            assert_eq!(interrupted.reply, expected);
        } else {
            let waiting = snapshot(ticket);
            assert_eq!(
                waiting.action, VAULT_SETTINGS_ACTION_CANCEL,
                "{interruption:?}: an untaken bind is revoked at once"
            );
            assert_eq!(waiting.outcome, VAULT_SETTINGS_OUTCOME_NONE);
        }
        let finished = cancel(
            ticket,
            if interruption == SettingsInterruption::Expire {
                VAULT_SETTINGS_REASON_EXPIRED
            } else {
                VAULT_SETTINGS_REASON_USER
            },
            at + 1,
        );
        assert_eq!(finished.reply, expected, "{interruption:?}");
        let terminal = snapshot(ticket);
        assert_eq!(terminal.action, 0);
        assert_eq!(terminal.outcome, expected);
        assert_eq!(h.record, None);
        assert_eq!(h.retires, 0);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
    {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(None);
        let ticket = new_ticket();
        let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let bind = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND, NOW);
        assert_eq!(bind.action, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let ended = snapshot(ticket);
        assert_eq!(ended.action, 0);
        assert_eq!(ended.outcome, VAULT_SETTINGS_OUTCOME_CANCELLED);
        assert_eq!(h.record, None);
    }
}

#[test]
fn enable_bind_taken_waits_for_interruptions_and_late_retirement() {
    for interruption in [
        SettingsInterruption::Lock,
        SettingsInterruption::Cancel,
        SettingsInterruption::Background,
        SettingsInterruption::Expire,
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(None);
        let ticket = new_ticket();
        let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let bind = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND, NOW);
        assert_eq!(bind.action, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND);
        let (work, work_revision, bytes) = work_bytes(ticket);
        assert_eq!(work, VAULT_SETTINGS_WORK_BIOMETRIC_BIND);
        assert_eq!(work_revision, bind.revision);
        assert_eq!(bytes.len(), 17);
        let at = if interruption == SettingsInterruption::Expire {
            DEADLINE
        } else {
            NOW + 1
        };
        let interrupted = interrupt_settings(ticket, interruption, at);
        if interruption == SettingsInterruption::Cancel {
            assert_eq!(
                interrupted.reply, VAULT_SETTINGS_OUTCOME_NONE,
                "cancel waits for the taken bind result"
            );
        } else if interruption == SettingsInterruption::Lock {
            assert_ne!(
                interrupted.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
                0
            );
        }
        let waiting = snapshot(ticket);
        assert_eq!(
            waiting.action, VAULT_SETTINGS_ACTION_CANCEL,
            "{interruption:?}: a taken bind waits for its result"
        );
        assert_eq!(waiting.outcome, VAULT_SETTINGS_OUTCOME_NONE);
        let late = work_done(
            ticket,
            VAULT_SETTINGS_WORK_BIOMETRIC_BIND,
            VAULT_SETTINGS_WORK_RESULT_OK,
            work_revision,
            &[],
            at + 2,
        );
        assert_eq!(late.reply, VAULT_SETTINGS_OUTCOME_NONE, "{interruption:?}");
        let retiring = snapshot(ticket);
        assert_eq!(retiring.action, VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT);
        assert_eq!(retiring.outcome, VAULT_SETTINGS_OUTCOME_NONE);
        let (retire, retire_revision, retire_bytes) = work_bytes(ticket);
        assert_eq!(retire, VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE);
        assert_eq!(retire_revision, retiring.revision);
        assert_eq!(retire_bytes.len(), 17);
        let retired = work_done(
            ticket,
            VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE,
            VAULT_SETTINGS_WORK_RESULT_OK,
            retiring.revision,
            &[],
            at + 3,
        );
        let expected = if interruption == SettingsInterruption::Expire {
            VAULT_SETTINGS_OUTCOME_EXPIRED
        } else {
            VAULT_SETTINGS_OUTCOME_CANCELLED
        };
        assert_eq!(retired.reply, expected, "{interruption:?}");
        let terminal = snapshot(ticket);
        assert_eq!(terminal.action, 0);
        assert_eq!(terminal.outcome, expected);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
    {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(None);
        let ticket = new_ticket();
        let started = begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW);
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let bind = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND, NOW);
        assert_eq!(bind.action, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND);
        let (work, work_revision, bytes) = work_bytes(ticket);
        assert_eq!(work, VAULT_SETTINGS_WORK_BIOMETRIC_BIND);
        assert_eq!(work_revision, bind.revision);
        assert_eq!(bytes.len(), 17);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let ended = snapshot(ticket);
        assert_eq!(ended.action, 0);
        assert_eq!(ended.outcome, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN);
    }
}

#[test]
fn retry_delay_marks_the_next_ack_step_due_now_while_deadline_is_298s_away() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let _ = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    let commit = step(ticket, NOW + 2_000);
    assert_eq!(commit.reply, VAULT_SETTINGS_OUTCOME_NONE);
    assert_eq!(commit.wake_ms, 298_000);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_SETTINGS_ACTION_STEP);
    assert_eq!(snap.retry_delay_ms, 0, "the ACK STEP is due at once");
    let acked = step(ticket, NOW + 2_000);
    assert_eq!(acked.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let _ = h.drive_to_terminal(ticket, NOW + 2_001);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn retry_delay_wake_clears_the_hold_while_deadline_is_still_ahead() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let _ = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        PENDING,
        0,
        &[],
    );
    let pending = step(ticket, NOW + 2_000);
    assert_eq!(pending.reply, VAULT_SETTINGS_OUTCOME_NONE);
    assert_eq!(pending.wake_ms, 10);
    assert_eq!(snapshot(ticket).retry_delay_ms, 10);
    let wake = wake_now(ticket, NOW + 2_010);
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_SETTINGS_ACTION_STEP);
    assert_eq!(snap.retry_delay_ms, 0, "WAKE consumes the retry hold");
    let _ = cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 2_011);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn wake_only_driver_past_deadline_ends_the_settings_flow() {
    let _guard = crate::lock_process_owner_for_test();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_THEN_BIOMETRICS));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let _ = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        PENDING,
        0,
        &[],
    );
    let mut now = DEADLINE - 5;
    let mut pending_seen = false;
    let mut ended = false;
    for _ in 0..24 {
        let snap = snapshot(ticket);
        if snap.action == 0
            && snap.outcome != VAULT_SETTINGS_OUTCOME_NONE
            && snap.flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING == 0
        {
            ended = true;
            break;
        }
        if snap.retry_delay_ms > 0 {
            now = now.saturating_add(snap.retry_delay_ms);
            let wake = wake_now(ticket, now);
            assert_eq!(wake.status, VaultNativeStatus::Ok);
        } else {
            let next = h.perform_action(ticket, now);
            if !pending_seen && next.action == VAULT_SETTINGS_ACTION_STEP {
                pending_seen = true;
            }
        }
    }
    assert!(
        ended,
        "the settings flow must end inside the WAKE-only driver"
    );
    assert!(
        pending_seen,
        "the settings commit retry ran before the deadline"
    );
    assert_eq!(
        snapshot(ticket).outcome,
        VAULT_SETTINGS_OUTCOME_EXPIRED,
        "the bytes-less commit ended expired, never a clean success"
    );
    assert_eq!(
        snapshot(ticket).flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING,
        0
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

fn wait_controlled_attempt() {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while !crate::wallet_api::release::control::attempt_waiting() {
        assert!(
            std::time::Instant::now() < deadline,
            "controlled release attempt not reached"
        );
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
}

#[test]
fn settings_ended_clean_release_reports_delay_wake_and_clears_with_new_revision() {
    let _guard = crate::lock_process_owner_for_test();
    let _control = crate::wallet_api::release::control::arm();
    let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_CREDENTIAL));
    let ticket = new_ticket();
    let started = begin_settings(
        ticket,
        VAULT_SETTINGS_OPERATION_POLICY,
        VAULT_SETTINGS_POLICY_CREDENTIAL,
        &h.session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
    let ready = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
    assert_eq!(ready.action, VAULT_SETTINGS_ACTION_STEP);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let pending = snapshot(ticket);
    assert_eq!(pending.outcome, VAULT_SETTINGS_OUTCOME_CANCELLED);
    assert_ne!(
        pending.flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING,
        0,
        "the ended flow keeps the pending release flag"
    );
    assert!(pending.retry_delay_ms > 0);
    let wake = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_WAKE,
        NOW + pending.retry_delay_ms,
        FOREGROUND,
        0,
    );
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    let acked = crate::vault_settings_ack_action(ticket, pending.revision, NOW);
    assert_eq!(acked.status, VaultNativeStatus::Ok);
    assert!(
        crate::wallet_api::release::control::run_job_with(
            crate::wallet_api::release::control::Attempt::Unchanged
        ),
        "the cleanup job was pending"
    );
    let settled = snapshot(ticket);
    assert_eq!(
        settled.outcome, VAULT_SETTINGS_OUTCOME_CANCELLED,
        "clean answer keeps the same outcome"
    );
    assert_eq!(settled.flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING, 0);
    assert!(settled.retry_delay_ms == 0);
    assert!(
        settled.revision > pending.revision,
        "clearing the flag must raise a fresh revision even for the same outcome"
    );
    let effect = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_WAKE,
        NOW + pending.retry_delay_ms,
        FOREGROUND,
        0,
    );
    assert_ne!(
        effect.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETTINGS,
        0
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
}

#[test]
fn settings_sent_commit_release_is_not_final_until_uncertain_answer_arrives() {
    for end_ticket in [true, false] {
        let _guard = crate::lock_process_owner_for_test();
        let _control = crate::wallet_api::release::control::arm();
        let mut h = NativeHarness::new(record_true(true, VAULT_SETTINGS_POLICY_CREDENTIAL));
        let ticket = new_ticket();
        let started = begin_settings(
            ticket,
            VAULT_SETTINGS_OPERATION_POLICY,
            VAULT_SETTINGS_POLICY_CREDENTIAL,
            &h.session,
            NOW,
        );
        assert_eq!(started.reply, VAULT_SETTINGS_OUTCOME_NONE);
        let ready = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_STEP, NOW);
        assert_eq!(ready.action, VAULT_SETTINGS_ACTION_STEP);
        let mut worker = crate::wallet_api::release::control::spawn_call(move || {
            crate::wallet_api::steps::set_next_reply(
                crate::wallet_api::steps::TestStep::Commit,
                STALE,
                0,
                &[],
            );
            step(ticket, NOW + 1)
        });
        wait_controlled_attempt();
        if end_ticket {
            assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
            let during = snapshot(ticket);
            assert_ne!(
                during.flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING,
                0,
                "ended flow must keep the release pending flag"
            );
        } else {
            let second = cancel(ticket, VAULT_SETTINGS_REASON_USER, NOW + 2);
            assert_eq!(
                second.reply, VAULT_SETTINGS_OUTCOME_NONE,
                "a second cancel while the sent-commit release runs keeps waiting"
            );
            let during = snapshot(ticket);
            assert_ne!(during.flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING, 0);
            assert_ne!(during.outcome, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN);
        }
        crate::wallet_api::release::control::supply_and_step(
            crate::wallet_api::release::control::Attempt::Uncertain,
        );
        let finished = worker
            .try_finish()
            .expect("controlled event finished")
            .expect("step result");
        assert_eq!(
            finished.reply, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN,
            "end_ticket={end_ticket}"
        );
        let end = snapshot(ticket);
        assert_eq!(end.action, 0);
        assert_eq!(end.outcome, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN);
        assert_eq!(end.flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING, 0);
        assert!(!crate::wallet_api::gate_entry_present_for_test());
        if !end_ticket {
            let _ = crate::vault_work_end(ticket);
        }
    }
}

#[test]
fn bind_receipt_observing_deadline_or_changed_binding_retires_before_terminal() {
    for expired in [true, false] {
        let _guard = crate::lock_process_owner_for_test();
        let mut h = NativeHarness::new(None);
        let ticket = new_ticket();
        assert_eq!(
            begin_settings(ticket, VAULT_SETTINGS_OPERATION_ENABLE, 1, &h.session, NOW).reply,
            0
        );
        let bind = h.drive_until_action(ticket, VAULT_SETTINGS_ACTION_BIOMETRIC_BIND, NOW);
        let (work, revision, _) = work_bytes(ticket);
        assert_eq!(revision, bind.revision);
        assert_eq!(work, VAULT_SETTINGS_WORK_BIOMETRIC_BIND);
        if !expired {
            assert!(crate::viewing_api::bump_wallet_session_for_test());
        }
        let now = if expired { DEADLINE } else { NOW + 1 };
        assert_eq!(
            work_done(
                ticket,
                work,
                VAULT_SETTINGS_WORK_RESULT_OK,
                revision,
                &[],
                now
            )
            .reply,
            0
        );
        assert_eq!(
            snapshot(ticket).action,
            VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT
        );
        let (work, revision, _) = work_bytes(ticket);
        assert_eq!(work, VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE);
        let expected = if expired {
            VAULT_SETTINGS_OUTCOME_EXPIRED
        } else {
            VAULT_SETTINGS_OUTCOME_CANCELLED
        };
        assert_eq!(
            work_done(
                ticket,
                work,
                VAULT_SETTINGS_WORK_RESULT_OK,
                revision,
                &[],
                now + 1
            )
            .reply,
            expected
        );
        assert_eq!(
            cancel(ticket, VAULT_SETTINGS_REASON_USER, now + 2).reply,
            expected
        );
        assert_eq!(snapshot(ticket).action, 0);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}
