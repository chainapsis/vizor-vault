use super::*;
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_DRAIN, LIFECYCLE_USER_LOCK, LIFECYCLE_WAKE,
    vault_lifecycle_event,
};
use crate::viewing_api::word_borrow::SETUP_BORROW_KIND_PHRASE;
use crate::viewing_api::*;
use std::cell::Cell;

const NOW: u64 = 1_000_000;
const DEADLINE: u64 = NOW + 120_000;
const FRONT: u32 = 1
    | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE
    | crate::viewing_api::admission::VAULT_FACT_UNCOVERED;
const PIN: &[u8] = b"012345";

thread_local! {
    static DURING_TICKET: Cell<u64> = const { Cell::new(0) };
    static DURING_LOCK_TICKET: Cell<u64> = const { Cell::new(0) };
}

fn purpose_phrase() -> (Vec<u8>, Vec<u8>) {
    let session = {
        let reply = call(15, [&[]; 8]);
        assert_eq!(reply.code, OK);
        reply.extra.to_vec()
    };
    let mut intent = vec![0x5a; 33];
    intent[0] = 4;
    (session, intent)
}

fn ticket() -> u64 {
    let ticket = crate::vault_work_begin(crate::VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    ticket
}

fn snap(ticket: u64) -> VaultCredentialSnapshot {
    crate::vault_credential_snapshot(ticket)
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

fn probe(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    unsafe {
        crate::vault_credential_probe(ticket, PIN.as_ptr(), PIN.len(), std::ptr::null(), 0, now_ms)
    }
}

fn work_done(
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

fn grant_phrase(ticket: u64, root: &[u8], session: &[u8], intent: &[u8], now_ms: u64) {
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, now_ms, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    let boot = [1u8; 24];
    let begun = unsafe {
        crate::vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_PHRASE_VIEW,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            intent.as_ptr(),
            intent.len(),
            session.as_ptr(),
            session.len(),
            now_ms,
            FRONT,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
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
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            snap(ticket).revision,
            root,
            now_ms,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(probe(ticket, now_ms).reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            snap(ticket).revision,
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
    assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
}

fn authorized_read(
    ticket: u64,
    root: &[u8],
    intent: &[u8],
    now_ms: u64,
) -> (VaultNativeStatus, VaultCredentialWork) {
    let work = unsafe {
        crate::vault_credential_authorized_read(
            ticket,
            root.as_ptr(),
            root.len(),
            intent.as_ptr(),
            intent.len(),
            now_ms,
        )
    };
    (work.status, work)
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
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
}

fn expect_one_more_cancel_record(before: usize) {
    let records = wait_for_cancel_records(before + 1);
    assert_eq!(
        records.len(),
        before + 1,
        "one command 10 release for the exact consumed grant"
    );
    let (token, viewing_lock_free) = &records[before];
    assert_eq!(token.len(), 32);
    assert!(token.iter().any(|byte| *byte != 0));
    assert!(
        *viewing_lock_free,
        "command 10 runs after Viewing is dropped"
    );
}

fn finish_lock_wait(ticket: u64, now_ms: u64) {
    if ticket == 0 {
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
            ticket,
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

fn hook_lock() {
    let result = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 1, FRONT, 0);
    DURING_LOCK_TICKET.with(|slot| slot.set(result.ticket));
}

fn hook_background() {
    let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 1, 0, 0);
}

fn hook_cancel() {
    let ticket = DURING_TICKET.with(Cell::get);
    let _ = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 1);
}

fn hook_expiry() {
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, FRONT, 0);
}

fn hook_ended() {
    let ticket = DURING_TICKET.with(Cell::get);
    let _ = crate::vault_work_end(ticket);
}

fn hook_panic() {
    panic!("test-only authorized read panic");
}

#[test]
fn phrase_authorized_read_uses_grant_once_and_releases_command10() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let (session, intent) = purpose_phrase();
    let ticket = ticket();
    grant_phrase(ticket, &root, &session, &intent, NOW);
    let before = cancel_records().len();
    let terminal = snap(ticket);
    let (status, work) = authorized_read(ticket, &root, &intent, NOW + 1);
    assert_eq!(status, VaultNativeStatus::Ok);
    assert_eq!(work.work, VAULT_CREDENTIAL_WORK_NONE);
    assert_eq!(
        work.revision, terminal.revision,
        "the bounded read carries the terminal action revision"
    );
    assert_eq!(work.bytes.len, 80);
    free_work(work);
    expect_one_more_cancel_record(before);
    let (second, work) = authorized_read(ticket, &root, &intent, NOW + 2);
    assert_eq!(second, VaultNativeStatus::InvalidHandle);
    assert!(work.bytes.data.is_null());
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn phrase_access_asks_enrolled_factor_and_opens_the_phrase_borrow_seam() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let (session, intent) = purpose_phrase();
    let ticket = ticket();
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    let boot = [1u8; 24];
    let begun = unsafe {
        crate::vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_PHRASE_VIEW,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            intent.as_ptr(),
            intent.len(),
            session.as_ptr(),
            session.len(),
            NOW,
            FRONT,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            boot.as_ptr(),
            boot.len(),
        )
    };
    assert_eq!(begun.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(ack(ticket, NOW).reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let issued = token(ticket);
    assert_eq!(
        submit(ticket, &issued, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            snap(ticket).revision,
            &root,
            NOW,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(probe(ticket, NOW).reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    let policy_work = crate::vault_credential_work(ticket);
    assert_eq!(policy_work.status, VaultNativeStatus::Ok);
    assert_eq!(policy_work.work, VAULT_CREDENTIAL_WORK_POLICY_READ);
    assert_eq!(policy_work.revision, snap(ticket).revision);
    assert_eq!(policy_work.bytes.len, 17);
    free_work(policy_work);
    // Credential-only signing policy still requires the enrolled factor for a phrase.
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            snap(ticket).revision,
            &[1, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL as u8],
            NOW + 1,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_BIOMETRIC);
    let (pending, pending_work) = authorized_read(ticket, &root, &intent, NOW + 2);
    assert_eq!(pending, VaultNativeStatus::Pending);
    assert!(pending_work.bytes.data.is_null());
    assert_eq!(
        crate::vault_credential_biometric_done(
            ticket,
            snap(ticket).revision,
            VAULT_CREDENTIAL_BIOMETRIC_SUCCESS,
            NOW + 3,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(
        crate::vault_credential_step(ticket, NOW + 3).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, NOW + 3).reply,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED
    );
    let before = cancel_records().len();
    let terminal = snap(ticket);
    let (status, work) = authorized_read(ticket, &root, &intent, NOW + 4);
    assert_eq!(status, VaultNativeStatus::Ok);
    assert_eq!(work.revision, terminal.revision);
    assert_eq!(work.bytes.len, 80);
    free_work(work);
    expect_one_more_cancel_record(before);
    assert_eq!(
        crate::viewing_api::operation::post_grant::phrase_borrow_for_test(ticket),
        Some((SETUP_BORROW_KIND_PHRASE, 0, terminal.revision,)),
        "the phrase entry opens the one process borrow at its exact ticket and revision"
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(
        crate::viewing_api::operation::post_grant::phrase_borrow_for_test(ticket),
        None,
        "work_end releases the dead owner's phrase borrow"
    );
}

#[test]
fn authorized_read_refuses_foreign_intent_and_releases_grant_once() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let (session, intent) = purpose_phrase();
    let ticket = ticket();
    grant_phrase(ticket, &root, &session, &intent, NOW);
    let before = cancel_records().len();
    let mut foreign = intent.clone();
    foreign[32] ^= 1;
    let (status, work) = authorized_read(ticket, &root, &foreign, NOW + 1);
    assert_eq!(status, VaultNativeStatus::ViewingStale);
    assert!(work.bytes.data.is_null());
    expect_one_more_cancel_record(before);
    let (second, work) = authorized_read(ticket, &root, &intent, NOW + 2);
    assert_eq!(second, VaultNativeStatus::InvalidHandle);
    assert!(work.bytes.data.is_null());
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn authorized_read_endings_before_read_release_grant_and_refuse() {
    for ending in ["lock", "cancel", "background", "expiry", "ended", "panic"] {
        let _global = crate::global_c_abi_test_guard();
        let (root, _current) = open_account_wallet(NetworkId::Mainnet);
        let (session, intent) = purpose_phrase();
        let ticket = ticket();
        grant_phrase(ticket, &root, &session, &intent, NOW);
        let before = cancel_records().len();
        match ending {
            "lock" => {
                let locked = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 1, FRONT, 0);
                assert_eq!(locked.status, VaultNativeStatus::Ok);
                let (status, work) = authorized_read(ticket, &root, &intent, NOW + 2);
                assert_eq!(status, VaultNativeStatus::InvalidHandle, "{ending}");
                assert!(work.bytes.data.is_null());
                expect_one_more_cancel_record(before);
                let _ = crate::vault_work_end(ticket);
                finish_lock_wait(locked.ticket, NOW + 3);
            }
            "cancel" => {
                let _ =
                    crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 1);
                let (status, work) = authorized_read(ticket, &root, &intent, NOW + 2);
                assert_eq!(status, VaultNativeStatus::InvalidHandle, "{ending}");
                assert!(work.bytes.data.is_null());
                expect_one_more_cancel_record(before);
                let _ = crate::vault_work_end(ticket);
            }
            "background" => {
                let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 1, 0, 0);
                let (status, work) = authorized_read(ticket, &root, &intent, NOW + 2);
                assert_eq!(status, VaultNativeStatus::InvalidHandle, "{ending}");
                assert!(work.bytes.data.is_null());
                expect_one_more_cancel_record(before);
                let _ = crate::vault_work_end(ticket);
            }
            "expiry" => {
                let (status, work) = authorized_read(ticket, &root, &intent, DEADLINE);
                assert_eq!(status, VaultNativeStatus::InvalidHandle, "{ending}");
                assert!(work.bytes.data.is_null());
                expect_one_more_cancel_record(before);
                let _ = crate::vault_work_end(ticket);
            }
            "ended" => {
                assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
                let (status, work) = authorized_read(ticket, &root, &intent, NOW + 2);
                assert_eq!(status, VaultNativeStatus::InvalidHandle, "{ending}");
                assert!(work.bytes.data.is_null());
                expect_one_more_cancel_record(before);
            }
            "panic" => {
                crate::viewing_api::operation::post_grant::test_hooks::panic_before_authorized_read(
                );
                let (status, work) = authorized_read(ticket, &root, &intent, NOW + 1);
                assert_eq!(status, VaultNativeStatus::Internal);
                assert_eq!(work.revision, 0);
                assert!(work.bytes.data.is_null());
                expect_one_more_cancel_record(before);
                let (again, work) = authorized_read(ticket, &root, &intent, NOW + 2);
                assert_eq!(again, VaultNativeStatus::InvalidHandle);
                assert!(work.bytes.data.is_null());
                let _ = crate::vault_work_end(ticket);
            }
            _ => unreachable!(),
        }
    }
}

#[test]
fn authorized_read_endings_during_read_release_grant_and_refuse() {
    for ending in ["lock", "cancel", "background", "expiry", "ended", "panic"] {
        let _global = crate::global_c_abi_test_guard();
        let (root, _current) = open_account_wallet(NetworkId::Mainnet);
        let (session, intent) = purpose_phrase();
        let ticket = ticket();
        grant_phrase(ticket, &root, &session, &intent, NOW);
        let before = cancel_records().len();
        DURING_TICKET.with(|slot| slot.set(ticket));
        DURING_LOCK_TICKET.with(|slot| slot.set(0));
        let hook: fn() = match ending {
            "lock" => hook_lock,
            "cancel" => hook_cancel,
            "background" => hook_background,
            "expiry" => hook_expiry,
            "ended" => hook_ended,
            "panic" => hook_panic,
            _ => unreachable!(),
        };
        AFTER_SELECTED_PAYLOAD.with(|slot| slot.set(Some(hook)));
        let (status, work) = authorized_read(ticket, &root, &intent, NOW + 1);
        if ending == "panic" {
            assert_eq!(status, VaultNativeStatus::Internal, "{ending}");
            assert_eq!(work.revision, 0);
        } else {
            assert_eq!(status, VaultNativeStatus::ViewingStale, "{ending}");
            assert_eq!(work.revision, 0);
        }
        assert!(work.bytes.data.is_null(), "{ending}");
        expect_one_more_cancel_record(before);
        if ending != "ended" {
            let _ = crate::vault_work_end(ticket);
        }
        if ending == "lock" {
            let lock_ticket = DURING_LOCK_TICKET.with(|slot| slot.replace(0));
            finish_lock_wait(lock_ticket, NOW + 2);
        }
    }
}

#[test]
fn signing_finish_authorized_read_returns_record_without_opening_phrase_borrow() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let session = {
        let reply = call(15, [&[]; 8]);
        assert_eq!(reply.code, OK);
        reply.extra.to_vec()
    };
    let intent = vec![1u8; 33];
    let parent = crate::vault_work_begin(crate::VAULT_WORK_SIGNING_ROUND);
    assert_ne!(parent, 0);
    let ticket = ticket();
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    let boot = [1u8; 24];
    let begun = unsafe {
        crate::vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            parent,
            VAULT_CREDENTIAL_METHOD_PIN,
            intent.as_ptr(),
            intent.len(),
            session.as_ptr(),
            session.len(),
            NOW,
            FRONT,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            boot.as_ptr(),
            boot.len(),
        )
    };
    assert_eq!(begun.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(ack(ticket, NOW).reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let issued = token(ticket);
    assert_eq!(
        submit(ticket, &issued, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            snap(ticket).revision,
            &root,
            NOW,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(probe(ticket, NOW).reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snap(ticket).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            snap(ticket).revision,
            &[0, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL as u8],
            NOW,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED
    );
    let before = cancel_records().len();
    let terminal = snap(ticket);
    let (status, work) = authorized_read(ticket, &root, &intent, NOW + 1);
    assert_eq!(status, VaultNativeStatus::Ok);
    assert_eq!(work.revision, terminal.revision);
    assert_eq!(work.bytes.len, 80);
    free_work(work);
    expect_one_more_cancel_record(before);
    assert_eq!(
        crate::viewing_api::operation::post_grant::phrase_borrow_for_test(ticket),
        None,
        "signing finish never opens the phrase word borrow"
    );
    let _ = crate::vault_work_end(ticket);
    let _ = crate::vault_work_end(parent);
}
