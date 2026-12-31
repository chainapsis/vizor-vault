use super::*;
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_DRAIN, LIFECYCLE_USER_LOCK, LIFECYCLE_WAKE,
    vault_lifecycle_event,
};
use crate::viewing_api::*;

const NOW: u64 = 1_000_000;
const FRONT: u32 = 1
    | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE
    | crate::viewing_api::admission::VAULT_FACT_UNCOVERED;
const OLD_PIN: &[u8] = b"012345";
const NEW_PIN: &[u8] = b"654321";
const THIRD_PIN: &[u8] = b"777777";
const SECOND_PIN: &[u8] = b"123456";
const WRONG_PIN: &[u8] = b"000000";
const KIND_CHANGE: u32 = 8;

fn ticket() -> u64 {
    let ticket = crate::vault_work_begin(crate::VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    ticket
}

fn begin_change_at(now_ms: u64) -> u64 {
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, now_ms, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    let ticket = ticket();
    let boot = [1u8; 24];
    let begun = unsafe {
        crate::vault_credential_begin(
            ticket,
            KIND_CHANGE,
            VAULT_CREDENTIAL_PURPOSE_CURRENT,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            now_ms,
            FRONT,
            0,
            boot.as_ptr(),
            boot.len(),
        )
    };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(begun.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    ticket
}

fn snap(ticket: u64) -> VaultCredentialSnapshot {
    crate::vault_credential_snapshot(ticket)
}

fn prompt(ticket: u64) -> VaultCredentialPrompt {
    crate::vault_credential_prompt(ticket)
}

fn token(ticket: u64) -> Vec<u8> {
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    assert!(out.iter().any(|byte| *byte != 0));
    out.to_vec()
}

fn submit(ticket: u64, token: &[u8], now_ms: u64) -> VaultLifecycleResult {
    unsafe { crate::vault_credential_submit(ticket, token.as_ptr(), token.len(), now_ms) }
}

fn probe(ticket: u64, credential: &[u8], candidate: &[u8], now_ms: u64) -> VaultLifecycleResult {
    let cptr = if candidate.is_empty() {
        std::ptr::null()
    } else {
        candidate.as_ptr()
    };
    unsafe {
        crate::vault_credential_probe(
            ticket,
            credential.as_ptr(),
            credential.len(),
            cptr,
            candidate.len(),
            now_ms,
        )
    }
}

fn work_done(ticket: u64, work: u32, bytes: &[u8], now_ms: u64) -> VaultLifecycleResult {
    let ptr = if bytes.is_empty() {
        std::ptr::null()
    } else {
        bytes.as_ptr()
    };
    unsafe {
        crate::vault_credential_work_done(
            ticket,
            work,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            snap(ticket).revision,
            ptr,
            bytes.len(),
            now_ms,
        )
    }
}

fn work_done_with_revision(
    ticket: u64,
    work: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let ptr = if bytes.is_empty() {
        std::ptr::null()
    } else {
        bytes.as_ptr()
    };
    unsafe {
        crate::vault_credential_work_done(
            ticket,
            work,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            revision,
            ptr,
            bytes.len(),
            now_ms,
        )
    }
}

fn ack(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_credential_ack_action(ticket, snap(ticket).revision, now_ms)
}

fn prompt_done(ticket: u64, reason: u32, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_credential_prompt_done(ticket, reason, now_ms)
}

fn free_work(work: VaultCredentialWork) {
    if !work.bytes.data.is_null() {
        unsafe {
            crate::vault_mobile_free(crate::VaultMobileBuffer {
                data: work.bytes.data,
                len: work.bytes.len,
            });
        }
    }
}

fn check_policy_work(ticket: u64, now_ms: u64) {
    let work = crate::vault_credential_work(ticket);
    assert_eq!(work.status, VaultNativeStatus::Ok);
    assert_eq!(work.work, VAULT_CREDENTIAL_WORK_POLICY_READ);
    assert_eq!(work.revision, snap(ticket).revision);
    assert_eq!(work.bytes.len, 17);
    free_work(work);
    let _ = now_ms;
}

fn counter_bytes() -> Vec<u8> {
    crate::storage::with_wallet(|files| files.counter())
        .unwrap()
        .map(|value| value.to_vec())
        .unwrap_or_default()
}

fn cancel_records() -> Vec<(Vec<u8>, bool)> {
    crate::wallet_api::steps::cancel_records_for_test()
}

fn wait_for_cancel_records(expected: usize) -> Vec<(Vec<u8>, bool)> {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    loop {
        let records = cancel_records();
        if records.len() >= expected || std::time::Instant::now() >= deadline {
            return records;
        }
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
}

fn expect_one_more_cancel_record(before: usize) {
    let records = wait_for_cancel_records(before + 1);
    assert_eq!(
        records.len(),
        before + 1,
        "one command 10 release for the dropped continuation or token"
    );
    let (token, viewing_lock_free) = &records[before];
    assert_eq!(token.len(), 32);
    assert!(token.iter().any(|byte| *byte != 0));
    assert!(
        *viewing_lock_free,
        "command 10 runs after the Viewing lock is dropped"
    );
}

fn finish_lock_wait(result: VaultLifecycleResult, now_ms: u64) {
    if result.ticket == 0 {
        return;
    }
    let mut settled = false;
    for step in 0..128u64 {
        let at = now_ms.saturating_add(step);
        let _ = vault_lifecycle_event(
            LIFECYCLE_DRAIN,
            at,
            FRONT | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
            0,
        );
        let wake = vault_lifecycle_event(
            LIFECYCLE_WAKE,
            at,
            FRONT | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
            result.ticket,
        );
        if wake.reply != 0 {
            assert_eq!(
                wake.reply,
                crate::viewing_api::lifecycle::LIFECYCLE_REPLY_LOCKED
            );
            settled = true;
            break;
        }
    }
    assert!(settled, "user Lock did not settle");
}

fn unlock_after_lock(root: &[u8], pin: &[u8], now_ms: u64) {
    let ticket = ticket();
    let boot = [1u8; 24];
    let begun = unsafe {
        crate::vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            now_ms,
            FRONT,
            0,
            boot.as_ptr(),
            boot.len(),
        )
    };
    assert_eq!(begun.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(ack(ticket, now_ms).reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let issued = token(ticket);
    assert_eq!(
        submit(ticket, &issued, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    assert_eq!(
        work_done(ticket, VAULT_CREDENTIAL_WORK_ROOT_READ, root, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
    assert_eq!(
        probe(ticket, pin, &[], now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    check_policy_work(ticket, now_ms);
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            &[0, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL as u8],
            now_ms,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED
    );
    let _ = crate::vault_work_end(ticket);
}

fn complete_policy(ticket: u64, enrolled: bool, signing_policy: u32, now_ms: u64) {
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    check_policy_work(ticket, now_ms);
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            &[u8::from(enrolled), signing_policy as u8,],
            now_ms,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
}

fn probe_old_pin_to_policy(ticket: u64, root: &[u8], pin: &[u8], now_ms: u64) {
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CURRENT);
    let presented = ack(ticket, now_ms);
    assert_eq!(presented.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let issued = token(ticket);
    assert_eq!(
        submit(ticket, &issued, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    assert_eq!(
        work_done(ticket, VAULT_CREDENTIAL_WORK_ROOT_READ, root, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
    assert_eq!(
        probe(ticket, pin, &[], now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let snap = snap(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
}

fn probe_old_pin_to_new_prompt(ticket: u64, root: &[u8], pin: &[u8], now_ms: u64) {
    probe_old_pin_to_policy(ticket, root, pin, now_ms);
    complete_policy(
        ticket,
        false,
        VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
        now_ms,
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(
        crate::vault_credential_step(ticket, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(
        crate::vault_credential_step(ticket, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let waiting = snap(ticket);
    assert_eq!(waiting.action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(waiting.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        prompt(ticket).purpose,
        VAULT_CREDENTIAL_PURPOSE_SET,
        "old passcode proof returns to the new passcode prompt"
    );
}

fn advance_wrong_old_pin(ticket: u64, root: &[u8], pin: &[u8], now_ms: u64) {
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CURRENT);
    let before_counter = counter_bytes();
    let issued = token(ticket);
    assert_eq!(
        submit(ticket, &issued, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    assert_eq!(
        work_done(ticket, VAULT_CREDENTIAL_WORK_ROOT_READ, root, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
    assert_eq!(
        probe(ticket, pin, &[], now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let after_probe = snap(ticket);
    assert_eq!(after_probe.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        after_probe.action, VAULT_CREDENTIAL_ACTION_STEP,
        "wrong old PIN goes straight to commit without policy or biometrics"
    );
    assert_eq!(
        crate::vault_credential_step(ticket, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let after = snap(ticket);
    assert_eq!(after.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(after.action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CURRENT);
    assert_eq!(prompt(ticket).feedback, VAULT_CREDENTIAL_FEEDBACK_MISMATCH);
    assert_ne!(
        counter_bytes(),
        before_counter,
        "the wrong old PIN is charged before comparison"
    );
}

fn advance_new_pin_to_probe(ticket: u64, root: &[u8], now_ms: u64) {
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_SET);
    let first = token(ticket);
    assert_eq!(
        submit(ticket, &first, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CONFIRM);
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    let second = token(ticket);
    assert_eq!(
        submit(ticket, &second, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    assert_eq!(
        work_done(ticket, VAULT_CREDENTIAL_WORK_ROOT_READ, root, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
}

fn submit_new_pin_to_step(ticket: u64, root: &[u8], pin: &[u8], typo: Option<&[u8]>, now_ms: u64) {
    advance_new_pin_to_probe(ticket, root, now_ms);
    if let Some(wrong) = typo {
        assert_eq!(
            probe(ticket, pin, wrong, now_ms).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_SET);
        assert_eq!(
            prompt(ticket).feedback,
            VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH
        );
        assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
        advance_new_pin_to_probe(ticket, root, now_ms);
    }
    assert_eq!(
        probe(ticket, pin, pin, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
}

fn finish_change(ticket: u64, now_ms: u64) -> u32 {
    finish_change_expecting(ticket, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED, now_ms)
}

fn finish_change_expecting(ticket: u64, expected: u32, now_ms: u64) -> u32 {
    assert_eq!(
        crate::vault_credential_step(ticket, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let finished = crate::vault_credential_step(ticket, now_ms);
    assert_eq!(snap(ticket).outcome, expected);
    assert_eq!(finished.reply, expected);
    assert_eq!(snap(ticket).action, 0);
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
    let _ = crate::vault_work_end(ticket);
    expected
}

fn cancel_prompt_and_wait(ticket: u64, reason: u32, now_ms: u64) {
    let before = cancel_records().len();
    let cancelled = crate::vault_credential_cancel(ticket, reason, now_ms);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snap(ticket).action, 0);
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
    expect_one_more_cancel_record(before);
    let _ = crate::vault_work_end(ticket);
}

fn open_two_wallet_store() -> Vec<u8> {
    let (root, current) = open_account_wallet(NetworkId::Mainnet);
    admit_next_addition();
    let (_, done) = round(
        &root,
        &current.doc,
        &current.counter,
        SECOND_PIN,
        material().as_slice(),
        6,
        &[],
    );
    assert_eq!(done.code, OK);
    root
}

fn assert_old_pin_fails_new_pin_succeeds(root: &[u8], old_pin: &[u8], new_pin: &[u8], now_ms: u64) {
    let rejected = begin_change_at(now_ms);
    advance_wrong_old_pin(rejected, root, old_pin, now_ms);
    assert_eq!(prompt(rejected).purpose, VAULT_CREDENTIAL_PURPOSE_CURRENT);
    assert_eq!(
        prompt(rejected).feedback,
        VAULT_CREDENTIAL_FEEDBACK_MISMATCH
    );
    let cancelled =
        crate::vault_credential_cancel(rejected, VAULT_CREDENTIAL_REASON_USER, now_ms + 1);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snap(rejected).action, 0);
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(rejected));
    let _ = crate::vault_work_end(rejected);

    let accepted = begin_change_at(now_ms + 2);
    probe_old_pin_to_new_prompt(accepted, root, new_pin, now_ms + 2);
    let before = cancel_records().len();
    let cancelled =
        crate::vault_credential_cancel(accepted, VAULT_CREDENTIAL_REASON_USER, now_ms + 3);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(accepted));
    expect_one_more_cancel_record(before);
    let _ = crate::vault_work_end(accepted);
}

#[test]
fn pin_change_confirm_back_typo_and_second_change_in_one_process() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let first = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(first, &root, OLD_PIN, NOW);
    // Confirm Back keeps the grant and original deadline, returning to Set.
    let first_token = token(first);
    assert_eq!(
        submit(first, &first_token, NOW + 1).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(prompt(first).purpose, VAULT_CREDENTIAL_PURPOSE_CONFIRM);
    assert_eq!(
        prompt_done(first, VAULT_CREDENTIAL_PROMPT_DONE_BACK, NOW + 2).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(prompt(first).purpose, VAULT_CREDENTIAL_PURPOSE_SET);
    assert!(snap(first).action != 0);
    // A confirm typo costs no attempt; the same grant still completes.
    submit_new_pin_to_step(first, &root, NEW_PIN, Some(WRONG_PIN), NOW + 3);
    finish_change(first, NOW + 6);
    assert_old_pin_fails_new_pin_succeeds(&root, OLD_PIN, NEW_PIN, NOW + 10);

    // The same process can change again using the new PIN and leaves it valid.
    let second = begin_change_at(NOW + 30);
    probe_old_pin_to_new_prompt(second, &root, NEW_PIN, NOW + 30);
    submit_new_pin_to_step(second, &root, THIRD_PIN, None, NOW + 31);
    finish_change(second, NOW + 32);
    assert_old_pin_fails_new_pin_succeeds(&root, NEW_PIN, THIRD_PIN, NOW + 40);
    let third = begin_change_at(NOW + 60);
    probe_old_pin_to_new_prompt(third, &root, THIRD_PIN, NOW + 60);
    cancel_prompt_and_wait(third, VAULT_CREDENTIAL_REASON_USER, NOW + 61);
}

#[test]
fn confirmation_typo_costs_no_attempt_and_keeps_continuation() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW);
    advance_new_pin_to_probe(ticket, &root, NOW + 1);
    let before_counter = counter_bytes();
    let before = snap(ticket);
    assert_eq!(
        probe(ticket, NEW_PIN, WRONG_PIN, NOW + 1).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let after = snap(ticket);
    assert_eq!(after.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(after.action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_SET);
    assert_eq!(
        prompt(ticket).feedback,
        VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH
    );
    assert!(after.revision > before.revision);
    assert_eq!(
        counter_bytes(),
        before_counter,
        "a confirmation typo compares before reserving any attempt"
    );
    submit_new_pin_to_step(ticket, &root, NEW_PIN, None, NOW + 2);
    finish_change(ticket, NOW + 3);
    assert_old_pin_fails_new_pin_succeeds(&root, OLD_PIN, NEW_PIN, NOW + 10);
}

#[test]
fn wrong_old_pin_is_charged_stays_alive_reports_wait_and_matching_retry_succeeds() {
    let _global = crate::global_c_abi_test_guard();
    crate::round_api::freeze_elapsed_time_for_test();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let ticket = begin_change_at(NOW);
    let mut attempts = 0u32;
    let waited = loop {
        attempts += 1;
        advance_wrong_old_pin(ticket, &root, WRONG_PIN, NOW);
        let current = prompt(ticket);
        assert_eq!(current.purpose, VAULT_CREDENTIAL_PURPOSE_CURRENT);
        assert_eq!(current.feedback, VAULT_CREDENTIAL_FEEDBACK_MISMATCH);
        assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert!(snap(ticket).action != 0);
        if current.delay_ms > 0 {
            break current.delay_ms;
        }
        assert!(attempts < 8, "wrong attempts must charge the shared delay");
    };
    assert!(
        attempts >= 5,
        "the first failures are charged before the wait begins"
    );
    assert_eq!(waited, 60_000);
    // Early submission stays at the old prompt with the remaining wait.
    let early_token = token(ticket);
    let early = submit(ticket, &early_token, NOW + 1_000);
    assert_eq!(early.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CURRENT);
    assert_eq!(prompt(ticket).delay_ms, waited - 1_000);
    // At the wait boundary the matching old PIN is accepted and continues.
    let retry_at = NOW + waited;
    let retry_token = token(ticket);
    assert_eq!(
        submit(ticket, &retry_token, retry_at).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    assert_eq!(
        work_done(ticket, VAULT_CREDENTIAL_WORK_ROOT_READ, &root, retry_at).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
    assert_eq!(
        probe(ticket, OLD_PIN, &[], retry_at).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, retry_at);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snap(ticket).action, 0);
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn change_window_starts_at_current_submission_expires_at_every_phase_and_leaves_old_pin() {
    // Waiting at the initial Current prompt before any submission has no window.
    {
        let _global = crate::global_c_abi_test_guard();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let ticket = begin_change_at(NOW);
        let idle = vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 120_000, FRONT, 0);
        assert_eq!(idle.status, VaultNativeStatus::Ok);
        assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
        assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CURRENT);
        assert_eq!(
            crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 120_001)
                .reply,
            VAULT_CREDENTIAL_OUTCOME_CANCELLED
        );
        assert_eq!(snap(ticket).action, 0);
        let _ = crate::vault_work_end(ticket);
        let _ = root;
    }
    let phases = [
        "root",
        "probe-old",
        "policy",
        "biometric",
        "set-prompt",
        "confirm-back",
        "probe-new",
        "commit-new",
        "ack-old",
    ];
    for phase in phases {
        let _global = crate::global_c_abi_test_guard();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let submitted_at = NOW + 5_000;
        let deadline = submitted_at + 300_000;
        let before_records = cancel_records().len();
        match phase {
            "root" => {
                let ticket = begin_change_at(NOW);
                let issued = token(ticket);
                assert_eq!(
                    submit(ticket, &issued, submitted_at).reply,
                    VAULT_CREDENTIAL_OUTCOME_NONE
                );
                assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
                let late = work_done(ticket, VAULT_CREDENTIAL_WORK_ROOT_READ, &root, deadline);
                assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).action, 0);
                assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
                let _ = crate::vault_work_end(ticket);
            }
            "probe-old" => {
                let ticket = begin_change_at(NOW);
                let issued = token(ticket);
                assert_eq!(
                    submit(ticket, &issued, submitted_at).reply,
                    VAULT_CREDENTIAL_OUTCOME_NONE
                );
                assert_eq!(
                    work_done(ticket, VAULT_CREDENTIAL_WORK_ROOT_READ, &root, submitted_at).reply,
                    VAULT_CREDENTIAL_OUTCOME_NONE
                );
                assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
                let late = probe(ticket, OLD_PIN, &[], deadline);
                assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).action, 0);
                let _ = crate::vault_work_end(ticket);
            }
            "policy" => {
                let ticket = begin_change_at(NOW);
                probe_old_pin_to_policy(ticket, &root, OLD_PIN, submitted_at);
                check_policy_work(ticket, submitted_at);
                let expired = work_done(
                    ticket,
                    VAULT_CREDENTIAL_WORK_POLICY_READ,
                    &[0, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL as u8],
                    deadline,
                );
                assert_eq!(expired.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).action, 0);
                expect_one_more_cancel_record(before_records);
                let _ = crate::vault_work_end(ticket);
            }
            "biometric" => {
                let ticket = begin_change_at(NOW);
                probe_old_pin_to_policy(ticket, &root, OLD_PIN, submitted_at);
                complete_policy(
                    ticket,
                    true,
                    VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
                    submitted_at,
                );
                assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_BIOMETRIC);
                let expired = crate::vault_credential_biometric_done(
                    ticket,
                    snap(ticket).revision,
                    VAULT_CREDENTIAL_BIOMETRIC_SUCCESS,
                    deadline,
                );
                assert_eq!(expired.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).action, 0);
                expect_one_more_cancel_record(before_records);
                let _ = crate::vault_work_end(ticket);
            }
            "set-prompt" => {
                let ticket = begin_change_at(NOW);
                probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, submitted_at);
                let before = snap(ticket);
                let tick = vault_lifecycle_event(LIFECYCLE_WAKE, deadline - 1, FRONT, 0);
                assert_eq!(tick.status, VaultNativeStatus::Ok);
                assert_eq!(snap(ticket), before, "window is not yet over");
                let expired = vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FRONT, 0);
                assert_ne!(
                    expired.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
                    0
                );
                assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
                assert!(
                    crate::viewing_api::operation::flow_revoked_material_cleared_for_test(ticket)
                );
                let cancelled = crate::vault_credential_cancel(
                    ticket,
                    VAULT_CREDENTIAL_REASON_EXPIRED,
                    deadline,
                );
                assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).action, 0);
                expect_one_more_cancel_record(before_records);
                let _ = crate::vault_work_end(ticket);
            }
            "confirm-back" => {
                let ticket = begin_change_at(NOW);
                probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, submitted_at);
                let first = token(ticket);
                assert_eq!(
                    submit(ticket, &first, submitted_at + 5_000).reply,
                    VAULT_CREDENTIAL_OUTCOME_NONE
                );
                assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CONFIRM);
                assert_eq!(
                    prompt_done(
                        ticket,
                        VAULT_CREDENTIAL_PROMPT_DONE_BACK,
                        submitted_at + 10_000
                    )
                    .reply,
                    VAULT_CREDENTIAL_OUTCOME_NONE
                );
                assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_SET);
                let tick = vault_lifecycle_event(LIFECYCLE_WAKE, deadline - 1, FRONT, 0);
                assert_eq!(tick.status, VaultNativeStatus::Ok);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
                assert_ne!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
                let expired = vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FRONT, 0);
                assert_ne!(
                    expired.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
                    0
                );
                assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
                let cancelled = crate::vault_credential_cancel(
                    ticket,
                    VAULT_CREDENTIAL_REASON_EXPIRED,
                    deadline,
                );
                assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                expect_one_more_cancel_record(before_records);
                let _ = crate::vault_work_end(ticket);
            }
            "probe-new" => {
                let ticket = begin_change_at(NOW);
                probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, submitted_at);
                advance_new_pin_to_probe(ticket, &root, submitted_at + 1);
                let late = probe(ticket, NEW_PIN, NEW_PIN, deadline);
                assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).action, 0);
                expect_one_more_cancel_record(before_records);
                let _ = crate::vault_work_end(ticket);
            }
            "commit-new" => {
                let ticket = begin_change_at(NOW);
                probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, submitted_at);
                submit_new_pin_to_step(ticket, &root, NEW_PIN, None, submitted_at + 1);
                let expired = crate::vault_credential_step(ticket, deadline);
                assert_eq!(expired.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).action, 0);
                expect_one_more_cancel_record(before_records);
                let _ = crate::vault_work_end(ticket);
            }
            "ack-old" => {
                let ticket = begin_change_at(NOW);
                probe_old_pin_to_policy(ticket, &root, OLD_PIN, submitted_at);
                complete_policy(
                    ticket,
                    false,
                    VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
                    submitted_at,
                );
                assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
                assert_eq!(
                    crate::vault_credential_step(ticket, submitted_at).reply,
                    VAULT_CREDENTIAL_OUTCOME_NONE
                );
                assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
                let wake = vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FRONT, 0);
                assert_ne!(
                    wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
                    0
                );
                assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
                let expired = crate::vault_credential_step(ticket, deadline);
                assert_eq!(expired.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
                assert_eq!(snap(ticket).action, 0);
                assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
                expect_one_more_cancel_record(before_records);
                let _ = crate::vault_work_end(ticket);
            }
            _ => unreachable!(),
        }
        // No phase leaves both old and new valid or invalid: the old PIN is
        // still accepted after every expired attempt.
        let verify = begin_change_at(deadline + 100);
        probe_old_pin_to_new_prompt(verify, &root, OLD_PIN, deadline + 100);
        cancel_prompt_and_wait(verify, VAULT_CREDENTIAL_REASON_USER, deadline + 101);
    }
}

#[test]
fn duplicate_new_pin_from_another_wallet_refuses_with_continuation_and_keeps_wallet() {
    let _global = crate::global_c_abi_test_guard();
    let root = open_two_wallet_store();
    // The added second wallet is selected with SECOND_PIN; the first wallet keeps OLD_PIN.
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(ticket, &root, SECOND_PIN, NOW);
    advance_new_pin_to_probe(ticket, &root, NOW + 1);
    assert_eq!(
        probe(ticket, OLD_PIN, OLD_PIN, NOW + 1).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(
        crate::vault_credential_step(ticket, NOW + 1).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, NOW + 1).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let duplicate = snap(ticket);
    assert_eq!(duplicate.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(duplicate.action, VAULT_CREDENTIAL_ACTION_PROMPT);
    let prompt_now = prompt(ticket);
    assert_eq!(prompt_now.purpose, VAULT_CREDENTIAL_PURPOSE_SET);
    assert_eq!(prompt_now.feedback, VAULT_CREDENTIAL_FEEDBACK_DUPLICATE);
    // The continuation is still live: retry a unique new PIN without re-proving the old one.
    let next_at = NOW + 2 + prompt_now.delay_ms;
    advance_new_pin_to_probe(ticket, &root, next_at);
    assert_eq!(
        probe(ticket, THIRD_PIN, THIRD_PIN, next_at).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    finish_change(ticket, next_at + 1);
    assert_old_pin_fails_new_pin_succeeds(&root, SECOND_PIN, THIRD_PIN, NOW + 20);
}

#[test]
fn change_biometrics_are_bound_to_old_state_and_retirement_continues() {
    let _global = crate::global_c_abi_test_guard();
    // A cancelled old-state bootstrap ends the change without touching the old PIN.
    {
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let ticket = begin_change_at(NOW);
        probe_old_pin_to_policy(ticket, &root, OLD_PIN, NOW);
        complete_policy(
            ticket,
            true,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            NOW,
        );
        assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_BIOMETRIC);
        let cancelled = crate::vault_credential_biometric_done(
            ticket,
            snap(ticket).revision,
            VAULT_CREDENTIAL_BIOMETRIC_CANCELLED,
            NOW + 1,
        );
        assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
        assert_eq!(
            crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 2).reply,
            VAULT_CREDENTIAL_OUTCOME_CANCELLED
        );
        let terminal = snap(ticket);
        assert_eq!(terminal.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        assert_eq!(terminal.action, 0);
        assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
        let _ = crate::vault_work_end(ticket);
        let verify = begin_change_at(NOW + 10);
        probe_old_pin_to_new_prompt(verify, &root, OLD_PIN, NOW + 10);
        cancel_prompt_and_wait(verify, VAULT_CREDENTIAL_REASON_USER, NOW + 11);
    }
    // Confirmed invalidation retires the factor and continues the old-state change.
    {
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let ticket = begin_change_at(NOW);
        probe_old_pin_to_policy(ticket, &root, OLD_PIN, NOW);
        complete_policy(
            ticket,
            true,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            NOW,
        );
        assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_BIOMETRIC);
        let invalidated = crate::vault_credential_biometric_done(
            ticket,
            snap(ticket).revision,
            VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED,
            NOW + 1,
        );
        assert_eq!(invalidated.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_eq!(
            snap(ticket).action,
            VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC
        );
        let work = crate::vault_credential_work(ticket);
        assert_eq!(work.status, VaultNativeStatus::Ok);
        assert_eq!(work.work, VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE);
        assert_eq!(work.revision, snap(ticket).revision);
        free_work(work);
        assert_eq!(
            work_done(ticket, VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE, &[], NOW + 2).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
        assert_eq!(
            crate::vault_credential_step(ticket, NOW + 2).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            crate::vault_credential_step(ticket, NOW + 2).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
        assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_SET);
        // The new PIN phase does not ask the enrolled factor again.
        submit_new_pin_to_step(ticket, &root, NEW_PIN, None, NOW + 3);
        finish_change_expecting(
            ticket,
            VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED,
            NOW + 4,
        );
        assert_old_pin_fails_new_pin_succeeds(&root, OLD_PIN, NEW_PIN, NOW + 20);
    }
}

#[test]
fn lock_and_cancel_after_old_proof_clear_continuation_and_leave_old_pin() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let before = cancel_records().len();
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW);
    // The continuation grant is live during the new prompt; Lock releases it.
    let locked = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 1, FRONT, 0);
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
    assert!(crate::viewing_api::operation::flow_revoked_material_cleared_for_test(ticket));
    assert_eq!(
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_LOCK, NOW + 2).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
    let _ = crate::vault_work_end(ticket);
    expect_one_more_cancel_record(before);
    finish_lock_wait(locked, NOW + 3);
    unlock_after_lock(&root, OLD_PIN, NOW + 5);

    // Cancel during the new prompt must not change the stored old PIN.
    let cancelled = begin_change_at(NOW + 10);
    probe_old_pin_to_new_prompt(cancelled, &root, OLD_PIN, NOW + 10);
    cancel_prompt_and_wait(cancelled, VAULT_CREDENTIAL_REASON_USER, NOW + 11);

    // Prompt Back at Set is a cancel, not a rewind, and releases the continuation.
    let set_back = begin_change_at(NOW + 20);
    probe_old_pin_to_new_prompt(set_back, &root, OLD_PIN, NOW + 20);
    let before_back = cancel_records().len();
    assert_eq!(
        prompt_done(set_back, VAULT_CREDENTIAL_PROMPT_DONE_BACK, NOW + 21).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    assert_eq!(snap(set_back).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(set_back));
    expect_one_more_cancel_record(before_back);
    let _ = crate::vault_work_end(set_back);

    // Background during Set ends the active flow and releases the continuation.
    let background = begin_change_at(NOW + 30);
    probe_old_pin_to_new_prompt(background, &root, OLD_PIN, NOW + 30);
    let before_background = cancel_records().len();
    let revoked = vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 31, 0, 0);
    assert_ne!(
        revoked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert_eq!(snap(background).action, VAULT_CREDENTIAL_ACTION_CANCEL);
    assert_eq!(
        crate::vault_credential_cancel(background, VAULT_CREDENTIAL_REASON_BACKGROUND, NOW + 32)
            .reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    assert_eq!(snap(background).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    let _ = crate::vault_work_end(background);
    expect_one_more_cancel_record(before_background);
}

#[test]
fn change_commit_without_settlement_byte_never_reports_changed() {
    let _global = crate::global_c_abi_test_guard();
    for code in [
        crate::wallet_api::steps::STEP_OK,
        crate::wallet_api::steps::STEP_STORAGE,
    ] {
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let ticket = begin_change_at(NOW);
        probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW);
        submit_new_pin_to_step(ticket, &root, NEW_PIN, None, NOW + 1);
        crate::wallet_api::steps::set_next_reply(
            crate::wallet_api::steps::TestStep::Commit,
            code,
            0,
            &[],
        );
        let committed = crate::vault_credential_step(ticket, NOW + 1);
        assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_STORAGE);
        let snap = snap(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_STORAGE);
        assert_eq!(snap.action, 0);
        assert_ne!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
        assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
        let _ = crate::vault_work_end(ticket);
        let _ = root;
    }
}

#[test]
fn change_settlement_byte_wins_over_lost_commit_reply() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW);
    submit_new_pin_to_step(ticket, &root, NEW_PIN, None, NOW + 1);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        crate::wallet_api::steps::STEP_STORAGE,
        0,
        &[1],
    );
    assert_eq!(
        crate::vault_credential_step(ticket, NOW + 1).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let finished = crate::vault_credential_step(ticket, NOW + 1);
    assert_eq!(finished.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
    assert_eq!(
        snap(ticket).outcome,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
    );
    assert_eq!(snap(ticket).action, 0);
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn change_lock_then_second_change_uses_only_the_old_pin() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let before = cancel_records().len();
    let first = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(first, &root, OLD_PIN, NOW);
    let locked = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 1, FRONT, 0);
    assert_eq!(
        crate::vault_credential_cancel(first, VAULT_CREDENTIAL_REASON_LOCK, NOW + 2).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    assert_eq!(snap(first).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(first));
    let _ = crate::vault_work_end(first);
    expect_one_more_cancel_record(before);
    finish_lock_wait(locked, NOW + 3);
    unlock_after_lock(&root, OLD_PIN, NOW + 5);
    let second = begin_change_at(NOW + 10);
    probe_old_pin_to_new_prompt(second, &root, OLD_PIN, NOW + 10);
    cancel_prompt_and_wait(second, VAULT_CREDENTIAL_REASON_USER, NOW + 11);
}

#[test]
fn change_cancel_during_held_commit_keeps_durable_change_and_reports_completed_changed() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW);
    submit_new_pin_to_step(ticket, &root, NEW_PIN, None, NOW + 1);
    crate::viewing_api::operation::test_hooks::arm_after_commit();
    let worker = std::thread::spawn(move || crate::vault_credential_step(ticket, NOW + 1));
    crate::viewing_api::operation::test_hooks::wait_commit_reached();
    let cancel = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 2);
    assert_eq!(cancel.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    crate::viewing_api::operation::test_hooks::release_after_commit();
    let committed = worker.join().unwrap();
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let acked = crate::vault_credential_step(ticket, NOW + 2);
    assert_eq!(acked.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
    assert_eq!(
        snap(ticket).outcome,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
    );
    assert_eq!(snap(ticket).action, 0);
    let _ = crate::vault_work_end(ticket);
    assert_old_pin_fails_new_pin_succeeds(&root, OLD_PIN, NEW_PIN, NOW + 20);
}

#[test]
fn change_cancel_during_held_old_proof_commit_releases_continuation_and_keeps_old_pin() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_policy(ticket, &root, OLD_PIN, NOW);
    complete_policy(
        ticket,
        false,
        VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
        NOW,
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let before = cancel_records().len();
    crate::viewing_api::operation::test_hooks::arm_after_commit();
    let worker = std::thread::spawn(move || crate::vault_credential_step(ticket, NOW));
    crate::viewing_api::operation::test_hooks::wait_commit_reached();
    let cancel = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 1);
    assert_eq!(cancel.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    crate::viewing_api::operation::test_hooks::release_after_commit();
    let committed = worker.join().unwrap();
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let acked = crate::vault_credential_step(ticket, NOW + 1);
    assert_eq!(acked.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snap(ticket).action, 0);
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
    expect_one_more_cancel_record(before);
    let _ = crate::vault_work_end(ticket);
    let verify = begin_change_at(NOW + 10);
    probe_old_pin_to_new_prompt(verify, &root, OLD_PIN, NOW + 10);
    cancel_prompt_and_wait(verify, VAULT_CREDENTIAL_REASON_USER, NOW + 11);
}

#[test]
fn change_late_ack_after_cancel_releases_continuation_and_reports_cancelled() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_policy(ticket, &root, OLD_PIN, NOW);
    complete_policy(
        ticket,
        false,
        VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
        NOW,
    );
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let before = cancel_records().len();
    crate::viewing_api::operation::test_hooks::arm_after_ack();
    let worker = std::thread::spawn(move || crate::vault_credential_step(ticket, NOW));
    crate::viewing_api::operation::test_hooks::wait_ack_reached();
    let cancel = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 1);
    assert_eq!(cancel.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    crate::viewing_api::operation::test_hooks::release_after_ack();
    let late = worker.join().unwrap();
    assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    let snap = snap(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snap.action, 0);
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
    expect_one_more_cancel_record(before);
    let _ = crate::vault_work_end(ticket);
    let verify = begin_change_at(NOW + 10);
    probe_old_pin_to_new_prompt(verify, &root, OLD_PIN, NOW + 10);
    cancel_prompt_and_wait(verify, VAULT_CREDENTIAL_REASON_USER, NOW + 11);
}

#[test]
fn change_ended_ticket_during_prompt_and_commit_step_releases_continuation_and_token() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    // End the ticket while the new-prompt continuation is live.
    {
        let ticket = begin_change_at(NOW);
        probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW);
        let issued = token(ticket);
        let before = cancel_records().len();
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        assert_eq!(snap(ticket).action, 0);
        assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
        assert_eq!(
            submit(ticket, &issued, NOW + 1).reply,
            VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION
        );
        expect_one_more_cancel_record(before);
    }
    // End the ticket after a new-PIN probe issued its commit token.
    {
        let ticket = begin_change_at(NOW + 10);
        probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW + 10);
        submit_new_pin_to_step(ticket, &root, NEW_PIN, None, NOW + 11);
        let before = cancel_records().len();
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        assert_eq!(snap(ticket).action, 0);
        assert_eq!(
            crate::vault_credential_step(ticket, NOW + 11).reply,
            VAULT_CREDENTIAL_OUTCOME_CANCELLED
        );
        assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
        expect_one_more_cancel_record(before);
    }
    let verify = begin_change_at(NOW + 20);
    probe_old_pin_to_new_prompt(verify, &root, OLD_PIN, NOW + 20);
    cancel_prompt_and_wait(verify, VAULT_CREDENTIAL_REASON_USER, NOW + 21);
}

#[test]
fn change_results_carry_revision_and_stale_revision_work_changes_nothing() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let ticket = begin_change_at(NOW);
    let before = snap(ticket);
    let presented = ack(ticket, NOW);
    assert_eq!(presented.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let issued = token(ticket);
    assert_eq!(
        submit(ticket, &issued, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    let root_snap = snap(ticket);
    assert!(root_snap.revision > before.revision);
    let stale = work_done_with_revision(
        ticket,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        root_snap.revision.wrapping_sub(1),
        &root,
        NOW,
    );
    assert_eq!(stale.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    assert_eq!(snap(ticket), root_snap);
    assert_eq!(
        work_done(ticket, VAULT_CREDENTIAL_WORK_ROOT_READ, &root, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
    let probe_snap = snap(ticket);
    let stale_ack =
        crate::vault_credential_ack_action(ticket, probe_snap.revision.wrapping_sub(1), NOW);
    assert_eq!(stale_ack.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snap(ticket), probe_snap);
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    let _ = crate::vault_work_end(ticket);
}
