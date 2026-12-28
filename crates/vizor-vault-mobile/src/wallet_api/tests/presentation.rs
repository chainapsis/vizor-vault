use super::*;
use crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_LOCK_NOW, LIFECYCLE_WAKE,
};
use crate::viewing_api::operation::{
    VAULT_CREDENTIAL_OUTCOME_CANCELLED, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED,
};
use crate::wallet_api::presentation::*;
use crate::wallet_api::tests::{call, clock, open_account_wallet};
use vizor_vault_protocol::NetworkId;

const NOW: u64 = 1_000_000;
const DEADLINE: u64 = NOW + 120_000;
const FOREGROUND: u32 = crate::viewing_api::admission::VAULT_FACT_FOREGROUND;
const AVATAR: u8 = 4;
const NAME: &[u8] = b"Settings Vault";

fn new_ticket() -> u64 {
    let ticket = crate::vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    ticket
}

fn selected_session() -> [u8; 8] {
    let reply = call(15, [&[]; 8]);
    assert_eq!(reply.code, OK);
    reply.extra.as_slice().try_into().unwrap()
}

fn presentation_begin(
    ticket: u64,
    session: &[u8; 8],
    name: &[u8],
    avatar: u8,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    let mut boot = [1u8; 24];
    boot[16..].copy_from_slice(&now_ms.to_be_bytes());
    unsafe {
        crate::vault_presentation_write_begin(
            ticket,
            session.as_ptr(),
            session.len(),
            name.as_ptr(),
            name.len(),
            u32::from(avatar),
            now_ms,
            facts,
            boot.as_ptr(),
            boot.len(),
        )
    }
}

fn p_snapshot(ticket: u64) -> VaultPresentationWriteSnapshot {
    crate::vault_presentation_write_snapshot(ticket)
}

fn p_work(ticket: u64) -> (u32, u32, Vec<u8>) {
    let work = crate::vault_presentation_write_work(ticket);
    assert_eq!(work.status, VaultNativeStatus::Ok);
    let mut bytes = Vec::new();
    if !work.bytes.data.is_null() {
        // SAFETY: the ABI returned this owned allocation for len bytes.
        bytes = unsafe { std::slice::from_raw_parts(work.bytes.data, work.bytes.len) }.to_vec();
        // SAFETY: free the exact returned allocation once.
        unsafe { crate::vault_mobile_free(work.bytes) };
    }
    (work.work, work.revision, bytes)
}

fn p_work_done(
    ticket: u64,
    work: u32,
    status: u32,
    revision: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    unsafe {
        crate::vault_presentation_write_work_done(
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

fn p_step(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_presentation_write_step(ticket, now_ms)
}

fn p_cancel(ticket: u64, reason: u32, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_presentation_write_cancel(ticket, reason, now_ms)
}

fn lock_now(now_ms: u64) -> VaultLifecycleResult {
    crate::vault_lifecycle_event(
        LIFECYCLE_LOCK_NOW,
        now_ms,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        0,
    )
}

fn document_bytes() -> Vec<u8> {
    crate::storage::with_wallet(|files| files.document_required())
        .unwrap()
        .to_vec()
}

fn presentation_name_avatar(bytes: &[u8]) -> (String, u8, Vec<u8>) {
    assert_eq!(bytes.len(), 149);
    let name_len = usize::from(u16::from_be_bytes(bytes[..2].try_into().unwrap()));
    let name = std::str::from_utf8(&bytes[2..2 + name_len])
        .unwrap()
        .to_owned();
    (name, bytes[130], bytes[141..].to_vec())
}

#[test]
fn presentation_write_real_commands_commit_ack_and_read_back_before_success() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session();
    let before_document = document_bytes();
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    assert_ne!(
        started.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PRESENTATION,
        0
    );
    let root_snap = p_snapshot(ticket);
    assert_eq!(root_snap.action, VAULT_PRESENTATION_WRITE_ACTION_ROOT_READ);
    let (work, revision, bytes) = p_work(ticket);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert!(bytes.is_empty());
    let rooted = p_work_done(
        ticket,
        work,
        VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
        revision,
        &root,
        NOW,
    );
    assert_eq!(rooted.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    assert_eq!(
        p_snapshot(ticket).action,
        VAULT_PRESENTATION_WRITE_ACTION_STEP
    );
    let mut step_revisions = Vec::new();
    let mut terminal = p_snapshot(ticket);
    for index in 0..8 {
        let snap = p_snapshot(ticket);
        if snap.action == 0 {
            terminal = snap;
            break;
        }
        assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
        step_revisions.push(snap.revision);
        let result = p_step(ticket, NOW + index);
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert_eq!(result.ticket, ticket);
        assert!(matches!(
            result.reply,
            VAULT_PRESENTATION_WRITE_OUTCOME_NONE | VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED
        ));
        terminal = p_snapshot(ticket);
        if terminal.action == 0 {
            break;
        }
    }
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED);
    assert_eq!(
        step_revisions.len(),
        4,
        "prepare, commit, ACK and readback each take one real worker step"
    );
    assert!(step_revisions.windows(2).all(|pair| pair[0] < pair[1]));
    assert_eq!(
        p_snapshot(ticket).revision,
        step_revisions.last().unwrap().saturating_add(1),
        "the terminal result carries its own revision"
    );
    let after_document = document_bytes();
    assert_ne!(before_document, after_document, "real wallet files changed");
    let shown = call(11, [&[]; 8]);
    assert_eq!(shown.code, OK);
    let (name, avatar, shown_session) = presentation_name_avatar(&shown.extra);
    assert_eq!(name.as_bytes(), NAME);
    assert_eq!(avatar, AVATAR);
    let new_session = selected_session();
    assert_ne!(
        new_session, session,
        "commit advances the selected wallet epoch"
    );
    assert_eq!(shown_session, new_session.to_vec());
    assert_eq!(call(15, [&[]; 8]).extra.as_slice(), new_session.as_slice());
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn presentation_write_missing_root_and_stale_session_never_change_files() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session();
    let before = document_bytes();

    let invalid_ticket = new_ticket();
    let stale = presentation_begin(invalid_ticket, &[0u8; 8], NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(stale.reply, VAULT_PRESENTATION_WRITE_OUTCOME_STALE);
    assert_eq!(p_snapshot(invalid_ticket).action, 0);
    assert_eq!(document_bytes(), before);
    assert_eq!(crate::vault_work_end(invalid_ticket), VaultNativeStatus::Ok);

    let unreadable_ticket = new_ticket();
    let started = presentation_begin(unreadable_ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let snap = p_snapshot(unreadable_ticket);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_ROOT_READ);
    let (work, revision, _) = p_work(unreadable_ticket);
    let missing = p_work_done(
        unreadable_ticket,
        work,
        VAULT_PRESENTATION_WRITE_WORK_RESULT_MISSING,
        revision,
        &root,
        NOW,
    );
    assert_eq!(missing.reply, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE);
    assert_eq!(
        p_snapshot(unreadable_ticket).outcome,
        VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE
    );
    assert_eq!(p_snapshot(unreadable_ticket).action, 0);
    assert_eq!(document_bytes(), before);
    assert_eq!(
        crate::vault_work_end(unreadable_ticket),
        VaultNativeStatus::Ok
    );
}

#[test]
fn presentation_lock_ends_flow_and_cancel_before_prepare_leaves_files_unchanged() {
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session();
    let before = document_bytes();
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let locked = lock_now(NOW);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PRESENTATION,
        0
    );
    let after_lock = p_snapshot(ticket);
    assert_eq!(after_lock.action, VAULT_PRESENTATION_WRITE_ACTION_CANCEL);
    let cancelled = p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_LOCK, NOW + 1);
    assert_eq!(cancelled.reply, VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED);
    assert_eq!(
        p_snapshot(ticket).outcome,
        VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED
    );
    assert_eq!(document_bytes(), before);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn presentation_write_rejects_invalid_name_avatar_and_non_live_ticket() {
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let unregistered = 0xDEAD_BEEF;
    let missing = presentation_begin(unregistered, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(missing.status, VaultNativeStatus::InvalidInput);
    assert_eq!(
        missing.reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST
    );
    let ticket = new_ticket();
    let bad_name = presentation_begin(ticket, &session, b"name\t", AVATAR, NOW, FOREGROUND);
    assert_eq!(bad_name.status, VaultNativeStatus::InvalidInput);
    let bad_avatar = presentation_begin(ticket, &session, NAME, 16, NOW, FOREGROUND);
    assert_eq!(bad_avatar.status, VaultNativeStatus::InvalidInput);
    let missing_pointer = unsafe {
        crate::vault_presentation_write_begin(
            ticket,
            std::ptr::null(),
            8,
            std::ptr::null(),
            0,
            1,
            NOW,
            FOREGROUND,
            std::ptr::null(),
            24,
        )
    };
    assert_eq!(missing_pointer.status, VaultNativeStatus::InvalidInput);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn appearance_uses_the_shared_clock_for_both_issue_and_expiry() {
    let _guard = crate::lock_process_owner_for_test();
    let _ = crate::vault_presentation_write_step(0, NOW);
    let ticket = crate::vault_appearance_begin(NOW - 100);
    assert_eq!(ticket.deadline_ms, NOW + 1_500);
    let _ = crate::vault_presentation_write_step(0, ticket.deadline_ms);
    let result = crate::vault_appearance_finish(
        ticket.ticket,
        VAULT_APPEARANCE_WORK_OK,
        VAULT_APPEARANCE_THEME_LIGHT,
        NOW,
    );
    assert_eq!(result.outcome, VAULT_APPEARANCE_OUTCOME_STALE);
    assert_eq!(result.apply, 0);
}

#[test]
fn appearance_expires_on_elapsed_time_despite_a_backward_report() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = crate::vault_appearance_begin(NOW);
    assert_eq!(ticket.status, VaultNativeStatus::Ok);
    assert_eq!(ticket.deadline_ms, NOW + 1_500);

    std::thread::sleep(std::time::Duration::from_millis(1_650));
    let result = crate::vault_appearance_finish(
        ticket.ticket,
        VAULT_APPEARANCE_WORK_OK,
        VAULT_APPEARANCE_THEME_LIGHT,
        500_000,
    );
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.outcome, VAULT_APPEARANCE_OUTCOME_STALE);
    assert_eq!(result.apply, 0);
}

#[test]
fn appearance_ticket_only_applies_the_current_in_budget_palette() {
    let _guard = crate::lock_process_owner_for_test();
    let first = crate::vault_appearance_begin(NOW);
    assert_eq!(first.status, VaultNativeStatus::Ok);
    assert_ne!(first.ticket, 0);
    assert_eq!(first.deadline_ms, NOW + 1_500);
    let completed = crate::vault_appearance_finish(
        first.ticket,
        VAULT_APPEARANCE_WORK_OK,
        VAULT_APPEARANCE_THEME_DARK,
        NOW + 100,
    );
    assert_eq!(completed.status, VaultNativeStatus::Ok);
    assert_eq!(completed.outcome, VAULT_APPEARANCE_OUTCOME_COMPLETED);
    assert_eq!(completed.theme, VAULT_APPEARANCE_THEME_DARK);
    assert_eq!(completed.apply, 1);

    let second = crate::vault_appearance_begin(NOW + 200);
    assert!(second.ticket > first.ticket);
    let old = crate::vault_appearance_finish(
        first.ticket,
        VAULT_APPEARANCE_WORK_OK,
        VAULT_APPEARANCE_THEME_LIGHT,
        NOW + 300,
    );
    assert_eq!(old.outcome, VAULT_APPEARANCE_OUTCOME_STALE);
    assert_eq!(old.apply, 0);

    let failed = crate::vault_appearance_finish(
        second.ticket,
        VAULT_APPEARANCE_WORK_FAILED,
        VAULT_APPEARANCE_THEME_LIGHT,
        NOW + 400,
    );
    assert_eq!(failed.outcome, VAULT_APPEARANCE_OUTCOME_UNAVAILABLE);
    assert_eq!(failed.apply, 0);

    let third = crate::vault_appearance_begin(NOW + 500);
    let expired = crate::vault_appearance_finish(
        third.ticket,
        VAULT_APPEARANCE_WORK_OK,
        VAULT_APPEARANCE_THEME_LIGHT,
        third.deadline_ms,
    );
    assert_eq!(expired.outcome, VAULT_APPEARANCE_OUTCOME_STALE);
    assert_eq!(expired.apply, 0);

    let fourth = crate::vault_appearance_begin(third.deadline_ms + 100);
    let bad = crate::vault_appearance_finish(
        fourth.ticket,
        VAULT_APPEARANCE_WORK_OK,
        99,
        third.deadline_ms + 200,
    );
    assert_eq!(bad.outcome, VAULT_APPEARANCE_OUTCOME_UNAVAILABLE);
    assert_eq!(bad.apply, 0);

    let fifth = crate::vault_appearance_begin(third.deadline_ms + 300);
    let success = crate::vault_appearance_finish(
        fifth.ticket,
        VAULT_APPEARANCE_WORK_OK,
        VAULT_APPEARANCE_THEME_LIGHT,
        third.deadline_ms + 400,
    );
    assert_eq!(success.outcome, VAULT_APPEARANCE_OUTCOME_COMPLETED);
    assert_eq!(success.theme, VAULT_APPEARANCE_THEME_LIGHT);
    assert_eq!(success.apply, 1);
}

#[test]
fn retirement_mapping_keeps_late_durable_deletion_and_equalizes_cancel_and_absent() {
    use crate::viewing_api::operation::*;
    for outcome in [
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED,
    ] {
        let removed = crate::vault_retirement_result(outcome, 1);
        assert_eq!(removed.status, VaultNativeStatus::Ok);
        assert_eq!(removed.outcome, VAULT_RETIREMENT_OUTCOME_REMOVED);
        let removed_absent = crate::vault_retirement_result(outcome, 0);
        assert_eq!(
            removed_absent.outcome, VAULT_RETIREMENT_OUTCOME_REMOVED,
            "durable removal wins over a late absent cancel"
        );
    }
    let cancelled = crate::vault_retirement_result(VAULT_CREDENTIAL_OUTCOME_CANCELLED, 1);
    assert_eq!(cancelled.outcome, VAULT_RETIREMENT_OUTCOME_CANCELLED);
    let absent = crate::vault_retirement_result(VAULT_CREDENTIAL_OUTCOME_CANCELLED, 0);
    assert_eq!(absent.outcome, VAULT_RETIREMENT_OUTCOME_ABSENT);
    let expired = crate::vault_retirement_result(VAULT_CREDENTIAL_OUTCOME_EXPIRED, 1);
    assert_eq!(expired.outcome, VAULT_RETIREMENT_OUTCOME_EXPIRED);
    assert_eq!(
        crate::vault_retirement_result(VAULT_CREDENTIAL_OUTCOME_ABSENT, 1).outcome,
        VAULT_RETIREMENT_OUTCOME_ABSENT
    );
    assert_eq!(
        crate::vault_retirement_result(VAULT_CREDENTIAL_OUTCOME_STORAGE, 1).outcome,
        VAULT_RETIREMENT_OUTCOME_STORAGE
    );
    assert_eq!(
        crate::vault_retirement_result(VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN, 1).outcome,
        VAULT_RETIREMENT_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_eq!(
        crate::vault_retirement_result(VAULT_CREDENTIAL_OUTCOME_BUSY, 1).outcome,
        VAULT_RETIREMENT_OUTCOME_BUSY
    );
    assert_eq!(
        crate::vault_retirement_result(VAULT_CREDENTIAL_OUTCOME_COMPLETED, 1).outcome,
        VAULT_RETIREMENT_OUTCOME_STORAGE
    );
}

#[test]
fn real_delete_commands_change_files_and_map_to_removed() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session().to_vec();
    let before = document_bytes();
    let now = clock();
    let reserved = call(
        2,
        [
            &root,
            &current.doc,
            &current.counter,
            &[],
            &[],
            &now,
            &session,
            &[5],
        ],
    );
    assert_eq!(reserved.code, OK);
    let prepared = call(
        3,
        [
            &root,
            &current.doc,
            &reserved.counter,
            b"012345",
            &[],
            &now,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    let committed = raw_call(33, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
    assert_eq!(committed.code, OK);
    let acknowledged = raw_call(4, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
    assert_eq!(acknowledged.code, OK);
    let after = document_bytes();
    assert_ne!(
        before, after,
        "the real delete commands changed the wallet file"
    );
    let mapped = crate::vault_retirement_result(VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED, 1);
    assert_eq!(mapped.outcome, VAULT_RETIREMENT_OUTCOME_REMOVED);
    let absent_after = crate::vault_retirement_result(VAULT_CREDENTIAL_OUTCOME_CANCELLED, 0);
    assert_eq!(absent_after.outcome, VAULT_RETIREMENT_OUTCOME_ABSENT);
}

#[test]
fn commit_uncertain_under_lock_or_cancel_reports_cleanup_uncertain_and_releases_token() {
    // Non-lock interruptions first; the final case performs a lifecycle Lock.
    for (extra, use_lock) in [(vec![3], false), (Vec::new(), false), (vec![2], true)] {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let ticket = new_ticket();
        let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
        assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
        crate::wallet_api::steps::reset_cancel_records();
        let worker_extra = extra.clone();
        crate::wallet_api::flow_test_hooks::arm(crate::wallet_api::flow_test_hooks::Point::Commit);
        let worker = std::thread::spawn(move || {
            // Test reply overrides are thread-local, so arm on the worker that
            // issues command 33 and command 10.
            crate::wallet_api::steps::set_next_reply(
                crate::wallet_api::steps::TestStep::Commit,
                OK,
                0,
                &worker_extra,
            );
            crate::wallet_api::steps::set_next_reply(
                crate::wallet_api::steps::TestStep::Cancel,
                OK,
                0,
                &[2],
            );
            p_step(ticket, NOW + 1)
        });
        crate::wallet_api::flow_test_hooks::wait_reached(
            crate::wallet_api::flow_test_hooks::Point::Commit,
        );
        if use_lock {
            let locked = lock_now(NOW + 2);
            assert_ne!(
                locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PRESENTATION,
                0
            );
        } else {
            let interrupted = if extra.is_empty() {
                p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_LOCK, NOW + 2)
            } else {
                p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_USER, NOW + 2)
            };
            assert_eq!(interrupted.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
        }
        crate::wallet_api::flow_test_hooks::release(
            crate::wallet_api::flow_test_hooks::Point::Commit,
        );
        let finished = worker.join().unwrap();
        assert_eq!(
            finished.reply, VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
            "settlement {extra:?} with an unresolved command 10 is doubt, never cancellation"
        );
        let terminal = p_snapshot(ticket);
        assert_eq!(terminal.action, 0);
        assert_eq!(
            terminal.outcome,
            VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN
        );
        let records = crate::wallet_api::steps::cancel_records_for_test();
        assert_eq!(records.len(), 1);
        assert!(
            records[0].0.iter().any(|byte| *byte != 0) && records[0].1,
            "command 10 runs once off the Viewing lock on every ending"
        );
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn cancelled_prepare_releases_its_late_staged_token_off_the_viewing_lock() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session();
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let root_snap = p_snapshot(ticket);
    let (work, revision, _) = p_work(ticket);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert_eq!(
        p_work_done(
            ticket,
            work,
            VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
            revision,
            &root,
            NOW,
        )
        .reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    assert_eq!(
        p_snapshot(ticket).action,
        VAULT_PRESENTATION_WRITE_ACTION_STEP
    );
    crate::wallet_api::steps::reset_cancel_records();
    crate::wallet_api::flow_test_hooks::arm(crate::wallet_api::flow_test_hooks::Point::Prepare);
    let worker = std::thread::spawn(move || p_step(ticket, NOW));
    crate::wallet_api::flow_test_hooks::wait_reached(
        crate::wallet_api::flow_test_hooks::Point::Prepare,
    );
    let cancelled = p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_USER, NOW + 1);
    assert_eq!(
        cancelled.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
        "cancellation waits for the accepted prepare command"
    );
    crate::wallet_api::flow_test_hooks::release(crate::wallet_api::flow_test_hooks::Point::Prepare);
    let finished = worker.join().unwrap();
    assert_eq!(finished.reply, VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED);
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED);
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(records.len(), 1, "the late prepare token is released once");
    assert!(
        records[0].0.iter().any(|byte| *byte != 0) && records[0].1,
        "command 10 uses the exact staged token outside the Viewing lock"
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn lock_after_known_commit_change_reports_changed_not_cleanup_uncertain() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session();
    let before = document_bytes();
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let root_snap = p_snapshot(ticket);
    let (work, revision, _) = p_work(ticket);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert_eq!(
        p_work_done(
            ticket,
            work,
            VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
            revision,
            &root,
            NOW,
        )
        .reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    assert_eq!(
        p_step(ticket, NOW).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
        "command 12 stages the rewrite"
    );
    assert_eq!(
        p_step(ticket, NOW + 1).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
        "command 33 commits the rewrite with settlement 1"
    );
    assert_ne!(before, document_bytes(), "the commit is durable");
    crate::wallet_api::steps::reset_cancel_records();
    let locked = lock_now(NOW + 2);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PRESENTATION,
        0
    );
    let finished = p_step(ticket, NOW + 3);
    assert_eq!(
        finished.reply, VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED,
        "a durable commit that cannot be read back is changed, not cleanup doubt"
    );
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED);
    assert!(
        crate::wallet_api::steps::cancel_records_for_test().is_empty(),
        "a proved change leaves the entry to the user's Lock instead of running command 10"
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn ending_ticket_during_prepare_releases_late_staged_token_for_live_and_replaced_flows() {
    for replaced in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        assert_eq!(
            unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
            VaultNativeStatus::Ok
        );
        let session = selected_session();
        let ticket = new_ticket();
        let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
        assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
        let root_snap = p_snapshot(ticket);
        let (work, revision, _) = p_work(ticket);
        assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
        assert_eq!(revision, root_snap.revision);
        assert_eq!(
            p_work_done(
                ticket,
                work,
                VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
                revision,
                &root,
                NOW,
            )
            .reply,
            VAULT_PRESENTATION_WRITE_OUTCOME_NONE
        );
        assert_eq!(
            p_snapshot(ticket).action,
            VAULT_PRESENTATION_WRITE_ACTION_STEP
        );
        crate::wallet_api::steps::reset_cancel_records();
        crate::wallet_api::flow_test_hooks::arm(crate::wallet_api::flow_test_hooks::Point::Prepare);
        let worker = std::thread::spawn(move || p_step(ticket, NOW));
        crate::wallet_api::flow_test_hooks::wait_reached(
            crate::wallet_api::flow_test_hooks::Point::Prepare,
        );
        let staged = crate::wallet_api::gate_entry_token_for_test()
            .expect("command 12 published a staged prepare entry");
        assert!(staged.iter().any(|byte| *byte != 0));
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let ended = p_snapshot(ticket);
        assert_eq!(ended.action, 0, "replaced={replaced}");
        let replacement = if replaced {
            let next = new_ticket();
            let started = presentation_begin(next, &session, NAME, AVATAR, NOW, FOREGROUND);
            assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
            Some(next)
        } else {
            None
        };
        crate::wallet_api::flow_test_hooks::release(
            crate::wallet_api::flow_test_hooks::Point::Prepare,
        );
        let finished = worker.join().unwrap();
        let _ = finished;
        let records = crate::wallet_api::steps::cancel_records_for_test();
        assert!(
            records
                .iter()
                .any(|(token, free)| *free && token.as_slice() == staged.as_slice()),
            "replaced={replaced}: the late staged prepare token is released off the Viewing lock"
        );
        assert!(
            crate::wallet_api::gate_entry_token_for_test().is_none(),
            "replaced={replaced}: the staged entry is retired from the gate"
        );
        if let Some(next) = replacement {
            let snap = p_snapshot(next);
            assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_ROOT_READ);
            let (work, revision, _) = p_work(next);
            assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
            assert_eq!(revision, snap.revision);
            assert_eq!(
                p_work_done(
                    next,
                    work,
                    VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
                    revision,
                    &root,
                    NOW + 2,
                )
                .reply,
                VAULT_PRESENTATION_WRITE_OUTCOME_NONE
            );
            for index in 0..4 {
                let result = p_step(next, NOW + 3 + index);
                assert!(
                    matches!(
                        result.reply,
                        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
                            | VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED
                    ),
                    "replacement flow step {index}: {}",
                    result.reply
                );
            }
            let terminal = p_snapshot(next);
            assert_eq!(terminal.action, 0);
            assert_eq!(
                terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED,
                "a later flow completes after the ended ticket released its late token"
            );
            assert_eq!(crate::vault_work_end(next), VaultNativeStatus::Ok);
        }
    }
}

#[test]
fn presentation_begin_without_foreground_fact_is_inactive_not_invalid() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let mut boot = [1u8; 24];
    boot[16..].copy_from_slice(&NOW.to_be_bytes());
    let inactive = unsafe {
        crate::vault_presentation_write_begin(
            ticket,
            session.as_ptr(),
            8,
            NAME.as_ptr(),
            NAME.len(),
            u32::from(AVATAR),
            NOW,
            0,
            boot.as_ptr(),
            boot.len(),
        )
    };
    assert_eq!(inactive.status, VaultNativeStatus::Ok);
    assert_eq!(inactive.reply, VAULT_PRESENTATION_WRITE_OUTCOME_INACTIVE);
    assert_eq!(
        p_snapshot(ticket),
        VaultPresentationWriteSnapshot::default()
    );
    let _ = root;
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn panic_inside_commit_clears_presentation_in_flight_state_and_token() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session();
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let root_snap = p_snapshot(ticket);
    let (work, revision, _) = p_work(ticket);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert_eq!(
        p_work_done(
            ticket,
            work,
            VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
            revision,
            &root,
            NOW,
        )
        .reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    assert_eq!(
        p_step(ticket, NOW).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
        "command 12 stages the rewrite before the panic"
    );
    crate::wallet_api::steps::reset_cancel_records();
    crate::wallet_api::steps::panic_next_commit();
    let panicked = p_step(ticket, NOW + 1);
    assert_eq!(panicked.status, VaultNativeStatus::Internal);
    assert_eq!(panicked.reply, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE);
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(
        terminal.outcome,
        VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN
    );
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert!(
        !records.is_empty()
            && records
                .iter()
                .all(|(token, free)| token.iter().any(|byte| *byte != 0) && *free),
        "panic recovery releases the staged token outside the Viewing lock"
    );
    assert_eq!(
        p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_USER, NOW + 2).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
        "the panicked flow no longer leaves presentation busy"
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn presentation_cancel_reports_stored_expiry_not_later_caller_reason() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session();
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let root_snap = p_snapshot(ticket);
    let (work, revision, _) = p_work(ticket);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert_eq!(
        p_work_done(
            ticket,
            work,
            VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
            revision,
            &root,
            NOW,
        )
        .reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    let expired = crate::vault_lifecycle_event(
        LIFECYCLE_WAKE,
        1_000_000 + 120_000,
        FOREGROUND | VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_ne!(
        expired.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PRESENTATION,
        0
    );
    let canceled = p_cancel(
        ticket,
        VAULT_PRESENTATION_WRITE_REASON_USER,
        1_000_000 + 120_001,
    );
    assert_eq!(canceled.reply, VAULT_PRESENTATION_WRITE_OUTCOME_EXPIRED);
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_EXPIRED);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn ack_error_after_known_commit_change_continues_to_readback_not_storage() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session();
    let before = document_bytes();
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let root_snap = p_snapshot(ticket);
    let (work, revision, _) = p_work(ticket);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert_eq!(
        p_work_done(
            ticket,
            work,
            VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
            revision,
            &root,
            NOW,
        )
        .reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    assert_eq!(
        p_step(ticket, NOW).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    assert_eq!(
        p_step(ticket, NOW + 1).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    assert_ne!(before, document_bytes());
    crate::wallet_api::steps::reset_cancel_records();
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Acknowledge,
        STORAGE,
        0,
        &[],
    );
    let acked = p_step(ticket, NOW + 2);
    assert_eq!(
        acked.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
        "ACK failure after a known change advances to readback"
    );
    assert_eq!(
        p_snapshot(ticket).action,
        VAULT_PRESENTATION_WRITE_ACTION_STEP
    );
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert!(
        !records.is_empty()
            && records
                .iter()
                .all(|(token, free)| token.iter().any(|b| *b != 0) && *free),
        "the unacknowledged staged token is released outside the Viewing lock"
    );
    let read = p_step(ticket, NOW + 3);
    assert!(
        matches!(
            read.reply,
            VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED | VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED
        ),
        "settlement 1 proves the write; readback verifies it or reports changed"
    );
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert!(matches!(
        terminal.outcome,
        VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED | VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED
    ));
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn presentation_write_completes_twice_in_one_process() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    for (run, (name, avatar)) in [
        (NAME, AVATAR),
        (b"Second Name".as_slice(), 7u8),
        (b"".as_slice(), 2u8),
    ]
    .into_iter()
    .enumerate()
    {
        let session = selected_session();
        let ticket = new_ticket();
        let started = presentation_begin(ticket, &session, name, avatar, NOW, FOREGROUND);
        assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
        let root_snap = p_snapshot(ticket);
        let (work, revision, _) = p_work(ticket);
        assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
        assert_eq!(revision, root_snap.revision);
        assert_eq!(
            p_work_done(
                ticket,
                work,
                VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
                revision,
                &root,
                NOW,
            )
            .reply,
            VAULT_PRESENTATION_WRITE_OUTCOME_NONE
        );
        for step_index in 0..4 {
            let step_result = p_step(ticket, NOW + step_index);
            assert!(
                matches!(
                    step_result.reply,
                    VAULT_PRESENTATION_WRITE_OUTCOME_NONE
                        | VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED
                ),
                "run {run} step {step_index}: {}",
                step_result.reply
            );
        }
        let terminal = p_snapshot(ticket);
        assert_eq!(terminal.action, 0, "run {run}");
        assert_eq!(
            terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED,
            "run {run}"
        );
        let shown = call(11, [&[]; 8]);
        assert_eq!(shown.code, OK);
        let (shown_name, shown_avatar, shown_session) = presentation_name_avatar(&shown.extra);
        assert_eq!(shown_name.as_bytes(), name, "run {run}");
        assert_eq!(shown_avatar, avatar, "run {run}");
        assert_eq!(
            shown_session,
            selected_session().to_vec(),
            "run {run} has a fresh selected session"
        );
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    }
}

#[test]
fn presentation_exports_are_neutral_without_a_flow_and_null_inputs_fail_closed() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(std::mem::size_of::<VaultPresentationWriteSnapshot>(), 32);
    assert_eq!(
        std::mem::offset_of!(VaultPresentationWriteSnapshot, flags),
        20
    );
    assert_eq!(
        std::mem::offset_of!(VaultPresentationWriteSnapshot, retry_delay_ms),
        24
    );
    assert_eq!(
        std::mem::offset_of!(VaultPresentationWriteSnapshot, ticket),
        0
    );
    assert_eq!(
        std::mem::offset_of!(VaultPresentationWriteSnapshot, action),
        8
    );
    assert_eq!(
        std::mem::offset_of!(VaultPresentationWriteSnapshot, revision),
        12
    );
    assert_eq!(
        std::mem::offset_of!(VaultPresentationWriteSnapshot, outcome),
        16
    );
    assert_eq!(std::mem::size_of::<VaultPresentationWriteWork>(), 32);
    let unknown = p_snapshot(0xDEAD_BEEF);
    assert_eq!(unknown, VaultPresentationWriteSnapshot::default());
    let absent = p_cancel(0xDEAD_BEEF, VAULT_PRESENTATION_WRITE_REASON_USER, NOW);
    assert_eq!(absent.reply, VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT);
    let neutral =
        crate::vault_lifecycle_event(crate::viewing_api::lifecycle::LIFECYCLE_DETACHED, NOW, 0, 0);
    assert_eq!(neutral.status, VaultNativeStatus::Ok);
    assert_eq!(
        neutral.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PRESENTATION,
        0
    );
    let invalid_run = p_work_done(
        0xDEAD_BEEF,
        VAULT_PRESENTATION_WRITE_WORK_ROOT_READ,
        VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
        0,
        &[],
        u64::MAX,
    );
    assert_eq!(invalid_run.status, VaultNativeStatus::InvalidInput);
    let invalid_appearance = crate::vault_appearance_begin(u64::MAX);
    assert_eq!(invalid_appearance.status, VaultNativeStatus::InvalidInput);
}

fn reach_prepared_presentation(
    ticket: u64,
    root: &[u8],
    session: &[u8; 8],
    at: u64,
) -> VaultPresentationWriteSnapshot {
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let started = presentation_begin(ticket, session, NAME, AVATAR, at, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let root_snap = p_snapshot(ticket);
    let (work, revision, _) = p_work(ticket);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert_eq!(
        p_work_done(
            ticket,
            work,
            VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
            revision,
            root,
            at,
        )
        .reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    assert_eq!(
        p_step(ticket, at).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
        "command 12 stages the rewrite"
    );
    p_snapshot(ticket)
}

fn complete_real_presentation_rename(root: &[u8], name: &[u8], avatar: u8, at: u64) {
    assert!(
        !crate::wallet_api::gate_entry_present_for_test(),
        "no staged entry may remain before the second rename"
    );
    assert!(!crate::viewing_api::wallet_locked_for_test());
    let session = selected_session();
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, name, avatar, at, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let root_snap = p_snapshot(ticket);
    let (work, revision, _) = p_work(ticket);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert_eq!(
        p_work_done(
            ticket,
            work,
            VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
            revision,
            root,
            at,
        )
        .reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    for index in 0..4 {
        let result = p_step(ticket, at + 1 + index);
        assert!(
            matches!(
                result.reply,
                VAULT_PRESENTATION_WRITE_OUTCOME_NONE | VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED
            ),
            "rename step {index}: {}",
            result.reply
        );
    }
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(
        terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED,
        "the next rename completes cleanly"
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(!crate::viewing_api::wallet_locked_for_test());
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

fn wait_presentation_completed(ticket: u64) -> VaultPresentationWriteSnapshot {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(3);
    loop {
        let snap = p_snapshot(ticket);
        if snap.action == 0
            && snap.outcome == VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED
            && !crate::wallet_api::gate_entry_present_for_test()
        {
            return snap;
        }
        if std::time::Instant::now() >= deadline {
            panic!(
                "presentation ticket {ticket} did not finish cleanly: {snap:?}, gate={}",
                crate::wallet_api::gate_entry_present_for_test()
            );
        }
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
}

#[test]
fn ending_ticket_reports_cancelled_when_nothing_sent_and_uses_command10_for_committed_zero() {
    enum Case {
        RootRead,
        Prepared,
        AckAfterZeroSettlement,
    }
    for (case, cancel_extra, expected) in [
        (
            Case::RootRead,
            None,
            VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED,
        ),
        (
            Case::Prepared,
            Some(0u8),
            VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED,
        ),
        (
            Case::Prepared,
            Some(1u8),
            VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED,
        ),
        (
            Case::AckAfterZeroSettlement,
            Some(0u8),
            VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED,
        ),
        (
            Case::AckAfterZeroSettlement,
            Some(1u8),
            VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED,
        ),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let ticket = new_ticket();
        let action = match case {
            Case::RootRead => {
                let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
                assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
                assert_eq!(
                    p_snapshot(ticket).action,
                    VAULT_PRESENTATION_WRITE_ACTION_ROOT_READ
                );
                VAULT_PRESENTATION_WRITE_ACTION_ROOT_READ
            }
            Case::Prepared => {
                let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
                assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
                VAULT_PRESENTATION_WRITE_ACTION_STEP
            }
            Case::AckAfterZeroSettlement => {
                let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
                assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
                crate::wallet_api::steps::set_next_reply(
                    crate::wallet_api::steps::TestStep::Commit,
                    OK,
                    0,
                    &[0],
                );
                assert_eq!(
                    p_step(ticket, NOW + 1).reply,
                    VAULT_PRESENTATION_WRITE_OUTCOME_NONE
                );
                assert_eq!(
                    p_snapshot(ticket).action,
                    VAULT_PRESENTATION_WRITE_ACTION_STEP
                );
                VAULT_PRESENTATION_WRITE_ACTION_STEP
            }
        };
        let _ = action;
        crate::wallet_api::steps::reset_cancel_records();
        if let Some(byte) = cancel_extra {
            crate::wallet_api::steps::set_next_cleanup_cancel_reply(OK, 0, &[byte]);
        }
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        if cancel_extra.is_some() {
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
            while (p_snapshot(ticket).outcome != expected
                || crate::wallet_api::steps::cancel_records_for_test().is_empty())
                && std::time::Instant::now() < deadline
            {
                std::thread::sleep(std::time::Duration::from_millis(1));
            }
        }
        let ended = p_snapshot(ticket);
        assert_eq!(ended.action, 0);
        assert_eq!(
            ended.outcome, expected,
            "case cancel_extra={cancel_extra:?}"
        );
        if matches!(case, Case::Prepared | Case::AckAfterZeroSettlement) {
            let records = crate::wallet_api::steps::cancel_records_for_test();
            assert!(
                records.len() == 1 && records[0].1 && records[0].0.iter().any(|b| *b != 0),
                "cancel_extra={cancel_extra:?}: the staged handle is released once off the Viewing lock"
            );
        }
    }
}

#[test]
fn presentation_readback_mismatch_is_storage_not_changed() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        OK,
        0,
        &[1],
    );
    assert_eq!(
        p_step(ticket, NOW + 1).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Acknowledge,
        OK,
        0,
        &[],
    );
    assert_eq!(
        p_step(ticket, NOW + 2).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    let read = p_step(ticket, NOW + 3);
    assert_eq!(read.reply, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE);
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(
        terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE,
        "a successful command 11 reply with another name or picture is a real mismatch"
    );
}

#[test]
fn user_cancel_after_real_commit_finishes_ack_and_readback_without_locking() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let before = document_bytes();
    let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    assert_eq!(
        p_step(ticket, NOW + 1).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
        "real command 33 commits the rename"
    );
    assert_ne!(before, document_bytes(), "the real commit is durable");
    assert_eq!(
        p_snapshot(ticket).action,
        VAULT_PRESENTATION_WRITE_ACTION_STEP
    );
    assert!(!crate::viewing_api::wallet_locked_for_test());
    crate::wallet_api::steps::reset_cancel_records();
    let cancelled = p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_USER, NOW + 2);
    assert_eq!(cancelled.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    assert!(
        !crate::viewing_api::wallet_locked_for_test(),
        "cancel after a proved change must not lock the wallet"
    );
    assert_eq!(
        p_snapshot(ticket).action,
        VAULT_PRESENTATION_WRITE_ACTION_STEP,
        "cancel leaves ACK/readback to the worker"
    );
    assert_eq!(
        p_step(ticket, NOW + 3).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
        "command 4 ACK acknowledges the durable change"
    );
    assert_eq!(
        p_step(ticket, NOW + 4).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED,
        "command 11 readback verifies the durable rename"
    );
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED);
    assert!(!crate::viewing_api::wallet_locked_for_test());
    assert!(
        crate::wallet_api::steps::cancel_records_for_test().is_empty(),
        "ACK and readback finish the rename without command 10"
    );
    let shown = call(11, [&[]; 8]);
    assert_eq!(shown.code, OK);
    let (name, avatar, shown_session) = presentation_name_avatar(&shown.extra);
    assert_eq!(name.as_bytes(), NAME);
    assert_eq!(avatar, AVATAR);
    assert_eq!(shown_session, selected_session().to_vec());
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    // A second protected presentation write starts clean after the completed rename.
    let next = new_ticket();
    let next_session = selected_session();
    let started = presentation_begin(next, &next_session, b"Second Name", 7, NOW + 10, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let root_snap = p_snapshot(next);
    let (work, revision, _) = p_work(next);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert_eq!(
        p_work_done(
            next,
            work,
            VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
            revision,
            &root,
            NOW + 10,
        )
        .reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    for index in 0..4 {
        let result = p_step(next, NOW + 11 + index);
        assert!(
            matches!(
                result.reply,
                VAULT_PRESENTATION_WRITE_OUTCOME_NONE | VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED
            ),
            "second flow step {index}: {}",
            result.reply
        );
    }
    let second_terminal = p_snapshot(next);
    assert_eq!(second_terminal.action, 0);
    assert_eq!(
        second_terminal.outcome,
        VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED
    );
    assert_eq!(crate::vault_work_end(next), VaultNativeStatus::Ok);
}

#[test]
fn user_lock_during_committed_presentation_does_not_issue_a_second_lock() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let before = document_bytes();
    let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    assert_eq!(
        p_step(ticket, NOW + 1).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    assert_ne!(before, document_bytes());
    crate::wallet_api::steps::reset_cancel_records();
    let facts = FOREGROUND | VAULT_FACT_DEVICE_SAFE;
    let locked = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_USER_LOCK,
        NOW + 2,
        facts,
        0,
    );
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    assert_eq!(locked.reply, 0);
    assert_ne!(locked.ticket, 0);
    assert!(
        !crate::viewing_api::wallet_locked_for_test(),
        "the real Lock executor has not run yet"
    );
    let cancelled = p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_LOCK, NOW + 3);
    assert_eq!(cancelled.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let finished = p_step(ticket, NOW + 4);
    assert_eq!(finished.reply, VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED);
    assert_eq!(
        p_snapshot(ticket).outcome,
        VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED
    );
    assert!(
        crate::wallet_api::steps::cancel_records_for_test().is_empty(),
        "command 10 must not run a second lock beside the user's Lock"
    );
    assert!(
        !crate::viewing_api::wallet_locked_for_test(),
        "only the user's real Lock executor may run the lock"
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let mut settled = None;
    for now in (NOW + 5)..(NOW + 200) {
        let _ =
            crate::vault_lifecycle_event(crate::viewing_api::lifecycle::LIFECYCLE_DRAIN, now, 0, 0);
        let wake = crate::vault_lifecycle_event(
            crate::viewing_api::lifecycle::LIFECYCLE_WAKE,
            now,
            facts,
            locked.ticket,
        );
        if wake.reply != 0 {
            settled = Some(wake);
            break;
        }
    }
    let settled = settled.expect("user lock did not settle");
    assert_eq!(
        settled.reply,
        crate::viewing_api::lifecycle::LIFECYCLE_REPLY_LOCKED
    );
    assert!(crate::viewing_api::wallet_locked_for_test());
}

#[test]
fn cancelled_commit_without_byte_asks_command10_for_unchanged_and_changed() {
    for (code, cancel_extra, expected_reply, expected_action) in [
        (
            PENDING,
            None,
            VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED,
            0u32,
        ),
        (
            STALE,
            None,
            VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED,
            0u32,
        ),
        (
            PENDING,
            Some(1u8),
            VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
            VAULT_PRESENTATION_WRITE_ACTION_STEP,
        ),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let ticket = new_ticket();
        let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
        assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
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
            if let Some(byte) = cancel_extra {
                crate::wallet_api::steps::set_next_reply(
                    crate::wallet_api::steps::TestStep::Cancel,
                    OK,
                    0,
                    &[byte],
                );
            }
            p_step(ticket, NOW + 1)
        });
        crate::wallet_api::flow_test_hooks::wait_reached(
            crate::wallet_api::flow_test_hooks::Point::Commit,
        );
        let cancelled = p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_USER, NOW + 2);
        assert_eq!(cancelled.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
        crate::wallet_api::flow_test_hooks::release(
            crate::wallet_api::flow_test_hooks::Point::Commit,
        );
        let finished = worker.join().unwrap();
        assert_eq!(
            finished.reply, expected_reply,
            "reply code {code} cancel_extra={cancel_extra:?}"
        );
        let snap = p_snapshot(ticket);
        assert_eq!(snap.action, expected_action);
        if expected_action == 0 {
            assert_eq!(snap.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED);
            assert!(!crate::wallet_api::gate_entry_present_for_test());
            let records = crate::wallet_api::steps::cancel_records_for_test();
            assert!(
                records.len() == 1 && records[0].1 && records[0].0.iter().any(|b| *b != 0),
                "command 10 unchanged settles the cancelled commit off the Viewing lock"
            );
        }
    }
}

#[test]
fn ending_ticket_during_real_commit_finishes_proof_and_leaves_wallet_open() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let before = document_bytes();
    let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    crate::wallet_api::steps::reset_cancel_records();
    crate::wallet_api::flow_test_hooks::arm(crate::wallet_api::flow_test_hooks::Point::Commit);
    let worker = std::thread::spawn(move || p_step(ticket, NOW + 1));
    crate::wallet_api::flow_test_hooks::wait_reached(
        crate::wallet_api::flow_test_hooks::Point::Commit,
    );
    assert_ne!(
        before,
        document_bytes(),
        "the real commit is already durable"
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let ended = p_snapshot(ticket);
    assert_eq!(ended.action, 0);
    crate::wallet_api::flow_test_hooks::release(crate::wallet_api::flow_test_hooks::Point::Commit);
    let finished = worker.join().unwrap();
    assert_eq!(finished.reply, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED);
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(
        terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED,
        "same wallet open and no Lock: the ended ticket still finishes ACK and readback"
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(
        crate::wallet_api::steps::cancel_records_for_test().is_empty(),
        "the proved commit finishes by ACK/readback, not command 10"
    );
    assert!(
        !crate::viewing_api::wallet_locked_for_test(),
        "ending the ticket does not add a second Lock"
    );
    complete_real_presentation_rename(&root, b"Second Name", 7, NOW + 20);
}

#[test]
fn wake_at_or_after_deadline_with_ack_retry_ahead_ends_changed_without_endless_wake() {
    for wake_at in [DEADLINE, DEADLINE + 3, DEADLINE + 10_000] {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let ticket = new_ticket();
        let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
        assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
        assert_eq!(
            p_step(ticket, NOW + 1).reply,
            VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
            "real command 33 proves the changed document"
        );
        crate::wallet_api::steps::set_next_reply(
            crate::wallet_api::steps::TestStep::Acknowledge,
            PENDING,
            0,
            &[],
        );
        let pending = p_step(ticket, DEADLINE - 5);
        assert_eq!(pending.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
        assert_eq!(pending.wake_ms, 5);
        let facts = FOREGROUND | VAULT_FACT_DEVICE_SAFE;
        let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, wake_at, facts, ticket);
        assert_eq!(wake.status, VaultNativeStatus::Ok);
        assert_eq!(
            wake.wake_ms, 0,
            "wake_at {wake_at}: no wake is scheduled after the passed deadline"
        );
        let waiting = p_snapshot(ticket);
        assert_eq!(waiting.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
        assert_eq!(waiting.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
        crate::wallet_api::steps::set_next_reply(
            crate::wallet_api::steps::TestStep::Acknowledge,
            PENDING,
            0,
            &[],
        );
        let last = p_step(ticket, wake_at);
        assert_eq!(last.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
        assert_eq!(
            last.wake_ms, 0,
            "wake_at {wake_at}: the last attempt at the deadline does not reschedule forever"
        );
        let read = p_step(ticket, wake_at + 1);
        assert_eq!(read.reply, VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED);
        let terminal = p_snapshot(ticket);
        assert_eq!(terminal.action, 0);
        assert_eq!(terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED);
    }
}

#[test]
fn real_commit_then_background_with_delay_finishes_proof_and_next_rename_completes() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let before = document_bytes();
    let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    assert_eq!(
        p_step(ticket, NOW + 1).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    assert_ne!(before, document_bytes());
    crate::wallet_api::steps::reset_cancel_records();
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    let facts = FOREGROUND | VAULT_FACT_DEVICE_SAFE;
    let background = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 2, facts, 0);
    assert_eq!(background.status, VaultNativeStatus::Ok);
    assert!(!crate::viewing_api::wallet_locked_for_test());
    assert!(
        crate::wallet_api::gate_entry_present_for_test(),
        "background retirement without Lock leaves the staged entry for the worker ACK"
    );
    assert_eq!(
        p_step(ticket, NOW + 3).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
        "the worker runs ACK after background retired the ticket"
    );
    assert_eq!(
        p_step(ticket, NOW + 4).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED,
        "readback completes although the ticket was retired without a Lock"
    );
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(!crate::viewing_api::wallet_locked_for_test());
    assert!(crate::wallet_api::steps::cancel_records_for_test().is_empty());
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let foreground = crate::vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW + 10, facts, 0);
    assert_eq!(foreground.status, VaultNativeStatus::Ok);
    assert!(!crate::viewing_api::wallet_locked_for_test());
    complete_real_presentation_rename(&root, b"Second Name", 7, NOW + 20);
}

#[test]
fn ticket_end_while_idle_after_real_commit_finishes_proof_and_next_rename_completes() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let before = document_bytes();
    let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    assert_eq!(
        p_step(ticket, NOW + 1).reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    assert_ne!(before, document_bytes());
    crate::wallet_api::steps::reset_cancel_records();
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let ended = p_snapshot(ticket);
    assert_eq!(ended.action, 0);
    let terminal = wait_presentation_completed(ticket);
    assert_eq!(terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(!crate::viewing_api::wallet_locked_for_test());
    assert!(crate::wallet_api::steps::cancel_records_for_test().is_empty());
    complete_real_presentation_rename(&root, b"Second Name", 7, NOW + 20);
}

#[test]
fn prepare_pending_without_token_retries_instead_of_storage() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session();
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let root_snap = p_snapshot(ticket);
    let (work, revision, _) = p_work(ticket);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert_eq!(
        p_work_done(
            ticket,
            work,
            VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
            revision,
            &root,
            NOW,
        )
        .reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    let before = p_snapshot(ticket);
    assert_eq!(before.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    crate::wallet_api::presentation::set_next_prepare_reply(PENDING, &[]);
    let retried = p_step(ticket, NOW);
    assert_eq!(retried.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    assert!(retried.wake_ms > 0);
    let after = p_snapshot(ticket);
    assert_eq!(after.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    assert_eq!(after.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    assert!(after.revision > before.revision);
    for index in 0..4 {
        let result = p_step(ticket, NOW + 1 + index);
        assert!(
            matches!(
                result.reply,
                VAULT_PRESENTATION_WRITE_OUTCOME_NONE | VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED
            ),
            "prepare retry step {index}: {}",
            result.reply
        );
    }
    let terminal = p_snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn presentation_write_refuses_active_s5b_owners_and_their_flows_refuse_presentation() {
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let facts =
        FOREGROUND | VAULT_FACT_DEVICE_SAFE | crate::viewing_api::admission::VAULT_FACT_UNCOVERED;
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    assert_eq!(
        crate::vault_passphrase_account_begin(ticket, NOW, facts).reply,
        crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY
    );
    assert_eq!(
        crate::vault_addition_begin(ticket, 0, NOW, facts).reply,
        crate::viewing_api::addition_flow::VAULT_ADDITION_OUTCOME_BUSY
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);

    let addition_ticket = new_ticket();
    assert_eq!(
        crate::vault_addition_begin(addition_ticket, 0, NOW, facts).reply,
        0
    );
    let blocked = presentation_begin(addition_ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(blocked.reply, VAULT_PRESENTATION_WRITE_OUTCOME_BUSY);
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
fn presentation_cleanup_worker_start_failure_and_panic_report_cleanup_uncertain() {
    for proof_worker in [false, true] {
        for panic in [false, true] {
            let _guard = crate::lock_process_owner_for_test();
            let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
            let session = selected_session();
            let ticket = new_ticket();
            let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
            assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
            if proof_worker {
                assert_eq!(
                    p_step(ticket, NOW + 1).reply,
                    VAULT_PRESENTATION_WRITE_OUTCOME_NONE,
                    "proof worker needs settlement 1 before ticket end"
                );
            }
            crate::wallet_api::steps::reset_cancel_records();
            if panic {
                crate::wallet_api::panic_next_cleanup_worker();
            } else {
                crate::wallet_api::fail_next_cleanup_spawn();
            }
            assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
            if panic {
                let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
                while p_snapshot(ticket).outcome
                    != VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN
                    && std::time::Instant::now() < deadline
                {
                    std::thread::sleep(std::time::Duration::from_millis(1));
                }
            }
            let terminal = p_snapshot(ticket);
            assert_eq!(terminal.action, 0, "proof={proof_worker} panic={panic}");
            assert_eq!(
                terminal.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
                "proof={proof_worker} panic={panic}: failed start or worker panic is cleanup uncertainty"
            );
            assert!(
                crate::wallet_api::steps::cancel_records_for_test().is_empty(),
                "proof={proof_worker} panic={panic}: no command 10 ran on a failed or panicked worker"
            );
        }
    }
}

#[test]
fn presentation_ticket_end_never_waits_for_wallet_gate() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    assert!(crate::wallet_api::gate_entry_present_for_test());
    crate::wallet_api::steps::reset_cancel_records();
    let gate = crate::wallet_api::transition_gate().unwrap();
    let (sender, receiver) = std::sync::mpsc::channel();
    let worker = std::thread::spawn(move || {
        let _ = sender.send(crate::vault_work_end(ticket));
    });
    let fast = receiver
        .recv_timeout(std::time::Duration::from_millis(300))
        .ok();
    let during = p_snapshot(ticket);
    assert_ne!(
        during.flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING,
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
        "slot must refuse while an ended rename release is still running"
    );
    let _ = crate::vault_work_end(slot_ticket);
    drop(gate);
    worker.join().unwrap();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while (crate::wallet_api::gate_entry_present_for_test()
        || p_snapshot(ticket).flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING != 0)
        && std::time::Instant::now() < deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    assert_eq!(
        fast,
        Some(VaultNativeStatus::Ok),
        "vault_work_end waited on the wallet gate instead of returning at once"
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert_eq!(
        p_snapshot(ticket).flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING,
        0
    );
}

#[test]
fn retry_delay_marks_the_next_ack_step_due_now_while_deadline_is_118s_away() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let prepared = reach_prepared_presentation(ticket, &root, &session, NOW);
    assert_eq!(prepared.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    assert_eq!(prepared.retry_delay_ms, 0, "the commit STEP is due at once");
    let commit = p_step(ticket, NOW + 2_000);
    assert_eq!(commit.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    assert_eq!(commit.wake_ms, 118_000);
    let snap = p_snapshot(ticket);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    assert_eq!(snap.retry_delay_ms, 0, "the ACK STEP is due at once");
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn retry_delay_wake_clears_the_hold_for_presentation_write() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let session = selected_session();
    let ticket = new_ticket();
    let started = presentation_begin(ticket, &session, NAME, AVATAR, NOW, FOREGROUND);
    assert_eq!(started.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    let root_snap = p_snapshot(ticket);
    let (work, revision, _) = p_work(ticket);
    assert_eq!(work, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ);
    assert_eq!(revision, root_snap.revision);
    assert_eq!(
        p_work_done(
            ticket,
            work,
            VAULT_PRESENTATION_WRITE_WORK_RESULT_OK,
            revision,
            &root,
            NOW,
        )
        .reply,
        VAULT_PRESENTATION_WRITE_OUTCOME_NONE
    );
    crate::wallet_api::presentation::set_next_prepare_reply(PENDING, &[]);
    let retried = p_step(ticket, NOW + 2_000);
    assert_eq!(retried.reply, VAULT_PRESENTATION_WRITE_OUTCOME_NONE);
    assert_eq!(retried.wake_ms, 10);
    assert_eq!(p_snapshot(ticket).retry_delay_ms, 10);
    let facts = FOREGROUND | VAULT_FACT_DEVICE_SAFE;
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 2_010, facts, ticket);
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    let snap = p_snapshot(ticket);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    assert_eq!(snap.retry_delay_ms, 0, "WAKE consumes the retry hold");
    let _ = p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_USER, NOW + 2_011);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn wake_only_driver_past_deadline_ends_the_presentation_write_flow() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let snap = reach_prepared_presentation(ticket, &root, &session, NOW);
    assert_eq!(snap.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        PENDING,
        0,
        &[],
    );
    let facts = FOREGROUND | VAULT_FACT_DEVICE_SAFE;
    let mut now = DEADLINE - 5;
    let mut ended = false;
    for _ in 0..24 {
        let snap = p_snapshot(ticket);
        if snap.action == 0
            && snap.outcome != VAULT_PRESENTATION_WRITE_OUTCOME_NONE
            && snap.flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING == 0
        {
            ended = true;
            break;
        }
        if snap.retry_delay_ms > 0 {
            now = now.saturating_add(snap.retry_delay_ms);
            let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, now, facts, ticket);
            assert_eq!(wake.status, VaultNativeStatus::Ok);
        } else {
            match snap.action {
                VAULT_PRESENTATION_WRITE_ACTION_STEP => {
                    let _ = p_step(ticket, now);
                }
                VAULT_PRESENTATION_WRITE_ACTION_CANCEL => {
                    let _ = p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_USER, now);
                }
                other => panic!("unexpected presentation action in WAKE driver: {other}"),
            }
        }
    }
    assert!(
        ended,
        "the presentation write flow must end inside the WAKE-only driver"
    );
    assert_eq!(
        p_snapshot(ticket).outcome,
        VAULT_PRESENTATION_WRITE_OUTCOME_EXPIRED,
        "the incomplete commit ended expired at the deadline"
    );
    assert_eq!(
        p_snapshot(ticket).flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING,
        0
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

fn wait_presentation_controlled_attempt() {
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
fn presentation_ended_clean_release_reports_delay_wake_and_clears_with_new_revision() {
    let _guard = crate::lock_process_owner_for_test();
    let _control = crate::wallet_api::release::control::arm();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = new_ticket();
    let prepared = reach_prepared_presentation(ticket, &root, &session, NOW);
    assert_eq!(prepared.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let pending = p_snapshot(ticket);
    assert_eq!(pending.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED);
    assert_ne!(
        pending.flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING,
        0
    );
    assert!(pending.retry_delay_ms > 0);
    let wake = crate::vault_lifecycle_event(
        LIFECYCLE_WAKE,
        NOW + pending.retry_delay_ms,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    let acked = crate::vault_presentation_write_ack_action(ticket, pending.revision, NOW);
    assert_eq!(acked.status, VaultNativeStatus::Ok);
    assert!(
        crate::wallet_api::release::control::run_job_with(
            crate::wallet_api::release::control::Attempt::Unchanged
        ),
        "the cleanup job was pending"
    );
    let settled = p_snapshot(ticket);
    assert_eq!(settled.outcome, VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED);
    assert_eq!(
        settled.flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING,
        0
    );
    assert_eq!(settled.retry_delay_ms, 0);
    assert!(settled.revision > pending.revision);
    let effect = crate::vault_lifecycle_event(
        LIFECYCLE_WAKE,
        NOW + pending.retry_delay_ms,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_ne!(
        effect.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PRESENTATION,
        0
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
}

#[test]
fn rename_ended_before_worker_returns_settles_cancel_failed_commit_and_failed_ack() {
    for branch in ["cancel", "failed_commit", "failed_ack"] {
        let _guard = crate::lock_process_owner_for_test();
        let _control = crate::wallet_api::release::control::arm();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let ticket = new_ticket();
        let prepared = reach_prepared_presentation(ticket, &root, &session, NOW);
        assert_eq!(prepared.action, VAULT_PRESENTATION_WRITE_ACTION_STEP);
        if branch == "failed_ack" {
            crate::wallet_api::steps::set_next_reply(
                crate::wallet_api::steps::TestStep::Commit,
                OK,
                0,
                &[1],
            );
            assert_eq!(
                p_step(ticket, NOW + 1).reply,
                VAULT_PRESENTATION_WRITE_OUTCOME_NONE
            );
            assert_eq!(
                p_snapshot(ticket).action,
                VAULT_PRESENTATION_WRITE_ACTION_STEP
            );
        }
        let mut worker = crate::wallet_api::release::control::spawn_call(move || {
            if branch == "cancel" {
                p_cancel(ticket, VAULT_PRESENTATION_WRITE_REASON_USER, NOW + 2)
            } else {
                if branch == "failed_commit" {
                    crate::wallet_api::steps::set_next_reply(
                        crate::wallet_api::steps::TestStep::Commit,
                        STORAGE,
                        0,
                        &[],
                    );
                } else {
                    crate::wallet_api::steps::set_next_reply(
                        crate::wallet_api::steps::TestStep::Acknowledge,
                        STORAGE,
                        0,
                        &[],
                    );
                }
                p_step(ticket, NOW + 2)
            }
        });
        wait_presentation_controlled_attempt();
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let during = p_snapshot(ticket);
        assert_ne!(
            during.flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING,
            0,
            "{branch}: ticket end keeps the release pending flag"
        );
        let (attempt, expected) = if branch == "failed_commit" {
            (
                crate::wallet_api::release::control::Attempt::Uncertain,
                VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN,
            )
        } else {
            (
                crate::wallet_api::release::control::Attempt::Unchanged,
                if branch == "failed_ack" {
                    VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED
                } else {
                    VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED
                },
            )
        };
        crate::wallet_api::release::control::supply_and_step(attempt);
        let finished = worker
            .try_finish()
            .expect("controlled event finished")
            .expect("step result");
        assert_eq!(finished.reply, expected, "{branch}");
        let end = p_snapshot(ticket);
        assert_eq!(end.action, 0, "{branch}");
        assert_eq!(
            end.outcome, expected,
            "{branch}: outcome must match the worker answer"
        );
        assert_eq!(
            end.flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING,
            0,
            "{branch}: release flag must clear"
        );
        assert!(
            end.revision > during.revision,
            "{branch}: in-process worker result raises a fresh revision"
        );
        assert!(
            !crate::wallet_api::gate_entry_present_for_test(),
            "{branch}"
        );
    }
}
