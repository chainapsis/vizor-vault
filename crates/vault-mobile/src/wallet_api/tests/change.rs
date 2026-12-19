use super::*;
use crate::viewing_api::lifecycle::{LIFECYCLE_ACTIVE, LIFECYCLE_USER_LOCK, vault_lifecycle_event};
use crate::viewing_api::*;

const NOW: u64 = 1_000_000;
const FRONT: u32 = 1 | crate::VAULT_FACT_DEVICE_SAFE | crate::VAULT_FACT_UNCOVERED;
const OLD_PIN: &[u8] = b"012345";
const NEW_PIN: &[u8] = b"654321";
const THIRD_PIN: &[u8] = b"777777";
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

fn ack(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_credential_ack_action(ticket, snap(ticket).revision, now_ms)
}

fn prompt_done(ticket: u64, reason: u32, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_credential_prompt_done(ticket, reason, now_ms)
}

fn complete_policy(ticket: u64, now_ms: u64) {
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            &vec![0, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL as u8],
            now_ms,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
}

fn probe_old_pin_to_new_prompt(ticket: u64, root: &[u8], pin: &[u8], now_ms: u64) {
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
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
    assert_eq!(
        snap(ticket).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    complete_policy(ticket, now_ms);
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
    assert_eq!(
        prompt(ticket).purpose,
        VAULT_CREDENTIAL_PURPOSE_SET,
        "old passcode proof returns to the new passcode prompt"
    );
}

fn submit_new_pin_to_step(ticket: u64, root: &[u8], pin: &[u8], typo: Option<&[u8]>, now_ms: u64) {
    let first = token(ticket);
    assert_eq!(
        submit(ticket, &first, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        prompt(ticket).purpose,
        VAULT_CREDENTIAL_PURPOSE_CONFIRM
    );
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
    if let Some(wrong) = typo {
        assert_eq!(
            probe(ticket, pin, wrong, now_ms).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            prompt(ticket).purpose,
            VAULT_CREDENTIAL_PURPOSE_SET,
            "confirmation typo returns to Set without reserving"
        );
        assert_eq!(
            prompt(ticket).feedback,
            VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH
        );
        let first = token(ticket);
        assert_eq!(
            submit(ticket, &first, now_ms).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        let second = token(ticket);
        assert_eq!(
            submit(ticket, &second, now_ms).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            work_done(ticket, VAULT_CREDENTIAL_WORK_ROOT_READ, root, now_ms).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
    }
    assert_eq!(
        probe(ticket, pin, pin, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
}

fn finish_change(ticket: u64, now_ms: u64) -> u32 {
    assert_eq!(
        crate::vault_credential_step(ticket, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let finished = crate::vault_credential_step(ticket, now_ms);
    assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
    assert_eq!(finished.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
    let _ = crate::vault_work_end(ticket);
    0
}

#[test]
fn pin_change_confirm_back_typo_and_second_change_in_one_process() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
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
    submit_new_pin_to_step(first, &root, NEW_PIN, Some(b"000000"), NOW + 3);
    finish_change(first, NOW + 6);

    // The same process can change again using the new PIN and leaves it valid.
    let second = begin_change_at(NOW + 10);
    probe_old_pin_to_new_prompt(second, &root, NEW_PIN, NOW + 10);
    submit_new_pin_to_step(second, &root, THIRD_PIN, None, NOW + 11);
    finish_change(second, NOW + 12);
    let third = begin_change_at(NOW + 20);
    probe_old_pin_to_new_prompt(third, &root, THIRD_PIN, NOW + 20);
    assert_eq!(
        crate::vault_credential_cancel(third, VAULT_CREDENTIAL_REASON_USER, NOW + 21).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    let _ = crate::vault_work_end(third);
}

#[test]
fn lock_and_cancel_after_old_proof_clear_continuation_and_leave_old_pin() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    crate::wallet_api::steps::reset_cancel_records();
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW);
    // The continuation grant is live during the new prompt; Lock releases it.
    let locked = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 1, FRONT, 0);
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
    assert!(crate::viewing_api::operation::flow_revoked_material_cleared_for_test(
        ticket
    ));
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(records.len(), 1, "one continuation release after Lock");
    assert_eq!(records[0].0.len(), 32);
    assert!(records[0].0.iter().any(|byte| *byte != 0));
    assert!(records[0].1, "command 10 runs after the Viewing lock is dropped");
    assert_eq!(
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_LOCK, NOW + 2).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    let _ = crate::vault_work_end(ticket);

    // Cancel during the new prompt must not change the stored old PIN.
    let cancelled = begin_change_at(NOW + 10);
    probe_old_pin_to_new_prompt(cancelled, &root, OLD_PIN, NOW + 10);
    assert_eq!(
        crate::vault_credential_cancel(cancelled, VAULT_CREDENTIAL_REASON_USER, NOW + 11).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    let _ = crate::vault_work_end(cancelled);
    let verify = begin_change_at(NOW + 20);
    probe_old_pin_to_new_prompt(verify, &root, OLD_PIN, NOW + 20);
    assert_eq!(
        crate::vault_credential_cancel(verify, VAULT_CREDENTIAL_REASON_USER, NOW + 21).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    let _ = crate::vault_work_end(verify);
}

#[test]
fn change_commit_without_settlement_byte_never_reports_changed() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW);
    submit_new_pin_to_step(ticket, &root, NEW_PIN, None, NOW);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        crate::wallet_api::steps::STEP_STORAGE,
        0,
        &[],
    );
    let committed = crate::vault_credential_step(ticket, NOW);
    assert_ne!(
        committed.reply,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED,
        "a commit without the settlement byte is never reported changed"
    );
    assert_ne!(
        snap(ticket).outcome,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
    );
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn change_lock_then_second_change_uses_only_the_old_pin() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let first = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(first, &root, OLD_PIN, NOW);
    let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 1, FRONT, 0);
    assert_eq!(
        crate::vault_credential_cancel(first, VAULT_CREDENTIAL_REASON_LOCK, NOW + 2).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    let _ = crate::vault_work_end(first);
    let second = begin_change_at(NOW + 10);
    probe_old_pin_to_new_prompt(second, &root, OLD_PIN, NOW + 10);
    assert_eq!(
        crate::vault_credential_cancel(second, VAULT_CREDENTIAL_REASON_USER, NOW + 11).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    let _ = crate::vault_work_end(second);
}

#[test]
fn change_cancel_during_held_commit_drops_late_worker_result_and_new_pin() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW);
    submit_new_pin_to_step(ticket, &root, NEW_PIN, None, NOW);
    crate::viewing_api::operation::test_hooks::arm_after_commit();
    let worker = std::thread::spawn(move || crate::vault_credential_step(ticket, NOW));
    crate::viewing_api::operation::test_hooks::wait_commit_reached();
    let cancel = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 1);
    assert_eq!(cancel.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    crate::viewing_api::operation::test_hooks::release_after_commit();
    let committed = worker.join().unwrap();
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let acked = crate::vault_credential_step(ticket, NOW + 2);
    assert_ne!(acked.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn change_ended_ticket_during_new_prompt_cannot_apply() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let ticket = begin_change_at(NOW);
    probe_old_pin_to_new_prompt(ticket, &root, OLD_PIN, NOW);
    let _issued = token(ticket);
    let _ = crate::vault_work_end(ticket);
    let fresh = begin_change_at(NOW + 10);
    probe_old_pin_to_new_prompt(fresh, &root, OLD_PIN, NOW + 10);
    assert_eq!(
        crate::vault_credential_cancel(fresh, VAULT_CREDENTIAL_REASON_USER, NOW + 11).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    let _ = crate::vault_work_end(fresh);
}
