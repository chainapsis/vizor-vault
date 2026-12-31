use super::*;
use crate::viewing_api::address_flow::{
    LIFECYCLE_EFFECTS_DONE, LIFECYCLE_FLOW_END, LIFECYCLE_HIDDEN, LIFECYCLE_SCAN_CANCEL,
    LIFECYCLE_WORK_DONE, LIFECYCLE_WORK_FAILED,
};
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_EFFECT_CANCEL_APPROVAL,
    LIFECYCLE_EFFECT_EXPIRE_APPROVAL, LIFECYCLE_ROUND_SETTLED, LIFECYCLE_USER_LOCK, LIFECYCLE_WAKE,
};
use crate::viewing_api::*;

const NOW: u64 = 1_000_000;
const DEADLINE: u64 = NOW + 300_000;
const FOREGROUND: u32 = 1;
const PIN: &[u8] = b"012345";

fn credential_ticket() -> u64 {
    let ticket = crate::vault_work_begin(crate::VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0, "credential work registration");
    ticket
}

fn end_ticket(ticket: u64) {
    // A terminal flow owns no native worker; dropping the registration is safe.
    let _ = crate::vault_work_end(ticket);
}

fn setup_parent() -> u64 {
    let ticket = crate::vault_work_begin(crate::VAULT_WORK_SETUP);
    assert_ne!(ticket, 0, "setup parent registration");
    ticket
}

fn signing_parent() -> u64 {
    let ticket = crate::vault_work_begin(crate::VAULT_WORK_SIGNING_ROUND);
    assert_ne!(ticket, 0, "signing parent registration");
    ticket
}

#[allow(clippy::too_many_arguments)]
fn begin_with_policy(
    ticket: u64,
    kind: u32,
    purpose: u32,
    parent: u64,
    method: u32,
    intent: &[u8],
    session: &[u8],
    now_ms: u64,
    expected_signing_policy: u32,
) -> VaultLifecycleResult {
    let intent_ptr = if intent.is_empty() {
        std::ptr::null()
    } else {
        intent.as_ptr()
    };
    let session_ptr = if session.is_empty() {
        std::ptr::null()
    } else {
        session.as_ptr()
    };
    let boot = [1u8; 24];
    unsafe {
        crate::vault_credential_begin(
            ticket,
            kind,
            purpose,
            parent,
            method,
            intent_ptr,
            intent.len(),
            session_ptr,
            session.len(),
            now_ms,
            FOREGROUND,
            expected_signing_policy,
            boot.as_ptr(),
            boot.len(),
        )
    }
}

#[allow(clippy::too_many_arguments)]
fn begin_with(
    ticket: u64,
    kind: u32,
    purpose: u32,
    parent: u64,
    method: u32,
    intent: &[u8],
    session: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let expected = if matches!(
        kind,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
            | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
            | VAULT_CREDENTIAL_KIND_NETWORK_SWITCH
    ) {
        VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL
    } else {
        0
    };
    begin_with_policy(
        ticket, kind, purpose, parent, method, intent, session, now_ms, expected,
    )
}

fn begin(
    kind: u32,
    purpose: u32,
    parent: u64,
    method: u32,
    intent: &[u8],
    session: &[u8],
) -> (u64, VaultLifecycleResult) {
    let ticket = credential_ticket();
    let result = begin_with(ticket, kind, purpose, parent, method, intent, session, NOW);
    assert_eq!(result.status, VaultNativeStatus::Ok, "begin status");
    (ticket, result)
}

fn snapshot(ticket: u64) -> VaultCredentialSnapshot {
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

fn work_done_with_revision(
    ticket: u64,
    work: u32,
    status: u32,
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
        crate::vault_credential_work_done(ticket, work, status, revision, ptr, bytes.len(), now_ms)
    }
}

fn work_done(
    ticket: u64,
    work: u32,
    status: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    work_done_with_revision(
        ticket,
        work,
        status,
        snapshot(ticket).revision,
        bytes,
        now_ms,
    )
}

fn biometric_done(ticket: u64, outcome: u32, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_credential_biometric_done(ticket, snapshot(ticket).revision, outcome, now_ms)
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

fn ack(ticket: u64) -> VaultLifecycleResult {
    let value = snapshot(ticket);
    crate::vault_credential_ack_action(ticket, value.revision, NOW)
}

fn work_bytes(ticket: u64) -> (u32, Vec<u8>) {
    let work = crate::vault_credential_work(ticket);
    assert_eq!(work.status, VaultNativeStatus::Ok);
    let work_kind = work.work;
    let data = work.bytes.data;
    let len = work.bytes.len;
    let mut bytes = Vec::new();
    if !data.is_null() {
        // SAFETY: the ABI returned an owned buffer of `len` bytes.
        bytes = unsafe { std::slice::from_raw_parts(data, len) }.to_vec();
        // SAFETY: free the exact returned allocation once.
        unsafe {
            crate::vault_mobile_free(crate::VaultMobileBuffer { data, len });
        }
    }
    (work_kind, bytes)
}

fn policy(enrolled: bool, signing_policy: u32) -> Vec<u8> {
    vec![u8::from(enrolled), signing_policy as u8]
}

fn account_read_intent() -> Vec<u8> {
    let mut intent = vec![0x5a; 33];
    intent[0] = 6;
    intent
}

fn signing_intent() -> Vec<u8> {
    let mut intent = vec![0x6b; 33];
    intent[0] = 3;
    intent
}

fn signing_intent_variant(fill: u8) -> Vec<u8> {
    let mut intent = vec![fill; 33];
    intent[0] = 3;
    intent
}

fn selected_session() -> Vec<u8> {
    let reply = call(15, [&[]; 8]);
    assert_eq!(reply.code, OK);
    reply.extra.to_vec()
}

fn begin_account_read_flow_at(session: &[u8], now_ms: u64) -> u64 {
    let ticket = credential_ticket();
    let result = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        session,
        now_ms,
    );
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    ticket
}

fn drive_account_read_to_policy_at(ticket: u64, root: &[u8], session: &[u8], now_ms: u64) {
    assert_eq!(session.len(), 8);
    assert_eq!(
        ack(ticket).dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    let issued = token(ticket);
    let submitted = submit(ticket, &issued, now_ms);
    assert_eq!(submitted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let rooted = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        root,
        now_ms,
    );
    assert_eq!(rooted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let probed = probe(ticket, PIN, &[], now_ms);
    assert_eq!(
        probed.reply, VAULT_CREDENTIAL_OUTCOME_NONE,
        "the next reserve must work at once"
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
}

fn assert_next_account_read_probe_works(session: &[u8], root: &[u8], now_ms: u64) {
    let next = begin_account_read_flow_at(session, now_ms);
    drive_account_read_to_policy_at(next, root, session, now_ms);
    let cancelled = crate::vault_credential_cancel(next, VAULT_CREDENTIAL_REASON_USER, now_ms);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(next);
}

fn assert_grant_released_with_command_10(expected: &[u8]) {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    let records = loop {
        let records = crate::wallet_api::steps::cancel_records_for_test();
        if !records.is_empty() || std::time::Instant::now() >= deadline {
            break records;
        }
        std::thread::sleep(std::time::Duration::from_millis(1));
    };
    assert_eq!(records.len(), 1, "one wallet command 10 per dropped grant");
    let (token, lock_free) = &records[0];
    assert_eq!(
        token.as_slice(),
        expected,
        "command 10 carries the exact dropped grant token"
    );
    assert!(
        *lock_free,
        "wallet command 10 runs after the Viewing lock is dropped"
    );
    while (crate::wallet_api::read_grant_token_for_test().is_some()
        || crate::wallet_api::addition_grant_token_for_test().is_some())
        && std::time::Instant::now() < deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
}

fn drive_setup_child_to_probe(ticket: u64, root: &[u8], now_ms: u64) {
    ack(ticket);
    let first = token(ticket);
    assert_eq!(
        submit(ticket, &first, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    ack(ticket);
    let second = token(ticket);
    assert_eq!(
        submit(ticket, &second, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            root,
            now_ms,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let probed = probe(ticket, PIN, PIN, now_ms);
    assert_eq!(
        probed.reply, VAULT_CREDENTIAL_OUTCOME_NONE,
        "the next setup reserve must work at once"
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
}

fn finish_setup_child_grant(ticket: u64, root: &[u8], now_ms: u64) {
    drive_setup_child_to_probe(ticket, root, now_ms);
    let (_, acknowledged) = finish_commit_ack(ticket, now_ms);
    assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
}

fn assert_next_setup_probe_works(parent: u64, root: &[u8], now_ms: u64) {
    let next = credential_ticket();
    let began = begin_with(
        next,
        VAULT_CREDENTIAL_KIND_SETUP,
        VAULT_CREDENTIAL_PURPOSE_SET,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        now_ms,
    );
    assert_eq!(began.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_setup_child_to_probe(next, root, now_ms);
    let cancelled = crate::vault_credential_cancel(next, VAULT_CREDENTIAL_REASON_USER, now_ms);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(next);
}

/// Drives policy read, root read and the first prompt acknowledgement up to a
/// live prompt token. Returns the root and current snapshot.
fn drive_to_prompt(ticket: u64, _root: &[u8], _policy_bytes: &[u8]) -> VaultCredentialSnapshot {
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_PROMPT, "prompt action");
    let acked = ack(ticket);
    assert_eq!(
        acked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    snapshot(ticket)
}

/// Drives a live prompt through count write and settlement checkpoint to the
/// next action (biometric or commit). The caller supplies the credential that
/// has already been submitted but not yet probed at the returned action.
fn drive_to_counter_write(
    ticket: u64,
    root: &[u8],
    now_ms: u64,
) -> (Vec<u8>, VaultLifecycleResult) {
    let issued = token(ticket);
    let submitted = submit(ticket, &issued, now_ms);
    assert_eq!(submitted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    let rooted = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        root,
        now_ms,
    );
    assert_eq!(rooted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_PROBE);
    (issued, submitted)
}

fn complete_counter_write(ticket: u64, _now_ms: u64) -> VaultCredentialSnapshot {
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_PROBE);
    snap
}

fn complete_checkpoint(ticket: u64, _now_ms: u64) -> VaultCredentialSnapshot {
    snapshot(ticket)
}

fn complete_delete_proof(ticket: u64, root: &[u8], now_ms: u64) {
    drive_to_prompt(ticket, root, &[]);
    drive_to_counter_write(ticket, root, now_ms);
    assert_eq!(
        probe(ticket, PIN, &[], now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, now_ms).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(false, 1), now_ms).action,
        VAULT_CREDENTIAL_ACTION_STEP
    );
}

fn complete_delete_cleanup(ticket: u64, now_ms: u64) {
    assert_eq!(
        snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT
    );
    let (work, identity) = work_bytes(ticket);
    assert_eq!(work, VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE);
    assert_eq!(identity.len(), 17);
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            &identity,
            now_ms,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
}

fn delete_flow_at_remove_enrollment() -> u64 {
    delete_on_network(NetworkId::Mainnet)
}

fn delete_on_network(network: NetworkId) -> u64 {
    let (root, _current) = open_account_wallet(network);
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_DELETE,
        VAULT_CREDENTIAL_PURPOSE_DELETE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    complete_delete_proof(ticket, &root, NOW);
    let committed = crate::vault_credential_step(ticket, NOW);
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT
    );
    ticket
}

fn complete_policy(ticket: u64, policy_bytes: &[u8], now_ms: u64) -> VaultCredentialSnapshot {
    let (work, identity) = work_bytes(ticket);
    assert_eq!(work, VAULT_CREDENTIAL_WORK_POLICY_READ);
    assert_eq!(
        identity.len(),
        17,
        "probe identity is delivered to policy read"
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    let result = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_POLICY_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        policy_bytes,
        now_ms,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    snapshot(ticket)
}

fn finish_commit_ack(ticket: u64, now_ms: u64) -> (VaultLifecycleResult, VaultLifecycleResult) {
    let committed = crate::vault_credential_step(ticket, now_ms);
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let acknowledged = crate::vault_credential_step(ticket, now_ms);
    (committed, acknowledged)
}

fn begin_biometric_account(session: &[u8]) -> (u64, VaultLifecycleResult) {
    let ticket = credential_ticket();
    let result = begin_with_policy(
        ticket,
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        session,
        NOW,
        VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS,
    );
    assert_eq!(result.status, VaultNativeStatus::Ok);
    (ticket, result)
}

fn selected_account_read_flow() -> (Vec<u8>, Vec<u8>, u64) {
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, result) = begin_biometric_account(&session);
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    (root, session, ticket)
}

fn assert_wrong_pin_then_matching_retry(ticket: u64, root: &[u8]) {
    const WRONG_PIN: &[u8] = b"999999";
    for attempt in 0..5 {
        let issued = token(ticket);
        let submitted = submit(ticket, &issued, NOW);
        assert_eq!(submitted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
        let rooted = work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            root,
            NOW,
        );
        assert_eq!(rooted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
        let probed = probe(ticket, WRONG_PIN, &[], NOW);
        assert_eq!(
            probed.reply, VAULT_CREDENTIAL_OUTCOME_NONE,
            "wrong PIN attempt {attempt} must not end the flow"
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_eq!(
            snap.action, VAULT_CREDENTIAL_ACTION_STEP,
            "wrong PIN goes straight to commit without policy or biometrics"
        );
        let committed = crate::vault_credential_step(ticket, NOW);
        assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        let acknowledged = crate::vault_credential_step(ticket, NOW);
        assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_PROMPT);
        assert_eq!(prompt(ticket).feedback, VAULT_CREDENTIAL_FEEDBACK_MISMATCH);
        if attempt < 4 {
            assert_eq!(prompt(ticket).delay_ms, 0);
        } else {
            assert!(prompt(ticket).delay_ms > 0);
        }
    }
    let waited = prompt(ticket).delay_ms;
    assert_eq!(waited, 60_000);
    let early_token = token(ticket);
    let early = submit(ticket, &early_token, NOW + 1_000);
    assert_eq!(early.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(prompt(ticket).delay_ms, waited - 1_000);
    let retry_token = token(ticket);
    let retry_at = NOW + waited;
    let retried = submit(ticket, &retry_token, retry_at);
    assert_eq!(retried.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    let rooted = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        root,
        retry_at,
    );
    assert_eq!(rooted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let matching = probe(ticket, PIN, &[], retry_at);
    assert_eq!(matching.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        snap.action, VAULT_CREDENTIAL_ACTION_POLICY_READ,
        "the matching retry continues to policy read"
    );
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, retry_at);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
}

#[test]
fn wrong_pin_keeps_every_kind_alive_reports_wait_and_allows_matching_retry() {
    // Unlock.
    {
        let _guard = crate::lock_process_owner_for_test();
        crate::round_api::freeze_elapsed_time_for_test();
        let (root, _current) = open_account_wallet(NetworkId::Mainnet);
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let (ticket, result) = begin(
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            &[],
            &[],
        );
        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_wrong_pin_then_matching_retry(ticket, &root);
        end_ticket(ticket);
    }
    // Delete.
    {
        let _guard = crate::lock_process_owner_for_test();
        crate::round_api::freeze_elapsed_time_for_test();
        let (root, _current) = open_account_wallet(NetworkId::Mainnet);
        let (ticket, result) = begin(
            VAULT_CREDENTIAL_KIND_DELETE,
            VAULT_CREDENTIAL_PURPOSE_DELETE,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            &[],
            &[],
        );
        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_wrong_pin_then_matching_retry(ticket, &root);
        end_ticket(ticket);
    }
    // Signing approval.
    {
        let _guard = crate::lock_process_owner_for_test();
        crate::round_api::freeze_elapsed_time_for_test();
        let (root, _current) = open_account_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let parent = signing_parent();
        let (ticket, result) = begin(
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            parent,
            VAULT_CREDENTIAL_METHOD_PIN,
            &signing_intent(),
            &session,
        );
        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_wrong_pin_then_matching_retry(ticket, &root);
        end_ticket(ticket);
        end_ticket(parent);
    }
    // Account reveal.
    {
        let _guard = crate::lock_process_owner_for_test();
        crate::round_api::freeze_elapsed_time_for_test();
        let (root, _current) = open_account_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let mut intent = account_read_intent();
        intent[0] = 6;
        let (ticket, result) = begin(
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            &intent,
            &session,
        );
        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_wrong_pin_then_matching_retry(ticket, &root);
        end_ticket(ticket);
    }
    // Network switch.
    {
        let _guard = crate::lock_process_owner_for_test();
        crate::round_api::freeze_elapsed_time_for_test();
        let (root, _current) = open_account_wallet(NetworkId::Mainnet);
        let generation = [1u8; 32];
        // SAFETY: The fixture generation remains readable for this call.
        let challenge = unsafe {
            crate::vault_network_authorization_begin(generation.as_ptr(), generation.len())
        };
        assert_eq!(challenge.status, VaultNativeStatus::Ok);
        let session = selected_session();
        let (ticket, result) = begin(
            VAULT_CREDENTIAL_KIND_NETWORK_SWITCH,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            &challenge.token.bytes,
            &session,
        );
        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_wrong_pin_then_matching_retry(ticket, &root);
        end_ticket(ticket);
    }
}

#[test]
fn undelivered_result_without_a_credential_flow_never_sets_credential_effect() {
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let facts = FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    crate::viewing_api::lifecycle::lifecycle_delivery_failed();
    let active = crate::vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, facts, 0);
    assert_eq!(active.status, VaultNativeStatus::Ok);
    assert_eq!(
        active.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0,
        "the dirty bit must not appear without a credential flow"
    );
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW, facts, 0);
    assert_eq!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0,
        "the dirty bit stays absent after a delivery failure without a flow"
    );
}

#[test]
fn no_flow_started_keeps_todays_native_results_for_swift_and_kotlin() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(crate::vault_work_pending(), 0);
    assert_eq!(
        crate::vault_credential_snapshot(0),
        VaultCredentialSnapshot::default()
    );
    assert_eq!(
        crate::vault_credential_snapshot(999),
        VaultCredentialSnapshot::default()
    );
    assert_eq!(
        crate::vault_credential_prompt(0),
        VaultCredentialPrompt::default()
    );
    assert_eq!(
        crate::vault_setup_snapshot(0),
        VaultSetupSnapshot::default()
    );
    assert_eq!(
        crate::vault_setup_snapshot(999),
        VaultSetupSnapshot::default()
    );
    // Existing wallet commands and lifecycle calls work unchanged with no new
    // setup or credential flow present.
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    assert!(!root.is_empty());
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(empty.code, OK);
    assert!(!empty.doc.is_empty());
    assert_eq!(call(7, [&[]; 8]).extra.as_slice(), &[0]);
    let facts = FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    let active = crate::vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, facts, 0);
    assert_eq!(active.status, VaultNativeStatus::Ok);
    assert_eq!(
        active.dirty_owners
            & (crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL
                | crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP),
        0
    );
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW, facts, 0);
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    assert_eq!(
        wake.dirty_owners
            & (crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL
                | crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP),
        0
    );
    assert_eq!(call(6, [&[]; 8]).code, OK);
    assert_eq!(crate::vault_work_pending(), 0);
}

#[test]
fn credential_numbers_are_additive_and_keep_old_events_bits() {
    assert_eq!(
        crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        1 << 0
    );
    assert_eq!(
        crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL & (1 << 31),
        0
    );
    assert_eq!(LIFECYCLE_EFFECT_EXPIRE_APPROVAL, 8192);
    assert_eq!(LIFECYCLE_EFFECT_CANCEL_APPROVAL, 16384);
    assert_eq!(LIFECYCLE_ROUND_SETTLED, 15);
    assert_eq!(LIFECYCLE_SCAN_CANCEL, 35);
    assert_eq!(LIFECYCLE_FLOW_END, 36);
    assert_eq!(LIFECYCLE_WORK_FAILED, 37);
    assert_eq!(LIFECYCLE_WORK_DONE, 38);
    assert_eq!(LIFECYCLE_HIDDEN, 39);
    assert_eq!(LIFECYCLE_EFFECTS_DONE, 40);
    // Geometry stays fixed for native decoders.
    assert_eq!(std::mem::size_of::<VaultCredentialSnapshot>(), 32);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, ticket), 0);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, action), 8);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, revision), 12);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, outcome), 16);
    assert_eq!(std::mem::offset_of!(VaultCredentialSnapshot, flags), 20);
    assert_eq!(
        std::mem::offset_of!(VaultCredentialSnapshot, retry_delay_ms),
        24
    );
    assert_eq!(std::mem::size_of::<VaultCredentialPrompt>(), 24);
    assert_eq!(std::mem::size_of::<VaultCredentialWork>(), 32);
}

#[test]
fn policy_read_unreadable_uncertain_lost_or_invalid_fails_closed_as_storage() {
    for (case, status, bytes) in [
        ("failed", VAULT_CREDENTIAL_WORK_RESULT_FAILED, vec![1, 1]),
        (
            "unreadable",
            VAULT_CREDENTIAL_WORK_RESULT_UNREADABLE,
            vec![1, 1],
        ),
        (
            "uncertain",
            VAULT_CREDENTIAL_WORK_RESULT_UNCERTAIN,
            vec![1, 1],
        ),
        ("lost", VAULT_CREDENTIAL_WORK_RESULT_LOST, vec![1, 1]),
        ("short", VAULT_CREDENTIAL_WORK_RESULT_OK, vec![1]),
        (
            "bad-enrollment",
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            vec![2, 1],
        ),
        ("bad-policy", VAULT_CREDENTIAL_WORK_RESULT_OK, vec![1, 9]),
        (
            "unexpected-enrollment",
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            vec![0, 2],
        ),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let intent = account_read_intent();
        let (ticket, result) = begin(
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            &intent,
            &session,
        );
        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE, "{case}");
        drive_to_prompt(ticket, &root, &[]);
        drive_to_counter_write(ticket, &root, NOW);
        complete_counter_write(ticket, NOW);
        assert_eq!(
            probe(ticket, PIN, &[], NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            complete_checkpoint(ticket, NOW).action,
            VAULT_CREDENTIAL_ACTION_POLICY_READ
        );
        let response = work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            status,
            &bytes,
            NOW,
        );
        assert_eq!(
            response.reply, VAULT_CREDENTIAL_OUTCOME_STORAGE,
            "{case} reply"
        );
        assert_ne!(
            response.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
            0,
            "{case} effect"
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_STORAGE, "{case}");
        assert_eq!(snap.action, 0, "{case} must not prompt or retire");
        assert_eq!(
            prompt(ticket).purpose,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            "{case} default prompt"
        );
        end_ticket(ticket);
    }
}

fn finish_account_read_credential(ticket: u64, root: &[u8], now_ms: u64) {
    drive_to_prompt(ticket, root, &[]);
    drive_to_counter_write(ticket, root, now_ms);
    complete_counter_write(ticket, now_ms);
    assert_eq!(
        probe(ticket, PIN, &[], now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, now_ms).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(true, 2), now_ms).action,
        VAULT_CREDENTIAL_ACTION_BIOMETRIC
    );
    assert_eq!(
        biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_SUCCESS, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let (_, acknowledged) = finish_commit_ack(ticket, now_ms);
    assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
}

#[test]
fn background_at_prompt_clears_token_and_cancels() {
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, _) = begin(
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
    );
    let issued = token(ticket);
    let revoked = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW, 0, 0);
    assert_ne!(
        revoked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
    let cancelled_submit = submit(ticket, &issued, NOW);
    assert_eq!(
        cancelled_submit.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED,
        "a revoked flow checks cancel_reason before consuming a token"
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_BACKGROUND, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    end_ticket(ticket);
}

#[test]
fn automatic_lock_revokes_prompt_and_token() {
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, _) = begin(
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
    );
    let _ = token(ticket);
    let locked = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_LOCK_NOW,
        NOW,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_LOCK, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    end_ticket(ticket);
}

#[test]
fn background_during_root_read_rejects_late_root_result() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, _) = begin(
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
    );
    drive_to_prompt(ticket, &root, &[]);
    let issued = token(ticket);
    assert_eq!(
        submit(ticket, &issued, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let root_action = snapshot(ticket);
    assert_eq!(root_action.action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW, 0, 0);
    let late = work_done_with_revision(
        ticket,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        root_action.revision,
        &root,
        NOW,
    );
    assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
    assert_eq!(
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_BACKGROUND, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    end_ticket(ticket);
}

#[test]
fn completed_grant_is_not_takeable_after_background() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, _) = begin_biometric_account(&session);
    finish_account_read_credential(ticket, &root, NOW);
    crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW, 0, 0);
    let mut grant = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, grant.as_mut_ptr(), NOW) },
        VaultNativeStatus::InvalidHandle
    );
    end_ticket(ticket);
}

#[test]
fn completed_grant_is_not_takeable_after_deadline() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, _) = begin_biometric_account(&session);
    finish_account_read_credential(ticket, &root, NOW);
    let mut grant = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, grant.as_mut_ptr(), DEADLINE) },
        VaultNativeStatus::InvalidHandle
    );
    end_ticket(ticket);
}

#[test]
fn dropped_grant_revoke_releases_exact_token_after_lock_and_next_reserve_works() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    let (root, session, ticket) = selected_account_read_flow();
    finish_account_read_credential(ticket, &root, NOW);
    let expected = crate::wallet_api::read_grant_token_for_test()
        .expect("completed account flow left its read grant in the wallet");
    crate::wallet_api::steps::reset_cancel_records();
    let facts = FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    let revoked = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW, facts, 0);
    assert_eq!(revoked.status, VaultNativeStatus::Ok);
    assert_grant_released_with_command_10(&expected);
    assert!(crate::wallet_api::read_grant_token_for_test().is_none());
    end_ticket(ticket);
    let resumed = crate::vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, facts, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    assert_next_account_read_probe_works(&session, &root, NOW);
}

#[test]
fn dropped_grant_deadline_releases_exact_token_after_lock_and_next_reserve_works() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, session, ticket) = selected_account_read_flow();
    finish_account_read_credential(ticket, &root, NOW);
    let expected = crate::wallet_api::read_grant_token_for_test()
        .expect("completed account flow left its read grant in the wallet");
    crate::wallet_api::steps::reset_cancel_records();
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, 0, 0);
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    assert_grant_released_with_command_10(&expected);
    assert!(crate::wallet_api::read_grant_token_for_test().is_none());
    end_ticket(ticket);
    assert_next_account_read_probe_works(&session, &root, DEADLINE);
}

#[test]
fn cancelled_ack_releases_exact_grant_token_after_lock_and_next_reserve_works() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_policy(ticket, &policy(true, 2), NOW).action,
        VAULT_CREDENTIAL_ACTION_BIOMETRIC
    );
    assert_eq!(
        biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_SUCCESS, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    crate::viewing_api::operation::test_hooks::arm_after_ack();
    let worker = std::thread::spawn(move || crate::vault_credential_step(ticket, NOW));
    crate::viewing_api::operation::test_hooks::wait_ack_reached();
    let expected = crate::wallet_api::read_grant_token_for_test()
        .expect("ACK published its read grant before cancellation");
    crate::wallet_api::steps::reset_cancel_records();
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    crate::viewing_api::operation::test_hooks::release_after_ack();
    let late = worker.join().unwrap();
    assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    assert_grant_released_with_command_10(&expected);
    assert!(crate::wallet_api::read_grant_token_for_test().is_none());
    end_ticket(ticket);
    assert_next_account_read_probe_works(&session, &root, NOW);
}

#[test]
fn refused_take_grant_releases_exact_token_after_lock_and_next_reserve_works() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, session, ticket) = selected_account_read_flow();
    finish_account_read_credential(ticket, &root, NOW);
    let expected = crate::wallet_api::read_grant_token_for_test()
        .expect("completed account flow left its read grant in the wallet");
    crate::wallet_api::steps::reset_cancel_records();
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, out.as_mut_ptr(), DEADLINE) },
        VaultNativeStatus::InvalidHandle
    );
    assert!(out.iter().all(|byte| *byte == 0));
    assert_grant_released_with_command_10(&expected);
    assert!(crate::wallet_api::read_grant_token_for_test().is_none());
    end_ticket(ticket);
    assert_next_account_read_probe_works(&session, &root, NOW);
}

#[test]
fn replaced_flow_releases_dropped_grant_after_lock_and_next_reserve_works() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, session, ticket) = selected_account_read_flow();
    finish_account_read_credential(ticket, &root, NOW);
    let expected = crate::wallet_api::read_grant_token_for_test()
        .expect("completed account flow left its read grant in the wallet");
    crate::wallet_api::steps::reset_cancel_records();
    let next = begin_account_read_flow_at(&session, NOW);
    assert_grant_released_with_command_10(&expected);
    assert!(crate::wallet_api::read_grant_token_for_test().is_none());
    drive_account_read_to_policy_at(next, &root, &session, NOW);
    let cancelled = crate::vault_credential_cancel(next, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(next);
    end_ticket(ticket);
}

#[test]
fn setup_authorization_without_deadline_releases_on_revoke_and_next_reserve_works() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra.to_vec();
    let _doc = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let parent = setup_parent();
    let ticket = credential_ticket();
    let began = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_SETUP,
        VAULT_CREDENTIAL_PURPOSE_SET,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        NOW,
    );
    assert_eq!(began.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    finish_setup_child_grant(ticket, &root, NOW);
    let expected = crate::wallet_api::addition_grant_token_for_test()
        .expect("interactive setup authorization stays in the wallet grant");
    crate::viewing_api::set_auto_lock_delay_seconds(30);
    crate::wallet_api::steps::reset_cancel_records();
    let facts = FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    let revoked = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW, facts, 0);
    assert_eq!(revoked.status, VaultNativeStatus::Ok);
    assert_grant_released_with_command_10(&expected);
    assert!(crate::wallet_api::addition_grant_token_for_test().is_none());
    end_ticket(ticket);
    let resumed = crate::vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, facts, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    end_ticket(parent);
    let next_parent = setup_parent();
    assert_next_setup_probe_works(next_parent, &root, NOW);
    end_ticket(next_parent);
}

#[test]
fn replaced_while_comparing_drops_the_viewing_lock_before_cancel() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    crate::viewing_api::operation::test_hooks::arm_after_probe();
    let worker = std::thread::spawn(move || unsafe {
        crate::vault_credential_probe(ticket, PIN.as_ptr(), PIN.len(), std::ptr::null(), 0, NOW)
    });
    crate::viewing_api::operation::test_hooks::wait_probe_reached();
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    let session = selected_session();
    let (replacement, result) = begin(
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    crate::viewing_api::operation::test_hooks::release_after_probe();
    let late = worker.join().unwrap();
    assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    let _ = crate::vault_credential_cancel(replacement, VAULT_CREDENTIAL_REASON_USER, NOW);
    end_ticket(replacement);
    end_ticket(ticket);
}

#[test]
fn cancel_during_commit_keeps_the_durable_byte_and_acks_the_delete() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_DELETE,
        VAULT_CREDENTIAL_PURPOSE_DELETE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    complete_delete_proof(ticket, &root, NOW);
    crate::viewing_api::operation::test_hooks::arm_after_commit();
    let worker = std::thread::spawn(move || crate::vault_credential_step(ticket, NOW));
    crate::viewing_api::operation::test_hooks::wait_commit_reached();
    let cancel = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(cancel.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    crate::viewing_api::operation::test_hooks::release_after_commit();
    let committed = worker.join().unwrap();
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT
    );
    complete_delete_cleanup(ticket, NOW);
    let acknowledged = crate::vault_credential_step(ticket, NOW);
    assert_eq!(
        acknowledged.reply,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
    );
    assert_eq!(
        snapshot(ticket).outcome,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
    );
    end_ticket(ticket);
}

fn reach_account_read_commit(ticket: u64, root: &[u8]) {
    drive_to_prompt(ticket, root, &[]);
    drive_to_counter_write(ticket, root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(true, 2), NOW).action,
        VAULT_CREDENTIAL_ACTION_BIOMETRIC
    );
    assert_eq!(
        biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_SUCCESS, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
}

#[test]
fn last_wallet_removal_resets_testnet_only_after_exact_cleanup() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = delete_on_network(NetworkId::Testnet);
    let before = crate::vault_network_state();
    assert_eq!(before.network, NetworkId::Testnet as u32);
    complete_delete_cleanup(ticket, NOW);
    assert_eq!(crate::vault_network_state().epoch, before.epoch);
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
    );
    end_ticket(ticket);
    let after = crate::vault_network_state();
    assert_eq!(after.network, NetworkId::Mainnet as u32);
    assert_eq!(after.epoch, before.epoch + 1);
    let setup = selection::begin_setup().unwrap();
    assert!(selection::setup_is_current(&setup));
    assert_eq!(crate::selected_network(), NetworkId::Mainnet);
}

#[test]
fn uncertain_storage_at_removal_ack_does_not_reset_network() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = delete_on_network(NetworkId::Testnet);
    let before = crate::vault_network_state();
    complete_delete_cleanup(ticket, NOW);
    crate::storage::with_wallet(|files| {
        files.latch_uncertainty();
        Ok(())
    })
    .unwrap();
    // The durable write still happened. Its outcome alone cannot authorize a reset.
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
    );
    end_ticket(ticket);
    let after = crate::vault_network_state();
    assert_eq!(after.network, NetworkId::Testnet as u32);
    assert_eq!(after.epoch, before.epoch);
}

#[test]
fn failed_enrollment_removal_after_committed_delete_ends_cleanup_uncertain() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Testnet);
    let epoch = crate::vault_network_state().epoch;
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_DELETE,
        VAULT_CREDENTIAL_PURPOSE_DELETE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    complete_delete_proof(ticket, &root, NOW);
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT
    );
    let (work, identity) = work_bytes(ticket);
    assert_eq!(work, VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE);
    assert_eq!(identity.len(), 17);
    let failed_remove = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE,
        VAULT_CREDENTIAL_WORK_RESULT_FAILED,
        &identity,
        NOW + 1,
    );
    assert_eq!(
        failed_remove.reply,
        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.action, 0);
    assert!(
        crate::viewing_api::wallet_locked_for_test(),
        "a failed enrollment removal after a committed delete locks the wallet"
    );
    assert_eq!(crate::selected_network(), NetworkId::Testnet);
    assert_eq!(crate::vault_network_state().epoch, epoch);
    end_ticket(ticket);
}

#[test]
fn delete_flow_refused_before_step_ends_cancelled_without_retrying_commit() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_DELETE,
        VAULT_CREDENTIAL_PURPOSE_DELETE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    complete_delete_proof(ticket, &root, NOW);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let document_before = crate::storage::with_wallet(|files| files.document())
        .unwrap()
        .map(|value| value.to_vec());
    // Native refuses to start the delete step (for example a refused log-area
    // install) and cancels instead of sending a commit that would retry on
    // STORAGE/Unchanged until the 300 s deadline.
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snap.action, 0);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    let late_step = crate::vault_credential_step(ticket, NOW);
    assert_eq!(late_step.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snapshot(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snapshot(ticket).action, 0);
    let document_after = crate::storage::with_wallet(|files| files.document())
        .unwrap()
        .map(|value| value.to_vec());
    assert_eq!(document_after, document_before);
    end_ticket(ticket);
}

#[test]
fn lock_before_enrollment_removal_still_hands_out_remove_work_and_reports_completed_changed() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = delete_flow_at_remove_enrollment();
    let locked = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_LOCK_NOW,
        NOW,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    let retired = crate::wallet_api::transition_gate()
        .unwrap()
        .invalidate_for_lock();
    drop(retired);
    assert_eq!(
        snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT
    );
    let (work, identity) = work_bytes(ticket);
    assert_eq!(work, VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE);
    assert_eq!(identity.len(), 17);
    let worked = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        &identity,
        NOW,
    );
    assert_eq!(worked.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let acked = crate::vault_credential_step(ticket, NOW);
    assert_eq!(acked.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
    assert_eq!(snap.action, 0);
    end_ticket(ticket);
}

#[test]
fn testnet_lock_before_removal_ack_blocks_setup_until_restart() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = delete_on_network(NetworkId::Testnet);
    complete_delete_cleanup(ticket, NOW);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let locked = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_LOCK_NOW,
        NOW,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    let retired = crate::wallet_api::transition_gate()
        .unwrap()
        .invalidate_for_lock();
    drop(retired);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let acked = crate::vault_credential_step(ticket, NOW);
    assert_eq!(acked.reply, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.action, 0);
    end_ticket(ticket);
    assert!(selection::begin_setup().is_err());
}

#[test]
fn lock_before_ack_after_changed_settlement_reports_completed_changed() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = delete_flow_at_remove_enrollment();
    complete_delete_cleanup(ticket, NOW);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let locked = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_LOCK_NOW,
        NOW,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    let retired = crate::wallet_api::transition_gate()
        .unwrap()
        .invalidate_for_lock();
    drop(retired);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let acked = crate::vault_credential_step(ticket, NOW);
    assert_eq!(acked.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
    assert_eq!(snap.action, 0);
    end_ticket(ticket);
}

#[test]
fn ack_storage_and_timeout_after_changed_settlement_report_completed_changed() {
    // Default/storage ACK failure still reports a durable change as done.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = delete_flow_at_remove_enrollment();
        complete_delete_cleanup(ticket, NOW);
        crate::wallet_api::steps::set_next_reply(
            crate::wallet_api::steps::TestStep::Acknowledge,
            crate::wallet_api::steps::STEP_STORAGE,
            0,
            &[],
        );
        let acked = crate::vault_credential_step(ticket, NOW);
        assert_eq!(acked.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
        assert_eq!(snap.action, 0);
        end_ticket(ticket);
    }
    // An ACK timeout also keeps the changed result.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = delete_flow_at_remove_enrollment();
        complete_delete_cleanup(ticket, NOW);
        let cleared = ack(ticket);
        assert_eq!(
            cleared.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
            0
        );
        let timed_out = crate::vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, 0, 0);
        assert_ne!(
            timed_out.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
            0
        );
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
        crate::wallet_api::steps::set_next_reply(
            crate::wallet_api::steps::TestStep::Acknowledge,
            crate::wallet_api::steps::STEP_PENDING,
            0,
            &[],
        );
        let finished = crate::vault_credential_step(ticket, DEADLINE);
        assert_eq!(finished.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
        assert_eq!(snap.action, 0);
        end_ticket(ticket);
    }
}

#[test]
fn lock_before_commit_is_sent_sets_cancel_action_and_cancels() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, _) = begin_biometric_account(&session);
    reach_account_read_commit(ticket, &root);
    let before = snapshot(ticket);
    assert_eq!(before.action, VAULT_CREDENTIAL_ACTION_STEP);
    let locked = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_LOCK_NOW,
        NOW,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
        0,
    );
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    let after = snapshot(ticket);
    assert_eq!(after.action, VAULT_CREDENTIAL_ACTION_CANCEL);
    assert_ne!(after.revision, before.revision);
    assert_eq!(after.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_LOCK, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snapshot(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snapshot(ticket).action, 0);
    end_ticket(ticket);
}

#[test]
fn expiry_at_commit_through_wake_sets_cancel_action_and_allows_next_begin() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, _) = begin_biometric_account(&session);
    reach_account_read_commit(ticket, &root);
    let before = snapshot(ticket);
    assert_eq!(before.action, VAULT_CREDENTIAL_ACTION_STEP);
    let expired = crate::vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, FOREGROUND, 0);
    assert_ne!(
        expired.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    let after = snapshot(ticket);
    assert_eq!(after.action, VAULT_CREDENTIAL_ACTION_CANCEL);
    assert_ne!(after.revision, before.revision);
    assert_eq!(after.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    let cancelled =
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_EXPIRED, DEADLINE);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
    assert_eq!(snap.action, 0);
    let next = credential_ticket();
    let began = begin_with(
        next,
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
        NOW,
    );
    assert_eq!(began.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(next).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    let _ = crate::vault_credential_cancel(next, VAULT_CREDENTIAL_REASON_USER, NOW);
    end_ticket(next);
    end_ticket(ticket);
}

#[test]
fn repeated_commit_and_pending_ack_reissue_with_a_new_revision_and_short_wake() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, _) = begin_biometric_account(&session);
    reach_account_read_commit(ticket, &root);
    let before_commit = snapshot(ticket);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        crate::wallet_api::steps::STEP_STORAGE,
        0,
        &[0],
    );
    let retried = crate::vault_credential_step(ticket, NOW);
    assert_eq!(retried.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_ne!(
        retried.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert!(retried.wake_ms > 0 && retried.wake_ms <= 10);
    let after_commit = snapshot(ticket);
    assert_eq!(after_commit.action, VAULT_CREDENTIAL_ACTION_STEP);
    assert!(after_commit.revision > before_commit.revision);
    let committed = crate::vault_credential_step(ticket, NOW);
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);

    let before_ack = snapshot(ticket);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Acknowledge,
        crate::wallet_api::steps::STEP_PENDING,
        0,
        &[],
    );
    let pending = crate::vault_credential_step(ticket, NOW);
    assert_eq!(pending.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_ne!(
        pending.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert!(pending.wake_ms > 0 && pending.wake_ms <= 10);
    let after_ack = snapshot(ticket);
    assert_eq!(after_ack.action, VAULT_CREDENTIAL_ACTION_STEP);
    assert!(after_ack.revision > before_ack.revision);
    let acknowledged = crate::vault_credential_step(ticket, NOW);
    assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    end_ticket(ticket);
}

#[test]
fn ack_phase_expires_with_cleanup_uncertain_and_wallet_lock() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, _) = begin_biometric_account(&session);
    reach_account_read_commit(ticket, &root);
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let acked_action = ack(ticket);
    assert_eq!(
        acked_action.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    let timed_out = crate::vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, 0, 0);
    assert_ne!(
        timed_out.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Acknowledge,
        crate::wallet_api::steps::STEP_PENDING,
        0,
        &[],
    );
    let finished = crate::vault_credential_step(ticket, DEADLINE);
    assert_eq!(finished.reply, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(
        snapshot(ticket).outcome,
        VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_eq!(snapshot(ticket).action, 0);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    end_ticket(ticket);
}

#[test]
fn ack_deadline_wake_announces_late_ack_without_delay_or_backoff() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_policy(ticket, &policy(true, 2), NOW).action,
        VAULT_CREDENTIAL_ACTION_BIOMETRIC
    );
    assert_eq!(
        biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_SUCCESS, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let before = snapshot(ticket);
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, 0, 0);
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert_eq!(
        wake.wake_ms, 0,
        "the late ACK is due at once and schedules no retry timer"
    );
    let announced = snapshot(ticket);
    assert_eq!(announced.action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(announced.retry_delay_ms, 0);
    assert_ne!(announced.revision, before.revision);
    // A later WAKE neither moves the retry nor announces a new revision.
    let later = crate::vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE + 1_000, 0, 0);
    assert_eq!(later.wake_ms, 0);
    assert_eq!(snapshot(ticket), announced);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Acknowledge,
        crate::wallet_api::steps::STEP_STALE,
        0,
        &[],
    );
    let finished = crate::vault_credential_step(ticket, DEADLINE + 1_000);
    assert_eq!(finished.reply, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snapshot(ticket).action, 0);
    end_ticket(ticket);
}

#[test]
fn setup_parent_can_start_another_child_after_cancellation_but_signing_cannot() {
    let _guard = crate::lock_process_owner_for_test();
    let parent = setup_parent();
    let (first, result) = begin(
        VAULT_CREDENTIAL_KIND_SETUP,
        VAULT_CREDENTIAL_PURPOSE_SET,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let cancelled =
        crate::vault_credential_prompt_done(first, VAULT_CREDENTIAL_PROMPT_DONE_CANCEL, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(first);
    let (second, result) = begin(
        VAULT_CREDENTIAL_KIND_SETUP,
        VAULT_CREDENTIAL_PURPOSE_SET,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let _ = crate::vault_credential_cancel(second, VAULT_CREDENTIAL_REASON_USER, NOW);
    end_ticket(second);
    end_ticket(parent);

    // A cancelled signing approval does not spend the round parent; a fresh
    // approval with a fresh intent may start on the same live round.
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let parent = signing_parent();
    let (first, result) = begin(
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(first, &root, &[]);
    let cancelled =
        crate::vault_credential_prompt_done(first, VAULT_CREDENTIAL_PROMPT_DONE_CANCEL, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(first);
    let next = credential_ticket();
    let fresh = begin_with(
        next,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent_variant(0x6c),
        &session,
        NOW,
    );
    assert_eq!(fresh.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let _ = crate::vault_credential_cancel(next, VAULT_CREDENTIAL_REASON_USER, NOW);
    end_ticket(next);
    end_ticket(parent);
}

#[test]
fn setup_and_signing_children_require_a_live_parent_of_the_right_kind() {
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let setup = setup_parent();
    // Wrong parent kind for a signing approval child.
    let ticket = credential_ticket();
    let wrong = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        setup,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
        NOW,
    );
    assert_eq!(wrong.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    end_ticket(ticket);
    // Dead parent.
    let signing = signing_parent();
    end_ticket(signing);
    let ticket = credential_ticket();
    let dead = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        signing,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
        NOW,
    );
    assert_eq!(dead.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    end_ticket(ticket);
    // Child kinds cannot omit their parent.
    let ticket = credential_ticket();
    let orphan = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_SETUP,
        VAULT_CREDENTIAL_PURPOSE_SET,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        NOW,
    );
    assert_eq!(orphan.status, VaultNativeStatus::InvalidInput);
    assert_eq!(orphan.reply, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST);
    end_ticket(ticket);
    // A non-child kind cannot borrow a parent.
    let ticket = credential_ticket();
    let borrowed = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_DELETE,
        VAULT_CREDENTIAL_PURPOSE_DELETE,
        setup,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        NOW,
    );
    assert_eq!(borrowed.status, VaultNativeStatus::InvalidInput);
    assert_eq!(borrowed.reply, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST);
    end_ticket(ticket);
    end_ticket(setup);
}

#[test]
fn account_reveal_verification_uses_kind_8_and_issues_no_grant() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let export_intent = [0x61u8; 32];
    // SAFETY: The fixed test intent stays readable during this synchronous call.
    let begun = unsafe {
        crate::vault_custody_export_begin(1, export_intent.as_ptr(), export_intent.len())
    };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let session = selected_session();
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &begun.lease.bytes,
        &session,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(false, 1), NOW).action,
        VAULT_CREDENTIAL_ACTION_STEP
    );
    let (_, acknowledged) = finish_commit_ack(ticket, NOW);
    assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    let mut grant = [0u8; 32];
    // SAFETY: `grant` is writable for 32 bytes during this synchronous call.
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, grant.as_mut_ptr(), NOW) },
        VaultNativeStatus::InvalidHandle,
        "verification-only reveal must not issue a grant"
    );
    let finished = crate::vault_custody_export_finish(begun.lease.clone());
    assert_eq!(
        finished.status,
        VaultNativeStatus::Ok,
        "ordinary account reveal verified the export lease"
    );
    if !finished.response.data.is_null() {
        // SAFETY: The successful ABI result owns this allocation and it is freed once.
        unsafe { crate::vault_mobile_free(finished.response) };
    }
    end_ticket(ticket);
}

#[test]
fn network_switch_verification_uses_kind_9_and_issues_no_grant() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let generation = [1u8; 32];
    // SAFETY: The fixture generation remains readable for this synchronous call.
    let challenge =
        unsafe { crate::vault_network_authorization_begin(generation.as_ptr(), generation.len()) };
    assert_eq!(challenge.status, VaultNativeStatus::Ok);
    let session = selected_session();
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_NETWORK_SWITCH,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &challenge.token.bytes,
        &session,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(false, 1), NOW).action,
        VAULT_CREDENTIAL_ACTION_STEP
    );
    let (_, acknowledged) = finish_commit_ack(ticket, NOW);
    assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    let mut grant = [0u8; 32];
    // SAFETY: `grant` is writable for 32 bytes during this synchronous call.
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, grant.as_mut_ptr(), NOW) },
        VaultNativeStatus::InvalidHandle,
        "network switch verification must not issue a grant"
    );
    // SAFETY: The fixture binding and challenge token are readable for these calls.
    let pending = unsafe {
        crate::vault_network_switch_begin(
            2,
            generation.as_ptr(),
            generation.len(),
            challenge.token.bytes.as_ptr(),
            32,
        )
    };
    assert_eq!(
        pending.status,
        VaultNativeStatus::Ok,
        "network switch verification authorized the exact challenge"
    );
    assert_eq!(
        crate::vault_network_switch_cancel(pending.token),
        VaultNativeStatus::Ok
    );
    end_ticket(ticket);
}

#[test]
fn setup_begins_with_interactive_kind_and_recovers_the_charged_check() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra.to_vec();
    let _doc = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let parent = setup_parent();
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_SETUP,
        VAULT_CREDENTIAL_PURPOSE_SET,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(ticket, &root, &[]);
    let first = token(ticket);
    assert_eq!(
        submit(ticket, &first, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CONFIRM);
    ack(ticket);
    let second = token(ticket);
    assert_eq!(
        submit(ticket, &second, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            &root,
            NOW,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
    assert_eq!(
        probe(ticket, PIN, PIN, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let committed = crate::vault_credential_step(ticket, NOW);
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let acknowledged = crate::vault_credential_step(ticket, NOW);
    assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    assert_eq!(snapshot(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    end_ticket(ticket);
    end_ticket(parent);
}

#[test]
fn panic_in_a_credential_export_locks_and_returns_internal() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(false, 1), NOW).action,
        VAULT_CREDENTIAL_ACTION_STEP
    );
    crate::wallet_api::steps::panic_next_commit();
    let panicked = crate::vault_credential_step(ticket, NOW);
    assert_eq!(panicked.status, VaultNativeStatus::Internal);
    assert_eq!(panicked.reply, VAULT_CREDENTIAL_OUTCOME_STORAGE);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    end_ticket(ticket);
}

fn recorded_flow_step(call: &str, result: VaultLifecycleResult, ticket: u64) -> serde_json::Value {
    use serde_json::json;
    assert_eq!(result.effects, 0);
    let unexpected = result.dirty_owners & !crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL;
    assert_eq!(unexpected, 0, "unexpected effect bits on {call}");
    let snap = snapshot(ticket);
    let work = crate::vault_credential_work(ticket);
    let work_kind = work.work;
    if !work.bytes.data.is_null() {
        // SAFETY: the work call returned this owned allocation once.
        unsafe { crate::vault_mobile_free(work.bytes) };
    }
    let effects =
        if result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL != 0 {
            vec!["CREDENTIAL_CHANGED"]
        } else {
            Vec::new()
        };
    let normalized_ticket = if snap.ticket == 0 { 0 } else { 1 };
    json!({
        "call": call,
        "facts": 1,
        "effects": effects,
        "snapshot": {
            "ticket": normalized_ticket,
            "action": snap.action,
            "revision": snap.revision,
            "outcome": snap.outcome,
        },
        "work": work_kind,
    })
}

fn recorded_flow_step_masking_other_effects(
    call: &str,
    result: VaultLifecycleResult,
    ticket: u64,
) -> serde_json::Value {
    let masked = VaultLifecycleResult {
        status: result.status,
        effects: 0,
        dirty_owners: result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        reply: result.reply,
        flags: result.flags,
        ticket: result.ticket,
        wake_ms: result.wake_ms,
    };
    recorded_flow_step(call, masked, ticket)
}

fn record_account_read_flow() -> serde_json::Value {
    use serde_json::json;
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = credential_ticket();
    let mut steps = Vec::new();
    let result = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
        NOW,
    );
    steps.push(recorded_flow_step("begin", result, ticket));
    let issued = token(ticket);
    let result = submit(ticket, &issued, NOW);
    steps.push(recorded_flow_step("submit", result, ticket));
    let result = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        &root,
        NOW,
    );
    steps.push(recorded_flow_step("work_done", result, ticket));
    let result = probe(ticket, PIN, &[], NOW);
    steps.push(recorded_flow_step("probe", result, ticket));
    let result = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_POLICY_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        &policy(false, 1),
        NOW,
    );
    steps.push(recorded_flow_step("work_done", result, ticket));
    let result = crate::vault_credential_step(ticket, NOW);
    steps.push(recorded_flow_step("step", result, ticket));
    let result = crate::vault_credential_step(ticket, NOW);
    steps.push(recorded_flow_step("step", result, ticket));
    let result = crate::vault_credential_ack_action(ticket, snapshot(ticket).revision, NOW);
    steps.push(recorded_flow_step("ack_action", result, ticket));
    end_ticket(ticket);
    json!({
        "name": "credential.account",
        "kind": VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        "purpose": VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        "steps": steps,
    })
}

fn record_delete_flow() -> serde_json::Value {
    use serde_json::json;
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let ticket = credential_ticket();
    let mut steps = Vec::new();
    let result = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_DELETE,
        VAULT_CREDENTIAL_PURPOSE_DELETE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        NOW,
    );
    steps.push(recorded_flow_step("begin", result, ticket));
    let issued = token(ticket);
    let result = submit(ticket, &issued, NOW);
    steps.push(recorded_flow_step("submit", result, ticket));
    let result = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        &root,
        NOW,
    );
    steps.push(recorded_flow_step("work_done", result, ticket));
    let result = probe(ticket, PIN, &[], NOW);
    steps.push(recorded_flow_step("probe", result, ticket));
    let result = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_POLICY_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        &policy(false, 1),
        NOW,
    );
    steps.push(recorded_flow_step("work_done", result, ticket));
    let result = crate::vault_credential_step(ticket, NOW);
    steps.push(recorded_flow_step("step", result, ticket));
    let (work, identity) = work_bytes(ticket);
    assert_eq!(work, VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE);
    let result = work_done(
        ticket,
        work,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        &identity,
        NOW,
    );
    steps.push(recorded_flow_step("work_done", result, ticket));
    let result = crate::vault_credential_step(ticket, NOW);
    steps.push(recorded_flow_step("step", result, ticket));
    let result = crate::vault_credential_ack_action(ticket, snapshot(ticket).revision, NOW);
    steps.push(recorded_flow_step("ack_action", result, ticket));
    end_ticket(ticket);
    json!({
        "name": "credential.delete",
        "kind": VAULT_CREDENTIAL_KIND_DELETE,
        "purpose": VAULT_CREDENTIAL_PURPOSE_DELETE,
        "steps": steps,
    })
}

fn record_setup_flow() -> serde_json::Value {
    use serde_json::json;
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra.to_vec();
    let _doc = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let parent = setup_parent();
    let ticket = credential_ticket();
    let mut steps = Vec::new();
    let result = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_SETUP,
        VAULT_CREDENTIAL_PURPOSE_SET,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        NOW,
    );
    steps.push(recorded_flow_step("begin", result, ticket));
    let first = token(ticket);
    let result = submit(ticket, &first, NOW);
    steps.push(recorded_flow_step("submit", result, ticket));
    let second = token(ticket);
    let result = submit(ticket, &second, NOW);
    steps.push(recorded_flow_step("submit", result, ticket));
    let result = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        &root,
        NOW,
    );
    steps.push(recorded_flow_step("work_done", result, ticket));
    let result = probe(ticket, PIN, PIN, NOW);
    steps.push(recorded_flow_step("probe", result, ticket));
    let result = crate::vault_credential_step(ticket, NOW);
    steps.push(recorded_flow_step("step", result, ticket));
    let result = crate::vault_credential_step(ticket, NOW);
    steps.push(recorded_flow_step("step", result, ticket));
    let result = crate::vault_credential_ack_action(ticket, snapshot(ticket).revision, NOW);
    steps.push(recorded_flow_step("ack_action", result, ticket));
    end_ticket(ticket);
    end_ticket(parent);
    json!({
        "name": "credential.setup",
        "kind": VAULT_CREDENTIAL_KIND_SETUP,
        "purpose": VAULT_CREDENTIAL_PURPOSE_SET,
        "steps": steps,
    })
}

fn record_wrong_pin_flow() -> serde_json::Value {
    use serde_json::json;
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let ticket = credential_ticket();
    let mut steps = Vec::new();
    let result = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_UNLOCK,
        VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        NOW,
    );
    steps.push(recorded_flow_step("begin", result, ticket));
    let issued = token(ticket);
    let result = submit(ticket, &issued, NOW);
    steps.push(recorded_flow_step("submit", result, ticket));
    let result = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        &root,
        NOW,
    );
    steps.push(recorded_flow_step("work_done", result, ticket));
    let result = probe(ticket, b"999999", &[], NOW);
    steps.push(recorded_flow_step("probe", result, ticket));
    let result = crate::vault_credential_step(ticket, NOW);
    steps.push(recorded_flow_step("step", result, ticket));
    let result = crate::vault_credential_step(ticket, NOW);
    steps.push(recorded_flow_step("step", result, ticket));
    end_ticket(ticket);
    json!({
        "name": "credential.wrong_pin",
        "kind": VAULT_CREDENTIAL_KIND_UNLOCK,
        "purpose": VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        "steps": steps,
    })
}

fn record_lock_flow() -> serde_json::Value {
    use serde_json::json;
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_account_wallet(NetworkId::Mainnet);
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let ticket = credential_ticket();
    let mut steps = Vec::new();
    let result = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_UNLOCK,
        VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        NOW,
    );
    steps.push(recorded_flow_step("begin", result, ticket));
    let result = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_LOCK_NOW,
        NOW,
        FOREGROUND,
        0,
    );
    steps.push(recorded_flow_step_masking_other_effects(
        "lock", result, ticket,
    ));
    let result = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_LOCK, NOW);
    steps.push(recorded_flow_step("cancel", result, ticket));
    let result = crate::vault_credential_ack_action(ticket, snapshot(ticket).revision, NOW);
    steps.push(recorded_flow_step("ack_action", result, ticket));
    end_ticket(ticket);
    json!({
        "name": "credential.lock",
        "kind": VAULT_CREDENTIAL_KIND_UNLOCK,
        "purpose": VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        "steps": steps,
    })
}

fn record_cancel_flow() -> serde_json::Value {
    use serde_json::json;
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_account_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let ticket = credential_ticket();
    let mut steps = Vec::new();
    let result = begin_with(
        ticket,
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
        NOW,
    );
    steps.push(recorded_flow_step("begin", result, ticket));
    let result = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    steps.push(recorded_flow_step("cancel", result, ticket));
    let result = crate::vault_credential_ack_action(ticket, snapshot(ticket).revision, NOW);
    steps.push(recorded_flow_step("ack_action", result, ticket));
    end_ticket(ticket);
    json!({
        "name": "credential.cancel",
        "kind": VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        "purpose": VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        "steps": steps,
    })
}

#[test]
fn flow_steps_fixture_is_recorded_from_the_state_machine() {
    use serde_json::json;
    let actions = vec![
        json!({"name": "PROMPT", "bit": 0, "value": VAULT_CREDENTIAL_ACTION_PROMPT}),
        json!({"name": "ROOT_READ", "bit": 1, "value": VAULT_CREDENTIAL_ACTION_ROOT_READ}),
        json!({"name": "POLICY_READ", "bit": 2, "value": VAULT_CREDENTIAL_ACTION_POLICY_READ}),
        json!({"name": "PROBE", "bit": 4, "value": VAULT_CREDENTIAL_ACTION_PROBE}),
        json!({"name": "BIOMETRIC", "bit": 6, "value": VAULT_CREDENTIAL_ACTION_BIOMETRIC}),
        json!({"name": "RETIRE_BIOMETRIC", "bit": 7, "value": VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC}),
        json!({"name": "STEP", "bit": 8, "value": VAULT_CREDENTIAL_ACTION_STEP}),
        json!({"name": "CANCEL", "bit": 10, "value": VAULT_CREDENTIAL_ACTION_CANCEL}),
        json!({"name": "REMOVE_ENROLLMENT", "bit": 12, "value": VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT}),
    ];
    let work = vec![
        json!({"name": "NONE", "value": VAULT_CREDENTIAL_WORK_NONE, "bytes": 0}),
        json!({"name": "ROOT_READ", "value": VAULT_CREDENTIAL_WORK_ROOT_READ, "bytes": 64}),
        json!({"name": "POLICY_READ", "value": VAULT_CREDENTIAL_WORK_POLICY_READ, "bytes": 2}),
        json!({"name": "BIOMETRIC_RETIRE", "value": VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE, "bytes": 0}),
        json!({"name": "ENROLLMENT_REMOVE", "value": VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE, "bytes": 17}),
    ];
    let value = json!({
        "schema": "vault.flow-steps.v1",
        "syntheticOnly": true,
        "effectBits": [
            {"name": "CREDENTIAL_CHANGED", "bit": 0, "value": crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL},
        ],
        "actions": actions,
        "work": work,
        "flows": [
            record_account_read_flow(),
            record_delete_flow(),
            record_setup_flow(),
            record_wrong_pin_flow(),
            record_lock_flow(),
            record_cancel_flow(),
        ],
    });
    let bytes = format!("{}\n", serde_json::to_string_pretty(&value).unwrap()).into_bytes();
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/app/flow_steps_v1.json");
    crate::adapter_contracts::check_file(&path, &bytes);
}

#[test]
fn expiry_at_biometric_and_commit_ends_expired_without_advancing() {
    // Biometric expiry.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        drive_to_prompt(ticket, &root, &[]);
        drive_to_counter_write(ticket, &root, NOW);
        complete_counter_write(ticket, NOW);
        assert_eq!(
            probe(ticket, PIN, &[], NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            complete_checkpoint(ticket, NOW).action,
            VAULT_CREDENTIAL_ACTION_POLICY_READ
        );
        assert_eq!(
            complete_policy(ticket, &policy(true, 2), NOW).action,
            VAULT_CREDENTIAL_ACTION_BIOMETRIC
        );
        let expired = crate::vault_credential_biometric_done(
            ticket,
            snapshot(ticket).revision,
            VAULT_CREDENTIAL_BIOMETRIC_SUCCESS,
            DEADLINE,
        );
        assert_eq!(expired.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        assert_eq!(snap.action, 0);
        end_ticket(ticket);
    }
    // Commit expiry.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let (ticket, _) = begin_biometric_account(&session);
        reach_account_read_commit(ticket, &root);
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
        let expired = crate::vault_credential_step(ticket, DEADLINE);
        assert_eq!(expired.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        assert_eq!(snap.action, 0);
        end_ticket(ticket);
    }
}

#[test]
fn rust_delay_gate_keeps_the_prompt_until_the_deadline_passes() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Reserve,
        crate::wallet_api::steps::STEP_DELAYED,
        5_000,
        &[],
    );
    let delayed = probe(ticket, PIN, &[], NOW);
    assert_eq!(delayed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(prompt(ticket).delay_ms, 5_000);
    assert_eq!(prompt(ticket).feedback, VAULT_CREDENTIAL_FEEDBACK_MISMATCH);
    let early_token = token(ticket);
    let early = submit(ticket, &early_token, NOW + 1_000);
    assert_eq!(early.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(
        prompt(ticket).delay_ms,
        4_000,
        "the Rust delay gate keeps the prompt closed until deadline"
    );
    let later_token = token(ticket);
    let later = submit(ticket, &later_token, NOW + 5_000);
    assert_eq!(later.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    end_ticket(ticket);
}

#[test]
fn background_during_probe_generation_check_drops_the_late_reservation() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    crate::viewing_api::operation::test_hooks::arm_after_probe();
    let worker = std::thread::spawn(move || unsafe {
        crate::vault_credential_probe(ticket, PIN.as_ptr(), PIN.len(), std::ptr::null(), 0, NOW)
    });
    crate::viewing_api::operation::test_hooks::wait_probe_reached();
    let revoked = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW, 0, 0);
    assert_ne!(
        revoked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    crate::viewing_api::operation::test_hooks::release_after_probe();
    let late = worker.join().unwrap();
    assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_CANCEL,
        "the generation check must not overwrite the cancel action with policy"
    );
    assert_eq!(
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_BACKGROUND, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    end_ticket(ticket);
}

#[test]
fn cancelled_policy_and_back_rewind_keep_the_cancel_action() {
    // Work result after a revoke is refused by cancel_reason without advancing.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        drive_to_prompt(ticket, &root, &[]);
        drive_to_counter_write(ticket, &root, NOW);
        complete_counter_write(ticket, NOW);
        assert_eq!(
            probe(ticket, PIN, &[], NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            complete_checkpoint(ticket, NOW).action,
            VAULT_CREDENTIAL_ACTION_POLICY_READ
        );
        crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW, 0, 0);
        let cancelled_work = work_done_with_revision(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            snapshot(ticket).revision,
            &policy(true, 2),
            NOW,
        );
        assert_eq!(cancelled_work.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
        assert_eq!(
            crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_BACKGROUND, NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_CANCELLED
        );
        end_ticket(ticket);
    }
    // Setup Back after a revoke cannot rewind the confirm prompt.
    {
        let _guard = crate::lock_process_owner_for_test();
        let parent = setup_parent();
        let (ticket, _) = begin(
            VAULT_CREDENTIAL_KIND_SETUP,
            VAULT_CREDENTIAL_PURPOSE_SET,
            parent,
            VAULT_CREDENTIAL_METHOD_PIN,
            &[],
            &[],
        );
        let first = token(ticket);
        assert_eq!(
            submit(ticket, &first, NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CONFIRM);
        crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW, 0, 0);
        let back =
            crate::vault_credential_prompt_done(ticket, VAULT_CREDENTIAL_PROMPT_DONE_BACK, NOW);
        assert_eq!(back.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        assert_eq!(snap.action, 0);
        end_ticket(ticket);
        end_ticket(parent);
    }
}

#[test]
fn failed_biometric_retirement_ends_cleanup_uncertain_without_commit() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(true, 2), NOW).action,
        VAULT_CREDENTIAL_ACTION_BIOMETRIC
    );
    assert_eq!(
        biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC
    );
    let failed = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE,
        VAULT_CREDENTIAL_WORK_RESULT_FAILED,
        &[],
        NOW,
    );
    assert_eq!(failed.reply, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.action, 0);
    end_ticket(ticket);
}

#[test]
fn terminal_flow_wipes_root_tokens_intent_and_session() {
    // Successful completion.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        finish_account_read_credential(ticket, &root, NOW);
        let mut grant = [0u8; 32];
        assert_eq!(
            unsafe { crate::vault_credential_take_grant(ticket, grant.as_mut_ptr(), NOW) },
            VaultNativeStatus::Ok
        );
        assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
        end_ticket(ticket);
    }
    // Cancellation while the prompt token and intent/session are live.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (_root, _session, ticket) = selected_account_read_flow();
        let _issued = token(ticket);
        assert_eq!(
            crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_CANCELLED
        );
        assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
        end_ticket(ticket);
    }
}

#[test]
fn refused_begin_keeps_the_previous_terminal_flow_receipt() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, session, ticket) = selected_account_read_flow();
    finish_account_read_credential(ticket, &root, NOW);
    let before = snapshot(ticket);
    assert_eq!(before.outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    assert_eq!(before.action, 0);
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
    assert_eq!(
        snapshot(ticket),
        before,
        "invalidating a terminal flow does not change its snapshot"
    );
    let next = credential_ticket();
    let refused = begin_with(
        next,
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
        NOW,
    );
    assert_eq!(refused.reply, VAULT_CREDENTIAL_OUTCOME_STALE);
    assert_eq!(
        snapshot(ticket),
        before,
        "refused begin keeps the previous flow receipt"
    );
    assert_eq!(snapshot(next), VaultCredentialSnapshot::default());
    end_ticket(next);
    end_ticket(ticket);
}

#[test]
fn work_done_cleanup_unknown_before_commit_keeps_the_clean_outcome() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Cancel,
        crate::wallet_api::steps::STEP_OK,
        0,
        &[3],
    );
    let failed = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_POLICY_READ,
        VAULT_CREDENTIAL_WORK_RESULT_FAILED,
        &[],
        NOW,
    );
    assert_eq!(failed.reply, VAULT_CREDENTIAL_OUTCOME_STORAGE);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_STORAGE);
    assert_eq!(snap.action, 0);
    end_ticket(ticket);
}

#[test]
fn cancel_unknown_before_commit_is_reported_as_the_real_cancel() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, _) = begin_biometric_account(&session);
    reach_account_read_commit(ticket, &root);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Cancel,
        crate::wallet_api::steps::STEP_OK,
        0,
        &[3],
    );
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(
        cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED,
        "unknown handle before commit was sent is a clean cancel"
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snap.action, 0);
    end_ticket(ticket);
}

#[test]
fn retry_after_wrong_pin_ack_mismatch_forgets_commit_sent_for_unknown_cancel() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    const WRONG_PIN: &[u8] = b"999999";
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    assert_eq!(
        probe(ticket, WRONG_PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let after_mismatch = snapshot(ticket);
    assert_eq!(after_mismatch.action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(after_mismatch.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(prompt(ticket).feedback, VAULT_CREDENTIAL_FEEDBACK_MISMATCH);
    // The retry reaches a live wallet token at the probe before any commit.
    let issued = token(ticket);
    assert_eq!(
        submit(ticket, &issued, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            &root,
            NOW,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        probe(ticket, WRONG_PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Cancel,
        crate::wallet_api::steps::STEP_OK,
        0,
        &[3],
    );
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(
        cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED,
        "the retry never sent commit, so an UNKNOWN cancel is clean"
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snap.action, 0);
    end_ticket(ticket);
}

#[test]
fn policy_read_uses_probe_identity_and_refuses_a_changed_signing_policy() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let mut intent = account_read_intent();
    intent[0] = 6;
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &intent,
        &session,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    let (work, identity) = work_bytes(ticket);
    assert_eq!(work, VAULT_CREDENTIAL_WORK_POLICY_READ);
    let current_identity = call(22, [&[]; 8]).extra;
    assert_eq!(
        identity.as_slice(),
        current_identity.as_slice(),
        "policy reads the matched identity"
    );
    let changed = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_POLICY_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        &policy(true, 2),
        NOW,
    );
    assert_eq!(changed.reply, VAULT_CREDENTIAL_OUTCOME_DENIED);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_DENIED);
    assert_eq!(snap.action, 0);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    end_ticket(ticket);
}

#[test]
fn kind_and_protected_intent_must_match_and_the_intent_selects_the_factor_rule() {
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    // An account intent cannot be submitted as a signing approval.
    let ticket = credential_ticket();
    let mismatch = begin_with_policy(
        ticket,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
        NOW,
        VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
    );
    assert_eq!(mismatch.status, VaultNativeStatus::InvalidInput);
    assert_eq!(mismatch.reply, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST);
    end_ticket(ticket);
    // A signing intent cannot be submitted as an account read.
    let ticket = credential_ticket();
    let mismatch = begin_with_policy(
        ticket,
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
        NOW,
        VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
    );
    assert_eq!(mismatch.status, VaultNativeStatus::InvalidInput);
    assert_eq!(mismatch.reply, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST);
    end_ticket(ticket);
    // The old display kind is reserved, even with a well-formed intent.
    let ticket = credential_ticket();
    let mut retired = account_read_intent();
    retired[0] = 4;
    let refusal = begin_with_policy(
        ticket,
        6,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &retired,
        &session,
        NOW,
        VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
    );
    assert_eq!(refusal.status, VaultNativeStatus::InvalidInput);
    assert_eq!(refusal.reply, VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST);
    end_ticket(ticket);
}

#[test]
fn policy_matrix_reaches_every_biometric_decision() {
    let mut account_intent = account_read_intent();
    account_intent[0] = 6;
    for (kind, enrolled, signing_policy, expected_biometric) in [
        (
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
            false,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            false,
        ),
        (
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
            true,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            false,
        ),
        (
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
            true,
            VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS,
            true,
        ),
        (
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
            false,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            false,
        ),
        (
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
            true,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            false,
        ),
        (
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
            true,
            VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS,
            true,
        ),
        (
            VAULT_CREDENTIAL_KIND_UNLOCK,
            false,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            false,
        ),
        (
            VAULT_CREDENTIAL_KIND_UNLOCK,
            true,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            true,
        ),
        (
            VAULT_CREDENTIAL_KIND_UNLOCK,
            true,
            VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS,
            true,
        ),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        if kind == VAULT_CREDENTIAL_KIND_UNLOCK {
            assert_eq!(call(6, [&[]; 8]).code, OK);
        }
        let session = if kind == VAULT_CREDENTIAL_KIND_UNLOCK {
            Vec::new()
        } else {
            selected_session()
        };
        let (intent, session, purpose, parent, expected_policy) = match kind {
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL => (
                signing_intent(),
                session,
                VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
                signing_parent(),
                signing_policy,
            ),
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL => (
                account_intent.clone(),
                session,
                VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
                0,
                signing_policy,
            ),
            _ => (
                Vec::new(),
                Vec::new(),
                VAULT_CREDENTIAL_PURPOSE_UNLOCK,
                0,
                0,
            ),
        };
        let ticket = credential_ticket();
        let result = begin_with_policy(
            ticket,
            kind,
            purpose,
            parent,
            VAULT_CREDENTIAL_METHOD_PIN,
            &intent,
            &session,
            NOW,
            expected_policy,
        );
        assert_eq!(result.status, VaultNativeStatus::Ok, "kind {kind}");
        drive_to_prompt(ticket, &root, &[]);
        drive_to_counter_write(ticket, &root, NOW);
        complete_counter_write(ticket, NOW);
        assert_eq!(
            probe(ticket, PIN, &[], NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE,
            "kind {kind} enrolled {enrolled} policy {signing_policy} probe"
        );
        assert_eq!(
            complete_checkpoint(ticket, NOW).action,
            VAULT_CREDENTIAL_ACTION_POLICY_READ,
            "kind {kind} reads policy only after the matched credential"
        );
        let after_policy = complete_policy(ticket, &policy(enrolled, signing_policy), NOW).action;
        let expected_action = if expected_biometric {
            VAULT_CREDENTIAL_ACTION_BIOMETRIC
        } else {
            VAULT_CREDENTIAL_ACTION_STEP
        };
        assert_eq!(
            after_policy, expected_action,
            "kind {kind} enrolled {enrolled} policy {signing_policy}"
        );
        let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
        assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        end_ticket(ticket);
        if parent != 0 {
            end_ticket(parent);
        }
    }
}

#[test]
fn credential_actions_are_one_use_and_policy_precedes_biometric() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    let _ = _session;
    // Wrong/replayed submits and a second probe are explicit refusals.
    drive_to_prompt(ticket, &root, &policy(true, 2));
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_AUTHORIZE);
    assert_eq!(prompt(ticket).method, VAULT_CREDENTIAL_METHOD_PIN);
    let issued = token(ticket);
    let submitted = submit(ticket, &issued, NOW);
    assert_eq!(submitted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let after_submit = snapshot(ticket);
    assert_eq!(after_submit.action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    let replay = submit(ticket, &issued, NOW);
    assert_eq!(replay.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    assert_eq!(snapshot(ticket).revision, after_submit.revision);
    // The snapshot never contains the credential or token bytes.
    let debug = format!("{after_submit:?} {:?}", prompt(ticket));
    assert!(!debug.contains("012345"));
    assert!(!debug.contains("password"));
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            &root,
            NOW,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
    complete_counter_write(ticket, NOW);
    // Second probe before the secret call is refused; one probe consumes it.
    let prepared = probe(ticket, PIN, &[], NOW);
    assert_eq!(prepared.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_ne!(
        prepared.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    let replay_probe = probe(ticket, PIN, &[], NOW);
    assert_eq!(replay_probe.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    let snap_after_checkpoint = complete_checkpoint(ticket, NOW);
    assert_eq!(
        snap_after_checkpoint.action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    let snap_after_policy = complete_policy(ticket, &policy(true, 2), NOW);
    assert_eq!(
        snap_after_policy.action, VAULT_CREDENTIAL_ACTION_BIOMETRIC,
        "checkpoint readback and policy precede biometric"
    );
    biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_CANCELLED, NOW);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    let retry = token(ticket);
    assert_ne!(retry, issued);
    assert_eq!(
        submit(ticket, &retry, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_BIOMETRIC);
    let success = biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_SUCCESS, NOW);
    assert_eq!(success.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    // Grant is issued only after ACK, never after commit or before ACK.
    let committed = crate::vault_credential_step(ticket, NOW);
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let mut before = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, before.as_mut_ptr(), NOW) },
        VaultNativeStatus::Pending
    );
    let acknowledged = crate::vault_credential_step(ticket, NOW);
    assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    let final_snap = snapshot(ticket);
    assert_eq!(final_snap.outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    let mut grant = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, grant.as_mut_ptr(), NOW) },
        VaultNativeStatus::Ok
    );
    assert!(grant.iter().any(|byte| *byte != 0));
    let mut second = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, second.as_mut_ptr(), NOW) },
        VaultNativeStatus::InvalidHandle
    );
    let final_ack = ack(ticket);
    assert_eq!(
        final_ack.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    // Snapshot, prompt and work structures never carry a secret field.
    let debug = format!("{final_snap:?} {:?}", prompt(ticket));
    assert!(!debug.contains("012345"));
    assert!(!debug.contains("password"));
    end_ticket(ticket);
}

#[test]
fn probe_clears_the_unwrapped_root_before_policy_and_biometric_prompt() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    assert!(
        crate::viewing_api::operation::flow_root_present_for_test(ticket),
        "the root is present for the probe"
    );
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert!(
        !crate::viewing_api::operation::flow_root_present_for_test(ticket),
        "the unwrapped root is cleared right after the probe"
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(true, 2), NOW).action,
        VAULT_CREDENTIAL_ACTION_BIOMETRIC
    );
    assert!(!crate::viewing_api::operation::flow_root_present_for_test(
        ticket
    ));
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(ticket);
}

#[test]
fn work_and_biometric_results_with_a_stale_action_revision_change_nothing() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let checkpoint = complete_checkpoint(ticket, NOW);
    assert_eq!(checkpoint.action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    let policy_revision = checkpoint.revision;
    let stale_work = work_done_with_revision(
        ticket,
        VAULT_CREDENTIAL_WORK_POLICY_READ,
        VAULT_CREDENTIAL_WORK_RESULT_OK,
        policy_revision.wrapping_sub(1),
        &policy(true, 2),
        NOW,
    );
    assert_eq!(stale_work.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    assert_eq!(snapshot(ticket), checkpoint);
    assert_eq!(
        complete_policy(ticket, &policy(true, 2), NOW).action,
        VAULT_CREDENTIAL_ACTION_BIOMETRIC
    );
    let biometric = snapshot(ticket);
    let stale_biometric = crate::vault_credential_biometric_done(
        ticket,
        biometric.revision.wrapping_sub(1),
        VAULT_CREDENTIAL_BIOMETRIC_SUCCESS,
        NOW,
    );
    assert_eq!(
        stale_biometric.reply,
        VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION
    );
    assert_eq!(snapshot(ticket), biometric);
    let accepted = crate::vault_credential_biometric_done(
        ticket,
        biometric.revision,
        VAULT_CREDENTIAL_BIOMETRIC_SUCCESS,
        NOW,
    );
    assert_eq!(accepted.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let _ = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    end_ticket(ticket);
}

#[test]
fn stale_ticket_work_done_is_refused_without_changing_a_replacement_flow() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, first) = selected_account_read_flow();
    drive_to_prompt(first, &root, &[]);
    let cancelled = crate::vault_credential_cancel(first, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(first);
    let session = selected_session();
    let intent = account_read_intent();
    let (second, result) = begin(
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &intent,
        &session,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(second, &root, &[]);
    drive_to_counter_write(second, &root, NOW);
    let before = snapshot(second);
    let stale = work_done(
        first,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        VAULT_CREDENTIAL_WORK_RESULT_LOST,
        &[],
        NOW,
    );
    assert_eq!(stale.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    let after = snapshot(second);
    assert_eq!(after, before);
    assert_eq!(after.action, VAULT_CREDENTIAL_ACTION_PROBE);
    let _ = crate::vault_credential_cancel(second, VAULT_CREDENTIAL_REASON_USER, NOW);
    end_ticket(second);
}

#[test]
fn late_ack_after_cancel_reports_completed_changed_and_cancel_after_ack_keeps_success() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_DELETE,
        VAULT_CREDENTIAL_PURPOSE_DELETE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    complete_delete_proof(ticket, &root, NOW);
    let committed = crate::vault_credential_step(ticket, NOW);
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT
    );
    // Cancel arrives after the durable commit; it must not turn the answer
    // into cancelled or expired. The cleanup completes and late ACK wins.
    let cancel = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(cancel.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT
    );
    complete_delete_cleanup(ticket, NOW);
    let acknowledged = crate::vault_credential_step(ticket, DEADLINE);
    assert_eq!(
        acknowledged.reply,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED);
    assert_eq!(snap.action, 0);
    let late_cancel =
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, DEADLINE);
    assert_eq!(
        late_cancel.reply,
        VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
    );
    let final_ack = ack(ticket);
    assert_eq!(
        final_ack.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    end_ticket(ticket);
}

#[test]
fn protected_attempt_deadline_tracks_the_prompt_parent_and_slot() {
    use crate::viewing_api::protected::{
        VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL, VAULT_PROTECTED_OUTCOME_EXPIRED,
        VAULT_PROTECTED_OUTCOME_NONE,
    };
    for kind in [
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_KIND_NETWORK_SWITCH,
    ] {
        for event in [
            LIFECYCLE_WAKE,
            LIFECYCLE_BACKGROUND,
            crate::viewing_api::lifecycle::LIFECYCLE_LOCK_NOW,
            LIFECYCLE_USER_LOCK,
        ] {
            let _guard = crate::lock_process_owner_for_test();
            let (root, _) = open_seeded_wallet(NetworkId::Mainnet);
            let session = selected_session();
            let ticket = credential_ticket();
            let switch = kind == VAULT_CREDENTIAL_KIND_NETWORK_SWITCH;
            let intent = if switch {
                assert_eq!(
                    crate::vault_protected_switch_begin(
                        ticket,
                        NetworkId::Testnet as u32,
                        NOW,
                        FOREGROUND
                    )
                    .reply,
                    VAULT_PROTECTED_OUTCOME_NONE
                );
                let challenge =
                    unsafe { crate::vault_network_authorization_begin([1u8; 32].as_ptr(), 32) };
                assert_eq!(challenge.status, VaultNativeStatus::Ok);
                challenge.token.bytes.to_vec()
            } else {
                assert_eq!(
                    crate::vault_protected_reveal_begin(
                        ticket,
                        VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL,
                        NOW,
                        FOREGROUND
                    )
                    .reply,
                    VAULT_PROTECTED_OUTCOME_NONE
                );
                account_read_intent().to_vec()
            };
            let parent = || {
                if switch {
                    let snap = crate::vault_protected_switch_snapshot(ticket);
                    (snap.deadline_ms, snap.outcome)
                } else {
                    let snap = crate::vault_protected_reveal_snapshot(ticket);
                    (snap.deadline_ms, snap.outcome)
                }
            };
            let assert_active = |deadline| {
                assert_eq!(parent(), (deadline, VAULT_PROTECTED_OUTCOME_NONE));
                let slot = crate::vault_protected_snapshot(ticket);
                assert_eq!(slot.outcome, VAULT_PROTECTED_OUTCOME_NONE);
                assert_eq!(slot.deadline_ms, deadline);
            };
            let started = begin_with(
                ticket,
                kind,
                VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
                0,
                VAULT_CREDENTIAL_METHOD_PIN,
                &intent,
                &session,
                NOW,
            );
            assert_eq!(started.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
            assert_eq!(started.wake_ms, 0);
            let now = DEADLINE + 1;
            crate::vault_lifecycle_event(LIFECYCLE_WAKE, now, FOREGROUND, 0);
            assert_active(0);
            if event == LIFECYCLE_WAKE {
                drive_to_counter_write(ticket, &root, now);
                assert_active(now + 300_000);
                crate::wallet_api::steps::set_next_reply(
                    crate::wallet_api::steps::TestStep::Reserve,
                    crate::wallet_api::steps::STEP_DELAYED,
                    3_600_000,
                    &[],
                );
                assert_eq!(probe(ticket, PIN, &[], now).wake_ms, 0);
                assert_active(0);
                let retry = now + 3_600_000;
                crate::vault_lifecycle_event(LIFECYCLE_WAKE, retry, FOREGROUND, 0);
                assert_active(0);
                drive_to_counter_write(ticket, &root, retry);
                let due = retry + 300_000;
                assert_active(due);
                crate::vault_lifecycle_event(LIFECYCLE_WAKE, due - 1, FOREGROUND, 0);
                assert_active(due);
                assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
                crate::vault_lifecycle_event(LIFECYCLE_WAKE, due, FOREGROUND, 0);
                assert_eq!(parent().1, VAULT_PROTECTED_OUTCOME_EXPIRED);
                assert_eq!(
                    crate::vault_protected_snapshot(ticket).outcome,
                    VAULT_PROTECTED_OUTCOME_EXPIRED
                );
                assert_eq!(
                    crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, due).reply,
                    VAULT_CREDENTIAL_OUTCOME_EXPIRED
                );
            } else {
                let issued = token(ticket);
                crate::vault_lifecycle_event(event, now + 1, FOREGROUND, 0);
                assert_ne!(parent().1, VAULT_PROTECTED_OUTCOME_NONE);
                assert_ne!(
                    crate::vault_protected_snapshot(ticket).outcome,
                    VAULT_PROTECTED_OUTCOME_NONE
                );
                assert_eq!(
                    submit(ticket, &issued, now + 1).reply,
                    VAULT_CREDENTIAL_OUTCOME_CANCELLED
                );
                assert_eq!(
                    crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, now + 1)
                        .reply,
                    VAULT_CREDENTIAL_OUTCOME_CANCELLED
                );
            }
            end_ticket(ticket);
        }
    }
}

#[test]
fn idle_independent_prompts_survive_until_submit_but_never_survive_revocation() {
    for (kind, purpose) in [
        (
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        ),
        (
            VAULT_CREDENTIAL_KIND_DELETE,
            VAULT_CREDENTIAL_PURPOSE_DELETE,
        ),
        (VAULT_CREDENTIAL_KIND_SETUP, VAULT_CREDENTIAL_PURPOSE_SET),
    ] {
        for event in [
            LIFECYCLE_WAKE,
            LIFECYCLE_BACKGROUND,
            crate::viewing_api::lifecycle::LIFECYCLE_LOCK_NOW,
            LIFECYCLE_USER_LOCK,
        ] {
            let _guard = crate::lock_process_owner_for_test();
            let parent = if kind == VAULT_CREDENTIAL_KIND_SETUP {
                setup_parent()
            } else {
                0
            };
            let (ticket, started) =
                begin(kind, purpose, parent, VAULT_CREDENTIAL_METHOD_PIN, &[], &[]);
            assert_eq!(started.wake_ms, 0);
            let issued = token(ticket);
            let now = DEADLINE + 1;
            crate::vault_lifecycle_event(event, now, FOREGROUND, 0);
            if event == LIFECYCLE_WAKE {
                assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
                let mut submitted = submit(ticket, &issued, now);
                let mut submitted_at = now;
                if parent != 0 {
                    assert_eq!(submitted.wake_ms, 0);
                    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CONFIRM);
                    submitted_at += 300_001;
                    submitted = submit(ticket, &token(ticket), submitted_at);
                }
                assert_eq!(submitted.wake_ms, 300_000);
                let due = submitted_at + 300_000;
                crate::vault_lifecycle_event(LIFECYCLE_WAKE, due - 1, FOREGROUND, 0);
                assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
                crate::vault_lifecycle_event(LIFECYCLE_WAKE, due, FOREGROUND, 0);
                assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
                assert_eq!(
                    crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, due).reply,
                    VAULT_CREDENTIAL_OUTCOME_EXPIRED
                );
            } else {
                assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
                assert_eq!(
                    submit(ticket, &issued, now).reply,
                    VAULT_CREDENTIAL_OUTCOME_CANCELLED
                );
                assert_eq!(
                    crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, now).reply,
                    VAULT_CREDENTIAL_OUTCOME_CANCELLED
                );
            }
            end_ticket(ticket);
            if parent != 0 {
                end_ticket(parent);
            }
        }
    }
}

#[test]
fn setup_child_set_confirm_rewind_back_and_confirmation_mismatch() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra.to_vec();
    let _doc = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let parent = setup_parent();
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_SETUP,
        VAULT_CREDENTIAL_PURPOSE_SET,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_SET);
    ack(ticket);
    // First PIN entry advances to Confirm without reserving.
    let first = token(ticket);
    assert_eq!(
        submit(ticket, &first, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_CONFIRM);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    ack(ticket);
    // Confirm Back rewinds to Set under the same owner and deadline.
    let back =
        crate::vault_credential_prompt_done(ticket, VAULT_CREDENTIAL_PROMPT_DONE_BACK, NOW + 1_000);
    assert_eq!(back.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_SET);
    ack(ticket);
    // Set -> Confirm -> reserve -> probe with a mismatching first candidate.
    let first = token(ticket);
    assert_eq!(
        submit(ticket, &first, NOW + 2_000).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    ack(ticket);
    let second = token(ticket);
    assert_eq!(
        submit(ticket, &second, NOW + 3_000).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            &root,
            NOW + 3_000,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
    complete_counter_write(ticket, NOW + 3_000);
    let mismatch = probe(ticket, PIN, b"654321", NOW + 3_000);
    assert_eq!(mismatch.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(mismatch.wake_ms, 0);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_PROMPT);
    assert_eq!(prompt(ticket).purpose, VAULT_CREDENTIAL_PURPOSE_SET);
    assert_eq!(
        prompt(ticket).feedback,
        VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH
    );
    ack(ticket);
    // Matching candidate/confirmation completes the setup credential child.
    let first = token(ticket);
    assert_eq!(
        submit(ticket, &first, NOW + 4_000).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    ack(ticket);
    let second = token(ticket);
    assert_eq!(
        submit(ticket, &second, NOW + 5_000).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            &root,
            NOW + 5_000,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    complete_counter_write(ticket, NOW + 5_000);
    let matched = probe(ticket, PIN, PIN, NOW + 5_000);
    assert_eq!(matched.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let checkpoint = complete_checkpoint(ticket, NOW + 5_000);
    assert_eq!(checkpoint.action, VAULT_CREDENTIAL_ACTION_STEP);
    let (_, acknowledged) = finish_commit_ack(ticket, NOW + 5_000);
    assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    let mut grant = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, grant.as_mut_ptr(), NOW) },
        VaultNativeStatus::Ok
    );
    assert!(grant.iter().any(|byte| *byte != 0));
    // Setup continuation is one-use; cancelling the leftover gate addition
    // keeps the host test process isolated without touching any vault state.
    let _ = raw_call(10, [&[], &[], &[], &[], &[], &[], &grant, &[]]);
    end_ticket(ticket);
    end_ticket(parent);
}

#[test]
fn signing_approval_child_close_and_expiries_allow_fresh_attempt_on_same_parent() {
    // Close before submission: terminal cancelled, same live round may approve again.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, session, ticket, parent) = {
            let (root, _current) = open_account_wallet(NetworkId::Mainnet);
            let session = selected_session();
            let intent = signing_intent();
            let parent = signing_parent();
            let (ticket, result) = begin(
                VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
                VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
                parent,
                VAULT_CREDENTIAL_METHOD_PIN,
                &intent,
                &session,
            );
            assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
            (root, session, ticket, parent)
        };
        drive_to_prompt(ticket, &root, &policy(false, 1));
        let closed = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
        assert_eq!(closed.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        end_ticket(ticket);
        let next = credential_ticket();
        let fresh = begin_with(
            next,
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            parent,
            VAULT_CREDENTIAL_METHOD_PIN,
            &signing_intent_variant(0x6c),
            &session,
            NOW,
        );
        assert_eq!(fresh.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        let _ = crate::vault_credential_cancel(next, VAULT_CREDENTIAL_REASON_USER, NOW);
        end_ticket(next);
        end_ticket(parent);
    }
    // Ending the parent ends its active credential child inside Rust.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_account_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let intent = signing_intent();
        let parent = signing_parent();
        let (ticket, result) = begin(
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            parent,
            VAULT_CREDENTIAL_METHOD_PIN,
            &intent,
            &session,
        );
        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        drive_to_prompt(ticket, &root, &policy(false, 1));
        end_ticket(parent);
        assert_eq!(snapshot(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).action, 0);
        end_ticket(ticket);
    }
    // Pre-entry expiry at the original deadline and mid-entry expiry after
    // the reservation readback allow a fresh approval on the same live round.
    for mid_entry in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_account_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let intent = signing_intent();
        let parent = signing_parent();
        let (ticket, result) = begin(
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            parent,
            VAULT_CREDENTIAL_METHOD_PIN,
            &intent,
            &session,
        );
        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        if mid_entry {
            drive_to_prompt(ticket, &root, &policy(false, 1));
            drive_to_counter_write(ticket, &root, NOW);
            let expired = probe(ticket, PIN, &[], DEADLINE);
            assert_eq!(expired.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        } else {
            let expired =
                crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_EXPIRED, DEADLINE);
            assert_eq!(expired.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        }
        assert_eq!(snapshot(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        end_ticket(ticket);
        let next = credential_ticket();
        let fresh = begin_with(
            next,
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            parent,
            VAULT_CREDENTIAL_METHOD_PIN,
            &signing_intent_variant(0x6d),
            &session,
            NOW,
        );
        assert_eq!(fresh.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        let _ = crate::vault_credential_cancel(next, VAULT_CREDENTIAL_REASON_USER, NOW);
        end_ticket(next);
        end_ticket(parent);
    }
}

#[test]
fn signing_approval_child_consumed_lease_and_one_use_grant() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let intent = signing_intent();
    let parent = signing_parent();
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &intent,
        &session,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(ticket, &root, &policy(false, 1));
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(false, 1), NOW).action,
        VAULT_CREDENTIAL_ACTION_STEP
    );
    let (_, acknowledged) = finish_commit_ack(ticket, NOW);
    assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    let mut grant = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, grant.as_mut_ptr(), NOW) },
        VaultNativeStatus::Ok
    );
    assert!(grant.iter().any(|byte| *byte != 0));
    let mut second = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, second.as_mut_ptr(), NOW) },
        VaultNativeStatus::InvalidHandle
    );
    ack(ticket);
    // The successful approval consumed its exact signing intent (its lease),
    // not the parent ticket. A fresh approval may replace the flow on the same
    // live round, but the consumed intent stays refused on any parent.
    let replay = credential_ticket();
    let refused_current = begin_with(
        replay,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &intent,
        &session,
        NOW,
    );
    assert_eq!(refused_current.reply, VAULT_CREDENTIAL_OUTCOME_CONSUMED);
    end_ticket(replay);
    let fresh = credential_ticket();
    let started = begin_with(
        fresh,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent_variant(0x6c),
        &session,
        NOW,
    );
    assert_eq!(started.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let _ = crate::vault_credential_cancel(fresh, VAULT_CREDENTIAL_REASON_USER, NOW);
    end_ticket(fresh);
    let replacement = credential_ticket();
    let refused = begin_with(
        replacement,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &intent,
        &session,
        NOW,
    );
    assert_eq!(refused.reply, VAULT_CREDENTIAL_OUTCOME_CONSUMED);
    end_ticket(replacement);
    let other_parent = signing_parent();
    let other = credential_ticket();
    let refused_other = begin_with(
        other,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        other_parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &intent,
        &session,
        NOW,
    );
    assert_eq!(refused_other.reply, VAULT_CREDENTIAL_OUTCOME_CONSUMED);
    end_ticket(other);
    end_ticket(other_parent);
    end_ticket(ticket);
    end_ticket(parent);
}

#[test]
fn signing_approval_accepts_adopted_unified_round_parent_and_ticket_end_cancels_child() {
    let _guard = crate::lock_process_owner_for_test();
    crate::install_viewing_for_test(material().as_slice());
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let fragment = crate::round_api::intake_tests::abi_unified_single_fragment();
    let unified = crate::viewing_api::unified_flow::test_begin_unified(Some(&fragment));
    let adopted = crate::round_abi::adopt_unified_round_ticket(unified);
    assert_eq!(adopted.status, VaultNativeStatus::Ok);
    let child = credential_ticket();
    let result = begin_with(
        child,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        unified,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
        NOW,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(child).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    drive_to_prompt(child, &root, &policy(false, 1));
    assert_eq!(crate::vault_work_end(unified), VaultNativeStatus::Ok);
    let snap = snapshot(child);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snap.action, 0);
    end_ticket(child);
}

#[test]
fn ending_parent_ticket_never_waits_for_the_wallet_gate_and_releases_the_held_child_token() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let parent = signing_parent();
    let child = credential_ticket();
    let result = begin_with(
        child,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
        NOW,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(child, &root, &policy(false, 1));
    drive_to_counter_write(child, &root, NOW);
    assert_eq!(
        probe(child, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(child).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    assert!(
        crate::wallet_api::gate_entry_present_for_test(),
        "the active child holds the reserved wallet entry"
    );
    crate::wallet_api::steps::reset_cancel_records();
    // Another wallet worker holds the gate. Ending the parent must return
    // without waiting; the cleanup worker releases the held token once the
    // gate is free.
    let gate = crate::wallet_api::transition_gate().unwrap();
    let (sender, receiver) = std::sync::mpsc::channel();
    let worker = std::thread::spawn(move || {
        let _ = sender.send(crate::vault_work_end(parent));
    });
    let fast = receiver
        .recv_timeout(std::time::Duration::from_millis(300))
        .ok();
    let record_deadline = std::time::Instant::now() + std::time::Duration::from_millis(500);
    while crate::wallet_api::steps::cancel_records_for_test().is_empty()
        && std::time::Instant::now() < record_deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    let ended_while_held = snapshot(child);
    drop(gate);
    worker.join().unwrap();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while crate::wallet_api::gate_entry_present_for_test() && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    assert_eq!(
        fast,
        Some(VaultNativeStatus::Ok),
        "vault_work_end waited on the wallet gate instead of returning at once"
    );
    assert_eq!(ended_while_held.action, 0);
    assert_eq!(ended_while_held.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert!(
        !crate::wallet_api::gate_entry_present_for_test(),
        "the cleanup worker released the held child token"
    );
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(records.len(), 1, "one command 10 releases the held token");
    assert!(records[0].1, "command 10 runs after the Viewing lock drops");
    assert_eq!(snapshot(child).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(snapshot(child).action, 0);
    end_ticket(child);
}

#[test]
fn signing_approval_refuses_a_unified_scan_that_is_still_scanning() {
    let _guard = crate::lock_process_owner_for_test();
    crate::install_viewing_for_test(material().as_slice());
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let unified = crate::viewing_api::unified_flow::test_begin_unified(None);
    let child = credential_ticket();
    let refused = begin_with(
        child,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        unified,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
        NOW,
    );
    assert_eq!(refused.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    end_ticket(child);
    assert_eq!(crate::vault_work_end(unified), VaultNativeStatus::Ok);
}

#[test]
fn signing_approval_refuses_an_adopted_address_and_a_foreign_unified_ticket() {
    let _guard = crate::lock_process_owner_for_test();
    crate::install_viewing_for_test(material().as_slice());
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let address = crate::public_orchard_address(
        crate::selected_network(),
        &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
        [0; 11],
    )
    .unwrap();
    let unified = crate::viewing_api::unified_flow::test_begin_unified(Some(address.as_bytes()));
    assert_eq!(
        crate::viewing_api::unified_flow::adopt_address(unified),
        Ok(())
    );
    let child = credential_ticket();
    let refused = begin_with(
        child,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        unified,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
        NOW,
    );
    assert_eq!(refused.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    end_ticket(child);
    assert_eq!(crate::vault_work_end(unified), VaultNativeStatus::Ok);

    let other = crate::vault_work_begin(crate::VAULT_WORK_UNIFIED_SCAN);
    assert_ne!(other, 0);
    let child = credential_ticket();
    let refused = begin_with(
        child,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        other,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
        NOW,
    );
    assert_eq!(refused.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    end_ticket(child);
    assert_eq!(crate::vault_work_end(other), VaultNativeStatus::Ok);
}

#[test]
fn signing_approval_refuses_an_adopted_request_whose_unified_ticket_is_closing() {
    let _guard = crate::lock_process_owner_for_test();
    crate::install_viewing_for_test(material().as_slice());
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let fragment = crate::round_api::intake_tests::abi_unified_single_fragment();
    let unified = crate::viewing_api::unified_flow::test_begin_unified(Some(&fragment));
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(unified).status,
        VaultNativeStatus::Ok
    );
    let facts = FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    let cancel = crate::vault_lifecycle_event(
        crate::viewing_api::unified_flow::LIFECYCLE_UNIFIED_CANCEL,
        NOW,
        facts | crate::viewing_api::admission::VAULT_FACT_DELIBERATE,
        unified,
    );
    assert_eq!(cancel.status, VaultNativeStatus::Ok);
    let selected = crate::vault_lifecycle_event(
        crate::viewing_api::unified_flow::LIFECYCLE_UNIFIED_SELECTED,
        NOW,
        facts,
        unified,
    );
    assert_eq!(selected.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_unified_flow_snapshot(unified).phase,
        crate::viewing_api::unified_flow::UNIFIED_PHASE_CLOSING
    );
    let child = credential_ticket();
    let refused = begin_with(
        child,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        unified,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
        NOW,
    );
    assert_eq!(refused.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    end_ticket(child);
    assert_eq!(crate::vault_work_end(unified), VaultNativeStatus::Ok);
}

#[test]
fn effect_repeats_until_acknowledged_old_and_unknown_acks_are_ignored() {
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let intent = account_read_intent();
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &intent,
        &session,
    );
    assert_ne!(
        result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    let first = snapshot(ticket);
    assert_ne!(first.revision, 0);
    // Unknown acknowledgement is ignored without an error.
    let unknown = crate::vault_credential_ack_action(ticket, 0, NOW);
    assert_eq!(unknown.status, VaultNativeStatus::Ok);
    assert_ne!(snapshot(ticket).action, 0);
    // Old revision after a newer action is ignored and the effect still repeats.
    let repeat = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW, 0, 0);
    assert_ne!(
        repeat.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    let cleared = crate::vault_credential_ack_action(ticket, first.revision, NOW);
    assert_eq!(
        cleared.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert_eq!(snapshot(ticket).action, 0);
    let issued = token(ticket);
    assert_eq!(
        submit(ticket, &issued, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
    let moved = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_ROOT_READ,
        VAULT_CREDENTIAL_WORK_RESULT_LOST,
        &[],
        NOW,
    );
    assert_eq!(moved.reply, VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING);
    let current = snapshot(ticket);
    assert!(current.revision > first.revision);
    let old = crate::vault_credential_ack_action(ticket, first.revision, NOW);
    assert_eq!(old.status, VaultNativeStatus::Ok);
    assert_ne!(
        old.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    let final_ack = crate::vault_credential_ack_action(ticket, current.revision, NOW);
    assert_eq!(
        final_ack.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    end_ticket(ticket);
}

#[test]
fn failed_biometric_retirement_releases_the_reservation_before_ending() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &policy(true, 2));
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    complete_checkpoint(ticket, NOW);
    complete_policy(ticket, &policy(true, 2), NOW);
    biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED, NOW);
    assert_eq!(
        snapshot(ticket).action,
        VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC
    );
    crate::wallet_api::steps::reset_cancel_records();
    let result = work_done(
        ticket,
        VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE,
        VAULT_CREDENTIAL_WORK_RESULT_FAILED,
        &[],
        NOW,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(records.len(), 1);
    assert!(records[0].1);
    assert_eq!(
        snapshot(ticket).flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING,
        0
    );
    end_ticket(ticket);
    crate::wallet_api::reset_cleanup_test_hooks();
}

#[test]
fn enrollment_change_requires_a_fresh_credential_after_retry_or_inactivity() {
    use crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    use crate::viewing_api::lifecycle::LIFECYCLE_INACTIVE;

    for (kind, purpose) in [
        (
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        ),
        (
            VAULT_CREDENTIAL_KIND_DELETE,
            VAULT_CREDENTIAL_PURPOSE_DELETE,
        ),
        (
            VAULT_CREDENTIAL_KIND_CHANGE,
            VAULT_CREDENTIAL_PURPOSE_CURRENT,
        ),
    ] {
        for (retry, inactive) in [(false, false), (true, false), (false, true)] {
            let _guard = crate::lock_process_owner_for_test();
            let (root, _session) = open_account_wallet(NetworkId::Mainnet);
            if kind == VAULT_CREDENTIAL_KIND_UNLOCK {
                assert_eq!(call(6, [&[]; 8]).code, OK);
            }
            let (ticket, began) = begin(kind, purpose, 0, VAULT_CREDENTIAL_METHOD_PIN, &[], &[]);
            assert_eq!(began.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
            drive_to_prompt(ticket, &root, &[]);
            drive_to_counter_write(ticket, &root, NOW);
            assert_eq!(
                probe(ticket, PIN, &[], NOW).reply,
                VAULT_CREDENTIAL_OUTCOME_NONE
            );
            assert_eq!(
                complete_policy(ticket, &policy(true, 1), NOW).action,
                VAULT_CREDENTIAL_ACTION_BIOMETRIC
            );

            if inactive {
                crate::vault_lifecycle_event(
                    LIFECYCLE_INACTIVE,
                    NOW + 1,
                    VAULT_FACT_DEVICE_SAFE,
                    0,
                );
                crate::vault_lifecycle_event(
                    LIFECYCLE_ACTIVE,
                    NOW + 2,
                    FOREGROUND | VAULT_FACT_DEVICE_SAFE,
                    0,
                );
            } else if retry {
                biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_CANCELLED, NOW + 1);
                let retry = token(ticket);
                assert_eq!(
                    submit(ticket, &retry, NOW + 2).reply,
                    VAULT_CREDENTIAL_OUTCOME_NONE
                );
            }
            assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_BIOMETRIC);
            biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED, NOW + 3);
            assert_eq!(
                snapshot(ticket).action,
                VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC
            );
            let retired = work_done(
                ticket,
                VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE,
                VAULT_CREDENTIAL_WORK_RESULT_OK,
                &[],
                NOW + 4,
            );
            if retry || inactive {
                assert_eq!(retired.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
                assert_eq!(snapshot(ticket).action, 0);
                assert!(!crate::wallet_api::gate_entry_present_for_test());
            } else {
                assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
                crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 5);
            }
            end_ticket(ticket);
        }
    }
}

#[test]
fn confirmed_biometric_invalidation_retires_only_through_work_and_ends_protected_action_unavailable()
 {
    // Account reveal follows the signing policy and ends unavailable after a
    // confirmed change: no commit, no ACK, no grant, and the factor is retired
    // only through the explicit native retire action.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
        let session = selected_session();
        let mut intent = vec![0x7c; 33];
        intent[0] = 6;
        let ticket = credential_ticket();
        let result = begin_with_policy(
            ticket,
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            &intent,
            &session,
            NOW,
            VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS,
        );
        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        drive_to_prompt(ticket, &root, &policy(true, 2));
        drive_to_counter_write(ticket, &root, NOW);
        complete_counter_write(ticket, NOW);
        assert_eq!(
            probe(ticket, PIN, &[], NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            complete_checkpoint(ticket, NOW).action,
            VAULT_CREDENTIAL_ACTION_POLICY_READ
        );
        assert_eq!(
            complete_policy(ticket, &policy(true, 2), NOW).action,
            VAULT_CREDENTIAL_ACTION_BIOMETRIC
        );
        let invalidated = biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED, NOW);
        assert_eq!(invalidated.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert_eq!(
            snapshot(ticket).action,
            VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC
        );
        let retired = work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            &[],
            NOW,
        );
        assert_eq!(retired.reply, VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED);
        assert_eq!(snap.action, 0);
        assert!(!crate::wallet_api::gate_entry_present_for_test());
        let mut grant = [0u8; 32];
        assert_eq!(
            unsafe { crate::vault_credential_take_grant(ticket, grant.as_mut_ptr(), NOW) },
            VaultNativeStatus::InvalidHandle
        );
        end_ticket(ticket);
    }
    // Retrying never repeats the credential probe or extends its deadline.
    for (outcome, feedback) in [
        (
            VAULT_CREDENTIAL_BIOMETRIC_CANCELLED,
            VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED,
        ),
        (
            VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE,
            VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE,
        ),
        (
            VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT,
            VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT,
        ),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        drive_to_prompt(ticket, &root, &policy(true, 2));
        drive_to_counter_write(ticket, &root, NOW);
        complete_counter_write(ticket, NOW);
        assert_eq!(
            probe(ticket, PIN, &[], NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            complete_checkpoint(ticket, NOW).action,
            VAULT_CREDENTIAL_ACTION_POLICY_READ
        );
        assert_eq!(
            complete_policy(ticket, &policy(true, 2), NOW).action,
            VAULT_CREDENTIAL_ACTION_BIOMETRIC
        );
        let old = snapshot(ticket).revision;
        assert_eq!(
            biometric_done(ticket, outcome, NOW + 1).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
        assert_eq!(prompt(ticket).feedback, feedback);
        let retry = token(ticket);
        assert_eq!(
            biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_SUCCESS, NOW + 2).reply,
            VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION
        );
        assert_eq!(
            submit(ticket, &retry, NOW + 3).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_BIOMETRIC);
        assert_eq!(
            submit(ticket, &retry, NOW + 4).reply,
            VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION
        );
        assert_eq!(
            crate::vault_credential_biometric_done(
                ticket,
                old,
                VAULT_CREDENTIAL_BIOMETRIC_SUCCESS,
                NOW + 5
            )
            .reply,
            VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION
        );
        assert_eq!(
            biometric_done(ticket, outcome, NOW + 6).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        let next = token(ticket);
        assert_ne!(retry, next);
        assert_eq!(
            submit(ticket, &next, NOW + 300_000).reply,
            VAULT_CREDENTIAL_OUTCOME_EXPIRED
        );
        assert_eq!(snapshot(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        assert!(!crate::wallet_api::gate_entry_present_for_test());
        end_ticket(ticket);
    }
}

#[test]
fn unknown_cancel_is_absent_and_old_or_foreign_events_do_not_change_the_live_flow() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &policy(true, 2));
    let before = snapshot(ticket);
    assert_eq!(
        crate::vault_credential_cancel(0xDEAD, VAULT_CREDENTIAL_REASON_USER, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_ABSENT
    );
    assert_eq!(snapshot(ticket), before);
    assert_eq!(
        unsafe {
            crate::vault_credential_work_done(
                0xDEAD,
                VAULT_CREDENTIAL_WORK_POLICY_READ,
                VAULT_CREDENTIAL_WORK_RESULT_LOST,
                0,
                std::ptr::null(),
                0,
                NOW,
            )
        }
        .reply,
        VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION
    );
    assert_eq!(snapshot(ticket), before);
    // Wrong-phase prompt_done and biometric_done cannot advance the prompt.
    assert_eq!(
        biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_SUCCESS, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION
    );
    assert_eq!(snapshot(ticket), before);
    let _ = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    end_ticket(ticket);
}

#[test]
fn user_lock_and_wallet_invalidation_revoke_live_credential_flows() {
    // USER_LOCK revokes the flow and clears its pending secret material.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        drive_to_prompt(ticket, &root, &[]);
        let _issued = token(ticket);
        let before = snapshot(ticket);
        let facts = FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
        let locked = crate::vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW, facts, 0);
        assert_eq!(locked.status, VaultNativeStatus::Ok);
        assert_ne!(locked.ticket, 0);
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_CANCEL);
        assert_ne!(snap.revision, before.revision);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert!(
            crate::viewing_api::operation::flow_revoked_material_cleared_for_test(ticket),
            "USER_LOCK revokes root, challenge, grant, intent and session"
        );
        let mut out = [0u8; 32];
        assert_eq!(
            unsafe { crate::vault_credential_token(ticket, out.as_mut_ptr()) },
            VaultNativeStatus::InvalidHandle
        );
        let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_LOCK, NOW);
        assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        end_ticket(ticket);
    }
    // Wallet invalidation revokes an active probe flow.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        drive_to_prompt(ticket, &root, &[]);
        drive_to_counter_write(ticket, &root, NOW);
        assert!(crate::viewing_api::operation::flow_root_present_for_test(
            ticket
        ));
        let before = snapshot(ticket);
        assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_CANCEL);
        assert_ne!(snap.revision, before.revision);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert!(
            crate::viewing_api::operation::flow_revoked_material_cleared_for_test(ticket),
            "wallet invalidation revokes root, challenge, grant, intent and session"
        );
        let cancelled =
            crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_SELECTION_REPLACED, NOW);
        assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        end_ticket(ticket);
    }
}

#[test]
fn user_lock_during_held_commit_then_ack_gives_no_grant_and_locks_wallet() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    reach_account_read_commit(ticket, &root);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    crate::viewing_api::operation::test_hooks::arm_after_commit();
    let worker = std::thread::spawn(move || crate::vault_credential_step(ticket, NOW));
    crate::viewing_api::operation::test_hooks::wait_commit_reached();
    let facts = FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE;
    let locked = crate::vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW, facts, 0);
    assert_eq!(locked.status, VaultNativeStatus::Ok);
    assert_eq!(locked.reply, 0);
    assert_ne!(locked.ticket, 0);
    crate::viewing_api::operation::test_hooks::release_after_commit();
    let committed = worker.join().unwrap();
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let acked = crate::vault_credential_step(ticket, NOW);
    assert_eq!(acked.reply, VAULT_CREDENTIAL_OUTCOME_STORAGE);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_STORAGE);
    assert_eq!(snap.action, 0);
    let mut grant = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_take_grant(ticket, grant.as_mut_ptr(), NOW) },
        VaultNativeStatus::InvalidHandle
    );
    assert!(grant.iter().all(|byte| *byte == 0));
    assert!(crate::wallet_api::read_grant_token_for_test().is_none());
    end_ticket(ticket);
    let mut settled = None;
    for now in 2..64u64 {
        let _ =
            crate::vault_lifecycle_event(crate::viewing_api::lifecycle::LIFECYCLE_DRAIN, now, 0, 0);
        let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, now, facts, locked.ticket);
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
fn revoke_clears_root_intent_and_session_while_the_flow_stays_active() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    assert!(
        !crate::viewing_api::operation::flow_revoked_material_cleared_for_test(ticket),
        "root, intent and session are live before revoke"
    );
    let revoked = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW, 0, 0);
    assert_ne!(
        revoked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_CANCEL);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert!(
        crate::viewing_api::operation::flow_revoked_material_cleared_for_test(ticket),
        "revoke wipes root, intent and session before the worker cancels"
    );
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_BACKGROUND, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(ticket);
}

#[test]
fn cancel_reason_is_checked_in_root_probe_biometric_and_commit() {
    // Root work result after a revoke is refused without storing the root.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        drive_to_prompt(ticket, &root, &[]);
        let issued = token(ticket);
        assert_eq!(
            submit(ticket, &issued, NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        let before = snapshot(ticket);
        assert_eq!(before.action, VAULT_CREDENTIAL_ACTION_ROOT_READ);
        assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
        let revoked = snapshot(ticket);
        assert_eq!(revoked.action, VAULT_CREDENTIAL_ACTION_CANCEL);
        assert_ne!(revoked.revision, before.revision);
        let late = work_done_with_revision(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            revoked.revision,
            &root,
            NOW,
        );
        assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_CANCEL);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
        assert!(!crate::viewing_api::operation::flow_root_present_for_test(
            ticket
        ));
        let cancelled =
            crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_SELECTION_REPLACED, NOW);
        assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        end_ticket(ticket);
    }
    // Probe after a revoke does not reserve or advance to policy.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        drive_to_prompt(ticket, &root, &[]);
        drive_to_counter_write(ticket, &root, NOW);
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
        assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
        let late = probe(ticket, PIN, &[], NOW);
        assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
        let cancelled =
            crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_SELECTION_REPLACED, NOW);
        assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        end_ticket(ticket);
    }
    // Biometric result after a revoke with the current revision is cancelled.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        drive_to_prompt(ticket, &root, &[]);
        drive_to_counter_write(ticket, &root, NOW);
        assert_eq!(
            probe(ticket, PIN, &[], NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            complete_checkpoint(ticket, NOW).action,
            VAULT_CREDENTIAL_ACTION_POLICY_READ
        );
        assert_eq!(
            complete_policy(ticket, &policy(true, 2), NOW).action,
            VAULT_CREDENTIAL_ACTION_BIOMETRIC
        );
        assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
        let revoked = snapshot(ticket);
        assert_eq!(revoked.action, VAULT_CREDENTIAL_ACTION_CANCEL);
        let late = crate::vault_credential_biometric_done(
            ticket,
            revoked.revision,
            VAULT_CREDENTIAL_BIOMETRIC_SUCCESS,
            NOW,
        );
        assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_CANCEL);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
        let cancelled =
            crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_SELECTION_REPLACED, NOW);
        assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        end_ticket(ticket);
    }
    // Commit step after a revoke cancels instead of sending commit.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        reach_account_read_commit(ticket, &root);
        assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
        assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
        let revoked = snapshot(ticket);
        assert_eq!(revoked.action, VAULT_CREDENTIAL_ACTION_CANCEL);
        let cancelled = crate::vault_credential_step(ticket, NOW);
        assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        assert_eq!(snap.action, 0);
        end_ticket(ticket);
    }
}

#[test]
fn background_after_reserve_drops_the_late_reservation_token() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROBE);
    crate::viewing_api::operation::test_hooks::arm_after_reserve();
    let worker = std::thread::spawn(move || probe(ticket, PIN, &[], NOW));
    crate::viewing_api::operation::test_hooks::wait_reserve_reached();
    let revoked = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW, 0, 0);
    assert_ne!(
        revoked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
    crate::viewing_api::operation::test_hooks::release_after_reserve();
    let late = worker.join().unwrap();
    assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_CANCEL);
    assert!(
        !crate::wallet_api::gate_entry_present_for_test(),
        "the late reserved wallet entry is canceled"
    );
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_BACKGROUND, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(ticket);
}

#[test]
fn generation_change_during_commit_discards_the_late_commit_result() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    reach_account_read_commit(ticket, &root);
    let before = snapshot(ticket);
    assert_eq!(before.action, VAULT_CREDENTIAL_ACTION_STEP);
    crate::viewing_api::operation::test_hooks::arm_after_commit();
    let worker = std::thread::spawn(move || crate::vault_credential_step(ticket, NOW));
    crate::viewing_api::operation::test_hooks::wait_commit_reached();
    assert!(crate::viewing_api::operation::bump_generation_for_test(
        ticket
    ));
    crate::viewing_api::operation::test_hooks::release_after_commit();
    let late = worker.join().unwrap();
    assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let after = snapshot(ticket);
    assert_eq!(after.action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(
        after.revision, before.revision,
        "a generation change discards the late commit result"
    );
    assert_eq!(after.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    let _ = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    end_ticket(ticket);
}

#[test]
fn deadline_wake_during_ack_discards_the_late_ack_result() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    reach_account_read_commit(ticket, &root);
    assert_eq!(
        crate::vault_credential_step(ticket, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let before = snapshot(ticket);
    crate::viewing_api::operation::test_hooks::arm_after_ack();
    let worker = std::thread::spawn(move || crate::vault_credential_step(ticket, NOW));
    crate::viewing_api::operation::test_hooks::wait_ack_reached();
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, 0, 0);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    crate::viewing_api::operation::test_hooks::release_after_ack();
    let late = worker.join().unwrap();
    assert_eq!(late.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let after = snapshot(ticket);
    assert_eq!(after.action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(after.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_ne!(
        after.revision, before.revision,
        "the deadline wake reissues the ACK action"
    );
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Acknowledge,
        crate::wallet_api::steps::STEP_STALE,
        0,
        &[],
    );
    let timed_out = crate::vault_credential_step(ticket, DEADLINE);
    assert_eq!(timed_out.reply, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.action, 0);
    end_ticket(ticket);
}

#[test]
fn work_done_after_deadline_expires_at_policy_and_biometric_retirement() {
    // Policy work arriving at the deadline expires.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        drive_to_prompt(ticket, &root, &[]);
        drive_to_counter_write(ticket, &root, NOW);
        assert_eq!(
            probe(ticket, PIN, &[], NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            complete_checkpoint(ticket, NOW).action,
            VAULT_CREDENTIAL_ACTION_POLICY_READ
        );
        let expired = work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            &policy(true, 2),
            DEADLINE,
        );
        assert_eq!(expired.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
        assert_eq!(snap.action, 0);
        end_ticket(ticket);
    }
    // Biometric retirement work arriving at the deadline expires.
    {
        let _guard = crate::lock_process_owner_for_test();
        let (root, _session, ticket) = selected_account_read_flow();
        drive_to_prompt(ticket, &root, &[]);
        drive_to_counter_write(ticket, &root, NOW);
        assert_eq!(
            probe(ticket, PIN, &[], NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            complete_checkpoint(ticket, NOW).action,
            VAULT_CREDENTIAL_ACTION_POLICY_READ
        );
        assert_eq!(
            complete_policy(ticket, &policy(true, 2), NOW).action,
            VAULT_CREDENTIAL_ACTION_BIOMETRIC
        );
        assert_eq!(
            biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED, NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE
        );
        assert_eq!(
            snapshot(ticket).action,
            VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC
        );
        let expired = work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            &[],
            DEADLINE,
        );
        assert_eq!(expired.reply, VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED);
        assert_eq!(snap.action, 0);
        end_ticket(ticket);
    }
}

#[test]
fn probe_refuses_present_identity_that_differs_from_admission() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let (ticket, result) = begin(
        VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &account_read_intent(),
        &session,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert!(crate::viewing_api::operation::flip_admission_identity_for_test(ticket));
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    let refused = probe(ticket, PIN, &[], NOW);
    assert_eq!(refused.reply, VAULT_CREDENTIAL_OUTCOME_DENIED);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_DENIED);
    assert_eq!(snap.action, 0);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(crate::viewing_api::operation::flow_secrets_cleared_for_test(ticket));
    end_ticket(ticket);
}

#[test]
fn unknown_cancel_after_sent_commit_is_cleanup_uncertain() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    reach_account_read_commit(ticket, &root);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        crate::wallet_api::steps::STEP_STORAGE,
        0,
        &[0],
    );
    let retried = crate::vault_credential_step(ticket, NOW);
    assert_eq!(retried.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Cancel,
        crate::wallet_api::steps::STEP_OK,
        0,
        &[3],
    );
    let cancelled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.action, 0);
    end_ticket(ticket);
}

fn biometric_success_after_revoke_does_not_advance(
    name: &str,
    event: u32,
    facts: u32,
    reason: u32,
) {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(true, 2), NOW).action,
        VAULT_CREDENTIAL_ACTION_BIOMETRIC
    );
    let before = snapshot(ticket);
    let revoked = crate::vault_lifecycle_event(event, NOW, facts, 0);
    assert_eq!(revoked.status, VaultNativeStatus::Ok, "{name}");
    let current = snapshot(ticket);
    assert_eq!(current.action, VAULT_CREDENTIAL_ACTION_CANCEL, "{name}");
    assert_ne!(current.revision, before.revision, "{name}");
    let late = crate::vault_credential_biometric_done(
        ticket,
        current.revision,
        VAULT_CREDENTIAL_BIOMETRIC_SUCCESS,
        NOW,
    );
    assert_eq!(
        late.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED,
        "{name} must not advance after revoke"
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_CANCEL, "{name}");
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_NONE, "{name}");
    let cancelled = crate::vault_credential_cancel(ticket, reason, NOW);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(ticket);
}

#[test]
fn biometric_success_after_background_with_current_revision_does_not_advance() {
    biometric_success_after_revoke_does_not_advance(
        "background",
        LIFECYCLE_BACKGROUND,
        0,
        VAULT_CREDENTIAL_REASON_BACKGROUND,
    );
}

#[test]
fn biometric_success_after_lock_with_current_revision_does_not_advance() {
    biometric_success_after_revoke_does_not_advance(
        "lock",
        crate::viewing_api::lifecycle::LIFECYCLE_LOCK_NOW,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
        VAULT_CREDENTIAL_REASON_LOCK,
    );
}

#[test]
fn step_event_purpose_matrix_drives_policy_root_prompt_and_cancel_for_every_kind() {
    let _guard = crate::lock_process_owner_for_test();
    let (_root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    type MatrixCase = (u32, u32, u32, Vec<u8>, Vec<u8>, Vec<u8>);
    let cases: [MatrixCase; 5] = [
        (
            VAULT_CREDENTIAL_KIND_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            Vec::new(),
            Vec::new(),
            vec![1, 1],
        ),
        (
            VAULT_CREDENTIAL_KIND_DELETE,
            VAULT_CREDENTIAL_PURPOSE_DELETE,
            VAULT_CREDENTIAL_PURPOSE_DELETE,
            Vec::new(),
            Vec::new(),
            vec![0, 1],
        ),
        (
            VAULT_CREDENTIAL_KIND_SETUP,
            VAULT_CREDENTIAL_PURPOSE_SET,
            VAULT_CREDENTIAL_PURPOSE_SET,
            Vec::new(),
            Vec::new(),
            Vec::new(),
        ),
        (
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            signing_intent(),
            vec![1; 8],
            vec![1, 1],
        ),
        (
            VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            {
                let mut intent = account_read_intent();
                intent[0] = 6;
                intent
            },
            vec![1; 8],
            vec![0, 1],
        ),
    ];
    for (kind, purpose, expected_prompt, intent, _case_session, _policy_bytes) in cases {
        let session = if matches!(
            kind,
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
        ) {
            session.clone()
        } else {
            Vec::new()
        };
        let parent = match kind {
            VAULT_CREDENTIAL_KIND_SETUP => setup_parent(),
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL => signing_parent(),
            _ => 0,
        };
        let (ticket, result) = begin(
            kind,
            purpose,
            parent,
            VAULT_CREDENTIAL_METHOD_PIN,
            &intent,
            &session,
        );
        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE, "begin {kind}");
        assert_eq!(
            snapshot(ticket).action,
            VAULT_CREDENTIAL_ACTION_PROMPT,
            "prompt action {kind}"
        );
        assert_eq!(prompt(ticket).purpose, expected_prompt, "prompt {kind}");
        assert_eq!(prompt(ticket).feedback, VAULT_CREDENTIAL_FEEDBACK_NONE);
        ack(ticket);
        let issued = token(ticket);
        assert_eq!(issued.len(), 32);
        let closed =
            crate::vault_credential_prompt_done(ticket, VAULT_CREDENTIAL_PROMPT_DONE_CANCEL, NOW);
        assert_eq!(
            closed.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED,
            "prompt_done cancel {kind}"
        );
        assert_eq!(snapshot(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).action, 0);
        end_ticket(ticket);
        if parent != 0 {
            end_ticket(parent);
        }
    }
}

fn start_signing_child_holding_wallet_token() -> (u64, u64) {
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    let session = selected_session();
    let parent = signing_parent();
    let child = credential_ticket();
    let result = begin_with(
        child,
        VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL,
        VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
        parent,
        VAULT_CREDENTIAL_METHOD_PIN,
        &signing_intent(),
        &session,
        NOW,
    );
    assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(child, &root, &policy(false, 1));
    drive_to_counter_write(child, &root, NOW);
    assert_eq!(
        probe(child, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(child).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    assert!(crate::wallet_api::gate_entry_present_for_test());
    (parent, child)
}

fn start_account_read_flow_holding_wallet_token() -> u64 {
    let (root, _session, ticket) = selected_account_read_flow();
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_POLICY_READ);
    assert!(crate::wallet_api::gate_entry_present_for_test());
    ticket
}

#[test]
fn ending_own_ticket_never_waits_for_the_wallet_gate_and_releases_the_held_token() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = start_account_read_flow_holding_wallet_token();
    crate::wallet_api::steps::reset_cancel_records();
    let gate = crate::wallet_api::transition_gate().unwrap();
    let (sender, receiver) = std::sync::mpsc::channel();
    let worker = std::thread::spawn(move || {
        let _ = sender.send(crate::vault_work_end(ticket));
    });
    let fast = receiver
        .recv_timeout(std::time::Duration::from_millis(300))
        .ok();
    let record_deadline = std::time::Instant::now() + std::time::Duration::from_millis(500);
    while crate::wallet_api::steps::cancel_records_for_test().is_empty()
        && std::time::Instant::now() < record_deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    let ended_while_held = snapshot(ticket);
    assert_ne!(
        ended_while_held.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING,
        0
    );
    let slot_ticket = crate::vault_work_begin(crate::VAULT_WORK_CREDENTIAL);
    assert_ne!(slot_ticket, 0);
    let refused = crate::viewing_api::protected::vault_protected_begin(
        slot_ticket,
        crate::viewing_api::protected::VAULT_PROTECTED_INTENT_INSPECT,
        NOW + 1,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
    );
    assert_eq!(
        refused.reply,
        crate::viewing_api::protected::VAULT_PROTECTED_OUTCOME_BUSY,
        "slot must refuse while an ended credential release is still running"
    );
    let _ = crate::vault_work_end(slot_ticket);
    drop(gate);
    worker.join().unwrap();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while crate::wallet_api::gate_entry_present_for_test() && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    assert_eq!(fast, Some(VaultNativeStatus::Ok));
    assert_eq!(ended_while_held.action, 0);
    assert_eq!(ended_while_held.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(records.len(), 1);
    assert!(records[0].1);
}

#[test]
fn ending_ticket_with_dropped_grant_never_waits_for_the_wallet_gate() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    finish_account_read_credential(ticket, &root, NOW);
    let expected = crate::wallet_api::read_grant_token_for_test()
        .expect("completed account flow left its read grant in the wallet");
    crate::wallet_api::steps::reset_cancel_records();
    let gate = crate::wallet_api::transition_gate().unwrap();
    let (sender, receiver) = std::sync::mpsc::channel();
    let worker = std::thread::spawn(move || {
        let _ = sender.send(crate::vault_work_end(ticket));
    });
    let fast = receiver
        .recv_timeout(std::time::Duration::from_millis(300))
        .ok();
    let record_deadline = std::time::Instant::now() + std::time::Duration::from_millis(500);
    while crate::wallet_api::steps::cancel_records_for_test().is_empty()
        && std::time::Instant::now() < record_deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    drop(gate);
    worker.join().unwrap();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while crate::wallet_api::read_grant_token_for_test().is_some()
        && std::time::Instant::now() < deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    assert_eq!(fast, Some(VaultNativeStatus::Ok));
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].0.as_slice(), expected.as_slice());
    assert!(records[0].1);
    assert!(crate::wallet_api::read_grant_token_for_test().is_none());
}

#[test]
fn cleanup_worker_start_failure_and_panic_report_cleanup_uncertain() {
    for panic in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let (parent, child) = start_signing_child_holding_wallet_token();
        crate::wallet_api::reset_cleanup_test_hooks();
        crate::wallet_api::steps::reset_cancel_records();
        if panic {
            crate::wallet_api::panic_next_cleanup_worker();
        } else {
            crate::wallet_api::fail_next_cleanup_spawn();
        }
        assert_eq!(crate::vault_work_end(parent), VaultNativeStatus::Ok);
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        while snapshot(child).outcome != VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
            && std::time::Instant::now() < deadline
        {
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
        let terminal = snapshot(child);
        assert_eq!(terminal.action, 0, "panic={panic}");
        assert_eq!(
            terminal.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING,
            0,
            "panic={panic}: a failed start or panic leaves no running worker"
        );
        assert_eq!(
            terminal.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
            "panic={panic}: a failed start or worker panic is cleanup uncertainty"
        );
        assert!(
            crate::wallet_api::steps::cancel_records_for_test().is_empty(),
            "panic={panic}: no command 10 ran on a failed or panicked worker"
        );
        crate::wallet_api::reset_cleanup_test_hooks();
    }
}

#[test]
fn ending_parent_after_commit_retry_does_not_report_clean_cancel_early() {
    let _guard = crate::lock_process_owner_for_test();
    let (parent, child) = start_signing_child_holding_wallet_token();
    assert_eq!(
        complete_policy(child, &policy(false, 1), NOW).action,
        VAULT_CREDENTIAL_ACTION_STEP
    );
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        crate::wallet_api::steps::STEP_STORAGE,
        0,
        &[0],
    );
    let retried = crate::vault_credential_step(child, NOW);
    assert_eq!(retried.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(child).action, VAULT_CREDENTIAL_ACTION_STEP);
    crate::wallet_api::steps::reset_cancel_records();
    let gate = crate::wallet_api::transition_gate().unwrap();
    let (sender, receiver) = std::sync::mpsc::channel();
    let worker = std::thread::spawn(move || {
        let _ = sender.send(crate::vault_work_end(parent));
    });
    let fast = receiver
        .recv_timeout(std::time::Duration::from_millis(300))
        .ok();
    let record_deadline = std::time::Instant::now() + std::time::Duration::from_millis(500);
    while crate::wallet_api::steps::cancel_records_for_test().is_empty()
        && std::time::Instant::now() < record_deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    let first = snapshot(child);
    drop(gate);
    worker.join().unwrap();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while crate::wallet_api::gate_entry_present_for_test() && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    assert_eq!(fast, Some(VaultNativeStatus::Ok));
    assert_ne!(
        first.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED,
        "a sent commit must not report a clean cancel before the release settles"
    );
    assert_eq!(first.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    assert_ne!(
        first.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING,
        0,
        "the provisional outcome is marked as release pending"
    );
    let settle_deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while snapshot(child).outcome != VAULT_CREDENTIAL_OUTCOME_CANCELLED
        && std::time::Instant::now() < settle_deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    let final_snap = snapshot(child);
    assert_eq!(final_snap.action, 0);
    assert_eq!(final_snap.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    assert_eq!(
        final_snap.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED,
        "the real command 10 Unchanged answer after a sent commit corrects the outcome"
    );
}

#[test]
fn ending_ticket_during_worker_cancel_uses_the_workers_final_answer() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = start_account_read_flow_holding_wallet_token();
    crate::wallet_api::steps::reset_cancel_records();
    crate::viewing_api::operation::test_hooks::arm_before_cancel_wallet();
    let worker = std::thread::spawn(move || {
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW)
    });
    crate::viewing_api::operation::test_hooks::wait_before_cancel_wallet_reached();
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    crate::wallet_api::steps::set_next_cleanup_cancel_reply(
        crate::wallet_api::steps::STEP_OK,
        0,
        &[2],
    );
    crate::viewing_api::operation::test_hooks::release_before_cancel_wallet();
    let finished = worker.join().unwrap();
    assert_eq!(finished.reply, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while snapshot(ticket).outcome != VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
        && std::time::Instant::now() < deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    let snap = snapshot(ticket);
    assert_eq!(snap.action, 0);
    assert_eq!(snap.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(crate::wallet_api::steps::cancel_records_for_test().len(), 1);
    crate::wallet_api::reset_cleanup_test_hooks();
}

#[test]
fn cleanup_release_pending_with_a_free_gate_retries_off_main_and_succeeds() {
    let _guard = crate::lock_process_owner_for_test();
    let (parent, child) = start_signing_child_holding_wallet_token();
    crate::wallet_api::reset_cleanup_test_hooks();
    crate::wallet_api::steps::reset_cancel_records();
    crate::wallet_api::steps::set_next_cleanup_cancel_reply(
        crate::wallet_api::steps::STEP_PENDING,
        0,
        &[],
    );
    let started = std::time::Instant::now();
    assert_eq!(crate::vault_work_end(parent), VaultNativeStatus::Ok);
    assert!(
        started.elapsed() < std::time::Duration::from_millis(300),
        "vault_work_end waited for a PENDING cleanup reply"
    );
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while crate::wallet_api::gate_entry_present_for_test() && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(records.len(), 2, "one PENDING and one real command 10");
    assert!(records.iter().all(|record| record.1));
    assert_eq!(snapshot(child).outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    crate::wallet_api::reset_cleanup_test_hooks();
}

#[test]
fn retry_delay_marks_the_next_ack_step_due_now_while_deadline_is_298s_away() {
    let _guard = crate::lock_process_owner_for_test();
    crate::round_api::freeze_elapsed_time_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    reach_account_read_commit(ticket, &root);
    let commit = crate::vault_credential_step(ticket, NOW + 2_000);
    assert_eq!(commit.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(commit.wake_ms, 298_000);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(
        snap.retry_delay_ms, 0,
        "the ACK STEP is due at once although the deadline is 298 s away"
    );
    let acknowledged = crate::vault_credential_step(ticket, NOW + 2_000);
    assert_eq!(acknowledged.reply, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
    end_ticket(ticket);

    let (root, _session, ticket) = selected_account_read_flow();
    reach_account_read_commit(ticket, &root);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        crate::wallet_api::steps::STEP_STORAGE,
        0,
        &[0],
    );
    let held = crate::vault_credential_step(ticket, NOW + 2_000);
    assert_eq!(held.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(held.wake_ms, 10);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(snap.retry_delay_ms, 10);
    let _ = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 2_010, 0, 0);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(snap.retry_delay_ms, 0, "WAKE consumes the retry hold");
    let cancelled =
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 2_010);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    end_ticket(ticket);
}

#[test]
fn late_ack_wake_at_deadline_is_due_at_once_and_step_ends_the_flow() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    reach_account_read_commit(ticket, &root);
    let committed = crate::vault_credential_step(ticket, NOW + 2_000);
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, 0, 0);
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert_eq!(
        wake.wake_ms, 0,
        "a late ACK at the deadline is due at once and sets no retry timer"
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_STEP);
    assert_eq!(snap.retry_delay_ms, 0);
    assert_eq!(snap.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    let finished = crate::vault_credential_step(ticket, DEADLINE);
    assert_ne!(finished.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let end = snapshot(ticket);
    assert_eq!(end.action, 0);
    assert_ne!(end.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    end_ticket(ticket);
}

#[test]
fn ack_pending_before_deadline_obeys_retry_delay_until_the_flow_ends() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    reach_account_read_commit(ticket, &root);
    let committed = crate::vault_credential_step(ticket, NOW + 2_000);
    assert_eq!(committed.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let mut now = DEADLINE - 5;
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Acknowledge,
        crate::wallet_api::steps::STEP_PENDING,
        0,
        &[],
    );
    let mut pending_seen = false;
    for _ in 0..8 {
        let snap = snapshot(ticket);
        if snap.action == 0 && snap.outcome != VAULT_CREDENTIAL_OUTCOME_NONE {
            break;
        }
        if snap.retry_delay_ms > 0 {
            now = now.saturating_add(snap.retry_delay_ms);
            let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, now, 0, 0);
            assert_eq!(wake.status, VaultNativeStatus::Ok);
        } else {
            let result = crate::vault_credential_step(ticket, now);
            if !pending_seen {
                assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
                pending_seen = true;
            }
        }
    }
    assert!(
        pending_seen,
        "the first ACK answered PENDING before the deadline"
    );
    let end = snapshot(ticket);
    assert_eq!(end.action, 0, "the flow ends within the limited WAKE loop");
    assert_ne!(end.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(end.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    end_ticket(ticket);
}

#[test]
fn deadline_passing_while_a_credential_repeat_waits_ends_the_flow() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    reach_account_read_commit(ticket, &root);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        crate::wallet_api::steps::STEP_STORAGE,
        0,
        &[0],
    );
    let retried = crate::vault_credential_step(ticket, DEADLINE - 5);
    assert_eq!(retried.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_STEP);
    assert!(snapshot(ticket).retry_delay_ms > 0);
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE + 5, 0, 0);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_CREDENTIAL_ACTION_CANCEL);
    assert_eq!(
        snap.retry_delay_ms, 0,
        "WAKE at the deadline releases the hold"
    );
    let cancelled =
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, DEADLINE + 5);
    assert_eq!(cancelled.reply, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
    let end = snapshot(ticket);
    assert_eq!(end.action, 0);
    assert_eq!(end.outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED);
    end_ticket(ticket);
}

#[test]
fn second_cancel_while_a_release_runs_keeps_the_workers_real_outcome() {
    let _guard = crate::lock_process_owner_for_test();
    crate::wallet_api::reset_cleanup_test_hooks();
    let ticket = start_account_read_flow_holding_wallet_token();
    crate::wallet_api::steps::reset_cancel_records();
    crate::viewing_api::operation::test_hooks::arm_before_cancel_wallet();
    let worker = std::thread::spawn(move || {
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW)
    });
    crate::viewing_api::operation::test_hooks::wait_before_cancel_wallet_reached();
    let second = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW);
    assert_eq!(
        second.reply, VAULT_CREDENTIAL_OUTCOME_NONE,
        "a second cancel while the first release runs must not end the flow"
    );
    let during = snapshot(ticket);
    assert!(
        during.retry_delay_ms > 0,
        "a running release reports a retry delay while pending"
    );
    assert_eq!(
        crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + during.retry_delay_ms, 0, 0).wake_ms,
        during.retry_delay_ms,
        "the pending release wake matches the snapshot retry delay"
    );
    assert_eq!(during.outcome, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_ne!(
        during.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING,
        0,
        "the running release marks the outcome as not final"
    );
    crate::wallet_api::steps::set_next_cleanup_cancel_reply(
        crate::wallet_api::steps::STEP_OK,
        0,
        &[2],
    );
    crate::viewing_api::operation::test_hooks::release_before_cancel_wallet();
    let first = worker.join().unwrap();
    assert_eq!(first.reply, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while snapshot(ticket).outcome != VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
        && std::time::Instant::now() < deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    let end = snapshot(ticket);
    assert_eq!(end.action, 0);
    assert_eq!(end.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    assert_eq!(end.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    crate::wallet_api::reset_cleanup_test_hooks();
    end_ticket(ticket);
}

#[test]
fn ended_unlock_keeps_cancelled_after_a_clean_biometric_retry_release() {
    let _guard = crate::lock_process_owner_for_test();
    crate::wallet_api::reset_cleanup_test_hooks();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let ticket = credential_ticket();
    let began = begin_with_policy(
        ticket,
        VAULT_CREDENTIAL_KIND_UNLOCK,
        VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        NOW,
        0,
    );
    assert_eq!(began.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(true, 1), NOW).action,
        VAULT_CREDENTIAL_ACTION_BIOMETRIC
    );
    crate::wallet_api::steps::reset_cancel_records();
    assert_eq!(
        biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_CANCELLED, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    crate::viewing_api::operation::test_hooks::arm_before_cancel_wallet();
    let worker = std::thread::spawn(move || {
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW)
    });
    crate::viewing_api::operation::test_hooks::wait_before_cancel_wallet_reached();
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let during = snapshot(ticket);
    assert_eq!(during.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(during.action, 0);
    assert_ne!(
        during.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING,
        0,
        "the cancelled unlock waits for its clean release"
    );
    crate::wallet_api::steps::set_next_cleanup_cancel_reply(
        crate::wallet_api::steps::STEP_OK,
        0,
        &[0],
    );
    crate::viewing_api::operation::test_hooks::release_before_cancel_wallet();
    let finished = worker.join().unwrap();
    assert_eq!(finished.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while snapshot(ticket).flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING != 0
        && std::time::Instant::now() < deadline
    {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    let end = snapshot(ticket);
    assert_eq!(
        end.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED,
        "a clean retry release never replaces the ended flow's cancellation"
    );
    assert_eq!(end.action, 0);
    assert_eq!(end.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    crate::wallet_api::reset_cleanup_test_hooks();
}

#[test]
fn wake_only_driver_past_deadline_ends_the_credential_flow() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _session, ticket) = selected_account_read_flow();
    reach_account_read_commit(ticket, &root);
    crate::wallet_api::steps::set_next_reply(
        crate::wallet_api::steps::TestStep::Commit,
        crate::wallet_api::steps::STEP_STORAGE,
        0,
        &[0],
    );
    let mut now = DEADLINE - 5;
    let mut pending_seen = false;
    let mut ended = false;
    for _ in 0..16 {
        let snap = snapshot(ticket);
        if snap.action == 0
            && snap.outcome != VAULT_CREDENTIAL_OUTCOME_NONE
            && snap.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING == 0
        {
            ended = true;
            break;
        }
        if snap.retry_delay_ms > 0 {
            now = now.saturating_add(snap.retry_delay_ms);
            let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, now, 0, 0);
            assert_eq!(wake.status, VaultNativeStatus::Ok);
        } else {
            match snap.action {
                VAULT_CREDENTIAL_ACTION_STEP => {
                    let result = crate::vault_credential_step(ticket, now);
                    if !pending_seen {
                        assert_eq!(result.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
                        pending_seen = true;
                    }
                }
                VAULT_CREDENTIAL_ACTION_CANCEL => {
                    let _ =
                        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, now);
                }
                other => panic!("unexpected credential action in WAKE driver: {other}"),
            }
        }
    }
    assert!(
        ended,
        "the credential flow must end inside the WAKE-only driver"
    );
    assert!(pending_seen, "the commit retry ran before the deadline");
    let end = snapshot(ticket);
    assert_eq!(end.action, 0);
    assert_eq!(end.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    assert_eq!(
        end.outcome, VAULT_CREDENTIAL_OUTCOME_EXPIRED,
        "the repeated commit ended expired at the deadline"
    );
    end_ticket(ticket);
}

fn wait_credential_controlled_attempt() {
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
fn credential_ended_clean_release_reports_delay_wake_and_clears_with_new_revision() {
    let _guard = crate::lock_process_owner_for_test();
    let _control = crate::wallet_api::release::control::arm();
    let ticket = start_account_read_flow_holding_wallet_token();
    assert!(crate::wallet_api::gate_entry_present_for_test());
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let pending = snapshot(ticket);
    assert_eq!(pending.action, 0);
    assert_eq!(pending.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_ne!(pending.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    assert!(pending.retry_delay_ms > 0);
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + pending.retry_delay_ms, 0, 0);
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    assert_eq!(wake.wake_ms, pending.retry_delay_ms);
    assert_eq!(
        crate::vault_credential_ack_action(ticket, pending.revision, NOW).status,
        VaultNativeStatus::Ok
    );
    assert!(
        crate::wallet_api::release::control::run_job_with(
            crate::wallet_api::release::control::Attempt::Unchanged
        ),
        "the ended cleanup job was pending"
    );
    let settled = snapshot(ticket);
    assert_eq!(
        settled.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED,
        "clean answer keeps the same outcome"
    );
    assert_eq!(settled.action, 0);
    assert_eq!(settled.retry_delay_ms, 0);
    assert_eq!(settled.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    assert!(
        settled.revision > pending.revision,
        "clearing the flag raises a new revision even with the same outcome"
    );
    let effect = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + pending.retry_delay_ms, 0, 0);
    assert_ne!(
        effect.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_CREDENTIAL,
        0
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
}

#[test]
fn credential_panic_inside_cancel_release_ends_uncertain_and_clears_flag() {
    let _guard = crate::lock_process_owner_for_test();
    let _silence = crate::wallet_api::release::control::PanicSilencer::new();
    let _control = crate::wallet_api::release::control::arm();
    let ticket = start_account_read_flow_holding_wallet_token();
    assert!(crate::wallet_api::gate_entry_present_for_test());
    let mut event = crate::wallet_api::release::control::spawn_call(move || {
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW)
    });
    wait_credential_controlled_attempt();
    crate::wallet_api::release::control::supply_and_step(
        crate::wallet_api::release::control::Attempt::Panic,
    );
    let result = event
        .try_finish()
        .expect("controlled event finished")
        .expect("guarded result");
    assert_eq!(result.status, VaultNativeStatus::Internal);
    let terminal = snapshot(ticket);
    assert_eq!(terminal.action, 0);
    assert_eq!(terminal.outcome, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(terminal.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    assert_eq!(terminal.retry_delay_ms, 0);
    assert!(
        !crate::viewing_api::operation::active_for_test(),
        "the panicked flow must end and release the owner for a new flow"
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    end_ticket(ticket);
}

#[test]
fn cancel_during_paused_unlock_retry_release_ends_cancelled_not_prompt() {
    let _guard = crate::lock_process_owner_for_test();
    crate::wallet_api::reset_cleanup_test_hooks();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let ticket = credential_ticket();
    let began = begin_with_policy(
        ticket,
        VAULT_CREDENTIAL_KIND_UNLOCK,
        VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
        NOW,
        0,
    );
    assert_eq!(began.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    complete_counter_write(ticket, NOW);
    assert_eq!(
        probe(ticket, PIN, &[], NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        complete_checkpoint(ticket, NOW).action,
        VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    assert_eq!(
        complete_policy(ticket, &policy(true, 1), NOW).action,
        VAULT_CREDENTIAL_ACTION_BIOMETRIC
    );
    assert_eq!(
        biometric_done(ticket, VAULT_CREDENTIAL_BIOMETRIC_CANCELLED, NOW).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_CREDENTIAL_ACTION_PROMPT);
    crate::viewing_api::operation::test_hooks::arm_before_cancel_wallet();
    let worker = std::thread::spawn(move || {
        crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW)
    });
    crate::viewing_api::operation::test_hooks::wait_before_cancel_wallet_reached();
    let canceled = crate::vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, NOW + 1);
    assert_eq!(
        canceled.reply, VAULT_CREDENTIAL_OUTCOME_NONE,
        "the cancel is remembered while the unlock retry release runs"
    );
    assert_ne!(
        snapshot(ticket).flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING,
        0
    );
    crate::wallet_api::steps::set_next_cleanup_cancel_reply(
        crate::wallet_api::steps::STEP_OK,
        0,
        &[0],
    );
    crate::viewing_api::operation::test_hooks::release_before_cancel_wallet();
    let finished = worker.join().unwrap();
    assert_eq!(finished.reply, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    let end = snapshot(ticket);
    assert_eq!(end.action, 0);
    assert_eq!(end.outcome, VAULT_CREDENTIAL_OUTCOME_CANCELLED);
    assert_eq!(end.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, 0);
    crate::wallet_api::reset_cleanup_test_hooks();
    end_ticket(ticket);
}

#[test]
fn corrupt_custody_document_and_root_read_report_custody_corrupt_while_io_failure_stays_storage() {
    let _guard = crate::lock_process_owner_for_test();
    let (root, _current) = open_seeded_wallet(NetworkId::Mainnet);

    // 1. ROOT_READ status and malformed-bytes classification.
    for (label, status, payload, expected) in [
        (
            "unreadable",
            VAULT_CREDENTIAL_WORK_RESULT_UNREADABLE,
            Vec::new(),
            VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT,
        ),
        (
            "mismatch",
            VAULT_CREDENTIAL_WORK_RESULT_MISMATCH,
            Vec::new(),
            VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT,
        ),
        (
            "malformed-root-bytes",
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            vec![0xffu8; 64],
            VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT,
        ),
        (
            "lost",
            VAULT_CREDENTIAL_WORK_RESULT_LOST,
            Vec::new(),
            VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING,
        ),
        (
            "uncertain",
            VAULT_CREDENTIAL_WORK_RESULT_UNCERTAIN,
            Vec::new(),
            VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
        ),
        (
            "storage-failed",
            VAULT_CREDENTIAL_WORK_RESULT_FAILED,
            Vec::new(),
            VAULT_CREDENTIAL_OUTCOME_STORAGE,
        ),
    ] {
        let (ticket, began) = begin(
            VAULT_CREDENTIAL_KIND_DELETE,
            VAULT_CREDENTIAL_PURPOSE_DELETE,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            &[],
            &[],
        );
        assert_eq!(began.reply, VAULT_CREDENTIAL_OUTCOME_NONE, "{label}");
        drive_to_prompt(ticket, &root, &[]);
        let issued = token(ticket);
        assert_eq!(
            submit(ticket, &issued, NOW).reply,
            VAULT_CREDENTIAL_OUTCOME_NONE,
            "{label}"
        );
        assert_eq!(
            snapshot(ticket).action,
            VAULT_CREDENTIAL_ACTION_ROOT_READ,
            "{label}"
        );
        let done = work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_ROOT_READ,
            status,
            &payload,
            NOW,
        );
        assert_eq!(done.reply, expected, "{label}");
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, expected, "{label}");
        assert_eq!(snap.action, 0, "{label}");
        let _ = crate::vault_credential_ack_action(ticket, snap.revision, NOW);
        end_ticket(ticket);
    }

    // 2. Offset-12 wallets.bin corruption returns CORRUPT from command 8 and
    // VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT from reserve/probe without charging attempts.
    let original = crate::storage::with_wallet(|files| Ok(files.document()?.unwrap().to_vec()))
        .expect("seeded wallet document");
    let mut corrupted = original.clone();
    corrupted[12] ^= 1;
    crate::storage::with_wallet(|files| files.set_test_file("wallets.bin", &corrupted)).unwrap();
    let validate_clock = crate::wallet_api::steps::clock_bytes(NOW, &[1u8; 16]);
    assert_eq!(
        call(8, [&root, &[], &[], &[], &[], &validate_clock, &[], &[]]).code,
        crate::wallet_api::CORRUPT
    );

    let (ticket, began) = begin(
        VAULT_CREDENTIAL_KIND_DELETE,
        VAULT_CREDENTIAL_PURPOSE_DELETE,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        &[],
        &[],
    );
    assert_eq!(began.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    drive_to_prompt(ticket, &root, &[]);
    drive_to_counter_write(ticket, &root, NOW);
    let probed = probe(ticket, PIN, &[], NOW);
    assert_eq!(probed.reply, VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT);
    assert_eq!(snap.action, 0);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    let _ = crate::vault_credential_ack_action(ticket, snap.revision, NOW);
    end_ticket(ticket);

    // Uncertain storage stays fail-closed STORAGE even with a corrupted file on disk.
    crate::storage::with_wallet(|files| {
        files.latch_uncertainty();
        files.set_test_file("wallets.bin", &[0u8; 12])
    })
    .unwrap();
    assert_eq!(
        call(8, [&root, &[], &[], &[], &[], &validate_clock, &[], &[]]).code,
        crate::wallet_api::STORAGE
    );
    crate::storage::with_wallet(|files| {
        files.set_test_file("wallets.bin", &original)?;
        files.reconcile_authenticated();
        Ok(())
    })
    .unwrap();
}
