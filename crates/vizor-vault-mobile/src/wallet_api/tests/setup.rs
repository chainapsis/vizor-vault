use super::*;
use crate::viewing_api::lifecycle::{
    LIFECYCLE_BACKGROUND, LIFECYCLE_DETACHED, LIFECYCLE_LOCK_NOW, LIFECYCLE_WAKE,
};
use crate::viewing_api::setup_flow::*;
use crate::viewing_api::word_borrow::*;

const NOW: u64 = 1_000_000;
const FOREGROUND: u32 = crate::VAULT_FACT_FOREGROUND;
const AUTH: [u8; 32] = [7u8; 32];

fn setup_ticket() -> u64 {
    let ticket = crate::vault_work_begin(crate::VAULT_WORK_SETUP);
    assert_ne!(ticket, 0, "setup work registration");
    ticket
}

fn credential_ticket() -> u64 {
    let ticket = crate::vault_work_begin(crate::VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0, "credential work registration");
    ticket
}

fn snapshot(ticket: u64) -> VaultSetupSnapshot {
    crate::vault_setup_snapshot(ticket)
}

fn wait_for_addition_flag(ticket: u64, flag: u32) -> VaultSetupSnapshot {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    loop {
        let snap = snapshot(ticket);
        if snap.flags & flag != 0 || std::time::Instant::now() >= deadline {
            return snap;
        }
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
}

fn begin(ticket: u64, mode: u32, now_ms: u64) -> VaultLifecycleResult {
    crate::storage::ensure_test_wallet_storage();
    crate::vault_setup_begin(ticket, mode, now_ms, FOREGROUND)
}

fn begin_create() -> u64 {
    let ticket = setup_ticket();
    let result = begin(ticket, VAULT_SETUP_MODE_CREATE, NOW);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_ne!(
        result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    assert_eq!(result.ticket, ticket);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_CHOICE);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_PROMPT);
    assert_eq!(snap.revision, 1);
    ticket
}

fn begin_restore() -> u64 {
    let ticket = setup_ticket();
    let result = begin(ticket, VAULT_SETUP_MODE_RESTORE, NOW);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.reply, VAULT_SETUP_OUTCOME_NONE);
    ticket
}

fn ack(ticket: u64) -> VaultLifecycleResult {
    let snap = snapshot(ticket);
    crate::vault_setup_ack(ticket, snap.revision)
}

fn action_with(
    ticket: u64,
    command: u32,
    revision: u32,
    value: u64,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    crate::vault_setup_action(ticket, command, revision, value, now_ms, facts)
}

fn action(ticket: u64, command: u32, value: u64, now_ms: u64) -> VaultLifecycleResult {
    let snap = snapshot(ticket);
    action_with(ticket, command, snap.revision, value, now_ms, FOREGROUND)
}

fn choose_method(
    ticket: u64,
    child: u64,
    method: u32,
    biometrics: bool,
    now_ms: u64,
) -> VaultLifecycleResult {
    let params = ((method - 1) & 0x3) | if biometrics { 0x4 } else { 0 };
    let facts = FOREGROUND | (params << 17);
    let snap = snapshot(ticket);
    action_with(
        ticket,
        VAULT_SETUP_COMMAND_CHOOSE_METHOD,
        snap.revision,
        child,
        now_ms,
        facts,
    )
}

fn child_done(
    parent: u64,
    child: u64,
    outcome: u32,
    authorization: Option<[u8; 32]>,
    now_ms: u64,
) -> VaultLifecycleResult {
    crate::viewing_api::setup_flow::child_finished_for_test(
        parent,
        child,
        outcome,
        authorization,
        now_ms,
    )
    .expect("child belongs to this setup parent")
}

fn work(ticket: u64) -> (u32, u32, Vec<u8>) {
    let value = crate::vault_setup_work(ticket);
    assert_eq!(value.status, VaultNativeStatus::Ok, "work status");
    let work_kind = value.work;
    let revision = value.revision;
    let data = value.bytes.data;
    let len = value.bytes.len;
    let mut bytes = Vec::new();
    if !data.is_null() {
        // SAFETY: the ABI returned an owned buffer of `len` bytes.
        bytes = unsafe { std::slice::from_raw_parts(data, len) }.to_vec();
        // SAFETY: free the exact returned allocation once.
        unsafe {
            crate::vault_mobile_free(crate::VaultMobileBuffer { data, len });
        }
    }
    (work_kind, revision, bytes)
}

fn work_done_with_revision(
    ticket: u64,
    work_kind: u32,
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
        crate::vault_setup_work_done(
            ticket,
            work_kind,
            status,
            revision,
            ptr,
            bytes.len(),
            now_ms,
        )
    }
}

fn work_done(
    ticket: u64,
    work_kind: u32,
    status: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    work_done_with_revision(
        ticket,
        work_kind,
        status,
        snapshot(ticket).revision,
        bytes,
        now_ms,
    )
}

fn erased(ticket: u64, cause: u32, clean: bool, now_ms: u64) -> VaultLifecycleResult {
    let snap = snapshot(ticket);
    crate::vault_setup_erased(ticket, snap.revision, cause, u8::from(clean), now_ms)
}

fn words_for_create(ticket: u64, now_ms: u64) -> Vec<u8> {
    let result = action(ticket, VAULT_SETUP_COMMAND_REVEAL_WORDS, 0, now_ms);
    assert_eq!(result.reply, VAULT_SETUP_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_WORDS_READY);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    let (kind, _, bytes) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_DRAFT_WORDS);
    assert_eq!(bytes.len(), 48);
    // A second read of the same borrow is refused.
    let second = crate::vault_setup_work(ticket);
    assert_eq!(second.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(second.work, VAULT_SETUP_WORK_NONE);
    // SAFETY: free the exact returned empty allocation if any.
    if !second.bytes.data.is_null() {
        unsafe { crate::vault_mobile_free(second.bytes) };
    }
    let done = work_done(
        ticket,
        VAULT_SETUP_WORK_DRAFT_WORDS,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        now_ms,
    );
    assert_eq!(done.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, 0);
    bytes
}

fn drive_to_words(ticket: u64, now_ms: u64) -> (u64, Vec<u8>) {
    let child = credential_ticket();
    let chosen = choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, now_ms);
    assert_eq!(chosen.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CREDENTIAL);
    let finished = child_done(ticket, child, 1, Some(AUTH), now_ms);
    assert_eq!(finished.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_INTRODUCTION);
    // SAFETY: child ticket is no longer owned by a live flow.
    assert_eq!(crate::vault_work_end(child), VaultNativeStatus::Ok);
    let words = words_for_create(ticket, now_ms);
    (child, words)
}

fn quiz_packet(ticket: u64, now_ms: u64) -> Vec<u8> {
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_QUIZ_READY);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    let (kind, _, packet) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_QUIZ_CHOICES);
    assert_eq!(packet.len(), 22);
    let second = crate::vault_setup_work(ticket);
    assert_eq!(second.status, VaultNativeStatus::InvalidHandle);
    if !second.bytes.data.is_null() {
        // SAFETY: free the exact returned empty allocation if any.
        unsafe { crate::vault_mobile_free(second.bytes) };
    }
    let done = work_done(
        ticket,
        VAULT_SETUP_WORK_QUIZ_CHOICES,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        now_ms,
    );
    assert_eq!(done.reply, VAULT_SETUP_OUTCOME_NONE);
    packet
}

fn option_word(packet: &[u8], position: usize) -> u16 {
    let offset = 12 + position * 2;
    u16::from_be_bytes([packet[offset], packet[offset + 1]])
}

fn word_at(words: &[u8], index: usize) -> u16 {
    u16::from_be_bytes([words[index * 2], words[index * 2 + 1]])
}

fn correct_position(packet: &[u8], words: &[u8]) -> u64 {
    let index = packet[2] as usize;
    let answer = word_at(words, index);
    (0..5)
        .find(|position| option_word(packet, *position) == answer)
        .expect("answer is among the choices") as u64
}

fn release_words(ticket: u64, now_ms: u64) -> Vec<u8> {
    let result = action(ticket, VAULT_SETUP_COMMAND_ADVANCE_WORDS, 0, now_ms);
    assert_eq!(result.reply, VAULT_SETUP_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_SECRET_ERASE);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_WORDS_READY);
    // The erase is the first owed effect and the next step is closed until
    // native reports the actual erasure.
    assert_ne!(
        result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let early = action(ticket, VAULT_SETUP_COMMAND_BEGIN_QUIZ, 0, now_ms);
    assert_eq!(early.reply, VAULT_SETUP_OUTCOME_INVALID_REQUEST);
    let done = erased(ticket, SETUP_CAUSE_NONE, true, now_ms);
    assert_eq!(done.reply, VAULT_SETUP_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_WORDS_READY);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_WORDS_RELEASED, 0);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_PROMPT);
    let quiz = action(ticket, VAULT_SETUP_COMMAND_BEGIN_QUIZ, 0, now_ms);
    assert_eq!(quiz.reply, VAULT_SETUP_OUTCOME_NONE);
    quiz_packet(ticket, now_ms)
}

fn drive_to_quiz(ticket: u64, now_ms: u64) -> (Vec<u8>, Vec<u8>) {
    let (_, words) = drive_to_words(ticket, now_ms);
    let packet = release_words(ticket, now_ms);
    (words, packet)
}

fn choose_quiz_feedback(
    ticket: u64,
    position: u64,
    correct: bool,
    now_ms: u64,
) -> VaultLifecycleResult {
    let before = snapshot(ticket);
    let chosen = action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, position, now_ms);
    assert_eq!(
        chosen.reply,
        if correct {
            VAULT_SETUP_OUTCOME_CHOICE_CORRECT
        } else {
            VAULT_SETUP_OUTCOME_CHOICE_WRONG
        }
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_QUIZ_READY);
    assert_eq!(snap.round, before.round);
    assert_eq!(
        snap.revision, before.revision,
        "feedback keeps the revision"
    );
    assert_eq!(snap.action, before.action, "feedback keeps the choices");
    assert_eq!(
        snap.feedback,
        if correct {
            VAULT_SETUP_FEEDBACK_QUIZ_CORRECT
        } else {
            VAULT_SETUP_FEEDBACK_QUIZ_WRONG
        }
    );
    assert_ne!(
        snap.flags & VAULT_SETUP_FLAG_BORROW_OPEN,
        0,
        "feedback keeps the current read open"
    );
    chosen
}

fn advance_quiz_and_erase(
    ticket: u64,
    cause: u32,
    clean: bool,
    now_ms: u64,
) -> VaultLifecycleResult {
    let advanced = action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, now_ms);
    assert_eq!(advanced.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_SECRET_ERASE);
    let done = erased(ticket, cause, clean, now_ms);
    if clean && matches!(cause, SETUP_CAUSE_NONE) {
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_NONE);
    }
    done
}

fn answer_all_quiz(ticket: u64, words: &[u8], mut packet: Vec<u8>, now_ms: u64) {
    for question in 0..24 {
        let snap = snapshot(ticket);
        assert_eq!(
            snap.phase, VAULT_SETUP_PHASE_QUIZ_READY,
            "question {question}"
        );
        assert_eq!(snap.round, question + 1);
        let answer = correct_position(&packet, words);
        let chosen = choose_quiz_feedback(ticket, answer, true, now_ms);
        assert_eq!(chosen.reply, VAULT_SETUP_OUTCOME_CHOICE_CORRECT);
        let done = advance_quiz_and_erase(ticket, SETUP_CAUSE_NONE, true, now_ms);
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_NONE);
        if question == 23 {
            assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CONFIRMED);
        } else {
            packet = quiz_packet(ticket, now_ms);
        }
    }
}

fn start_save(ticket: u64, now_ms: u64, biometrics: bool) -> u32 {
    let save = action(ticket, VAULT_SETUP_COMMAND_SAVE, 0, now_ms);
    assert_eq!(save.reply, VAULT_SETUP_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_SAVING);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    assert_eq!(snap.saving_revision, snap.revision);
    let _ = biometrics;
    snap.saving_revision
}

fn prepare_through_quiz(ticket: u64, now_ms: u64) {
    let child = credential_ticket();
    assert_eq!(
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, now_ms).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(
        child_done(ticket, child, 1, Some(AUTH), now_ms).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let words = words_for_create(ticket, now_ms);
    let packet = release_words(ticket, now_ms);
    answer_all_quiz(ticket, &words, packet, now_ms);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CONFIRMED);
    let _ = crate::vault_work_end(child);
}

fn drive_save_to_stage(ticket: u64, now_ms: u64) -> u32 {
    start_save(ticket, now_ms, false);
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        now_ms,
    );
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_STAGE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[0x11u8; 32],
        now_ms,
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    snap.revision
}

fn assert_internal_lifecycle(result: VaultLifecycleResult) {
    assert_eq!(result.status, VaultNativeStatus::Internal);
    assert_eq!(result.reply, VAULT_SETUP_OUTCOME_STORAGE);
}

#[test]
fn panic_wrapper_contains_begin_panic() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::setup_flow::arm_setup_panic_for_test();
    assert_internal_lifecycle(crate::vault_setup_begin(0, 0, 0, 0));
}

#[test]
fn panic_wrapper_contains_snapshot_panic() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::setup_flow::arm_setup_panic_for_test();
    let snap = snapshot(1);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_STORAGE);
    assert_eq!(snap.refusal, VAULT_SETUP_REFUSAL_STORAGE);
    assert_eq!(snap.action, 0);
}

#[test]
fn panic_wrapper_contains_ack_panic() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::setup_flow::arm_setup_panic_for_test();
    assert_internal_lifecycle(crate::vault_setup_ack(0, 0));
}

#[test]
fn panic_wrapper_contains_action_panic() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::setup_flow::arm_setup_panic_for_test();
    assert_internal_lifecycle(crate::vault_setup_action(0, 0, 0, 0, 0, 0));
}

#[test]
fn panic_wrapper_contains_token_panic() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::setup_flow::arm_setup_panic_for_test();
    assert_eq!(
        unsafe { crate::vault_setup_token(0, std::ptr::null_mut()) },
        VaultNativeStatus::Internal
    );
}

#[test]
fn panic_wrapper_contains_submit_panic() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::setup_flow::arm_setup_panic_for_test();
    assert_internal_lifecycle(unsafe {
        crate::vault_setup_submit(0, std::ptr::null(), 0, std::ptr::null(), 0, 0)
    });
}

#[test]
fn panic_wrapper_contains_erased_panic() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::setup_flow::arm_setup_panic_for_test();
    assert_internal_lifecycle(crate::vault_setup_erased(0, 0, 0, 0, 0));
}

#[test]
fn panic_wrapper_contains_work_panic() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::setup_flow::arm_setup_panic_for_test();
    let value = crate::vault_setup_work(0);
    assert_eq!(value.status, VaultNativeStatus::Internal);
    assert_eq!(value.work, VAULT_SETUP_WORK_NONE);
    assert!(value.bytes.data.is_null());
}

#[test]
fn panic_wrapper_contains_work_done_panic() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::setup_flow::arm_setup_panic_for_test();
    assert_internal_lifecycle(unsafe {
        crate::vault_setup_work_done(0, 0, 0, 0, std::ptr::null(), 0, 0)
    });
}

#[test]
fn panic_wrapper_contains_effects_done_panic() {
    let _guard = crate::lock_process_owner_for_test();
    crate::viewing_api::setup_flow::arm_setup_panic_for_test();
    assert_internal_lifecycle(crate::vault_setup_effects_done(0, 0, 0));
}

#[test]
fn many_wakes_after_a_passed_deadline_do_not_spin_or_set_a_one_ms_wake() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    let _commit_revision = drive_save_to_stage(ticket, NOW);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    let deadline = NOW + 300_000;
    let first = crate::vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FOREGROUND, 0);
    assert_ne!(
        first.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    assert_ne!(first.wake_ms, 1, "no 1 ms wake for a passed deadline");
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    let revision = snap.revision;
    for step in 1..20u64 {
        let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, deadline + step, FOREGROUND, 0);
        assert_ne!(wake.wake_ms, 1, "no 1 ms wake at step {step}");
        assert_eq!(
            snapshot(ticket).revision,
            revision,
            "repeated wakes do not bump an awaiting terminal action"
        );
    }
}

#[test]
fn ended_ticket_with_a_live_real_credential_child_drains_the_claim_first() {
    let _guard = crate::lock_process_owner_for_test();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let _root = call(0, [&[]; 8]).extra;
    let ticket = begin_create();
    let child = credential_ticket();
    assert_eq!(
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW + 1).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let begun = real_credential_begin(
        child,
        crate::viewing_api::VAULT_CREDENTIAL_KIND_SETUP,
        crate::viewing_api::VAULT_CREDENTIAL_PURPOSE_SET,
        ticket,
        NOW + 1,
    );
    assert_eq!(
        begun.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(
        real_credential_snapshot(child).outcome,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_CANCELLED,
        "ending the parent drains its live child claim"
    );
    let _ = crate::vault_work_end(child);
    let next = begin_create();
    assert_eq!(snapshot(next).phase, VAULT_SETUP_PHASE_CHOICE);
    let _ = crate::vault_work_end(next);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn choose_method_facts_do_not_clash_with_known_facts() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    let snap = snapshot(ticket);
    let params = ((VAULT_SETUP_METHOD_PASSWORD - 1) & 0x3) | 0x4;
    let facts = FOREGROUND | crate::VAULT_FACT_DELIBERATE | (params << 17);
    let chosen = action_with(
        ticket,
        VAULT_SETUP_COMMAND_CHOOSE_METHOD,
        snap.revision,
        child,
        NOW,
        facts,
    );
    assert_eq!(chosen.reply, VAULT_SETUP_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_CREDENTIAL);
    assert_eq!(snap.method, VAULT_SETUP_METHOD_PASSWORD);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_BIOMETRICS, 0);
    let _ = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
    let _ = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 2);
    let _ = crate::vault_work_end(child);
    let _ = crate::vault_work_end(ticket);
    // An unknown fact bit outside the known mask and the parameter bits is
    // still refused rather than read as parameters.
    let ticket = begin_create();
    let child = credential_ticket();
    let snap = snapshot(ticket);
    let refused = action_with(
        ticket,
        VAULT_SETUP_COMMAND_CHOOSE_METHOD,
        snap.revision,
        child,
        NOW,
        FOREGROUND | (1 << 20),
    );
    assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_INVALID_REQUEST);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CHOICE);
}

#[test]
fn begin_states_are_explicit_and_invalid_tickets_are_refused() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let snap = snapshot(ticket);
    assert_eq!(snap.mode, VAULT_SETUP_MODE_CREATE);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_NONE);
    let debug = format!("{snap:?}");
    assert!(!debug.contains("012345"));
    // Unknown ticket reads as absent, and a second begin while active is busy.
    assert_eq!(snapshot(ticket + 1000).phase, 0);
    let busy = begin(setup_ticket(), VAULT_SETUP_MODE_CREATE, NOW);
    assert_eq!(busy.reply, VAULT_SETUP_OUTCOME_BUSY);
    // Invalid inputs.
    assert_eq!(
        begin(0, VAULT_SETUP_MODE_CREATE, NOW).status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        begin(setup_ticket(), 9, NOW).status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        crate::vault_setup_begin(setup_ticket(), VAULT_SETUP_MODE_CREATE, NOW, 0).status,
        VaultNativeStatus::InvalidInput
    );
    // The foreign ack above was ignored; the flow is still alive.
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CHOICE);
    // A stale action revision changes nothing.
    let stale = action_with(
        ticket,
        VAULT_SETUP_COMMAND_REVEAL_WORDS,
        99,
        0,
        NOW,
        FOREGROUND,
    );
    assert_eq!(stale.reply, VAULT_SETUP_OUTCOME_STALE);
    assert_eq!(snapshot(ticket).revision, 1);
}

#[test]
fn effect_repeats_until_the_exact_revision_is_acknowledged() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW, 0, 0);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    // Old and foreign acknowledgements are ignored and keep the effect.
    assert_ne!(
        crate::vault_setup_ack(ticket, 0).dirty_owners
            & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    assert_eq!(
        crate::vault_setup_ack(ticket + 500, 1).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_PROMPT);
    let acknowledged = ack(ticket);
    assert_eq!(
        acknowledged.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    assert_eq!(snapshot(ticket).action, 0);
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW, 0, 0);
    assert_eq!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
}

#[test]
fn credential_child_cancel_returns_to_choice_and_allows_another_child() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let first = credential_ticket();
    let chosen = choose_method(ticket, first, VAULT_SETUP_METHOD_PIN, false, NOW);
    assert_eq!(chosen.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CREDENTIAL);
    let cancelled = child_done(ticket, first, 5, None, NOW);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_CHOICE);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_PROMPT);
    assert_eq!(snap.method, VAULT_SETUP_METHOD_PIN);
    // A new child may start after the cancelled one.
    let second = credential_ticket();
    let chosen = choose_method(ticket, second, VAULT_SETUP_METHOD_PASSWORD, false, NOW + 1);
    assert_eq!(chosen.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CREDENTIAL);
    assert_eq!(snapshot(ticket).method, VAULT_SETUP_METHOD_PASSWORD);
    let finished = child_done(ticket, second, 1, Some(AUTH), NOW + 1);
    assert_eq!(finished.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_INTRODUCTION);
    let _ = crate::vault_work_end(first);
    let _ = crate::vault_work_end(second);
}

#[test]
fn credential_child_failures_end_with_their_explicit_outcome() {
    let _guard = crate::lock_process_owner_for_test();
    for (outcome, expected_outcome, refusal) in [
        (
            7u32,
            VAULT_SETUP_OUTCOME_STORAGE,
            VAULT_SETUP_REFUSAL_STORAGE,
        ),
        (12, VAULT_SETUP_OUTCOME_EXPIRED, VAULT_SETUP_REFUSAL_EXPIRED),
        (
            14,
            VAULT_SETUP_OUTCOME_UNAVAILABLE,
            VAULT_SETUP_REFUSAL_UNAVAILABLE,
        ),
        (
            16,
            VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
            VAULT_SETUP_REFUSAL_STORAGE,
        ),
    ] {
        let ticket = begin_create();
        let child = credential_ticket();
        assert_eq!(
            choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let result = child_done(ticket, child, outcome, None, NOW);
        assert_eq!(result.reply, expected_outcome, "outcome {outcome}");
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, expected_outcome);
        assert_eq!(snap.refusal, refusal);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
        let _ = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 1);
        let _ = crate::vault_work_end(child);
        let _ = crate::vault_work_end(ticket);
    }
}

#[test]
fn completed_child_without_a_valid_grant_returns_to_the_choice() {
    let _guard = crate::lock_process_owner_for_test();
    for grant in [None, Some([0u8; 32])] {
        let ticket = begin_create();
        let child = credential_ticket();
        assert_eq!(
            choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let result = child_done(ticket, child, 1, grant, NOW);
        assert_eq!(result.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CHOICE);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        assert_eq!(
            crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 1).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let _ = crate::vault_work_end(child);
        let _ = crate::vault_work_end(ticket);
    }
}

#[test]
fn back_rewinds_only_the_same_choice_at_the_new_revision() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    assert_eq!(
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let rewound = action(ticket, VAULT_SETUP_COMMAND_BACK, 0, NOW);
    assert_eq!(rewound.reply, VAULT_SETUP_OUTCOME_REWOUND);
    let snap = snapshot(ticket);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_CREDENTIAL_REWOUND, 0);
    // A mismatched resubmission is refused, the same one resumes.
    let mismatch = choose_method(ticket, child, VAULT_SETUP_METHOD_PASSWORD, false, NOW);
    assert_eq!(mismatch.reply, VAULT_SETUP_OUTCOME_INVALID_REQUEST);
    let resumed = choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    assert_eq!(resumed.reply, VAULT_SETUP_OUTCOME_NONE);
    // The resubmitted attempt is a fresh confirmation and may rewind again.
    let again = action(ticket, VAULT_SETUP_COMMAND_BACK, 0, NOW);
    assert_eq!(again.reply, VAULT_SETUP_OUTCOME_REWOUND);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CREDENTIAL);
    let _ = crate::vault_work_end(child);
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn words_borrow_is_consumed_once_and_blocks_the_next_borrow_until_erasure() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (_, words) = drive_to_words(ticket, NOW);
    assert_eq!(words.len(), 48);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_WORDS_READY);
    let _ = release_words(ticket, NOW);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_QUIZ_READY);
    // The quiz packet moved to native in work(); Rust keeps no copy.
    assert_eq!(
        crate::viewing_api::setup_flow::retained_secret_lengths_for_test(ticket)
            .unwrap()
            .0,
        0
    );
}

fn exhaust_quiz_and_reread_words() -> u64 {
    let ticket = begin_create();
    let (words, packet) = drive_to_quiz(ticket, NOW);
    let correct = correct_position(&packet, &words);
    let wrong = (correct + 1) % 5;
    // First wrong answer: feedback first, same question, two tries left.
    choose_quiz_feedback(ticket, wrong, false, NOW);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_QUIZ_READY);
    assert_eq!(snap.round, 1);
    assert_eq!(snap.tries_left, 2);
    advance_quiz_and_erase(ticket, SETUP_CAUSE_NONE, true, NOW);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_QUIZ_READY);
    assert_eq!(snap.round, 1);
    assert_eq!(snap.tries_left, 2);
    let packet = quiz_packet(ticket, NOW);
    let wrong = (correct_position(&packet, &words) + 1) % 5;
    choose_quiz_feedback(ticket, wrong, false, NOW);
    advance_quiz_and_erase(ticket, SETUP_CAUSE_NONE, true, NOW);
    let packet = quiz_packet(ticket, NOW);
    let wrong = (correct_position(&packet, &words) + 1) % 5;
    choose_quiz_feedback(ticket, wrong, false, NOW);
    advance_quiz_and_erase(ticket, SETUP_CAUSE_NONE, true, NOW);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_EXHAUSTED);
    assert_eq!(snap.tries_left, 0);
    // Show words again returns to the same phrase with a fresh borrow.
    let again = action(ticket, VAULT_SETUP_COMMAND_SHOW_WORDS_AGAIN, 0, NOW);
    assert_eq!(again.reply, VAULT_SETUP_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_WORDS_READY);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
    let (kind, _, reread) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_DRAFT_WORDS);
    assert!(reread == words, "the same draft words are shown again");
    ticket
}

#[test]
fn exhausted_quiz_restarts_at_word_one_after_second_words_handoff() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = exhaust_quiz_and_reread_words();
    let done = work_done(
        ticket,
        VAULT_SETUP_WORK_DRAFT_WORDS,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    assert_eq!(done.reply, VAULT_SETUP_OUTCOME_NONE);
    // Requires ADVANCE_WORDS, confirmed erasure, BEGIN_QUIZ and fresh choices.
    let _ = release_words(ticket, NOW);
    let restarted = snapshot(ticket);
    assert_eq!(restarted.phase, VAULT_SETUP_PHASE_QUIZ_READY);
    assert_eq!(restarted.round, 1);
    assert_eq!(restarted.tries_left, 3);
    assert_eq!(restarted.flags & VAULT_SETUP_FLAG_WORDS_RELEASED, 0);
}

#[test]
fn wrong_quiz_answer_retries_same_question_with_fewer_tries_and_exhaustion_returns_to_words() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = exhaust_quiz_and_reread_words();
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW).reply,
        VAULT_SETUP_OUTCOME_CANCELLED
    );
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CANCELLED);
}

#[test]
fn quiz_feedback_keeps_revision_and_read_until_advance_then_changes_once() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (words, packet) = drive_to_quiz(ticket, NOW);
    let before = snapshot(ticket);
    let correct = correct_position(&packet, &words);
    let wrong = (correct + 1) % 5;
    choose_quiz_feedback(ticket, wrong, false, NOW);
    let feedback = snapshot(ticket);
    assert_eq!(feedback.revision, before.revision);
    assert_eq!(feedback.round, 1);
    assert_eq!(feedback.tries_left, 2);
    assert_eq!(feedback.feedback, VAULT_SETUP_FEEDBACK_QUIZ_WRONG);
    assert_no_setup_work(ticket);
    // A second choose during feedback is refused; the read stays open.
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, correct, NOW).reply,
        VAULT_SETUP_OUTCOME_INVALID_REQUEST
    );
    let advanced = action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW);
    assert_eq!(advanced.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_ne!(snapshot(ticket).revision, before.revision);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_SECRET_ERASE);
    assert_eq!(
        erased(ticket, SETUP_CAUSE_NONE, true, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let packet = quiz_packet(ticket, NOW);
    let correct = correct_position(&packet, &words);
    let before_correct = snapshot(ticket);
    choose_quiz_feedback(ticket, correct, true, NOW);
    let feedback = snapshot(ticket);
    assert_eq!(feedback.revision, before_correct.revision);
    assert_eq!(feedback.round, 1);
    assert_eq!(feedback.tries_left, 2);
    assert_eq!(feedback.feedback, VAULT_SETUP_FEEDBACK_QUIZ_CORRECT);
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(
        erased(ticket, SETUP_CAUSE_NONE, true, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let next = snapshot(ticket);
    assert_eq!(next.phase, VAULT_SETUP_PHASE_QUIZ_READY);
    assert_eq!(next.round, 2);
    assert_eq!(next.tries_left, 2);
}

#[test]
fn cover_during_quiz_feedback_resumes_the_next_challenge_without_replaying_choose() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (words, packet) = drive_to_quiz(ticket, NOW);
    let correct = correct_position(&packet, &words);
    let wrong = (correct + 1) % 5;
    choose_quiz_feedback(ticket, wrong, false, NOW);
    let snap = snapshot(ticket);
    let suspended_revision = snap.revision;
    let _ = setup_suspend(ticket, NOW + 1);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_SECRET_ERASE);
    assert_eq!(
        erased(ticket, SETUP_CAUSE_NONE, true, NOW + 2).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let _ = setup_resume(ticket, NOW + 3);
    let resumed = action_with(
        ticket,
        VAULT_SETUP_COMMAND_RESUME_DISPLAY,
        suspended_revision,
        0,
        NOW + 4,
        FOREGROUND,
    );
    assert_eq!(resumed.reply, VAULT_SETUP_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_QUIZ_READY);
    assert_eq!(snap.round, 1);
    assert_eq!(snap.tries_left, 2);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    let (kind, _, next_packet) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_QUIZ_CHOICES);
    assert_eq!(next_packet.len(), 22);
    assert_eq!(
        next_packet[1], 5,
        "resume increments the challenge generation"
    );
    assert_eq!(
        work_done(
            ticket,
            VAULT_SETUP_WORK_QUIZ_CHOICES,
            VAULT_SETUP_WORK_RESULT_OK,
            &[],
            NOW + 4,
        )
        .reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    // A fresh answer is accepted after the resume; choose was never replayed.
    let next_wrong = (correct_position(&next_packet, &words) + 1) % 5;
    choose_quiz_feedback(ticket, next_wrong, false, NOW + 5);
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW + 5).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(
        erased(ticket, SETUP_CAUSE_NONE, true, NOW + 5).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_QUIZ_READY);
    assert_eq!(snap.round, 1);
    assert_eq!(snap.tries_left, 1);
}

#[test]
fn unknown_release_handle_before_commit_is_clean() {
    // Unknown grant release handle is clean when no commit ran.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[3],
            NOW + 2,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        let snap = snapshot(ticket);
        assert_eq!(snap.cleanup, 0);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    }
    // Unknown staged handle before COMMIT is clean as well.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        let _commit_revision = drive_save_to_stage(ticket, NOW);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_RELEASE);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[3],
            NOW + 2,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        let snap = snapshot(ticket);
        assert_eq!(snap.cleanup, 0);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    }
}

#[test]
fn capture_and_screenshot_have_their_own_outcomes_and_accept_a_native_wipe_once() {
    // A clean capture wipe started by native is accepted without a Rust erase order.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (_words, _packet) = drive_to_quiz(ticket, NOW);
        let revision = snapshot(ticket).revision;
        let captured = crate::vault_setup_erased(ticket, revision, SETUP_CAUSE_CAPTURE, 1, NOW + 1);
        assert_eq!(captured.reply, VAULT_SETUP_OUTCOME_SCREEN_CAPTURE);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_SCREEN_CAPTURE);
        assert_eq!(snap.refusal, VAULT_SETUP_REFUSAL_SCREEN_CAPTURE);
        assert_eq!(snap.cleanup, 1);
        assert_eq!(snap.quiz_end, SETUP_CAUSE_CAPTURE);
        assert_eq!(snap.flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
        crate::vault_api::assert_draft_empty_for_test();
        // The self-started wipe is accepted exactly once.
        let again = crate::vault_setup_erased(ticket, revision, SETUP_CAUSE_CAPTURE, 1, NOW + 2);
        assert_eq!(again.reply, VAULT_SETUP_OUTCOME_STALE);
        let seen = drive_terminal_releases(ticket, NOW + 3);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
    }
    // An unclean screenshot/exposure report keeps its own outcome and marks cleanup uncertain.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (_, _) = drive_to_words(ticket, NOW);
        let revision = snapshot(ticket).revision;
        let exposed = crate::vault_setup_erased(ticket, revision, SETUP_CAUSE_EXPOSURE, 0, NOW + 1);
        assert_eq!(exposed.reply, VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE);
        assert_eq!(snap.refusal, VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE);
        assert_eq!(snap.cleanup, 2);
        crate::vault_api::assert_draft_empty_for_test();
    }
}

#[test]
fn pending_release_retries_with_backoff_and_one_grace_budget_after_a_sleep_gap() {
    // A sleep gap past the cleanup deadline gets one 10 s grace budget, with
    // the same revision on the late attempt and no wake for the passed deadline.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let (kind, revision, token) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(token.as_slice(), &AUTH);
        let pending = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_PENDING,
            revision,
            &[],
            NOW + 1,
        );
        assert_eq!(pending.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        assert_eq!(pending.wake_ms, 10, "first PENDING back-off is 10 ms");
        assert_eq!(
            crate::vault_work_faults() & (1 << crate::VAULT_WORK_SETUP),
            0
        );
        // The process slept past the cleanup deadline: one late attempt is
        // announced with the same revision, and no wake is set for it.
        let before = snapshot(ticket);
        let late = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 200_000, FOREGROUND, 0);
        assert_ne!(
            late.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0
        );
        assert_eq!(late.wake_ms, 0, "no wake for a passed deadline");
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        assert_eq!(
            snap.revision, before.revision,
            "late attempt keeps revision"
        );
        let (kind, revision, token) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(token.as_slice(), &AUTH);
        assert_eq!(revision, before.revision);
        let pending = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_PENDING,
            revision,
            &[],
            NOW + 200_000,
        );
        assert_eq!(pending.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        assert_eq!(
            pending.wake_ms, 20,
            "back-off doubles inside the grace budget"
        );
        assert_eq!(
            crate::vault_work_faults() & (1 << crate::VAULT_WORK_SETUP),
            0,
            "sleep gap is not a fault while the new budget runs"
        );
        // A second gap inside that budget does not renew it; the final
        // attempt is announced first and a PENDING answer at its end latches.
        let final_attempt =
            crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 210_000, FOREGROUND, 0);
        assert_eq!(final_attempt.wake_ms, 0);
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        assert_eq!(snap.revision, before.revision);
        let (kind, revision, token) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(token.as_slice(), &AUTH);
        assert_eq!(revision, before.revision);
        let expired = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_PENDING,
            revision,
            &[],
            NOW + 210_000,
        );
        assert_eq!(expired.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        assert_eq!(snap.cleanup, 2);
        assert_ne!(
            crate::vault_work_faults() & (1 << crate::VAULT_WORK_SETUP),
            0
        );
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    }
    // Without a sleep gap, the original 120 s budget still latches at its end.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW);
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        let pending = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_PENDING,
            revision,
            &[],
            NOW + 119_000,
        );
        assert_eq!(pending.wake_ms, 10);
        let before = snapshot(ticket);
        let retried = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 119_010, FOREGROUND, 0);
        assert_ne!(
            retried.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0
        );
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_ne!(revision, before.revision);
        let ended = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_PENDING,
            revision,
            &[],
            NOW + 120_000,
        );
        assert_eq!(ended.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        let snap = snapshot(ticket);
        assert_eq!(snap.cleanup, 2);
        assert_ne!(
            crate::vault_work_faults() & (1 << crate::VAULT_WORK_SETUP),
            0
        );
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    }
}

#[test]
fn cleanup_wake_at_deadline_while_retry_is_ahead_announces_attempt_and_ends() {
    for &(grace, offset) in &[(false, 0u64), (false, 3), (true, 0), (true, 5)] {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let (kind, revision, token) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(token.as_slice(), &AUTH);
        let deadline;
        let wake_at;
        let expected_revision;
        if !grace {
            deadline = NOW + 120_000;
            wake_at = deadline + offset;
            expected_revision = revision;
            let pending = work_done_with_revision(
                ticket,
                kind,
                VAULT_SETUP_WORK_RESULT_PENDING,
                revision,
                &[],
                NOW + 119_995,
            );
            assert_eq!(pending.reply, VAULT_SETUP_OUTCOME_CANCELLED);
            assert_eq!(pending.wake_ms, 5, "wake is the approaching deadline");
        } else {
            // Reach the one 10 s grace budget after a sleep gap.
            let pending = work_done_with_revision(
                ticket,
                kind,
                VAULT_SETUP_WORK_RESULT_PENDING,
                revision,
                &[],
                NOW + 1,
            );
            assert_eq!(pending.wake_ms, 10);
            let late = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 200_000, FOREGROUND, 0);
            assert_eq!(late.wake_ms, 0);
            let (kind, revision, token) = work(ticket);
            assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
            assert_eq!(token.as_slice(), &AUTH);
            let pending = work_done_with_revision(
                ticket,
                kind,
                VAULT_SETUP_WORK_RESULT_PENDING,
                revision,
                &[],
                NOW + 200_000,
            );
            assert_eq!(pending.wake_ms, 20, "grace budget starts");
            // A retry near the end lands after the grace deadline.
            let near_end =
                crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 209_999, FOREGROUND, 0);
            assert_ne!(
                near_end.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
                0
            );
            let (kind, revision, token) = work(ticket);
            assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
            assert_eq!(token.as_slice(), &AUTH);
            let pending = work_done_with_revision(
                ticket,
                kind,
                VAULT_SETUP_WORK_RESULT_PENDING,
                revision,
                &[],
                NOW + 209_999,
            );
            assert_eq!(pending.reply, VAULT_SETUP_OUTCOME_CANCELLED);
            deadline = NOW + 210_000;
            wake_at = deadline + offset;
            expected_revision = revision;
        }
        let attempted = crate::vault_lifecycle_event(LIFECYCLE_WAKE, wake_at, FOREGROUND, 0);
        assert_ne!(
            attempted.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0,
            "grace={grace} offset={offset}: the retry or deadline due enters follow"
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK, "grace={grace}");
        assert_eq!(
            snap.revision, expected_revision,
            "grace={grace} offset={offset}"
        );
        let (kind, revision, token) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(token.as_slice(), &AUTH);
        assert_eq!(revision, expected_revision);
        let ended = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_PENDING,
            revision,
            &[],
            wake_at,
        );
        assert_eq!(
            ended.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN,
            "grace={grace} offset={offset}"
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        assert_eq!(snap.cleanup, 2);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
        assert_ne!(
            crate::vault_work_faults() & (1 << crate::VAULT_WORK_SETUP),
            0
        );
        let _ = (deadline, wake_at);
    }
}

#[test]
fn commit_byte_zero_keeps_its_own_not_written_proof_after_unknown_release() {
    // COMMIT itself answers byte 0: proved not written, so an unknown handle
    // on the following release is a clean ending.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        let commit_revision = drive_save_to_stage(ticket, NOW);
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
        let unchanged = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            commit_revision,
            &[0],
            NOW + 1,
        );
        assert_eq!(unchanged.reply, VAULT_SETUP_OUTCOME_STORAGE);
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_RELEASE);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[3],
            NOW + 2,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_STORAGE);
        let snap = snapshot(ticket);
        assert_eq!(snap.cleanup, 0);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    }
    // COMMIT PENDING proved nothing written; cancel then unknown release is clean.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        let commit_revision = drive_save_to_stage(ticket, NOW);
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
        let pending = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_PENDING,
            commit_revision,
            &[],
            NOW + 1,
        );
        assert_eq!(pending.reply, VAULT_SETUP_OUTCOME_NONE);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 2).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_RELEASE);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[3],
            NOW + 3,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        let snap = snapshot(ticket);
        assert_eq!(snap.cleanup, 0);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    }
}

#[test]
fn unknown_release_handle_after_commit_taken_is_not_proof_of_not_written() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    let commit_revision = drive_save_to_stage(ticket, NOW);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    let lost = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_LOST,
        commit_revision,
        &[],
        NOW + 1,
    );
    assert_eq!(lost.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    let (kind, release_revision, handle) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_RELEASE);
    assert_eq!(handle, vec![0x11u8; 32]);
    let unknown = work_done_with_revision(
        ticket,
        kind,
        VAULT_SETUP_WORK_RESULT_OK,
        release_revision,
        &[3],
        NOW + 2,
    );
    assert_eq!(unknown.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.cleanup, 2);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
}

#[test]
fn capture_during_commit_or_ack_lets_the_durable_result_decide() {
    // Capture while COMMIT is in flight waits for the settlement byte and
    // completes as saved; capture during ACK also completes as saved.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        let commit_revision = drive_save_to_stage(ticket, NOW);
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
        let captured =
            crate::vault_setup_erased(ticket, commit_revision, SETUP_CAUSE_CAPTURE, 1, NOW + 1);
        assert_eq!(captured.reply, VAULT_SETUP_OUTCOME_NONE);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_SAVING);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_NONE);
        let next = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_SAVE_COMMIT,
            VAULT_SETUP_WORK_RESULT_OK,
            commit_revision,
            &[1],
            NOW + 2,
        );
        assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
        let (kind, ack_revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_ACK);
        let exposed =
            crate::vault_setup_erased(ticket, ack_revision, SETUP_CAUSE_EXPOSURE, 1, NOW + 3);
        assert_eq!(exposed.reply, VAULT_SETUP_OUTCOME_NONE);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
        let completed = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_SAVE_ACK,
            VAULT_SETUP_WORK_RESULT_STORAGE,
            ack_revision,
            &[1],
            NOW + 4,
        );
        assert_eq!(completed.reply, VAULT_SETUP_OUTCOME_COMPLETED);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
        assert_ne!(snap.flags & VAULT_SETUP_FLAG_SAVE_COMMITTED, 0);
    }
    // Capture before COMMIT is handed out ends as the capture outcome and
    // releases the staged handle without removing a factor.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        let commit_revision = drive_save_to_stage(ticket, NOW);
        let captured =
            crate::vault_setup_erased(ticket, commit_revision, SETUP_CAUSE_CAPTURE, 1, NOW + 1);
        assert_eq!(captured.reply, VAULT_SETUP_OUTCOME_SCREEN_CAPTURE);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_SCREEN_CAPTURE);
        let seen = drive_terminal_releases(ticket, NOW + 2);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_SAVE_RELEASE);
        assert_eq!(seen[0].1, vec![0x11u8; 32]);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
}

#[test]
fn doubtful_capture_release_never_retires_a_bound_biometric_factor() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_biometric_save_to_stage(ticket, NOW);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
    assert_eq!(
        finish_biometric_stage(ticket, &[0x33u8; 17], NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let (kind, revision, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_BIOMETRIC_BIND);
    assert_eq!(
        work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[],
            NOW + 1,
        )
        .reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    // Capture before COMMIT is handed out settles as the capture outcome.
    let captured = crate::vault_setup_erased(
        ticket,
        snapshot(ticket).revision,
        SETUP_CAUSE_CAPTURE,
        1,
        NOW + 2,
    );
    assert_eq!(captured.reply, VAULT_SETUP_OUTCOME_SCREEN_CAPTURE);
    let (kind, release_revision, handle) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_RELEASE);
    assert_eq!(handle, vec![0x11u8; 32]);
    let doubtful = work_done_with_revision(
        ticket,
        kind,
        VAULT_SETUP_WORK_RESULT_OK,
        release_revision,
        &[2],
        NOW + 3,
    );
    assert_eq!(doubtful.reply, VAULT_SETUP_OUTCOME_SCREEN_CAPTURE);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_SCREEN_CAPTURE);
    assert_eq!(snap.cleanup, 2);
    assert_eq!(
        snap.action, VAULT_SETUP_ACTION_RETIRE,
        "a doubtful release must not remove the bound biometric factor"
    );
}

#[test]
fn cancel_after_quiz_exhaustion_reports_the_exhausted_outcome() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (words, mut packet) = drive_to_quiz(ticket, NOW);
    for _ in 0..3 {
        let wrong = (correct_position(&packet, &words) + 1) % 5;
        choose_quiz_feedback(ticket, wrong, false, NOW);
        advance_quiz_and_erase(ticket, SETUP_CAUSE_NONE, true, NOW);
        if snapshot(ticket).phase == VAULT_SETUP_PHASE_QUIZ_READY {
            packet = quiz_packet(ticket, NOW);
        }
    }
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_EXHAUSTED);
    let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_BACKUP_EXHAUSTED);
    assert_eq!(
        snapshot(ticket).phase,
        VAULT_SETUP_PHASE_CANCELLED_AFTER_BACKUP_EXHAUSTION
    );
}

#[test]
fn quiz_cleanup_uncertain_keeps_cause_and_fences_the_process() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (words, packet) = drive_to_quiz(ticket, NOW);
    let answer = correct_position(&packet, &words);
    choose_quiz_feedback(ticket, answer, true, NOW);
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let failed = erased(ticket, SETUP_CAUSE_EXPOSURE, false, NOW);
    assert_eq!(failed.reply, VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE);
    assert_eq!(snap.refusal, VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE);
    assert_eq!(snap.quiz_end, SETUP_CAUSE_EXPOSURE);
    assert_eq!(snap.cleanup, 2);
    // The fence stays latched for the process: no new work registration opens.
    assert_eq!(crate::vault_work_begin(crate::VAULT_WORK_SETUP), 0);
}

#[test]
fn cause_ranking_keeps_the_strongest_and_never_downgrades() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (words, packet) = drive_to_quiz(ticket, NOW);
    // First erase reports expired; the later exposure still outranks it and
    // keeps its own screenshot exposure outcome.
    let answer = correct_position(&packet, &words);
    choose_quiz_feedback(ticket, answer, true, NOW);
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(
        erased(ticket, SETUP_CAUSE_EXPIRED, true, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).quiz_end, SETUP_CAUSE_EXPIRED);
    let packet = quiz_packet(ticket, NOW);
    let answer = correct_position(&packet, &words);
    choose_quiz_feedback(ticket, answer, true, NOW);
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let exposed = erased(ticket, SETUP_CAUSE_EXPOSURE, true, NOW);
    assert_eq!(exposed.reply, VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE);
    assert_eq!(
        snapshot(ticket).quiz_end,
        SETUP_CAUSE_EXPOSURE,
        "exposure outranks expiry"
    );
}

#[test]
fn suspend_suspends_only_the_exact_revision_range_and_resume_does_not_replay_a_choice() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (_words, _packet) = drive_to_quiz(ticket, NOW);
    let before = snapshot(ticket);
    let suspended = crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_SUSPEND,
        NOW + 10,
        FOREGROUND,
        ticket,
    );
    assert_ne!(
        suspended.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let snap = snapshot(ticket);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_SUSPENDED, 0);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_SECRET_ERASE);
    let erased_clean = erased(ticket, SETUP_CAUSE_NONE, true, NOW + 10);
    assert_eq!(erased_clean.reply, VAULT_SETUP_OUTCOME_NONE);
    let current = snapshot(ticket);
    assert_eq!(current.action, 0);
    // The cover release is a distinct fact from the revisioned resume action.
    let resumed_cover = crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_RESUME,
        NOW + 15,
        FOREGROUND,
        ticket,
    );
    assert_eq!(resumed_cover.reply, VAULT_SETUP_OUTCOME_NONE);
    // Asking below the suspended range or above current is stale.
    let below = action_with(
        ticket,
        VAULT_SETUP_COMMAND_RESUME_DISPLAY,
        1,
        0,
        NOW + 20,
        FOREGROUND,
    );
    assert_eq!(below.reply, VAULT_SETUP_OUTCOME_STALE);
    let above = action_with(
        ticket,
        VAULT_SETUP_COMMAND_RESUME_DISPLAY,
        current.revision + 5,
        0,
        NOW + 20,
        FOREGROUND,
    );
    assert_eq!(above.reply, VAULT_SETUP_OUTCOME_STALE);
    let resumed = action_with(
        ticket,
        VAULT_SETUP_COMMAND_RESUME_DISPLAY,
        before.revision,
        0,
        NOW + 20,
        FOREGROUND,
    );
    assert_eq!(resumed.reply, VAULT_SETUP_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_QUIZ_READY);
    assert_eq!(snap.round, before.round);
    assert_eq!(snap.tries_left, before.tries_left);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    let (kind, _, packet) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_QUIZ_CHOICES);
    assert_eq!(packet[1], 5, "resume issues the Resumed quiz outcome");
    assert_eq!(packet[2] as u32 + 1, snap.round);
}

fn assert_no_setup_work(ticket: u64) {
    let value = crate::vault_setup_work(ticket);
    if !value.bytes.data.is_null() {
        // SAFETY: free the exact returned allocation once.
        unsafe { crate::vault_mobile_free(value.bytes) };
    }
    assert_eq!(value.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(value.work, VAULT_SETUP_WORK_NONE);
}

fn drive_terminal_releases(ticket: u64, now_ms: u64) -> Vec<(u32, Vec<u8>)> {
    let mut seen = Vec::new();
    loop {
        let snap = snapshot(ticket);
        match snap.action {
            VAULT_SETUP_ACTION_WORK => {
                let (kind, revision, bytes) = work(ticket);
                assert!(
                    matches!(
                        kind,
                        VAULT_SETUP_WORK_RELEASE_GRANT
                            | VAULT_SETUP_WORK_SAVE_RELEASE
                            | VAULT_SETUP_WORK_BIOMETRIC_RETIRE
                    ),
                    "unexpected terminal work {kind}"
                );
                seen.push((kind, bytes));
                let result_bytes: &[u8] = if kind == VAULT_SETUP_WORK_BIOMETRIC_RETIRE {
                    &[]
                } else {
                    &[0]
                };
                let done = work_done_with_revision(
                    ticket,
                    kind,
                    VAULT_SETUP_WORK_RESULT_OK,
                    revision,
                    result_bytes,
                    now_ms,
                );
                assert_eq!(done.status, VaultNativeStatus::Ok);
            }
            VAULT_SETUP_ACTION_RETIRE | 0 => break,
            other => panic!("unexpected terminal action {other}"),
        }
    }
    seen
}

fn setup_suspend(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_SUSPEND,
        now_ms,
        FOREGROUND,
        ticket,
    )
}

fn setup_resume(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_RESUME,
        now_ms,
        FOREGROUND,
        ticket,
    )
}

#[test]
fn cover_refuses_setup_actions_in_every_phase_and_missing_foreground() {
    // Choice: choose method is refused under the cover before any child starts.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        let _ = setup_suspend(ticket, NOW + 1);
        let snap = snapshot(ticket);
        assert_ne!(snap.flags & VAULT_SETUP_FLAG_SUSPENDED, 0);
        let refused = choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW + 1);
        assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_INACTIVE);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CHOICE);
        assert_eq!(snapshot(ticket).revision, snap.revision);
        let _ = setup_resume(ticket, NOW + 2);
        assert_eq!(
            choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW + 2).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CREDENTIAL);
    }
    // Introduction: reveal words is refused under cover and opens no borrow.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_INTRODUCTION);
        let _ = setup_suspend(ticket, NOW + 1);
        let refused = action(ticket, VAULT_SETUP_COMMAND_REVEAL_WORDS, 0, NOW + 1);
        assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_INACTIVE);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_INTRODUCTION);
        assert_eq!(snapshot(ticket).flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
        assert_no_setup_work(ticket);
        let _ = setup_resume(ticket, NOW + 2);
        let revealed = action(ticket, VAULT_SETUP_COMMAND_REVEAL_WORDS, 0, NOW + 2);
        assert_eq!(revealed.reply, VAULT_SETUP_OUTCOME_NONE);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_WORDS_READY);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_WORK);
    }
    // WordsReady: the cover erases the open borrow and refuses actions until
    // the cover is lowered and RESUME_DISPLAY refreshes the display.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (_, _) = drive_to_words(ticket, NOW);
        let suspended_revision = snapshot(ticket).revision;
        let _ = setup_suspend(ticket, NOW + 1);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_SECRET_ERASE);
        assert_eq!(
            erased(ticket, SETUP_CAUSE_NONE, true, NOW + 2).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let refused = action(ticket, VAULT_SETUP_COMMAND_ADVANCE_WORDS, 0, NOW + 2);
        assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_INACTIVE);
        let _ = setup_resume(ticket, NOW + 3);
        let still_suspended = action(ticket, VAULT_SETUP_COMMAND_ADVANCE_WORDS, 0, NOW + 3);
        assert_eq!(still_suspended.reply, VAULT_SETUP_OUTCOME_INACTIVE);
        let resumed = action_with(
            ticket,
            VAULT_SETUP_COMMAND_RESUME_DISPLAY,
            suspended_revision,
            0,
            NOW + 4,
            FOREGROUND,
        );
        assert_eq!(resumed.reply, VAULT_SETUP_OUTCOME_NONE);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_WORDS_READY);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_WORK);
    }
    // QuizReady: choose is refused under the cover.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (_words, packet) = drive_to_quiz(ticket, NOW);
        let _ = setup_suspend(ticket, NOW + 1);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_SECRET_ERASE);
        assert_eq!(
            erased(ticket, SETUP_CAUSE_NONE, true, NOW + 2).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let refused = action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, 0, NOW + 2);
        assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_INACTIVE);
        assert_eq!(snapshot(ticket).flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
        let _ = packet;
    }
    // Confirmed: save is refused under cover and while display resume is owed.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        let suspended_revision = snapshot(ticket).revision;
        let _ = setup_suspend(ticket, NOW + 1);
        let refused = action(ticket, VAULT_SETUP_COMMAND_SAVE, 0, NOW + 1);
        assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_INACTIVE);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CONFIRMED);
        let _ = setup_resume(ticket, NOW + 2);
        let still_suspended = action(ticket, VAULT_SETUP_COMMAND_SAVE, 0, NOW + 2);
        assert_eq!(still_suspended.reply, VAULT_SETUP_OUTCOME_INACTIVE);
        let resumed = action_with(
            ticket,
            VAULT_SETUP_COMMAND_RESUME_DISPLAY,
            suspended_revision,
            0,
            NOW + 3,
            FOREGROUND,
        );
        assert_eq!(resumed.reply, VAULT_SETUP_OUTCOME_NONE);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_PROMPT);
        let saved = action(ticket, VAULT_SETUP_COMMAND_SAVE, 0, NOW + 3);
        assert_eq!(saved.reply, VAULT_SETUP_OUTCOME_NONE);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
    }
    // Restore input: covered input is refused, token and cancel stay closed.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_restore();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        let _ = setup_suspend(ticket, NOW + 1);
        let refused = action(ticket, VAULT_SETUP_COMMAND_INPUT_CANCEL, 0, NOW + 1);
        assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_INACTIVE);
        let mut token = [0u8; 32];
        assert_eq!(
            unsafe { crate::vault_setup_token(ticket, token.as_mut_ptr()) },
            VaultNativeStatus::InvalidHandle
        );
        let _ = setup_resume(ticket, NOW + 2);
        assert_eq!(
            unsafe { crate::vault_setup_token(ticket, token.as_mut_ptr()) },
            VaultNativeStatus::Ok
        );
        let cancelled = action(ticket, VAULT_SETUP_COMMAND_INPUT_CANCEL, 0, NOW + 2);
        assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CLOSED);
    }
    // Missing foreground fact refuses an otherwise valid action.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        let snap = snapshot(ticket);
        let facts = ((VAULT_SETUP_METHOD_PIN - 1) & 0x3) << 17;
        let refused = action_with(
            ticket,
            VAULT_SETUP_COMMAND_CHOOSE_METHOD,
            snap.revision,
            child,
            NOW,
            facts,
        );
        assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_INACTIVE);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CHOICE);
        assert_eq!(snapshot(ticket).revision, snap.revision);
    }
}

#[test]
fn cover_during_pending_word_or_quiz_erase_opens_nothing_until_resume_display() {
    // Quiz erase after an answer: the cover keeps the next challenge closed.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (words, packet) = drive_to_quiz(ticket, NOW);
        let answer = correct_position(&packet, &words);
        choose_quiz_feedback(ticket, answer, true, NOW);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let suspended_revision = snapshot(ticket).revision;
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_SECRET_ERASE);
        let _ = setup_suspend(ticket, NOW + 1);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_SECRET_ERASE);
        let clean = erased(ticket, SETUP_CAUSE_NONE, true, NOW + 2);
        assert_eq!(clean.reply, VAULT_SETUP_OUTCOME_NONE);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_QUIZ_READY);
        assert_eq!(snap.action, 0, "no work opens under the cover");
        assert_eq!(snap.flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
        assert_no_setup_work(ticket);
        let _ = setup_resume(ticket, NOW + 3);
        assert_eq!(snapshot(ticket).action, 0);
        assert_no_setup_work(ticket);
        let resumed = action_with(
            ticket,
            VAULT_SETUP_COMMAND_RESUME_DISPLAY,
            suspended_revision,
            0,
            NOW + 4,
            FOREGROUND,
        );
        assert_eq!(resumed.reply, VAULT_SETUP_OUTCOME_NONE);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_QUIZ_READY);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let (kind, _, next_packet) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_QUIZ_CHOICES);
        assert_eq!(next_packet.len(), 22);
    }
    // Word release erase: the cover installs no prompt or borrow under cover.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (_, _) = drive_to_words(ticket, NOW);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_ADVANCE_WORDS, 0, NOW).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let suspended_revision = snapshot(ticket).revision;
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_SECRET_ERASE);
        let _ = setup_suspend(ticket, NOW + 1);
        assert_eq!(
            erased(ticket, SETUP_CAUSE_NONE, true, NOW + 2).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_WORDS_READY);
        assert_eq!(snap.action, 0);
        assert_eq!(snap.flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
        assert_ne!(snap.flags & VAULT_SETUP_FLAG_WORDS_RELEASED, 0);
        assert_no_setup_work(ticket);
        let _ = setup_resume(ticket, NOW + 3);
        let resumed = action_with(
            ticket,
            VAULT_SETUP_COMMAND_RESUME_DISPLAY,
            suspended_revision,
            0,
            NOW + 4,
            FOREGROUND,
        );
        assert_eq!(resumed.reply, VAULT_SETUP_OUTCOME_NONE);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_WORDS_READY);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let (kind, _, reread) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_DRAFT_WORDS);
        assert_eq!(reread.len(), 48);
    }
}

#[test]
fn restore_input_capability_is_one_use_and_checksum_failure_spends_it() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_restore();
    let child = credential_ticket();
    assert_eq!(
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(
        child_done(ticket, child, 1, Some(AUTH), NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_RESTORE_INPUT);
    let mut token = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_setup_token(ticket, token.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    assert!(token.iter().any(|byte| *byte != 0));
    // A second begin while one capability is live is pending.
    let mut second = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_setup_token(ticket, second.as_mut_ptr()) },
        VaultNativeStatus::Pending
    );
    // Out-of-range index does not spend the capability.
    let mut out_of_range = [0u8; 48];
    out_of_range[0] = 0x08; // 2048, outside the dictionary
    out_of_range[1] = 0x00;
    let refused = unsafe {
        crate::vault_setup_submit(ticket, token.as_ptr(), 32, out_of_range.as_ptr(), 48, NOW)
    };
    assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_INVALID_REQUEST);
    // Wrong token is stale and does not spend it either.
    let wrong = [9u8; 32];
    let stale = unsafe {
        crate::vault_setup_submit(ticket, wrong.as_ptr(), 32, out_of_range.as_ptr(), 48, NOW)
    };
    assert_eq!(stale.reply, VAULT_SETUP_OUTCOME_STALE);
    // Checksum failure spends the token and wipes any previous draft.
    crate::vault_api::setup_draft_create().unwrap();
    let bad_words = [0u8; 48];
    let invalid = unsafe {
        crate::vault_setup_submit(ticket, token.as_ptr(), 32, bad_words.as_ptr(), 48, NOW)
    };
    assert_eq!(invalid.reply, VAULT_SETUP_OUTCOME_INVALID_WORDS);
    crate::vault_api::assert_draft_empty_for_test();
    assert_eq!(
        snapshot(ticket).feedback,
        VAULT_SETUP_FEEDBACK_INVALID_WORDS
    );
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_RESTORE_INPUT);
    // The spent token is stale and the capability is free for a new one.
    let replay = unsafe {
        crate::vault_setup_submit(ticket, token.as_ptr(), 32, bad_words.as_ptr(), 48, NOW)
    };
    assert_eq!(replay.reply, VAULT_SETUP_OUTCOME_STALE);
    let mut next = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_setup_token(ticket, next.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    // A valid checksum-valid public phrase starts the save order at once.
    let mut valid = [0u8; 48];
    valid[46] = 0;
    let input_revision = snapshot(ticket).public_revision;
    valid[47] = 102;
    crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_SUSPEND,
        NOW,
        FOREGROUND,
        ticket,
    );
    let covered =
        unsafe { crate::vault_setup_submit(ticket, next.as_ptr(), 32, valid.as_ptr(), 48, NOW) };
    assert_eq!(covered.reply, VAULT_SETUP_OUTCOME_INACTIVE);
    crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_RESUME,
        NOW + 1,
        FOREGROUND,
        ticket,
    );
    assert_eq!(snapshot(ticket).public_revision, input_revision);
    let accepted = unsafe {
        crate::vault_setup_submit(ticket, next.as_ptr(), 32, valid.as_ptr(), 48, NOW + 1)
    };
    assert_eq!(accepted.reply, VAULT_SETUP_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_SAVING);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    assert_eq!(snap.saving_revision, snap.revision);
    let _ = crate::vault_work_end(child);
}

#[test]
fn restore_input_late_begin_under_cover_is_refused() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_restore();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let suspended = crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_SUSPEND,
        NOW + 1,
        FOREGROUND,
        ticket,
    );
    assert_ne!(
        suspended.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    assert_ne!(snapshot(ticket).flags & VAULT_SETUP_FLAG_SUSPENDED, 0);
    let mut token = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_setup_token(ticket, token.as_mut_ptr()) },
        VaultNativeStatus::InvalidHandle
    );
    // Resuming clears the cover for restore input without any display action.
    let resumed = crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_RESUME,
        NOW + 2,
        FOREGROUND,
        ticket,
    );
    assert_eq!(resumed.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).flags & VAULT_SETUP_FLAG_SUSPENDED, 0);
    assert_eq!(
        unsafe { crate::vault_setup_token(ticket, token.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    let cancel = action(ticket, VAULT_SETUP_COMMAND_INPUT_CANCEL, 0, NOW + 2);
    assert_eq!(cancel.reply, VAULT_SETUP_OUTCOME_CLOSED);
    let again = action(ticket, VAULT_SETUP_COMMAND_INPUT_CANCEL, 0, NOW + 2);
    assert_eq!(again.reply, VAULT_SETUP_OUTCOME_ABSENT);
    let _ = crate::vault_work_end(child);
}

#[test]
fn save_order_runs_prepare_stage_bind_commit_ack_and_completes_on_settlement_byte() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    assert_eq!(
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, true, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(
        child_done(ticket, child, 1, Some(AUTH), NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let words = words_for_create(ticket, NOW);
    let packet = release_words(ticket, NOW);
    answer_all_quiz(ticket, &words, packet, NOW);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CONFIRMED);
    let saving_revision = start_save(ticket, NOW, true);
    // Step 1: prepare has an empty buffer.
    let (kind, _, buffer) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_PREPARE);
    assert!(buffer.is_empty());
    let next = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
    // Step 2: stage carries the draft handle and the setup authorization.
    let (kind, _, buffer) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
    assert_eq!(buffer.len(), 64);
    assert_eq!(&buffer[32..], &AUTH);
    let mut staged = vec![0x11u8; 32];
    staged.extend_from_slice(&[0x22u8; 17]);
    let next = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_STAGE,
        VAULT_SETUP_WORK_RESULT_OK,
        &staged,
        NOW,
    );
    assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
    // Step 3: biometric binding carries the seventeen byte identity.
    let (kind, _, identity) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_BIOMETRIC_BIND);
    assert_eq!(identity, vec![0x22u8; 17]);
    let next = work_done(
        ticket,
        VAULT_SETUP_WORK_BIOMETRIC_BIND,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
    // Step 4: commit carries the staged handle; a durable byte 1 wins even
    // when the reply code is a failure.
    let (kind, revision, handle) = work(ticket);
    for event in [
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_SUSPEND,
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_RESUME,
    ] {
        crate::vault_lifecycle_event(event, NOW, FOREGROUND, ticket);
        assert_eq!(snapshot(ticket).revision, revision);
    }
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    assert_eq!(handle, vec![0x11u8; 32]);
    let next = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_STORAGE,
        &[1],
        NOW,
    );
    assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
    // Step 5: acknowledgement; the settlement byte wins over the code.
    let (kind, _, handle) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_ACK);
    assert_eq!(handle, vec![0x11u8; 32]);
    let completed = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_ACK,
        VAULT_SETUP_WORK_RESULT_STORAGE,
        &[1],
        NOW,
    );
    assert_eq!(completed.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    assert_eq!(snap.saving_revision, saving_revision);
    // Cleanup confirmation settles the terminal receipt.
    let done = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 1);
    assert_eq!(done.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let snap = snapshot(ticket);
    assert_eq!(snap.cleanup, 1);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_RETIRED, 0);
    let _ = crate::vault_work_end(child);
}

#[test]
fn commit_without_a_settlement_byte_is_cleanup_uncertain_not_unchanged() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    let commit_revision = drive_save_to_stage(ticket, NOW);
    let (kind, _, handle) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    assert_eq!(handle, vec![0x11u8; 32]);
    let missing = work_done_with_revision(
        ticket,
        kind,
        VAULT_SETUP_WORK_RESULT_OK,
        commit_revision,
        &[],
        NOW + 1,
    );
    assert_eq!(missing.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.refusal, VAULT_SETUP_REFUSAL_STORAGE);
    assert_eq!(snap.cleanup, 2);
    let seen = drive_terminal_releases(ticket, NOW + 2);
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0].0, VAULT_SETUP_WORK_SAVE_RELEASE);
    assert_eq!(seen[0].1, vec![0x11u8; 32]);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
}

#[test]
fn save_pending_retries_with_a_new_revision_and_short_backoff_wake() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let words = words_for_create(ticket, NOW);
    let packet = release_words(ticket, NOW);
    answer_all_quiz(ticket, &words, packet, NOW);
    start_save(ticket, NOW, false);
    let before = snapshot(ticket);
    let pending = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_PENDING,
        &[],
        NOW,
    );
    assert_eq!(pending.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(pending.wake_ms, 10);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, 0);
    assert_eq!(snap.retry_delay_ms, 10);
    assert!(snap.revision > before.revision);
    assert_eq!(
        pending.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    // Before the wake nothing is reissued.
    let early = action_with(
        ticket,
        VAULT_SETUP_COMMAND_SAVE,
        snap.revision,
        0,
        NOW + 5,
        FOREGROUND,
    );
    assert_eq!(early.reply, VAULT_SETUP_OUTCOME_INVALID_REQUEST);
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 10, FOREGROUND, 0);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    assert_eq!(snap.retry_delay_ms, 0, "WAKE consumes the retry hold");
    assert!(snap.revision > before.revision);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_PREPARE);
    // Second pending doubles the backoff.
    let again = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_PENDING,
        &[],
        NOW + 10,
    );
    assert_eq!(again.wake_ms, 20);
    let _ = crate::vault_work_end(child);
}

#[test]
fn save_deadline_after_commit_proof_completes_the_saved_wallet() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let words = words_for_create(ticket, NOW);
    let packet = release_words(ticket, NOW);
    answer_all_quiz(ticket, &words, packet, NOW);
    start_save(ticket, NOW, false);
    // Drive prepare -> stage -> commit -> ack.
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_STAGE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[0x11u8; 32],
        NOW,
    );
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_OK,
        &[1],
        NOW,
    );
    let before_deadline = snapshot(ticket);
    assert_eq!(before_deadline.action, VAULT_SETUP_ACTION_WORK);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_ACK);
    // 300 seconds pass on the sleep-inclusive clock without any work result.
    // The durable commit proof already exists, so the saved wallet completes.
    let deadline = NOW + 300_000;
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FOREGROUND, 0);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
    assert_eq!(snap.cleanup, 0);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_SAVE_COMMITTED, 0);
    // A late acknowledgement reply cannot undo the completed result.
    let late = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_SAVE_ACK,
        VAULT_SETUP_WORK_RESULT_STORAGE,
        before_deadline.revision,
        &[],
        deadline + 1,
    );
    assert_eq!(late.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
    let _ = crate::vault_work_end(child);
}

#[test]
fn cancel_or_lock_before_commit_work_starts_writes_nothing() {
    for lock in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        drive_save_to_stage(ticket, NOW);
        let before = snapshot(ticket);
        assert_eq!(before.action, VAULT_SETUP_ACTION_WORK);
        if lock {
            let _ = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
            assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        } else {
            let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
            assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_CANCELLED);
            assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CANCELLED);
        }
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let seen = drive_terminal_releases(ticket, NOW + 2);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_SAVE_RELEASE);
        assert_eq!(seen[0].1, vec![0x11u8; 32]);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
        let late = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_SAVE_COMMIT,
            VAULT_SETUP_WORK_RESULT_OK,
            before.revision,
            &[1],
            NOW + 3,
        );
        assert_ne!(late.reply, VAULT_SETUP_OUTCOME_COMPLETED);
        assert_ne!(snapshot(ticket).phase, VAULT_SETUP_PHASE_COMPLETED);
    }
}

#[test]
fn deadline_before_commit_work_starts_expires_without_cleanup_uncertainty() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    drive_save_to_stage(ticket, NOW);
    let deadline = NOW + 300_000;
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FOREGROUND, 0);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_EXPIRED);
    assert_eq!(snap.cleanup, 0);
    let seen = drive_terminal_releases(ticket, deadline + 1);
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0].0, VAULT_SETUP_WORK_SAVE_RELEASE);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
}

#[test]
fn save_deadline_before_commit_expires_without_a_durable_write() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let words = words_for_create(ticket, NOW);
    let packet = release_words(ticket, NOW);
    answer_all_quiz(ticket, &words, packet, NOW);
    start_save(ticket, NOW, false);
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 300_000, FOREGROUND, 0);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_EXPIRED);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    let (kind, release_revision, grant) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
    assert_eq!(grant.as_slice(), &AUTH);
    let released = work_done_with_revision(
        ticket,
        kind,
        VAULT_SETUP_WORK_RESULT_OK,
        release_revision,
        &[0],
        NOW + 300_000,
    );
    assert_eq!(released.reply, VAULT_SETUP_OUTCOME_EXPIRED);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    // A late non-committed result cannot undo the expiry.
    let stale = unsafe {
        crate::vault_setup_work_done(
            ticket,
            VAULT_SETUP_WORK_SAVE_PREPARE,
            VAULT_SETUP_WORK_RESULT_OK,
            2,
            std::ptr::null(),
            0,
            NOW + 300_001,
        )
    };
    assert_eq!(stale.reply, VAULT_SETUP_OUTCOME_EXPIRED);
    let _ = crate::vault_work_end(child);
}

#[test]
fn unclean_terminal_cleanup_keeps_completed_truth_and_reports_uncertain() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let words = words_for_create(ticket, NOW);
    let packet = release_words(ticket, NOW);
    answer_all_quiz(ticket, &words, packet, NOW);
    start_save(ticket, NOW, false);
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_STAGE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[0x11u8; 32],
        NOW,
    );
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_OK,
        &[1],
        NOW,
    );
    let completed = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_ACK,
        VAULT_SETUP_WORK_RESULT_OK,
        &[1],
        NOW,
    );
    assert_eq!(completed.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let fault = crate::vault_setup_effects_done(
        ticket,
        FOREGROUND | crate::VAULT_FACT_CLEANUP_FAULT,
        NOW + 1,
    );
    assert_eq!(fault.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let snap = snapshot(ticket);
    assert_eq!(snap.cleanup, 2);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
    assert_eq!(snap.refusal, VAULT_SETUP_REFUSAL_STORAGE);
    let _ = crate::vault_work_end(child);
}

#[test]
fn detached_revokes_an_unacknowledged_setup_flow() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let before = snapshot(ticket);
    assert_eq!(before.action, VAULT_SETUP_ACTION_PROMPT);
    // Native has not acknowledged the pending prompt action yet.
    let detached = crate::vault_lifecycle_event(LIFECYCLE_DETACHED, NOW + 1, 0, 1);
    assert_ne!(
        detached.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0,
        "DETACHED must still report the revoked unacknowledged setup owner"
    );
    let after = snapshot(ticket);
    assert_eq!(after.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(after.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
    assert_eq!(after.action, VAULT_SETUP_ACTION_RETIRE);
    assert_ne!(after.revision, before.revision);
}

#[test]
fn lock_background_and_destroy_revoke_inside_rust_at_each_step() {
    // Choice, introduction, words, quiz, confirmed and restore input.
    for stage in [
        "choice",
        "introduction",
        "words",
        "quiz",
        "confirmed",
        "restore_input",
    ] {
        let _guard = crate::lock_process_owner_for_test();
        if stage == "restore_input" {
            let ticket = begin_restore();
            let child = credential_ticket();
            choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
            child_done(ticket, child, 1, Some(AUTH), NOW);
            let result = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 1, 0, 0);
            assert_ne!(
                result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
                0
            );
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "{stage}");
            assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED, "{stage}");
            let seen = drive_terminal_releases(ticket, NOW + 2);
            assert_eq!(seen.len(), 1, "{stage}");
            assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
            assert_eq!(seen[0].1.as_slice(), &AUTH);
            assert_eq!(
                snapshot(ticket).action,
                VAULT_SETUP_ACTION_RETIRE,
                "{stage}"
            );
            continue;
        }
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        if stage == "choice" {
            let cancel = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
            assert_eq!(cancel.reply, VAULT_SETUP_OUTCOME_CANCELLED);
            assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CANCELLED);
            let _ = crate::vault_work_end(child);
            continue;
        }
        child_done(ticket, child, 1, Some(AUTH), NOW);
        if stage == "introduction" {
            let result = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
            assert_ne!(
                result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
                0
            );
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "{stage}");
            assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED, "{stage}");
            let seen = drive_terminal_releases(ticket, NOW + 2);
            assert_eq!(seen.len(), 1, "{stage}");
            assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
            assert_eq!(seen[0].1.as_slice(), &AUTH);
            continue;
        }
        let words = words_for_create(ticket, NOW);
        if stage == "words" {
            let result = crate::vault_lifecycle_event(LIFECYCLE_DETACHED, NOW + 1, 0, 1);
            assert_ne!(
                result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
                0
            );
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "{stage}");
            assert_eq!(snap.action, VAULT_SETUP_ACTION_SECRET_ERASE);
            assert_eq!(
                erased(ticket, SETUP_CAUSE_CANCELLED, true, NOW + 2).status,
                VaultNativeStatus::Ok
            );
            let seen = drive_terminal_releases(ticket, NOW + 3);
            assert_eq!(seen.len(), 1, "{stage}");
            assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
            assert_eq!(seen[0].1.as_slice(), &AUTH);
            continue;
        }
        let packet = release_words(ticket, NOW);
        if stage == "quiz" {
            let result = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 1, 0, 0);
            assert_ne!(
                result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
                0
            );
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "{stage}");
            assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
            // The open quiz cause is recorded; the borrow is fenced only
            // after native reports the actual erasure result.
            assert_eq!(snap.quiz_end, SETUP_CAUSE_INTERRUPTED);
            assert_eq!(snap.action, VAULT_SETUP_ACTION_SECRET_ERASE);
            assert_eq!(
                erased(ticket, SETUP_CAUSE_INTERRUPTED, true, NOW + 2).status,
                VaultNativeStatus::Ok
            );
            let seen = drive_terminal_releases(ticket, NOW + 3);
            assert_eq!(seen.len(), 1);
            assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
            assert_eq!(seen[0].1.as_slice(), &AUTH);
            continue;
        }
        answer_all_quiz(ticket, &words, packet, NOW);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CONFIRMED);
        let result = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 1, 0, 0);
        assert_ne!(
            result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "{stage}");
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        let seen = drive_terminal_releases(ticket, NOW + 2);
        assert_eq!(seen.len(), 1, "{stage}");
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(seen[0].1.as_slice(), &AUTH);
    }
}

#[test]
fn interrupted_ack_backoff_keeps_durable_completion() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let words = words_for_create(ticket, NOW);
    let packet = release_words(ticket, NOW);
    answer_all_quiz(ticket, &words, packet, NOW);
    start_save(ticket, NOW, false);
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_STAGE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[0x11u8; 32],
        NOW,
    );
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_OK,
        &[1],
        NOW,
    );
    let pending = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_ACK,
        VAULT_SETUP_WORK_RESULT_PENDING,
        &[],
        NOW,
    );
    assert_eq!(pending.wake_ms, 10);
    crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
    crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 11, 0, 0);
    let done = snapshot(ticket);
    assert_eq!(done.phase, VAULT_SETUP_PHASE_COMPLETED);
    assert_eq!(done.action, VAULT_SETUP_ACTION_RETIRE);
    assert_eq!(done.cleanup, 0);
    let _ = crate::vault_work_end(child);
}

#[test]
fn lock_during_ack_lets_a_late_durable_commit_answer() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let words = words_for_create(ticket, NOW);
    let packet = release_words(ticket, NOW);
    answer_all_quiz(ticket, &words, packet, NOW);
    start_save(ticket, NOW, false);
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_STAGE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[0x11u8; 32],
        NOW,
    );
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_OK,
        &[1],
        NOW,
    );
    let before = snapshot(ticket);
    let _lock = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
    let completed = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_SAVE_ACK,
        VAULT_SETUP_WORK_RESULT_OK,
        before.revision,
        &[1],
        NOW + 2,
    );
    assert_eq!(completed.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_COMPLETED);
    let _ = crate::vault_work_end(child);
}

#[test]
fn work_done_with_a_stale_revision_or_wrong_kind_changes_nothing() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let _ = crate::vault_work_end(child);
    let revealed = action(ticket, VAULT_SETUP_COMMAND_REVEAL_WORDS, 0, NOW);
    assert_eq!(revealed.reply, VAULT_SETUP_OUTCOME_NONE);
    let before = snapshot(ticket);
    assert_eq!(before.action, VAULT_SETUP_ACTION_WORK);
    let wrong_kind = work_done(
        ticket,
        VAULT_SETUP_WORK_QUIZ_CHOICES,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW + 1,
    );
    assert_eq!(wrong_kind.reply, VAULT_SETUP_OUTCOME_STALE);
    let stale = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_DRAFT_WORDS,
        VAULT_SETUP_WORK_RESULT_OK,
        before.revision.saturating_sub(1),
        &[],
        NOW + 1,
    );
    assert_eq!(stale.reply, VAULT_SETUP_OUTCOME_STALE);
    let snap = snapshot(ticket);
    assert_eq!(snap.revision, before.revision);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_WORDS_READY);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    // The exact revision still completes the step.
    let done = work_done(
        ticket,
        VAULT_SETUP_WORK_DRAFT_WORDS,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW + 1,
    );
    assert_eq!(done.reply, VAULT_SETUP_OUTCOME_NONE);
    let completed = snapshot(ticket);
    assert_eq!(completed.action, 0);
    // A duplicate result for the already-finished step changes nothing.
    let duplicate = work_done(
        ticket,
        VAULT_SETUP_WORK_DRAFT_WORDS,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW + 2,
    );
    assert_eq!(duplicate.reply, VAULT_SETUP_OUTCOME_STALE);
    let after_duplicate = snapshot(ticket);
    assert_eq!(after_duplicate.revision, completed.revision);
    assert_eq!(after_duplicate.action, 0);
    assert_eq!(after_duplicate.phase, VAULT_SETUP_PHASE_WORDS_READY);
}

#[test]
fn lock_erases_an_open_word_borrow_first_and_cleans_after_report() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (_, _words) = drive_to_words(ticket, NOW);
    assert_ne!(snapshot(ticket).flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
    let lock = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
    assert_ne!(
        lock.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_SECRET_ERASE);
    // The native packet is still held until its actual erasure is reported.
    let report = erased(ticket, SETUP_CAUSE_INTERRUPTED, true, NOW + 2);
    assert_eq!(report.reply, VAULT_SETUP_OUTCOME_INTERRUPTED);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    assert_eq!(snap.flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
    let (kind, revision, grant) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
    assert_eq!(grant.as_slice(), &AUTH);
    let released = work_done_with_revision(
        ticket,
        kind,
        VAULT_SETUP_WORK_RESULT_OK,
        revision,
        &[0],
        NOW + 2,
    );
    assert_eq!(released.reply, VAULT_SETUP_OUTCOME_INTERRUPTED);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    let done = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 3);
    assert_eq!(done.reply, VAULT_SETUP_OUTCOME_INTERRUPTED);
    assert_eq!(snapshot(ticket).cleanup, 1);
}

#[test]
fn terminal_setup_effects_repeat_until_acknowledged_and_foreign_results_carry_them() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    ack(ticket);
    let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    // The unacknowledged terminal RETIRE repeats on later lifecycle events.
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 1, FOREGROUND, 0);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    // A foreign direct call still carries this owner's pending effect and wake.
    let foreign = crate::vault_setup_ack(ticket + 500, 1);
    assert_eq!(foreign.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_ne!(
        foreign.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0,
        "direct result carries the setup pending effect"
    );
    // A wrong revision keeps the effect; the exact revision clears it.
    assert_ne!(
        crate::vault_setup_ack(ticket, snap.revision.saturating_sub(1)).dirty_owners
            & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let acknowledged = crate::vault_setup_ack(ticket, snap.revision);
    assert_eq!(
        acknowledged.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 2, FOREGROUND, 0);
    assert_eq!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
}

#[test]
fn user_lock_with_open_words_ends_setup_and_reports_the_setup_effect() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (_, _words) = drive_to_words(ticket, NOW);
    let locked = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_USER_LOCK,
        NOW + 1,
        FOREGROUND,
        0,
    );
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_SECRET_ERASE);
    assert_eq!(
        erased(ticket, SETUP_CAUSE_INTERRUPTED, true, NOW + 2).status,
        VaultNativeStatus::Ok
    );
    let seen = drive_terminal_releases(ticket, NOW + 3);
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
}

#[test]
fn direct_setup_result_carries_the_shorter_wake_of_another_owner() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    drive_save_to_stage(ticket, NOW);
    // Fetch the commit work so the write has started and Lock keeps it saving.
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    let lock = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
    assert_eq!(lock.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
    // The setup save deadline is still 300 seconds away; the pending Lock
    // owner has a shorter wake that the direct setup result must carry.
    let direct = crate::vault_setup_ack(ticket, 0);
    assert!(
        direct.wake_ms > 0 && direct.wake_ms < 300_000,
        "direct wake was {}",
        direct.wake_ms
    );
}

#[test]
fn lock_decided_on_active_or_admission_also_ends_the_setup_flow() {
    // Active on an unsafe device decides a Lock; the open words are erased first.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (_, _words) = drive_to_words(ticket, NOW);
        let active = crate::vault_lifecycle_event(
            crate::viewing_api::lifecycle::LIFECYCLE_ACTIVE,
            NOW + 1,
            FOREGROUND,
            0,
        );
        assert_ne!(
            active.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_SECRET_ERASE);
        assert_eq!(
            erased(ticket, SETUP_CAUSE_INTERRUPTED, true, NOW + 2).status,
            VaultNativeStatus::Ok
        );
        let seen = drive_terminal_releases(ticket, NOW + 3);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
    }
    // Admission on an unsafe device decides a Lock during credential input.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        let admission = crate::vault_lifecycle_event(
            crate::viewing_api::lifecycle::LIFECYCLE_ADMISSION,
            NOW + 1,
            0,
            0,
        );
        assert_ne!(
            admission.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    }
}

#[test]
fn lock_in_credential_ends_the_flow_at_once() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    let lock = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
    assert_ne!(
        lock.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    let _ = crate::vault_work_end(child);
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn lock_before_commit_ends_at_once_and_wipes_the_draft() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    start_save(ticket, NOW, false);
    let lock = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
    assert_ne!(
        lock.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    let (kind, revision, grant) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
    assert_eq!(grant.as_slice(), &AUTH);
    let released = work_done_with_revision(
        ticket,
        kind,
        VAULT_SETUP_WORK_RESULT_OK,
        revision,
        &[0],
        NOW + 1,
    );
    assert_eq!(released.reply, VAULT_SETUP_OUTCOME_INTERRUPTED);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    crate::vault_api::assert_draft_empty_for_test();
}

#[test]
fn lock_during_commit_keeps_saving_until_the_durable_result_arrives() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    let commit_revision = drive_save_to_stage(ticket, NOW);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    let lock = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
    let _ = lock;
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
    let next = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_OK,
        commit_revision,
        &[1],
        NOW + 2,
    );
    assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
    let ack_revision = snapshot(ticket).revision;
    let completed = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_SAVE_ACK,
        VAULT_SETUP_WORK_RESULT_STORAGE,
        ack_revision,
        &[1],
        NOW + 3,
    );
    assert_eq!(completed.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_COMPLETED);
}

#[test]
fn cancel_during_commit_keeps_saving_until_the_durable_result_arrives() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    let commit_revision = drive_save_to_stage(ticket, NOW);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    let cancel = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
    assert_eq!(cancel.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
    let next = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_STORAGE,
        commit_revision,
        &[1],
        NOW + 2,
    );
    assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
    let ack_revision = snapshot(ticket).revision;
    let completed = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_SAVE_ACK,
        VAULT_SETUP_WORK_RESULT_OK,
        ack_revision,
        &[1],
        NOW + 3,
    );
    assert_eq!(completed.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_COMPLETED);
}

#[test]
fn deadline_during_commit_still_accepts_a_late_durable_settlement() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    let commit_revision = drive_save_to_stage(ticket, NOW);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    let deadline = NOW + 300_000;
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FOREGROUND, 0);
    assert_ne!(
        wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
        0
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.cleanup, 2);
    let late = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_STORAGE,
        commit_revision,
        &[1],
        deadline + 1,
    );
    assert_eq!(late.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
}

#[test]
fn lost_commit_or_ack_reply_still_accepts_a_late_durable_settlement() {
    for lost_work in [VAULT_SETUP_WORK_SAVE_COMMIT, VAULT_SETUP_WORK_SAVE_ACK] {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        let mut revision = drive_save_to_stage(ticket, NOW);
        if lost_work == VAULT_SETUP_WORK_SAVE_ACK {
            let next = work_done_with_revision(
                ticket,
                VAULT_SETUP_WORK_SAVE_COMMIT,
                VAULT_SETUP_WORK_RESULT_OK,
                revision,
                &[1],
                NOW,
            );
            assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
            revision = snapshot(ticket).revision;
        }
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, lost_work);
        let lost = work_done_with_revision(
            ticket,
            lost_work,
            VAULT_SETUP_WORK_RESULT_LOST,
            revision,
            &[],
            NOW + 1,
        );
        if lost_work == VAULT_SETUP_WORK_SAVE_ACK {
            // The durable commit proof was already recorded at COMMIT, so a
            // lost ACK reply cannot turn the saved wallet into a failure.
            assert_eq!(lost.reply, VAULT_SETUP_OUTCOME_COMPLETED);
        } else {
            assert_eq!(lost.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
            assert_eq!(snap.cleanup, 2);
            let late = work_done_with_revision(
                ticket,
                lost_work,
                VAULT_SETUP_WORK_RESULT_STORAGE,
                revision,
                &[1],
                NOW + 2,
            );
            assert_eq!(
                late.reply, VAULT_SETUP_OUTCOME_COMPLETED,
                "work {lost_work}"
            );
        }
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED);
        assert_ne!(snap.flags & VAULT_SETUP_FLAG_SAVE_COMMITTED, 0);
    }
}

#[test]
fn cancel_or_lock_after_a_pending_commit_writes_nothing_and_releases_the_handle() {
    for scenario in ["cancel", "lock", "expiry", "lost_cancel"] {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        let commit_revision = drive_save_to_stage(ticket, NOW);
        let (kind, _, handle) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
        assert_eq!(handle, vec![0x11u8; 32]);
        if scenario == "lost_cancel" {
            let cancel = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW);
            assert_eq!(cancel.reply, VAULT_SETUP_OUTCOME_NONE);
            assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
            let lost = work_done_with_revision(
                ticket,
                VAULT_SETUP_WORK_SAVE_COMMIT,
                VAULT_SETUP_WORK_RESULT_LOST,
                commit_revision,
                &[],
                NOW + 1,
            );
            assert_eq!(lost.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
            let seen = drive_terminal_releases(ticket, NOW + 2);
            assert_eq!(seen.len(), 1);
            assert_eq!(seen[0].0, VAULT_SETUP_WORK_SAVE_RELEASE);
            assert_eq!(seen[0].1, vec![0x11u8; 32]);
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_CANCELLED);
            assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CANCELLED);
            assert_eq!(snap.cleanup, 0);
            assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
            continue;
        }
        let pending = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_SAVE_COMMIT,
            VAULT_SETUP_WORK_RESULT_PENDING,
            commit_revision,
            &[],
            NOW,
        );
        assert_eq!(pending.reply, VAULT_SETUP_OUTCOME_NONE);
        assert_eq!(pending.wake_ms, 10);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_SAVING);
        assert_eq!(snap.action, 0);
        let (expected_outcome, expected_phase) = match scenario {
            "cancel" => {
                let cancel = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
                assert_eq!(cancel.reply, VAULT_SETUP_OUTCOME_CANCELLED);
                (VAULT_SETUP_OUTCOME_CANCELLED, VAULT_SETUP_PHASE_CANCELLED)
            }
            "lock" => {
                let lock = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
                assert_ne!(
                    lock.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
                    0
                );
                (VAULT_SETUP_OUTCOME_INTERRUPTED, VAULT_SETUP_PHASE_FAILED)
            }
            "expiry" => {
                let wake =
                    crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 300_000, FOREGROUND, 0);
                assert_ne!(
                    wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
                    0
                );
                assert_ne!(wake.wake_ms, 1, "no 1 ms wake after the deadline");
                (VAULT_SETUP_OUTCOME_EXPIRED, VAULT_SETUP_PHASE_FAILED)
            }
            _ => unreachable!(),
        };
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, expected_phase, "scenario {scenario}");
        assert_eq!(snap.outcome, expected_outcome, "scenario {scenario}");
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK, "scenario {scenario}");
        let seen = drive_terminal_releases(ticket, NOW + 300_001);
        assert_eq!(
            seen.len(),
            1,
            "scenario {scenario}: only the staged handle releases"
        );
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_SAVE_RELEASE);
        assert_eq!(seen[0].1, vec![0x11u8; 32]);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
        if scenario == "cancel" {
            let done = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 300_002);
            assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
            assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
            let next = begin_create();
            assert_eq!(snapshot(next).phase, VAULT_SETUP_PHASE_CHOICE);
            let _ = crate::vault_work_end(next);
        }
    }
}

#[test]
fn recovery_phrase_draft_is_erased_after_failed_word_work_unclean_erase_and_deadline() {
    // Failed word work erases the draft even before the word wipe report.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_REVEAL_WORDS, 0, NOW).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let (kind, revision, words) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_DRAFT_WORDS);
        assert_eq!(words.len(), 48);
        let failed = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_DRAFT_WORDS,
            VAULT_SETUP_WORK_RESULT_FAILED,
            revision,
            &[],
            NOW + 1,
        );
        assert_eq!(failed.reply, VAULT_SETUP_OUTCOME_STORAGE);
        crate::vault_api::assert_draft_empty_for_test();
        assert_eq!(
            erased(ticket, SETUP_CAUSE_INTERRUPTED, true, NOW + 2).reply,
            VAULT_SETUP_OUTCOME_STORAGE
        );
        crate::vault_api::assert_draft_empty_for_test();
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_FAILED);
    }
    // An unclean erase erases the draft at once.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (_words, packet) = drive_to_quiz(ticket, NOW);
        let answer = correct_position(&packet, &_words);
        choose_quiz_feedback(ticket, answer, true, NOW);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let unclean = erased(ticket, SETUP_CAUSE_EXPIRED, false, NOW + 1);
        assert_eq!(unclean.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        crate::vault_api::assert_draft_empty_for_test();
        assert_eq!(snapshot(ticket).cleanup, 2);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_FAILED);
    }
    // The save deadline during commit/ack also erases the draft.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        let _commit_revision = drive_save_to_stage(ticket, NOW);
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
        let deadline = NOW + 300_000;
        let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FOREGROUND, 0);
        assert_ne!(
            wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0
        );
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(
            snapshot(ticket).outcome,
            VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN
        );
        crate::vault_api::assert_draft_empty_for_test();
    }
}

#[test]
fn setup_grant_and_staged_handle_are_released_on_every_terminal_ending() {
    // Introduction cancel: the accepted grant is released then retired.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let (kind, revision, bytes) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(bytes.as_slice(), &AUTH);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[0],
            NOW + 2,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
    // Restore input cancel: no borrow, release grant directly.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_restore();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let seen = drive_terminal_releases(ticket, NOW + 2);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(seen[0].1.as_slice(), &AUTH);
    }
    // Save before stage: release grant on deadline.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        start_save(ticket, NOW, false);
        let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 300_000, FOREGROUND, 0);
        assert_ne!(
            wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0
        );
        let seen = drive_terminal_releases(ticket, NOW + 300_001);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(seen[0].1.as_slice(), &AUTH);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
    // A proved non-write at commit: release the staged handle, not the spent grant.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        let commit_revision = drive_save_to_stage(ticket, NOW);
        let (kind, _, handle) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
        assert_eq!(handle, vec![0x11u8; 32]);
        let unchanged = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_SAVE_COMMIT,
            VAULT_SETUP_WORK_RESULT_OK,
            commit_revision,
            &[0],
            NOW + 1,
        );
        assert_eq!(unchanged.reply, VAULT_SETUP_OUTCOME_STORAGE);
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let seen = drive_terminal_releases(ticket, NOW + 2);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_SAVE_RELEASE);
        assert_eq!(seen[0].1, vec![0x11u8; 32]);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
    // A stage result arriving after cancel is accepted once and its staged
    // handle is cancelled before retire.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        start_save(ticket, NOW, false);
        assert_eq!(
            work_done(
                ticket,
                VAULT_SETUP_WORK_SAVE_PREPARE,
                VAULT_SETUP_WORK_RESULT_OK,
                &[],
                NOW,
            )
            .reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let (kind, stage_revision, buffer) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
        assert_eq!(buffer.len(), 64);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let late = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_SAVE_STAGE,
            VAULT_SETUP_WORK_RESULT_OK,
            stage_revision,
            &[0x22u8; 32],
            NOW + 2,
        );
        assert_eq!(late.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        let (kind, revision, grant) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(grant.as_slice(), &AUTH);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[0],
            NOW + 3,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        let (kind, revision, staged) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_RELEASE);
        assert_eq!(staged, vec![0x22u8; 32]);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[0],
            NOW + 4,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
    // An uncertain cancel release is reported as uncertain cleanup.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        let uncertain = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[2],
            NOW + 2,
        );
        assert_eq!(uncertain.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        assert_eq!(snap.cleanup, 2);
    }
}

#[test]
fn ack_before_worker_result_accepts_the_exact_pending_work_and_revision() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    let commit_revision = drive_save_to_stage(ticket, NOW);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    assert_eq!(snap.revision, commit_revision);
    let acknowledged = crate::vault_setup_ack(ticket, commit_revision);
    assert_eq!(acknowledged.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).action, 0);
    let committed = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_OK,
        commit_revision,
        &[1],
        NOW + 1,
    );
    assert_eq!(committed.reply, VAULT_SETUP_OUTCOME_NONE);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_ACK);
}

#[test]
fn ack_before_terminal_work_or_result_still_releases_and_decides() {
    // ACK before the terminal work is handed out: the grant is still handed
    // to the worker and released.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let _ = crate::vault_setup_ack(ticket, snap.revision);
        assert_eq!(snapshot(ticket).action, 0);
        let (kind, revision, grant) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(grant.as_slice(), &AUTH);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[0],
            NOW + 2,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
    // ACK between terminal work and its result: the result still advances.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
        let (kind, revision, grant) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(grant.as_slice(), &AUTH);
        let _ = crate::vault_setup_ack(ticket, revision);
        assert_eq!(snapshot(ticket).action, 0);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[0],
            NOW + 2,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
    // Late STAGE after ACK and cancel still releases the staged handle before
    // retiring.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        start_save(ticket, NOW, false);
        assert_eq!(
            work_done(
                ticket,
                VAULT_SETUP_WORK_SAVE_PREPARE,
                VAULT_SETUP_WORK_RESULT_OK,
                &[],
                NOW,
            )
            .reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let (kind, stage_revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
        let _ = crate::vault_setup_ack(ticket, stage_revision);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let late = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_SAVE_STAGE,
            VAULT_SETUP_WORK_RESULT_OK,
            stage_revision,
            &[0x22u8; 32],
            NOW + 2,
        );
        assert_eq!(late.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        let (kind, revision, grant) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(grant.as_slice(), &AUTH);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[0],
            NOW + 3,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        let (kind, revision, staged) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_RELEASE);
        assert_eq!(staged, vec![0x22u8; 32]);
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[0],
            NOW + 4,
        );
        assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
}

#[test]
fn choose_quiz_error_erases_the_stuck_borrow_and_ends_the_flow() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (_words, _packet) = drive_to_quiz(ticket, NOW);
    crate::vault_api::setup_draft_reset();
    let failed = action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, 0, NOW + 1);
    assert_eq!(failed.reply, VAULT_SETUP_OUTCOME_STORAGE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_SECRET_ERASE);
    assert_eq!(
        erased(ticket, SETUP_CAUSE_INTERRUPTED, true, NOW + 2).status,
        VaultNativeStatus::Ok
    );
    let seen = drive_terminal_releases(ticket, NOW + 3);
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    assert_eq!(snapshot(ticket).flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
}

#[test]
fn ended_work_ticket_revokes_the_flow_and_unblocks_the_next_setup() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (_, _words) = drive_to_words(ticket, NOW);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
    assert_eq!(snap.action, 0, "ended ticket finishes cleanup inside Rust");
    assert_eq!(
        erased(ticket, SETUP_CAUSE_INTERRUPTED, true, NOW + 1).status,
        VaultNativeStatus::Ok
    );
    let seen = drive_terminal_releases(ticket, NOW + 2);
    assert!(seen.is_empty());
    assert_eq!(
        crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 3).reply,
        VAULT_SETUP_OUTCOME_INTERRUPTED
    );
    let next = begin_create();
    assert_eq!(snapshot(next).phase, VAULT_SETUP_PHASE_CHOICE);
    let _ = crate::vault_work_end(next);
}

#[test]
fn ended_ticket_releases_grant_and_does_not_block_next_setup() {
    // Active grant: ending the ticket releases the exact token once and the
    // next setup starts without driving the old ticket.
    {
        let _guard = crate::lock_process_owner_for_test();
        crate::wallet_api::steps::reset_cancel_records();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        let records = loop {
            let records = crate::wallet_api::steps::cancel_records_for_test();
            if !records.is_empty() || std::time::Instant::now() >= deadline {
                break records;
            }
            std::thread::sleep(std::time::Duration::from_millis(1));
        };
        assert_eq!(records.len(), 1, "ended ticket releases its grant");
        assert_eq!(records[0].0.as_slice(), &AUTH);
        assert!(records[0].1, "command 10 runs after the Viewing lock drops");
        let snap = snapshot(ticket);
        assert_eq!(snap.action, 0);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        assert_eq!(crate::vault_work_end(child), VaultNativeStatus::Ok);
        let next = begin_create();
        assert_eq!(snapshot(next).phase, VAULT_SETUP_PHASE_CHOICE);
        assert_eq!(crate::vault_work_end(next), VaultNativeStatus::Ok);
    }
    // An acknowledged terminal action still releases its held grant on end.
    {
        let _guard = crate::lock_process_owner_for_test();
        crate::wallet_api::steps::reset_cancel_records();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let _ = crate::vault_setup_ack(ticket, snap.revision);
        assert_eq!(snapshot(ticket).action, 0);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        let records = loop {
            let records = crate::wallet_api::steps::cancel_records_for_test();
            if !records.is_empty() || std::time::Instant::now() >= deadline {
                break records;
            }
            std::thread::sleep(std::time::Duration::from_millis(1));
        };
        assert_eq!(records.len(), 1, "acked release still releases on end");
        assert_eq!(records[0].0.as_slice(), &AUTH);
        assert_eq!(crate::vault_work_end(child), VaultNativeStatus::Ok);
        let next = begin_create();
        assert_eq!(snapshot(next).phase, VAULT_SETUP_PHASE_CHOICE);
        assert_eq!(crate::vault_work_end(next), VaultNativeStatus::Ok);
    }
}

#[test]
fn ended_ticket_with_open_words_allows_next_word_view_and_late_erase_settles() {
    // Ending the ticket while words are open does not block the next view,
    // even when the old erase report never arrives.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (_, _words) = drive_to_words(ticket, NOW);
        assert_ne!(snapshot(ticket).flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let next = begin_create();
        let (_, words) = drive_to_words(next, NOW + 1);
        assert_eq!(words.len(), 48, "next setup reads its own words");
        assert_eq!(crate::vault_work_end(next), VaultNativeStatus::Ok);
    }
    // A late erase report for the ended ticket still settles the borrow.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (_, _words) = drive_to_words(ticket, NOW);
        let action_revision = snapshot(ticket).revision + 1;
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        let erased =
            crate::vault_setup_erased(ticket, action_revision, SETUP_CAUSE_INTERRUPTED, 1, NOW + 1);
        assert_eq!(erased.status, VaultNativeStatus::Ok);
        assert_eq!(snapshot(ticket).flags & VAULT_SETUP_FLAG_BORROW_OPEN, 0);
        let next = begin_create();
        let (_, words) = drive_to_words(next, NOW + 2);
        assert_eq!(words.len(), 48);
        assert_eq!(crate::vault_work_end(next), VaultNativeStatus::Ok);
    }
}

#[test]
fn command6_panic_and_user_lock_end_the_setup_flow_and_release_the_grant() {
    // Wallet command 6 (internal lock_once) ends the active flow.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        let locked = raw_call(6, [&[]; 8]);
        assert_eq!(locked.code, OK);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let seen = drive_terminal_releases(ticket, NOW + 1);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(seen[0].1.as_slice(), &AUTH);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
        let _ = crate::vault_work_end(child);
        let _ = crate::vault_work_end(ticket);
    }
    // A panic in a setup export locks and ends the flow the same way.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        crate::viewing_api::setup_flow::arm_setup_panic_for_test();
        let panicked = snapshot(ticket);
        assert_eq!(panicked.phase, VAULT_SETUP_PHASE_FAILED);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let seen = drive_terminal_releases(ticket, NOW + 1);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(seen[0].1.as_slice(), &AUTH);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
        let _ = crate::vault_work_end(child);
        let _ = crate::vault_work_end(ticket);
    }
    // A real user Lock ends the normal setup flow, not only an addition.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let child = credential_ticket();
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        child_done(ticket, child, 1, Some(AUTH), NOW);
        let lock = crate::vault_lifecycle_event(
            crate::viewing_api::lifecycle::LIFECYCLE_USER_LOCK,
            NOW + 1,
            FOREGROUND,
            0,
        );
        assert_eq!(lock.status, VaultNativeStatus::Ok);
        assert_ne!(lock.ticket, 0);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let seen = drive_terminal_releases(ticket, NOW + 2);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(seen[0].1.as_slice(), &AUTH);
        let _ = crate::vault_work_end(child);
        let _ = crate::vault_work_end(ticket);
    }
}

#[test]
fn effects_done_requires_a_terminal_flow_and_changes_nothing_while_active() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let before = snapshot(ticket);
    let refused = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 1);
    assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_INVALID_REQUEST);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_CHOICE);
    assert_eq!(snap.action, before.action);
    assert_eq!(snap.revision, before.revision);
    assert_eq!(snap.flags & VAULT_SETUP_FLAG_RETIRED, 0);
    assert_eq!(snap.cleanup, 0);
    // The live flow still works normally after the refused retirement.
    let child = credential_ticket();
    assert_eq!(
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW + 1).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CREDENTIAL);
}

#[test]
fn effects_done_fault_keeps_cleanup_uncertain_outcome() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (_words, packet) = drive_to_quiz(ticket, NOW);
    let answer = correct_position(&packet, &_words);
    choose_quiz_feedback(ticket, answer, true, NOW);
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let failed = erased(ticket, SETUP_CAUSE_EXPIRED, false, NOW + 1);
    assert_eq!(failed.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    let fault = crate::vault_setup_effects_done(
        ticket,
        FOREGROUND | crate::VAULT_FACT_CLEANUP_FAULT,
        NOW + 2,
    );
    assert_eq!(fault.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    let snap = snapshot(ticket);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.cleanup, 2);
}

#[test]
fn flow_end_on_screen_replacement_revokes_active_setup_and_releases_secrets() {
    // Screen replacement while choosing ends the active flow.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let result = crate::vault_lifecycle_event(
            crate::viewing_api::setup_flow::LIFECYCLE_SETUP_FLOW_END,
            NOW + 1,
            FOREGROUND,
            ticket,
        );
        assert_ne!(
            result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
        let _ = crate::vault_work_end(ticket);
    }
    // Screen replacement while quiz choices are open erases the borrow first,
    // then releases the setup grant and retires.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        let (_, _packet) = drive_to_quiz(ticket, NOW);
        let result = crate::vault_lifecycle_event(
            crate::viewing_api::setup_flow::LIFECYCLE_SETUP_FLOW_END,
            NOW + 1,
            FOREGROUND,
            ticket,
        );
        assert_ne!(
            result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_SECRET_ERASE);
        assert_eq!(
            erased(ticket, SETUP_CAUSE_INTERRUPTED, true, NOW + 2).status,
            VaultNativeStatus::Ok
        );
        let seen = drive_terminal_releases(ticket, NOW + 3);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
        assert_eq!(seen[0].1.as_slice(), &AUTH);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
        crate::vault_api::assert_draft_empty_for_test();
        let _ = crate::vault_work_end(ticket);
    }
    // Screen replacement before the commit call writes nothing and releases the
    // staged wallet handle.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        drive_save_to_stage(ticket, NOW);
        let result = crate::vault_lifecycle_event(
            crate::viewing_api::setup_flow::LIFECYCLE_SETUP_FLOW_END,
            NOW + 1,
            FOREGROUND,
            ticket,
        );
        assert_ne!(
            result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
            0
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let seen = drive_terminal_releases(ticket, NOW + 2);
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_SAVE_RELEASE);
        assert_eq!(seen[0].1, vec![0x11u8; 32]);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
        crate::vault_api::assert_draft_empty_for_test();
        let _ = crate::vault_work_end(ticket);
    }
}

#[test]
fn late_cleanup_of_first_setup_never_erases_the_second_setup_draft() {
    let _guard = crate::lock_process_owner_for_test();
    let first = begin_create();
    let child = credential_ticket();
    choose_method(first, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(first, child, 1, Some(AUTH), NOW);
    assert_eq!(
        action(first, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1).reply,
        VAULT_SETUP_OUTCOME_CANCELLED
    );
    let seen = drive_terminal_releases(first, NOW + 2);
    assert_eq!(seen.len(), 1);
    assert_eq!(
        crate::vault_setup_effects_done(first, FOREGROUND, NOW + 3).reply,
        VAULT_SETUP_OUTCOME_CANCELLED
    );
    assert_eq!(crate::vault_work_end(first), VaultNativeStatus::Ok);
    assert_eq!(crate::vault_work_end(child), VaultNativeStatus::Ok);

    let second = begin_create();
    let child2 = credential_ticket();
    choose_method(second, child2, VAULT_SETUP_METHOD_PIN, false, NOW + 4);
    child_done(second, child2, 1, Some(AUTH), NOW + 4);
    assert_eq!(snapshot(second).phase, VAULT_SETUP_PHASE_INTRODUCTION);

    // Late teardown facts and results addressed to the first setup arrive
    // after the second setup owns a new phrase draft.
    let _ = crate::vault_setup_effects_done(
        first,
        FOREGROUND | crate::VAULT_FACT_CLEANUP_FAULT,
        NOW + 5,
    );
    let _ = unsafe {
        crate::vault_setup_work_done(
            first,
            VAULT_SETUP_WORK_RELEASE_GRANT,
            VAULT_SETUP_WORK_RESULT_OK,
            1,
            [0u8].as_ptr(),
            1,
            NOW + 5,
        )
    };
    let _ = crate::vault_setup_erased(first, 1, 0, 1, NOW + 5);
    let _ = crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_FLOW_END,
        NOW + 5,
        FOREGROUND,
        first,
    );

    assert_eq!(snapshot(second).phase, VAULT_SETUP_PHASE_INTRODUCTION);
    assert_eq!(
        action(second, VAULT_SETUP_COMMAND_REVEAL_WORDS, 0, NOW + 6).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let (kind, _, words) = work(second);
    assert_eq!(kind, VAULT_SETUP_WORK_DRAFT_WORDS);
    assert_eq!(words.len(), 48, "second setup still reads its own draft");
}

fn prepare_biometric_save_to_stage(ticket: u64, now_ms: u64) {
    let child = credential_ticket();
    assert_eq!(
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, true, now_ms).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(
        child_done(ticket, child, 1, Some(AUTH), now_ms).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let words = words_for_create(ticket, now_ms);
    let packet = release_words(ticket, now_ms);
    answer_all_quiz(ticket, &words, packet, now_ms);
    let _ = crate::vault_work_end(child);
    start_save(ticket, now_ms, true);
    assert_eq!(
        work_done(
            ticket,
            VAULT_SETUP_WORK_SAVE_PREPARE,
            VAULT_SETUP_WORK_RESULT_OK,
            &[],
            now_ms,
        )
        .reply,
        VAULT_SETUP_OUTCOME_NONE
    );
}

fn finish_biometric_stage(ticket: u64, identity: &[u8], now_ms: u64) -> VaultLifecycleResult {
    let mut staged = vec![0x11u8; 32];
    staged.extend_from_slice(identity);
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_STAGE,
        VAULT_SETUP_WORK_RESULT_OK,
        &staged,
        now_ms,
    )
}

#[test]
fn chosen_biometrics_fail_closed_on_missing_identity_failed_bind_or_mismatch() {
    for case in [
        "no_identity",
        "zero_identity",
        "bind_failed",
        "bind_mismatch",
        "bind_storage",
        "bind_uncertain",
        "bind_lost",
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_biometric_save_to_stage(ticket, NOW);
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
        let result = match case {
            "no_identity" => finish_biometric_stage(ticket, &[], NOW),
            "zero_identity" => finish_biometric_stage(ticket, &[0u8; 17], NOW),
            _ => {
                let next = finish_biometric_stage(ticket, &[0x22u8; 17], NOW);
                assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
                let (kind, revision, identity) = work(ticket);
                assert_eq!(kind, VAULT_SETUP_WORK_BIOMETRIC_BIND);
                assert_eq!(identity, vec![0x22u8; 17]);
                let status = match case {
                    "bind_failed" => VAULT_SETUP_WORK_RESULT_FAILED,
                    "bind_mismatch" => VAULT_SETUP_WORK_RESULT_MISMATCH,
                    "bind_storage" => VAULT_SETUP_WORK_RESULT_STORAGE,
                    "bind_uncertain" => VAULT_SETUP_WORK_RESULT_UNCERTAIN,
                    "bind_lost" => VAULT_SETUP_WORK_RESULT_LOST,
                    _ => unreachable!(),
                };
                work_done_with_revision(ticket, kind, status, revision, &[], NOW + 1)
            }
        };
        assert_eq!(result.reply, VAULT_SETUP_OUTCOME_STORAGE, "case {case}");
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "case {case}");
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_STORAGE);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let (kind, _, _) = work(ticket);
        assert_eq!(
            kind, VAULT_SETUP_WORK_SAVE_RELEASE,
            "case {case}: no commit may start"
        );
        crate::vault_api::assert_draft_empty_for_test();
    }
}

#[test]
fn skipped_biometric_prompt_continues_without_biometrics() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_biometric_save_to_stage(ticket, NOW);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
    assert_eq!(
        finish_biometric_stage(ticket, &[0x22u8; 17], NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let (kind, revision, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_BIOMETRIC_BIND);
    let skipped = work_done_with_revision(
        ticket,
        kind,
        VAULT_SETUP_WORK_RESULT_SKIPPED,
        revision,
        &[],
        NOW + 1,
    );
    assert_eq!(skipped.reply, VAULT_SETUP_OUTCOME_NONE);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_SAVING);
    assert_eq!(snap.feedback, VAULT_SETUP_FEEDBACK_BIOMETRIC_SKIPPED);
    assert_eq!(snap.flags & VAULT_SETUP_FLAG_BIOMETRICS, 0);
    let (kind, _, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
}

#[test]
fn failed_bind_or_cancel_while_bind_is_open_still_retires_the_factor() {
    for case in ["failed", "storage", "uncertain", "lost", "cancel"] {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_biometric_save_to_stage(ticket, NOW);
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
        assert_eq!(
            finish_biometric_stage(ticket, &[0x66u8; 17], NOW).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let (kind, revision, identity) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_BIOMETRIC_BIND);
        assert_eq!(identity, vec![0x66u8; 17]);
        if case == "cancel" {
            let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
            assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
            // A late BIND OK after cancel cannot revive the flow; the factor
            // is still retired once the wallet is proved not written.
            let late = work_done_with_revision(
                ticket,
                kind,
                VAULT_SETUP_WORK_RESULT_OK,
                revision,
                &[],
                NOW + 2,
            );
            assert_eq!(late.reply, VAULT_SETUP_OUTCOME_CANCELLED);
        } else {
            let status = match case {
                "failed" => VAULT_SETUP_WORK_RESULT_FAILED,
                "storage" => VAULT_SETUP_WORK_RESULT_STORAGE,
                "uncertain" => VAULT_SETUP_WORK_RESULT_UNCERTAIN,
                "lost" => VAULT_SETUP_WORK_RESULT_LOST,
                _ => unreachable!(),
            };
            let failed = work_done_with_revision(ticket, kind, status, revision, &[], NOW + 1);
            assert_eq!(failed.reply, VAULT_SETUP_OUTCOME_STORAGE, "case {case}");
        }
        let seen = drive_terminal_releases(ticket, NOW + 3);
        let kinds: Vec<u32> = seen.iter().map(|entry| entry.0).collect();
        assert_eq!(
            kinds,
            vec![
                VAULT_SETUP_WORK_SAVE_RELEASE,
                VAULT_SETUP_WORK_BIOMETRIC_RETIRE
            ],
            "case {case}"
        );
        assert_eq!(seen[1].1, vec![0x66u8; 17], "case {case}");
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
}

#[test]
fn bound_biometric_factor_is_retired_only_after_proved_non_write() {
    // Commit proved unchanged (non-write): release staged handle, retire factor, retire.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_biometric_save_to_stage(ticket, NOW);
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
        finish_biometric_stage(ticket, &[0x33u8; 17], NOW);
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_BIOMETRIC_BIND);
        assert_eq!(
            work_done_with_revision(
                ticket,
                kind,
                VAULT_SETUP_WORK_RESULT_OK,
                revision,
                &[],
                NOW + 1,
            )
            .reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let (kind, commit_revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
        let unchanged = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_SAVE_COMMIT,
            VAULT_SETUP_WORK_RESULT_OK,
            commit_revision,
            &[0],
            NOW + 2,
        );
        assert_eq!(unchanged.reply, VAULT_SETUP_OUTCOME_STORAGE);
        let seen = drive_terminal_releases(ticket, NOW + 3);
        assert_eq!(seen.len(), 2);
        assert_eq!(seen[0].0, VAULT_SETUP_WORK_SAVE_RELEASE);
        assert_eq!(seen[0].1, vec![0x11u8; 32]);
        assert_eq!(seen[1].0, VAULT_SETUP_WORK_BIOMETRIC_RETIRE);
        assert_eq!(seen[1].1, vec![0x33u8; 17]);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
    // Cancel before commit starts is also a proved non-write.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_biometric_save_to_stage(ticket, NOW);
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
        finish_biometric_stage(ticket, &[0x44u8; 17], NOW);
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_BIOMETRIC_BIND);
        work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[],
            NOW + 1,
        );
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 2).reply,
            VAULT_SETUP_OUTCOME_CANCELLED
        );
        let seen = drive_terminal_releases(ticket, NOW + 3);
        let kinds: Vec<u32> = seen.iter().map(|entry| entry.0).collect();
        assert_eq!(
            kinds,
            vec![
                VAULT_SETUP_WORK_SAVE_RELEASE,
                VAULT_SETUP_WORK_BIOMETRIC_RETIRE,
            ]
        );
        assert_eq!(seen[1].1, vec![0x44u8; 17]);
        assert_eq!(snapshot(ticket).outcome, VAULT_SETUP_OUTCOME_CANCELLED);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    }
    // An uncertain commit is proved not written only by a byte-0 release, and
    // the bound factor is removed then by all three ways into cleanup doubt.
    for way in ["byte2", "lost", "deadline"] {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_biometric_save_to_stage(ticket, NOW);
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
        let _ = finish_biometric_stage(ticket, &[0x55u8; 17], NOW);
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_BIOMETRIC_BIND);
        work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[],
            NOW + 1,
        );
        let (kind, commit_revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
        let (expected_outcome, release_at) = match way {
            "byte2" => {
                let uncertain = work_done_with_revision(
                    ticket,
                    kind,
                    VAULT_SETUP_WORK_RESULT_OK,
                    commit_revision,
                    &[2],
                    NOW + 2,
                );
                assert_eq!(uncertain.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
                (VAULT_SETUP_OUTCOME_STORAGE, NOW + 3)
            }
            "lost" => {
                let lost = work_done_with_revision(
                    ticket,
                    kind,
                    VAULT_SETUP_WORK_RESULT_LOST,
                    commit_revision,
                    &[],
                    NOW + 2,
                );
                assert_eq!(lost.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
                (VAULT_SETUP_OUTCOME_STORAGE, NOW + 3)
            }
            "deadline" => {
                let deadline = NOW + 300_000;
                let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FOREGROUND, 0);
                assert_ne!(
                    wake.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP,
                    0
                );
                let snap = snapshot(ticket);
                assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
                assert_eq!(snap.cleanup, 2);
                (VAULT_SETUP_OUTCOME_EXPIRED, deadline + 1)
            }
            _ => unreachable!(),
        };
        let seen = drive_terminal_releases(ticket, release_at);
        let kinds: Vec<u32> = seen.iter().map(|entry| entry.0).collect();
        assert_eq!(
            kinds,
            vec![
                VAULT_SETUP_WORK_SAVE_RELEASE,
                VAULT_SETUP_WORK_BIOMETRIC_RETIRE
            ],
            "way {way}"
        );
        assert_eq!(seen[1].1, vec![0x55u8; 17], "way {way}");
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, expected_outcome, "way {way}");
        assert_eq!(snap.cleanup, 0, "way {way}");
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE, "way {way}");
    }
    // Lasting release doubt never removes the factor.
    {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_biometric_save_to_stage(ticket, NOW);
        let (kind, _, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
        let _ = finish_biometric_stage(ticket, &[0x77u8; 17], NOW);
        let (kind, revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_BIOMETRIC_BIND);
        work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            revision,
            &[],
            NOW + 1,
        );
        let (kind, commit_revision, _) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
        let uncertain = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            commit_revision,
            &[2],
            NOW + 2,
        );
        assert_eq!(uncertain.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        let (kind, release_revision, handle) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_RELEASE);
        assert_eq!(handle, vec![0x11u8; 32]);
        let doubtful = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            release_revision,
            &[2],
            NOW + 3,
        );
        assert_eq!(doubtful.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        assert_eq!(snap.cleanup, 2);
        assert_eq!(
            snap.action, VAULT_SETUP_ACTION_RETIRE,
            "lasting doubt must not remove the bound factor"
        );
    }
}

#[test]
fn secret_holders_account_for_the_setup_grant_and_wipe_on_release() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    let probe = crate::viewing_api::setup_flow::retained_secret_lengths_for_test(ticket).unwrap();
    assert_eq!(
        probe,
        (0, 32, 0, 0, false, 0, 0),
        "the accepted credential grant is held for the save step"
    );
    let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    let probe = crate::viewing_api::setup_flow::retained_secret_lengths_for_test(ticket).unwrap();
    assert_eq!(
        probe,
        (0, 0, 0, 0, false, 32, 0),
        "terminal cleanup owns the grant until the release work"
    );
    let seen = drive_terminal_releases(ticket, NOW + 1);
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
    assert_eq!(seen[0].1.as_slice(), &AUTH);
    let probe = crate::viewing_api::setup_flow::retained_secret_lengths_for_test(ticket).unwrap();
    assert_eq!(probe, (0, 0, 0, 0, false, 0, 0));
}

#[test]
fn secret_holders_empty_after_the_step_that_needs_them() {
    let _guard = crate::lock_process_owner_for_test();
    // Restore input token exists only while the capability is live.
    let restore = begin_restore();
    let child = credential_ticket();
    choose_method(restore, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(restore, child, 1, Some(AUTH), NOW);
    let mut token = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_setup_token(restore, token.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    let probe = crate::viewing_api::setup_flow::retained_secret_lengths_for_test(restore).unwrap();
    assert!(probe.4, "input capability active");
    assert_eq!(probe.1, 32, "accepted grant held before submit");
    let mut valid = [0u8; 48];
    valid[47] = 102;
    assert_eq!(
        unsafe {
            crate::vault_setup_submit(restore, token.as_ptr(), 32, valid.as_ptr(), 48, NOW + 1)
        }
        .reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let probe = crate::viewing_api::setup_flow::retained_secret_lengths_for_test(restore).unwrap();
    assert!(!probe.4, "input token spent");
    assert_eq!(probe.1, 0, "grant moved to the save state");
    assert_eq!(probe.2, 32, "authorization held for the stage step");
    work_done(
        restore,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW + 1,
    );
    let (kind, _, buffer) = work(restore);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
    assert_eq!(buffer.len(), 64);
    work_done(
        restore,
        VAULT_SETUP_WORK_SAVE_STAGE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[0x11u8; 32],
        NOW + 1,
    );
    let probe = crate::viewing_api::setup_flow::retained_secret_lengths_for_test(restore).unwrap();
    assert_eq!(probe.0, 0);
    assert_eq!(probe.1, 0);
    assert_eq!(probe.2, 0, "authorization wiped after the stage step");
    assert_eq!(probe.3, 32, "staged handle held for commit and ack");
    work_done(
        restore,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_OK,
        &[1],
        NOW + 1,
    );
    work_done(
        restore,
        VAULT_SETUP_WORK_SAVE_ACK,
        VAULT_SETUP_WORK_RESULT_OK,
        &[1],
        NOW + 1,
    );
    let probe = crate::viewing_api::setup_flow::retained_secret_lengths_for_test(restore).unwrap();
    assert_eq!(probe, (0, 0, 0, 0, false, 0, 0));
    let _ = crate::vault_work_end(child);
}

fn tx_clock(now_ms: u64) -> [u8; 24] {
    let mut value = [0u8; 24];
    value[..16].fill(1);
    value[16..].copy_from_slice(&now_ms.to_be_bytes());
    value
}

/// Runs real wallet commands 2, 3 and 4 with the setup entry kind and PIN.
/// The acknowledgement returns the gate addition continuation used by stage.
fn drive_real_credential_commands(root: &[u8], pin: &[u8], now_ms: u64) -> [u8; 32] {
    let clock = tx_clock(now_ms);
    let reserved = raw_call(2, [root, &[], &[], &[], &[], &clock, &[], &[6, 1]]);
    assert_eq!(reserved.code, OK, "wallet command 2 reserves");
    let material_bytes = material();
    let prepared = raw_call(
        3,
        [
            root,
            &[],
            &[],
            pin,
            material_bytes.as_slice(),
            &clock,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING, "wallet command 3 probes");
    assert_eq!(prepared.token.len(), 32);
    let committed = raw_call(33, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
    assert_eq!(committed.code, OK, "wallet command 33 settles");
    let grant = raw_call(4, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
    assert_eq!(grant.code, OK, "wallet command 4 grants");
    assert_eq!(grant.token.len(), 32);
    assert!(grant.token.iter().any(|byte| *byte != 0));
    grant.token.try_into().expect("32 byte grant")
}

fn map_wallet_reply_to_work_status(code: u32) -> u32 {
    match code {
        OK => VAULT_SETUP_WORK_RESULT_OK,
        PENDING => VAULT_SETUP_WORK_RESULT_PENDING,
        STORAGE => VAULT_SETUP_WORK_RESULT_STORAGE,
        _ => VAULT_SETUP_WORK_RESULT_FAILED,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum RealSaveTwist {
    None,
    CancelBeforeCommit,
    LockBeforeCommit,
    LockAfterCommit,
    CancelAfterCommit,
    LostCommitReply,
    LockAtAck,
    CancelAtAck,
    LostAckReply,
}

/// One real-wallet save helper: drives words, quiz, wallet command 8 prepare,
/// command 14 stage, command 33 commit and command 4 acknowledgement through
/// the actual files.
fn drive_real_save(
    ticket: u64,
    root: &[u8],
    pin: &[u8],
    now_ms: u64,
    twist: RealSaveTwist,
) -> (VaultLifecycleResult, Vec<u8>) {
    let child = credential_ticket();
    let chosen = choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, now_ms);
    assert_eq!(chosen.reply, VAULT_SETUP_OUTCOME_NONE);
    let grant = drive_real_credential_commands(root, pin, now_ms);
    let intro = child_done(ticket, child, 1, Some(grant), now_ms);
    assert_eq!(intro.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_INTRODUCTION);
    let words = words_for_create(ticket, now_ms);
    let packet = release_words(ticket, now_ms);
    answer_all_quiz(ticket, &words, packet, now_ms);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CONFIRMED);
    let _ = crate::vault_work_end(child);
    start_save(ticket, now_ms, false);
    // Work SAVE_PREPARE: real wallet command 8 reconciles the authenticated store.
    let (kind, _, buffer) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_PREPARE);
    assert!(buffer.is_empty());
    let reply = raw_call(8, [root, &[], &[], &[], &[], &tx_clock(now_ms), &[], &[]]);
    assert_eq!(reply.code, OK, "wallet command 8");
    let next = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        map_wallet_reply_to_work_status(reply.code),
        &reply.extra,
        now_ms,
    );
    assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
    // Work SAVE_STAGE: real wallet command 14 stages the draft with the grant.
    let (kind, revision, buffer) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
    assert_eq!(buffer.len(), 64);
    let draft_token = &buffer[..32];
    let grant = &buffer[32..];
    let reply = raw_call(
        14,
        [root, &[], &[], &[], draft_token, &[], grant, b"\x012026-11"],
    );
    assert_eq!(reply.code, PENDING, "wallet command 14 stages");
    assert_eq!(reply.token.len(), 32);
    assert!(reply.token.iter().any(|byte| *byte != 0));
    let staged_handle = reply.token.clone();
    let next = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_STAGE,
        VAULT_SETUP_WORK_RESULT_OK,
        &reply.token,
        now_ms,
    );
    assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
    let _ = revision;
    // Cancel or Lock before the commit call writes nothing and releases the
    // staged handle through the real wallet command 10.
    if matches!(
        twist,
        RealSaveTwist::CancelBeforeCommit | RealSaveTwist::LockBeforeCommit
    ) {
        let (expected_outcome, expected_phase, expected_reply) =
            if twist == RealSaveTwist::CancelBeforeCommit {
                let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, now_ms + 1);
                assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
                (
                    VAULT_SETUP_OUTCOME_CANCELLED,
                    VAULT_SETUP_PHASE_CANCELLED,
                    VAULT_SETUP_OUTCOME_CANCELLED,
                )
            } else {
                let _ = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, now_ms + 1, 0, 0);
                (
                    VAULT_SETUP_OUTCOME_INTERRUPTED,
                    VAULT_SETUP_PHASE_FAILED,
                    VAULT_SETUP_OUTCOME_INTERRUPTED,
                )
            };
        let snap = snapshot(ticket);
        assert_eq!(snap.outcome, expected_outcome);
        assert_eq!(snap.phase, expected_phase);
        assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
        let (kind, release_revision, staged) = work(ticket);
        assert_eq!(kind, VAULT_SETUP_WORK_SAVE_RELEASE);
        assert_eq!(staged, staged_handle);
        let release = raw_call(10, [&[], &[], &[], &[], &[], &[], &staged, &[]]);
        assert_eq!(release.code, OK, "wallet command 10 cancels staged");
        let done = work_done_with_revision(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            release_revision,
            &release.extra,
            now_ms + 2,
        );
        assert_eq!(done.reply, expected_reply);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
        let saved = crate::storage::with_wallet(|files| files.document_required()).unwrap();
        return (done, saved.to_vec());
    }
    // Work SAVE_COMMIT: real wallet command 33 persists the staged document.
    let (kind, commit_revision, handle) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    assert_eq!(handle, staged_handle);
    let commit_reply = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged_handle, &[]]);
    assert_eq!(commit_reply.code, OK, "wallet command 33 commits");
    assert_eq!(commit_reply.extra.as_slice(), &[1]);
    match twist {
        RealSaveTwist::LockAfterCommit => {
            let _ = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, now_ms + 1, 0, 0);
            assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
        }
        RealSaveTwist::CancelAfterCommit => {
            let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, now_ms + 1);
            assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_NONE);
            assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
        }
        _ => {}
    }
    if twist == RealSaveTwist::LostCommitReply {
        let lost = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_SAVE_COMMIT,
            VAULT_SETUP_WORK_RESULT_LOST,
            commit_revision,
            &[],
            now_ms + 1,
        );
        assert_eq!(lost.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_FAILED);
        let late = work_done_with_revision(
            ticket,
            VAULT_SETUP_WORK_SAVE_COMMIT,
            VAULT_SETUP_WORK_RESULT_STORAGE,
            commit_revision,
            &commit_reply.extra,
            now_ms + 2,
        );
        assert_eq!(late.reply, VAULT_SETUP_OUTCOME_COMPLETED);
        let saved = crate::storage::with_wallet(|files| files.document_required()).unwrap();
        assert!(saved.iter().any(|byte| *byte != 0));
        crate::vault_api::assert_draft_empty_for_test();
        return (late, saved.to_vec());
    }
    let next = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        map_wallet_reply_to_work_status(commit_reply.code),
        &commit_reply.extra,
        now_ms,
    );
    assert_eq!(next.reply, VAULT_SETUP_OUTCOME_NONE);
    // Work SAVE_ACK: real wallet command 4 acknowledges; success carries no
    // settlement byte because only command 33 sends one.
    let (kind, _, handle) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_ACK);
    assert_eq!(handle, staged_handle);
    match twist {
        RealSaveTwist::LockAtAck => {
            let _ = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, now_ms + 2, 0, 0);
            assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
            assert_eq!(raw_call(6, [&[]; 8]).code, OK, "wallet command 6 locks");
        }
        RealSaveTwist::CancelAtAck => {
            let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, now_ms + 2);
            assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_NONE);
            assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_SAVING);
        }
        _ => {}
    }
    let ack_reply = raw_call(4, [&[], &[], &[], &[], &[], &[], &staged_handle, &[]]);
    let saved = crate::storage::with_wallet(|files| files.document_required()).unwrap();
    assert!(saved.iter().any(|byte| *byte != 0));
    let completed = if twist == RealSaveTwist::LostAckReply {
        work_done(
            ticket,
            VAULT_SETUP_WORK_SAVE_ACK,
            VAULT_SETUP_WORK_RESULT_LOST,
            &[],
            now_ms + 3,
        )
    } else {
        if matches!(
            twist,
            RealSaveTwist::LockAfterCommit | RealSaveTwist::LockAtAck
        ) {
            assert_ne!(
                ack_reply.code, OK,
                "Lock invalidates the gate so ACK is refused"
            );
        } else {
            assert_eq!(ack_reply.code, OK, "wallet command 4 acknowledges");
            assert!(
                ack_reply.extra.is_empty(),
                "command 4 sends no settlement byte"
            );
        }
        work_done(
            ticket,
            VAULT_SETUP_WORK_SAVE_ACK,
            map_wallet_reply_to_work_status(ack_reply.code),
            &ack_reply.extra,
            now_ms + 3,
        )
    };
    (completed, saved.to_vec())
}

#[test]
fn real_wallet_save_completes_through_commands_with_pin() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let initial = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(initial.code, OK);
    let ticket = begin_create();
    let (completed, saved) = drive_real_save(ticket, &root, b"123456", NOW, RealSaveTwist::None);
    assert_eq!(completed.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_SAVE_COMMITTED, 0);
    assert_ne!(saved.as_slice(), initial.doc.as_slice());
    crate::vault_api::assert_draft_empty_for_test();
    let presentation = call(11, [&[]; 8]);
    assert_eq!(presentation.code, OK);
    assert_eq!(presentation.extra.len(), 149);
    assert_eq!(&presentation.extra[132..141], b"\x01\x012026-11");
    let _ = crate::vault_work_end(ticket);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn real_wallet_setup_runs_twice_in_one_process() {
    let _guard = crate::global_c_abi_test_guard();
    for run in 0..2u64 {
        let now_ms = NOW + run * 100;
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let initial = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
        assert_eq!(initial.code, OK, "run {run}");
        let ticket = begin_create();
        let (completed, saved) =
            drive_real_save(ticket, &root, b"123456", now_ms, RealSaveTwist::None);
        assert_eq!(completed.reply, VAULT_SETUP_OUTCOME_COMPLETED, "run {run}");
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED, "run {run}");
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
        assert_ne!(saved.as_slice(), initial.doc.as_slice(), "run {run}");
        crate::vault_api::assert_draft_empty_for_test();
        if snap.action == VAULT_SETUP_ACTION_RETIRE {
            let retired = crate::vault_setup_effects_done(ticket, FOREGROUND, now_ms + 4);
            assert_eq!(retired.reply, VAULT_SETUP_OUTCOME_COMPLETED, "run {run}");
        }
        assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
        assert_eq!(call(6, [&[]; 8]).code, OK, "run {run}");
    }
}

#[test]
fn real_wallet_cancel_releases_the_setup_grant_in_the_wallet() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let initial = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(initial.code, OK);
    let ticket = begin_create();
    let child = credential_ticket();
    let chosen = choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    assert_eq!(chosen.reply, VAULT_SETUP_OUTCOME_NONE);
    let grant = drive_real_credential_commands(&root, b"123456", NOW);
    assert_eq!(
        child_done(ticket, child, 1, Some(grant), NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert!(
        crate::wallet_api::gate_addition_present_for_test(),
        "credential ack holds the addition continuation"
    );
    let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    let (kind, revision, bytes) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
    assert_eq!(bytes.as_slice(), &grant);
    let release = raw_call(10, [&[], &[], &[], &[], &[], &[], &grant, &[]]);
    assert_eq!(release.code, OK, "wallet command 10 cancels the grant");
    assert_eq!(release.extra.as_slice(), &[0]);
    assert!(
        !crate::wallet_api::gate_addition_present_for_test(),
        "the wallet gate addition is gone"
    );
    let done = work_done_with_revision(
        ticket,
        kind,
        VAULT_SETUP_WORK_RESULT_OK,
        revision,
        &release.extra,
        NOW + 2,
    );
    assert_eq!(done.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_RETIRE);
    let after = crate::storage::with_wallet(|files| files.document_required()).unwrap();
    assert_eq!(after.as_slice(), initial.doc.as_slice());
    let _ = crate::vault_work_end(child);
    let _ = crate::vault_work_end(ticket);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn real_wallet_save_reports_completed_around_commit_and_ack_errors() {
    for twist in [
        RealSaveTwist::CancelBeforeCommit,
        RealSaveTwist::LockBeforeCommit,
        RealSaveTwist::LockAfterCommit,
        RealSaveTwist::CancelAfterCommit,
        RealSaveTwist::LostCommitReply,
        RealSaveTwist::LockAtAck,
        RealSaveTwist::CancelAtAck,
        RealSaveTwist::LostAckReply,
    ] {
        let _guard = crate::global_c_abi_test_guard();
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let initial = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
        assert_eq!(initial.code, OK);
        let ticket = begin_create();
        let (completed, saved) = drive_real_save(ticket, &root, b"123456", NOW, twist);
        let snap = snapshot(ticket);
        if matches!(
            twist,
            RealSaveTwist::CancelBeforeCommit | RealSaveTwist::LockBeforeCommit
        ) {
            let (outcome, phase) = if twist == RealSaveTwist::CancelBeforeCommit {
                (VAULT_SETUP_OUTCOME_CANCELLED, VAULT_SETUP_PHASE_CANCELLED)
            } else {
                (VAULT_SETUP_OUTCOME_INTERRUPTED, VAULT_SETUP_PHASE_FAILED)
            };
            assert_eq!(completed.reply, outcome, "twist {twist:?}");
            assert_eq!(snap.phase, phase, "twist {twist:?}");
            assert_eq!(snap.outcome, outcome);
            assert_eq!(
                saved.as_slice(),
                initial.doc.as_slice(),
                "cancel or Lock before commit writes nothing"
            );
        } else {
            assert_eq!(
                completed.reply, VAULT_SETUP_OUTCOME_COMPLETED,
                "twist {twist:?}"
            );
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED, "twist {twist:?}");
            assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
            assert_ne!(saved.as_slice(), initial.doc.as_slice());
        }
        crate::vault_api::assert_draft_empty_for_test();
        let _ = crate::vault_work_end(ticket);
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }
}

fn real_credential_snapshot(ticket: u64) -> VaultCredentialSnapshot {
    crate::vault_credential_snapshot(ticket)
}

fn real_credential_ack(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    let snap = real_credential_snapshot(ticket);
    crate::vault_credential_ack_action(ticket, snap.revision, now_ms)
}

fn real_credential_token(ticket: u64) -> Vec<u8> {
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    assert!(out.iter().any(|byte| *byte != 0));
    out.to_vec()
}

fn real_credential_submit(ticket: u64, token: &[u8], now_ms: u64) -> VaultLifecycleResult {
    unsafe { crate::vault_credential_submit(ticket, token.as_ptr(), token.len(), now_ms) }
}

fn real_credential_work_done(
    ticket: u64,
    work: u32,
    status: u32,
    bytes: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
    let snap = real_credential_snapshot(ticket);
    let ptr = if bytes.is_empty() {
        std::ptr::null()
    } else {
        bytes.as_ptr()
    };
    unsafe {
        crate::vault_credential_work_done(
            ticket,
            work,
            status,
            snap.revision,
            ptr,
            bytes.len(),
            now_ms,
        )
    }
}

fn real_credential_probe(
    ticket: u64,
    credential: &[u8],
    candidate: &[u8],
    now_ms: u64,
) -> VaultLifecycleResult {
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

fn real_credential_begin(
    ticket: u64,
    kind: u32,
    purpose: u32,
    parent: u64,
    now_ms: u64,
) -> VaultLifecycleResult {
    let boot = [1u8; 24];
    unsafe {
        crate::vault_credential_begin(
            ticket,
            kind,
            purpose,
            parent,
            crate::viewing_api::VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            now_ms,
            FOREGROUND,
            0,
            boot.as_ptr(),
            boot.len(),
        )
    }
}

fn drive_real_setup_child(parent: u64, child: u64, root: &[u8], pin: &[u8], now_ms: u64) {
    let begun = real_credential_begin(
        child,
        crate::viewing_api::VAULT_CREDENTIAL_KIND_SETUP,
        crate::viewing_api::VAULT_CREDENTIAL_PURPOSE_SET,
        parent,
        now_ms,
    );
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(
        begun.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let first_snap = real_credential_snapshot(child);
    assert_eq!(
        first_snap.action,
        crate::viewing_api::VAULT_CREDENTIAL_ACTION_PROMPT
    );
    let _ = real_credential_ack(child, now_ms);
    let first = real_credential_token(child);
    assert_eq!(
        real_credential_submit(child, &first, now_ms).reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let second_snap = real_credential_snapshot(child);
    assert_eq!(
        second_snap.action,
        crate::viewing_api::VAULT_CREDENTIAL_ACTION_PROMPT
    );
    let _ = real_credential_ack(child, now_ms);
    let second = real_credential_token(child);
    assert_eq!(
        real_credential_submit(child, &second, now_ms).reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        real_credential_snapshot(child).action,
        crate::viewing_api::VAULT_CREDENTIAL_ACTION_ROOT_READ
    );
    let rooted = real_credential_work_done(
        child,
        crate::viewing_api::VAULT_CREDENTIAL_WORK_ROOT_READ,
        crate::viewing_api::VAULT_CREDENTIAL_WORK_RESULT_OK,
        root,
        now_ms,
    );
    assert_eq!(
        rooted.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        real_credential_snapshot(child).action,
        crate::viewing_api::VAULT_CREDENTIAL_ACTION_PROBE
    );
    let probed = real_credential_probe(child, pin, pin, now_ms);
    assert_eq!(
        probed.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE,
        "real setup child probe"
    );
    assert_eq!(
        real_credential_snapshot(child).action,
        crate::viewing_api::VAULT_CREDENTIAL_ACTION_STEP
    );
    let committed = crate::vault_credential_step(child, now_ms);
    assert_eq!(
        committed.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let acknowledged = crate::vault_credential_step(child, now_ms);
    assert_eq!(
        acknowledged.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_COMPLETED
    );
}

fn unlock_saved_wallet_with_real_pin(root: &[u8], pin: &[u8], now_ms: u64) {
    let ticket = credential_ticket();
    let begun = real_credential_begin(
        ticket,
        crate::viewing_api::VAULT_CREDENTIAL_KIND_UNLOCK,
        crate::viewing_api::VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        0,
        now_ms,
    );
    assert_eq!(
        begun.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let issued = real_credential_token(ticket);
    assert_eq!(
        real_credential_submit(ticket, &issued, now_ms).reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        real_credential_snapshot(ticket).action,
        crate::viewing_api::VAULT_CREDENTIAL_ACTION_ROOT_READ
    );
    let rooted = real_credential_work_done(
        ticket,
        crate::viewing_api::VAULT_CREDENTIAL_WORK_ROOT_READ,
        crate::viewing_api::VAULT_CREDENTIAL_WORK_RESULT_OK,
        root,
        now_ms,
    );
    assert_eq!(
        rooted.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        real_credential_snapshot(ticket).action,
        crate::viewing_api::VAULT_CREDENTIAL_ACTION_PROBE
    );
    let probed = real_credential_probe(ticket, pin, &[], now_ms);
    assert_eq!(
        probed.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE,
        "unlock probe"
    );
    assert_eq!(
        real_credential_snapshot(ticket).action,
        crate::viewing_api::VAULT_CREDENTIAL_ACTION_POLICY_READ
    );
    let policy = real_credential_work_done(
        ticket,
        crate::viewing_api::VAULT_CREDENTIAL_WORK_POLICY_READ,
        crate::viewing_api::VAULT_CREDENTIAL_WORK_RESULT_OK,
        &[0, 1],
        now_ms,
    );
    assert_eq!(
        policy.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        real_credential_snapshot(ticket).action,
        crate::viewing_api::VAULT_CREDENTIAL_ACTION_STEP
    );
    let committed = crate::vault_credential_step(ticket, now_ms);
    assert_eq!(
        committed.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_NONE
    );
    let completed = crate::vault_credential_step(ticket, now_ms);
    assert_eq!(
        completed.reply,
        crate::viewing_api::VAULT_CREDENTIAL_OUTCOME_COMPLETED,
        "saved wallet unlocks with the PIN"
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn real_first_setup_keeps_its_ticket_runs_a_real_credential_child_and_unlocks() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let initial = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(initial.code, OK);
    let ticket = begin_create();
    assert_eq!(
        crate::vault_work_retirement(ticket),
        0,
        "empty-store begin must not retire its own setup ticket"
    );
    let child = credential_ticket();
    assert_eq!(
        choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW + 1).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    drive_real_setup_child(ticket, child, &root, b"123456", NOW + 1);
    let introduced = snapshot(ticket);
    assert_eq!(
        introduced.phase, VAULT_SETUP_PHASE_INTRODUCTION,
        "real child grant is taken by the setup parent"
    );
    let words = words_for_create(ticket, NOW + 2);
    let packet = release_words(ticket, NOW + 2);
    answer_all_quiz(ticket, &words, packet, NOW + 2);
    start_save(ticket, NOW + 2, false);
    let (kind, _, prepare) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_PREPARE);
    assert!(prepare.is_empty());
    let reply = raw_call(8, [&root, &[], &[], &[], &[], &tx_clock(NOW + 2), &[], &[]]);
    assert_eq!(reply.code, OK, "real wallet command 8");
    assert_eq!(
        work_done(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            &reply.extra,
            NOW + 2
        )
        .reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let (kind, _, buffer) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
    assert_eq!(buffer.len(), 64);
    let draft_token = &buffer[..32];
    let real_grant = &buffer[32..];
    assert_eq!(real_grant.len(), 32);
    assert!(real_grant.iter().any(|byte| *byte != 0));
    let staged = raw_call(
        14,
        [
            &root,
            &[],
            &[],
            &[],
            draft_token,
            &[],
            real_grant,
            b"\x012026-11",
        ],
    );
    assert_eq!(staged.code, PENDING, "real wallet command 14");
    assert_eq!(staged.token.len(), 32);
    assert_eq!(
        work_done(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            &staged.token,
            NOW + 2
        )
        .reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let (kind, _, handle) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    assert_eq!(handle, staged.token);
    let committed = raw_call(33, [&[], &[], &[], &[], &[], &[], &handle, &[]]);
    assert_eq!(committed.code, OK, "real wallet command 33");
    assert_eq!(committed.extra.as_slice(), &[1]);
    assert_eq!(
        work_done(
            ticket,
            kind,
            VAULT_SETUP_WORK_RESULT_OK,
            &committed.extra,
            NOW + 2
        )
        .reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let (kind, _, handle) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_ACK);
    let acknowledged = raw_call(4, [&[], &[], &[], &[], &[], &[], &handle, &[]]);
    assert_eq!(acknowledged.code, OK, "real wallet command 4");
    assert!(acknowledged.extra.is_empty());
    let completed = work_done(
        ticket,
        kind,
        VAULT_SETUP_WORK_RESULT_OK,
        &acknowledged.extra,
        NOW + 2,
    );
    assert_eq!(completed.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let saved = crate::storage::with_wallet(|files| files.document_required()).unwrap();
    assert_ne!(saved.as_slice(), initial.doc.as_slice());
    crate::vault_api::assert_draft_empty_for_test();
    let _ = crate::vault_work_end(child);
    if snapshot(ticket).action == VAULT_SETUP_ACTION_RETIRE {
        let _ = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 3);
    }
    let _ = crate::vault_work_end(ticket);
    assert_eq!(call(6, [&[]; 8]).code, OK);
    unlock_saved_wallet_with_real_pin(&root, b"123456", NOW + 3);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

fn prepare_occupied_addition() -> zeroize::Zeroizing<Vec<u8>> {
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (_, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    assert_eq!(
        call(17, [&[]; 8]).code,
        OK,
        "addition transfer becomes pending"
    );
    root
}

fn retire_setup_for_next(ticket: u64, now_ms: u64) {
    let snap = snapshot(ticket);
    if snap.action != 0 && snap.action != VAULT_SETUP_ACTION_RETIRE {
        let _ = drive_terminal_releases(ticket, now_ms);
    }
    if snapshot(ticket).action == VAULT_SETUP_ACTION_RETIRE {
        let _ = crate::vault_setup_effects_done(ticket, FOREGROUND, now_ms + 1);
    }
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn occupied_addition_claims_on_entry_and_renews_after_cancel() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = prepare_occupied_addition();
    let ticket = begin_create();
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_CHOICE);
    assert_eq!(snap.flags & VAULT_SETUP_FLAG_ADDITION_RENEWED, 0);
    let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    let snap = wait_for_addition_flag(ticket, VAULT_SETUP_FLAG_ADDITION_RENEWED);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_CANCELLED);
    assert_ne!(
        snap.flags & VAULT_SETUP_FLAG_ADDITION_RENEWED,
        0,
        "Rust renewed the cancelled addition"
    );
    assert_eq!(snap.flags & VAULT_SETUP_FLAG_ADDITION_LOCKED, 0);
    retire_setup_for_next(ticket, NOW + 2);
    // The renewed one-use permission is claimable by the successor entry.
    let successor = begin_create();
    assert_eq!(snapshot(successor).phase, VAULT_SETUP_PHASE_CHOICE);
    let cancelled = action(successor, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 4);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    assert_ne!(
        wait_for_addition_flag(successor, VAULT_SETUP_FLAG_ADDITION_RENEWED).flags
            & VAULT_SETUP_FLAG_ADDITION_RENEWED,
        0
    );
    retire_setup_for_next(successor, NOW + 5);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn occupied_addition_completes_through_real_wallet_commands() {
    let _guard = crate::global_c_abi_test_guard();
    let root = prepare_occupied_addition();
    let before = crate::storage::with_wallet(|files| files.document_required()).unwrap();
    let ticket = begin_create();
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CHOICE);
    let (completed, saved) =
        drive_real_save(ticket, &root, b"123456", NOW + 1, RealSaveTwist::None);
    assert_eq!(completed.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED);
    assert_eq!(snap.flags & VAULT_SETUP_FLAG_ADDITION_RENEWED, 0);
    assert_eq!(snap.flags & VAULT_SETUP_FLAG_ADDITION_LOCKED, 0);
    assert_ne!(saved.as_slice(), before.as_slice(), "wallet was added");
    assert!(!crate::wallet_api::gate_addition_present_for_test());
    assert_eq!(call(18, [&[]; 8]).code, STALE);
    crate::vault_api::assert_draft_empty_for_test();
    if snap.action == VAULT_SETUP_ACTION_RETIRE {
        let retired = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 5);
        assert_eq!(retired.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    }
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn user_lock_after_addition_grant_keeps_the_lock_receipt_valid() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = prepare_occupied_addition();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let lock = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_USER_LOCK,
        NOW + 1,
        FOREGROUND,
        0,
    );
    assert_eq!(lock.status, VaultNativeStatus::Ok);
    assert_ne!(lock.ticket, 0, "user Lock ticket");
    for _ in 0..4 {
        let drained = crate::vault_lifecycle_event(
            crate::viewing_api::lifecycle::LIFECYCLE_DRAIN,
            NOW + 1,
            0,
            0,
        );
        assert_eq!(drained.status, VaultNativeStatus::Ok);
    }
    let seen = drive_terminal_releases(ticket, NOW + 2);
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0].0, VAULT_SETUP_WORK_RELEASE_GRANT);
    assert_eq!(seen[0].1.as_slice(), &AUTH);
    let snap = wait_for_addition_flag(ticket, VAULT_SETUP_FLAG_ADDITION_LOCKED);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_ADDITION_LOCKED, 0);
    assert_eq!(snap.flags & VAULT_SETUP_FLAG_ADDITION_RENEWED, 0);
    let _ = crate::vault_work_end(child);
    let _ = crate::vault_work_end(ticket);
    let mut answer = None;
    for _ in 0..16 {
        let _ = crate::vault_lifecycle_event(
            crate::viewing_api::lifecycle::LIFECYCLE_DRAIN,
            NOW + 3,
            0,
            0,
        );
        let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 4, FOREGROUND, lock.ticket);
        if wake.reply != 0 {
            answer = Some(wake);
            break;
        }
    }
    let answer = answer.expect("the user Lock answer arrives");
    assert_eq!(
        answer.reply,
        crate::viewing_api::lifecycle::LIFECYCLE_REPLY_LOCKED,
        "cleanup must not invalidate the user's own Lock receipt"
    );
    assert_ne!(
        answer.effects & crate::viewing_api::lifecycle::LIFECYCLE_EFFECT_RESUME,
        0,
        "the user's Lock resume effect is kept"
    );
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn stale_addition_claim_is_refused() {
    // Occupied store without a pending transfer: claim of a stale addition fails.
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (_, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let ticket = setup_ticket();
    let refused = begin(ticket, VAULT_SETUP_MODE_CREATE, NOW);
    assert_eq!(refused.status, VaultNativeStatus::Ok);
    assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_STALE);
    let _ = crate::vault_work_end(ticket);
    // A pending transfer revoked by Lock is stale too.
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (_, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    assert_eq!(call(17, [&[]; 8]).code, OK);
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let ticket = setup_ticket();
    let refused = begin(ticket, VAULT_SETUP_MODE_CREATE, NOW + 1);
    assert_eq!(refused.reply, VAULT_SETUP_OUTCOME_STALE);
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn addition_lock_at_each_step_records_locked_and_revokes_the_claim() {
    for stage in ["choice", "introduction", "words", "quiz", "confirmed"] {
        let _guard = crate::global_c_abi_test_guard();
        let _root = prepare_occupied_addition();
        let ticket = begin_create();
        let child = credential_ticket();
        if stage != "choice" {
            choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
        }
        if matches!(stage, "introduction" | "words" | "quiz" | "confirmed") {
            child_done(ticket, child, 1, Some(AUTH), NOW);
        }
        let words = if matches!(stage, "words" | "quiz" | "confirmed") {
            words_for_create(ticket, NOW)
        } else {
            Vec::new()
        };
        let mut packet = Vec::new();
        if matches!(stage, "quiz" | "confirmed") {
            packet = release_words(ticket, NOW);
        }
        if stage == "confirmed" {
            answer_all_quiz(ticket, &words, packet, NOW);
        }
        let _ = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, NOW + 1, 0, 0);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "stage {stage}");
        assert_eq!(
            snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED,
            "stage {stage}"
        );
        if snap.action == VAULT_SETUP_ACTION_SECRET_ERASE {
            assert_eq!(
                erased(ticket, SETUP_CAUSE_INTERRUPTED, true, NOW + 2).status,
                VaultNativeStatus::Ok,
                "stage {stage}"
            );
        }
        let _ = drive_terminal_releases(ticket, NOW + 3);
        let snap = wait_for_addition_flag(ticket, VAULT_SETUP_FLAG_ADDITION_LOCKED);
        assert_ne!(
            snap.flags & VAULT_SETUP_FLAG_ADDITION_LOCKED,
            0,
            "stage {stage}: Rust locked the addition"
        );
        assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE, "stage {stage}");
        let _ = crate::vault_work_end(child);
        retire_setup_for_next(ticket, NOW + 4);
        assert_eq!(
            call(18, [&[]; 8]).code,
            STALE,
            "stage {stage}: the claimed addition permission is revoked"
        );
        assert!(
            !crate::wallet_api::gate_addition_present_for_test(),
            "stage {stage}: a locked addition leaves no claim for a successor"
        );
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }
}

#[test]
fn ordinary_first_setup_has_no_addition_decision_and_stays_unchanged() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let initial = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(initial.code, OK);
    let ticket = begin_create();
    let snap = snapshot(ticket);
    assert_eq!(snap.mode, VAULT_SETUP_MODE_CREATE);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_CHOICE);
    let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    let snap = snapshot(ticket);
    assert_eq!(snap.flags & VAULT_SETUP_FLAG_ADDITION_RENEWED, 0);
    assert_eq!(snap.flags & VAULT_SETUP_FLAG_ADDITION_LOCKED, 0);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    let _ = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 2);
    let _ = crate::vault_work_end(ticket);
    let doc = crate::storage::with_wallet(|files| files.document_required()).unwrap();
    assert_eq!(doc.as_slice(), initial.doc.as_slice());
}

fn rec_action_name(action: u32) -> &'static str {
    match action {
        VAULT_SETUP_ACTION_PROMPT => "PROMPT",
        VAULT_SETUP_ACTION_WORK => "WORK",
        VAULT_SETUP_ACTION_SECRET_ERASE => "SECRET_ERASE",
        VAULT_SETUP_ACTION_RETIRE => "RETIRE",
        _ => "NONE",
    }
}

fn rec_phase_name(phase: u32) -> &'static str {
    match phase {
        VAULT_SETUP_PHASE_CHOICE => "CHOICE",
        VAULT_SETUP_PHASE_CREDENTIAL => "CREDENTIAL",
        VAULT_SETUP_PHASE_INTRODUCTION => "INTRODUCTION",
        VAULT_SETUP_PHASE_WORDS_READY => "WORDS_READY",
        VAULT_SETUP_PHASE_QUIZ_READY => "QUIZ_READY",
        VAULT_SETUP_PHASE_EXHAUSTED => "EXHAUSTED",
        VAULT_SETUP_PHASE_CONFIRMED => "CONFIRMED",
        VAULT_SETUP_PHASE_SAVING => "SAVING",
        VAULT_SETUP_PHASE_RESTORE_INPUT => "RESTORE_INPUT",
        VAULT_SETUP_PHASE_COMPLETED => "COMPLETED",
        VAULT_SETUP_PHASE_CANCELLED => "CANCELLED",
        VAULT_SETUP_PHASE_CANCELLED_AFTER_BACKUP_EXHAUSTION => "CANCELLED_AFTER_BACKUP_EXHAUSTION",
        VAULT_SETUP_PHASE_FAILED => "FAILED",
        _ => "NONE",
    }
}

fn rec_outcome_name(outcome: u32) -> &'static str {
    match outcome {
        VAULT_SETUP_OUTCOME_NONE => "NONE",
        VAULT_SETUP_OUTCOME_COMPLETED => "COMPLETED",
        VAULT_SETUP_OUTCOME_CANCELLED => "CANCELLED",
        VAULT_SETUP_OUTCOME_BACKUP_EXHAUSTED => "BACKUP_EXHAUSTED",
        VAULT_SETUP_OUTCOME_STORAGE => "STORAGE",
        VAULT_SETUP_OUTCOME_EXPIRED => "EXPIRED",
        VAULT_SETUP_OUTCOME_INACTIVE => "INACTIVE",
        VAULT_SETUP_OUTCOME_UNAVAILABLE => "UNAVAILABLE",
        VAULT_SETUP_OUTCOME_BUSY => "BUSY",
        VAULT_SETUP_OUTCOME_STALE => "STALE",
        VAULT_SETUP_OUTCOME_INVALID_REQUEST => "INVALID_REQUEST",
        VAULT_SETUP_OUTCOME_REWOUND => "REWOUND",
        VAULT_SETUP_OUTCOME_DENIED => "DENIED",
        VAULT_SETUP_OUTCOME_INTERRUPTED => "INTERRUPTED",
        VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN => "CLEANUP_UNCERTAIN",
        VAULT_SETUP_OUTCOME_INVALID_WORDS => "INVALID_WORDS",
        VAULT_SETUP_OUTCOME_ABSENT => "ABSENT",
        VAULT_SETUP_OUTCOME_CLOSED => "CLOSED",
        VAULT_SETUP_OUTCOME_SCREEN_CAPTURE => "SCREEN_CAPTURE",
        VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE => "SCREENSHOT_EXPOSURE",
        VAULT_SETUP_OUTCOME_CHOICE_CORRECT => "CHOICE_CORRECT",
        VAULT_SETUP_OUTCOME_CHOICE_WRONG => "CHOICE_WRONG",
        _ => "UNKNOWN",
    }
}

fn rec_refusal_name(refusal: u32) -> &'static str {
    match refusal {
        VAULT_SETUP_REFUSAL_NONE => "NONE",
        VAULT_SETUP_REFUSAL_STORAGE => "STORAGE",
        VAULT_SETUP_REFUSAL_EXPIRED => "EXPIRED",
        VAULT_SETUP_REFUSAL_INACTIVE => "INACTIVE",
        VAULT_SETUP_REFUSAL_UNAVAILABLE => "UNAVAILABLE",
        VAULT_SETUP_REFUSAL_DENIED => "DENIED",
        VAULT_SETUP_REFUSAL_SCREEN_CAPTURE => "SCREEN_CAPTURE",
        VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE => "SCREENSHOT_EXPOSURE",
        _ => "UNKNOWN",
    }
}

fn rec_cause_name(cause: u32) -> &'static str {
    match cause {
        SETUP_CAUSE_NONE => "NONE",
        SETUP_CAUSE_CANCELLED => "CANCELLED",
        SETUP_CAUSE_INTERRUPTED => "INTERRUPTED",
        SETUP_CAUSE_UNAVAILABLE => "UNAVAILABLE",
        SETUP_CAUSE_EXPIRED => "EXPIRED",
        SETUP_CAUSE_CAPTURE => "CAPTURE",
        SETUP_CAUSE_EXPOSURE => "EXPOSURE",
        _ => "UNKNOWN",
    }
}

fn rec_cleanup_name(cleanup: u32) -> &'static str {
    match cleanup {
        0 => "NONE",
        1 => "SETTLED",
        2 => "UNCERTAIN",
        _ => "UNKNOWN",
    }
}

fn rec_work_name(work: u32) -> &'static str {
    match work {
        VAULT_SETUP_WORK_NONE => "NONE",
        VAULT_SETUP_WORK_DRAFT_WORDS => "DRAFT_WORDS",
        VAULT_SETUP_WORK_QUIZ_CHOICES => "QUIZ_CHOICES",
        VAULT_SETUP_WORK_SAVE_PREPARE => "SAVE_PREPARE",
        VAULT_SETUP_WORK_SAVE_STAGE => "SAVE_STAGE",
        VAULT_SETUP_WORK_BIOMETRIC_BIND => "BIOMETRIC_BIND",
        VAULT_SETUP_WORK_SAVE_COMMIT => "SAVE_COMMIT",
        VAULT_SETUP_WORK_SAVE_ACK => "SAVE_ACK",
        VAULT_SETUP_WORK_BIOMETRIC_RETIRE => "BIOMETRIC_RETIRE",
        VAULT_SETUP_WORK_SAVE_RELEASE => "SAVE_RELEASE",
        VAULT_SETUP_WORK_RELEASE_GRANT => "RELEASE_GRANT",
        _ => "UNKNOWN",
    }
}

fn rec_flags(flags: u32) -> Vec<&'static str> {
    let mut names = Vec::new();
    for (bit, name) in [
        (VAULT_SETUP_FLAG_SUSPENDED, "SUSPENDED"),
        (VAULT_SETUP_FLAG_QUIZ_PROTECTED, "QUIZ_PROTECTED"),
        (VAULT_SETUP_FLAG_WORDS_RELEASED, "WORDS_RELEASED"),
        (VAULT_SETUP_FLAG_INPUT_ACTIVE, "INPUT_ACTIVE"),
        (VAULT_SETUP_FLAG_BIOMETRICS, "BIOMETRICS"),
        (VAULT_SETUP_FLAG_CREDENTIAL_ACCEPTED, "CREDENTIAL_ACCEPTED"),
        (VAULT_SETUP_FLAG_CREDENTIAL_REWOUND, "CREDENTIAL_REWOUND"),
        (VAULT_SETUP_FLAG_BORROW_OPEN, "BORROW_OPEN"),
        (VAULT_SETUP_FLAG_SAVE_COMMITTED, "SAVE_COMMITTED"),
        (VAULT_SETUP_FLAG_RETIRED, "RETIRED"),
        (VAULT_SETUP_FLAG_ADDITION_RENEWED, "ADDITION_RENEWED"),
        (VAULT_SETUP_FLAG_ADDITION_LOCKED, "ADDITION_LOCKED"),
    ] {
        if flags & bit != 0 {
            names.push(name);
        }
    }
    names
}

fn rec_effects(effects: u32) -> Vec<&'static str> {
    if effects & crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP != 0 {
        vec!["SETUP_CHANGED"]
    } else {
        Vec::new()
    }
}

fn rec_step(
    steps: &mut Vec<serde_json::Value>,
    op: &str,
    ticket: u64,
    reply: &str,
    effects: u32,
    work: Option<(u32, usize)>,
) {
    let snap = snapshot(ticket);
    let mut value = serde_json::json!({
        "op": op,
        "reply": reply,
        "effects": rec_effects(effects),
        "snapshot": {
            "phase": rec_phase_name(snap.phase),
            "action": rec_action_name(snap.action),
            "revision": snap.revision,
            "outcome": rec_outcome_name(snap.outcome),
            "refusal": rec_refusal_name(snap.refusal),
            "cleanup": rec_cleanup_name(snap.cleanup),
            "quiz_end": rec_cause_name(snap.quiz_end),
            "round": snap.round,
            "tries_left": snap.tries_left,
            "flags": rec_flags(snap.flags),
        },
    });
    if let Some((kind, len)) = work {
        value["work"] = serde_json::json!({"kind": rec_work_name(kind), "bytes": len});
    }
    steps.push(value);
}

fn rec_result(
    steps: &mut Vec<serde_json::Value>,
    op: &str,
    ticket: u64,
    result: &VaultLifecycleResult,
    work: Option<(u32, usize)>,
) {
    rec_step(
        steps,
        op,
        ticket,
        rec_outcome_name(result.reply),
        result.dirty_owners,
        work,
    );
}

fn record_quiz_packet(steps: &mut Vec<serde_json::Value>, ticket: u64, now_ms: u64) -> Vec<u8> {
    let (kind, _, packet) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_QUIZ_CHOICES);
    rec_step(
        steps,
        "work.QUIZ_CHOICES",
        ticket,
        "NONE",
        0,
        Some((kind, packet.len())),
    );
    let done = work_done(
        ticket,
        VAULT_SETUP_WORK_QUIZ_CHOICES,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        now_ms,
    );
    rec_result(steps, "work_done.QUIZ_CHOICES", ticket, &done, None);
    packet
}

#[test]
fn setup_steps_fixture_is_recorded_from_the_state_machine() {
    use serde_json::json;
    let _guard = crate::lock_process_owner_for_test();
    let mut create_steps = Vec::new();
    let ticket = setup_ticket();
    let begun = begin(ticket, VAULT_SETUP_MODE_CREATE, NOW);
    rec_result(&mut create_steps, "vault_setup_begin", ticket, &begun, None);
    let child = credential_ticket();
    let chosen = choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    rec_result(
        &mut create_steps,
        "command.CHOOSE_METHOD",
        ticket,
        &chosen,
        None,
    );
    let accepted = child_done(ticket, child, 1, Some(AUTH), NOW);
    rec_result(
        &mut create_steps,
        "child_finished.COMPLETED",
        ticket,
        &accepted,
        None,
    );
    let _ = crate::vault_work_end(child);
    let revealed = action(ticket, VAULT_SETUP_COMMAND_REVEAL_WORDS, 0, NOW);
    rec_result(
        &mut create_steps,
        "command.REVEAL_WORDS",
        ticket,
        &revealed,
        None,
    );
    let (kind, _, words) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_DRAFT_WORDS);
    rec_step(
        &mut create_steps,
        "work.DRAFT_WORDS",
        ticket,
        "NONE",
        0,
        Some((kind, words.len())),
    );
    let done = work_done(
        ticket,
        VAULT_SETUP_WORK_DRAFT_WORDS,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    rec_result(
        &mut create_steps,
        "work_done.DRAFT_WORDS",
        ticket,
        &done,
        None,
    );
    let advanced = action(ticket, VAULT_SETUP_COMMAND_ADVANCE_WORDS, 0, NOW);
    rec_result(
        &mut create_steps,
        "command.ADVANCE_WORDS",
        ticket,
        &advanced,
        None,
    );
    let erased_clean = erased(ticket, SETUP_CAUSE_NONE, true, NOW);
    rec_result(
        &mut create_steps,
        "vault_setup_erased.clean",
        ticket,
        &erased_clean,
        None,
    );
    let beginning = action(ticket, VAULT_SETUP_COMMAND_BEGIN_QUIZ, 0, NOW);
    rec_result(
        &mut create_steps,
        "command.BEGIN_QUIZ",
        ticket,
        &beginning,
        None,
    );
    let packet = record_quiz_packet(&mut create_steps, ticket, NOW);
    let correct = correct_position(&packet, &words);
    let wrong = (correct + 1) % 5;
    let chosen = action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, wrong, NOW);
    rec_result(
        &mut create_steps,
        "command.CHOOSE_QUIZ.wrong",
        ticket,
        &chosen,
        None,
    );
    let advanced = action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW);
    rec_result(
        &mut create_steps,
        "command.ADVANCE_QUIZ",
        ticket,
        &advanced,
        None,
    );
    let erased_clean = erased(ticket, SETUP_CAUSE_NONE, true, NOW);
    rec_result(
        &mut create_steps,
        "vault_setup_erased.clean",
        ticket,
        &erased_clean,
        None,
    );
    let packet = record_quiz_packet(&mut create_steps, ticket, NOW);
    let correct = correct_position(&packet, &words);
    let chosen = action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, correct, NOW);
    rec_result(
        &mut create_steps,
        "command.CHOOSE_QUIZ.correct",
        ticket,
        &chosen,
        None,
    );
    let advanced = action(ticket, VAULT_SETUP_COMMAND_ADVANCE_QUIZ, 0, NOW);
    rec_result(
        &mut create_steps,
        "command.ADVANCE_QUIZ",
        ticket,
        &advanced,
        None,
    );
    let erased_clean = erased(ticket, SETUP_CAUSE_NONE, true, NOW);
    rec_result(
        &mut create_steps,
        "vault_setup_erased.clean",
        ticket,
        &erased_clean,
        None,
    );
    let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW);
    rec_result(
        &mut create_steps,
        "command.CANCEL",
        ticket,
        &cancelled,
        None,
    );
    let erased_clean = erased(ticket, SETUP_CAUSE_INTERRUPTED, true, NOW);
    rec_result(
        &mut create_steps,
        "vault_setup_erased.clean",
        ticket,
        &erased_clean,
        None,
    );
    let (kind, _, grant) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_RELEASE_GRANT);
    rec_step(
        &mut create_steps,
        "work.RELEASE_GRANT",
        ticket,
        "NONE",
        0,
        Some((kind, grant.len())),
    );
    let released = work_done(
        ticket,
        VAULT_SETUP_WORK_RELEASE_GRANT,
        VAULT_SETUP_WORK_RESULT_OK,
        &[0],
        NOW + 1,
    );
    rec_result(
        &mut create_steps,
        "work_done.RELEASE_GRANT",
        ticket,
        &released,
        None,
    );
    let retired = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 2);
    rec_result(
        &mut create_steps,
        "vault_setup_effects_done.clean",
        ticket,
        &retired,
        None,
    );
    let _ = crate::vault_work_end(ticket);

    let mut restore_steps = Vec::new();
    let ticket = setup_ticket();
    let begun = begin(ticket, VAULT_SETUP_MODE_RESTORE, NOW);
    rec_result(
        &mut restore_steps,
        "vault_setup_begin",
        ticket,
        &begun,
        None,
    );
    let child = credential_ticket();
    let chosen = choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    rec_result(
        &mut restore_steps,
        "command.CHOOSE_METHOD",
        ticket,
        &chosen,
        None,
    );
    let accepted = child_done(ticket, child, 1, Some(AUTH), NOW);
    rec_result(
        &mut restore_steps,
        "child_finished.COMPLETED",
        ticket,
        &accepted,
        None,
    );
    let _ = crate::vault_work_end(child);
    let mut token = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_setup_token(ticket, token.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    rec_step(
        &mut restore_steps,
        "vault_setup_token",
        ticket,
        "OK",
        0,
        None,
    );
    let suspended = crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_SUSPEND,
        NOW + 1,
        FOREGROUND,
        ticket,
    );
    rec_result(
        &mut restore_steps,
        "event.SETUP_SUSPEND",
        ticket,
        &suspended,
        None,
    );
    let resumed = crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_RESUME,
        NOW + 2,
        FOREGROUND,
        ticket,
    );
    rec_result(
        &mut restore_steps,
        "event.SETUP_RESUME",
        ticket,
        &resumed,
        None,
    );
    // Resume preserves the original one-use capability. Never overwrite it
    // with a second issuance before the checksum submission consumes it.
    let mut duplicate = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_setup_token(ticket, duplicate.as_mut_ptr()) },
        VaultNativeStatus::Pending
    );
    assert!(duplicate.iter().all(|byte| *byte == 0));
    rec_step(
        &mut restore_steps,
        "vault_setup_token",
        ticket,
        "PENDING",
        0,
        None,
    );
    let bad_words = [0u8; 48];
    let invalid = unsafe {
        crate::vault_setup_submit(ticket, token.as_ptr(), 32, bad_words.as_ptr(), 48, NOW + 2)
    };
    rec_result(
        &mut restore_steps,
        "vault_setup_submit.invalid_checksum",
        ticket,
        &invalid,
        None,
    );
    let mut token = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_setup_token(ticket, token.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    let mut valid = [0u8; 48];
    valid[47] = 102;
    let submitted = unsafe {
        crate::vault_setup_submit(ticket, token.as_ptr(), 32, valid.as_ptr(), 48, NOW + 3)
    };
    rec_result(
        &mut restore_steps,
        "vault_setup_submit.accepted",
        ticket,
        &submitted,
        None,
    );
    let (kind, _, buffer) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_PREPARE);
    rec_step(
        &mut restore_steps,
        "work.SAVE_PREPARE",
        ticket,
        "NONE",
        0,
        Some((kind, buffer.len())),
    );
    let done = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW + 3,
    );
    rec_result(
        &mut restore_steps,
        "work_done.SAVE_PREPARE",
        ticket,
        &done,
        None,
    );
    let (kind, _, buffer) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_STAGE);
    rec_step(
        &mut restore_steps,
        "work.SAVE_STAGE",
        ticket,
        "NONE",
        0,
        Some((kind, buffer.len())),
    );
    let done = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_STAGE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[0x11u8; 32],
        NOW + 3,
    );
    rec_result(
        &mut restore_steps,
        "work_done.SAVE_STAGE",
        ticket,
        &done,
        None,
    );
    let (kind, _, buffer) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    rec_step(
        &mut restore_steps,
        "work.SAVE_COMMIT",
        ticket,
        "NONE",
        0,
        Some((kind, buffer.len())),
    );
    let done = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_COMMIT,
        VAULT_SETUP_WORK_RESULT_STORAGE,
        &[1],
        NOW + 3,
    );
    rec_result(
        &mut restore_steps,
        "work_done.SAVE_COMMIT.settlement1",
        ticket,
        &done,
        None,
    );
    let (kind, _, buffer) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_ACK);
    rec_step(
        &mut restore_steps,
        "work.SAVE_ACK",
        ticket,
        "NONE",
        0,
        Some((kind, buffer.len())),
    );
    let done = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_ACK,
        VAULT_SETUP_WORK_RESULT_STORAGE,
        &[1],
        NOW + 3,
    );
    rec_result(
        &mut restore_steps,
        "work_done.SAVE_ACK.settlement1",
        ticket,
        &done,
        None,
    );
    let done = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 4);
    rec_result(
        &mut restore_steps,
        "vault_setup_effects_done.clean",
        ticket,
        &done,
        None,
    );
    let _ = crate::vault_work_end(ticket);

    let mut teardown_steps = Vec::new();
    let ticket = setup_ticket();
    let begun = begin(ticket, VAULT_SETUP_MODE_CREATE, NOW);
    rec_result(
        &mut teardown_steps,
        "vault_setup_begin",
        ticket,
        &begun,
        None,
    );
    let ended = crate::vault_lifecycle_event(
        crate::viewing_api::setup_flow::LIFECYCLE_SETUP_FLOW_END,
        NOW + 1,
        FOREGROUND,
        ticket,
    );
    rec_result(
        &mut teardown_steps,
        "event.SETUP_FLOW_END",
        ticket,
        &ended,
        None,
    );
    let fault = crate::vault_setup_effects_done(
        ticket,
        FOREGROUND | crate::VAULT_FACT_CLEANUP_FAULT,
        NOW + 2,
    );
    rec_result(
        &mut teardown_steps,
        "vault_setup_effects_done.fault",
        ticket,
        &fault,
        None,
    );
    let _ = crate::vault_work_end(ticket);

    let value = json!({
        "schema": "vault.setup-steps.v1",
        "syntheticOnly": true,
        "effectBits": [
            {"name": "SETUP_CHANGED", "bit": 6, "value": crate::viewing_api::lifecycle::VAULT_DIRTY_SETUP},
        ],
        "events": [
            {"number": crate::viewing_api::setup_flow::LIFECYCLE_SETUP_FLOW_END, "name": "SETUP_FLOW_END", "handler": "setup"},
            {"number": crate::viewing_api::setup_flow::LIFECYCLE_SETUP_SUSPEND, "name": "SETUP_SUSPEND", "handler": "setup"},
            {"number": crate::viewing_api::setup_flow::LIFECYCLE_SETUP_RESUME, "name": "SETUP_RESUME", "handler": "setup"},
        ],
        "actions": [
            {"name": "PROMPT", "bit": 0, "value": VAULT_SETUP_ACTION_PROMPT},
            {"name": "WORK", "bit": 1, "value": VAULT_SETUP_ACTION_WORK},
            {"name": "SECRET_ERASE", "bit": 2, "value": VAULT_SETUP_ACTION_SECRET_ERASE},
            {"name": "RETIRE", "bit": 5, "value": VAULT_SETUP_ACTION_RETIRE},
        ],
        "work": [
            {"name": rec_work_name(VAULT_SETUP_WORK_NONE), "value": VAULT_SETUP_WORK_NONE, "bytes": 0},
            {"name": rec_work_name(VAULT_SETUP_WORK_DRAFT_WORDS), "value": VAULT_SETUP_WORK_DRAFT_WORDS, "bytes": 48},
            {"name": rec_work_name(VAULT_SETUP_WORK_QUIZ_CHOICES), "value": VAULT_SETUP_WORK_QUIZ_CHOICES, "bytes": 22},
            {"name": rec_work_name(VAULT_SETUP_WORK_SAVE_PREPARE), "value": VAULT_SETUP_WORK_SAVE_PREPARE, "bytes": 0},
            {"name": rec_work_name(VAULT_SETUP_WORK_SAVE_STAGE), "value": VAULT_SETUP_WORK_SAVE_STAGE, "bytes": 64},
            {"name": rec_work_name(VAULT_SETUP_WORK_BIOMETRIC_BIND), "value": VAULT_SETUP_WORK_BIOMETRIC_BIND, "bytes": 17},
            {"name": rec_work_name(VAULT_SETUP_WORK_SAVE_COMMIT), "value": VAULT_SETUP_WORK_SAVE_COMMIT, "bytes": 32},
            {"name": rec_work_name(VAULT_SETUP_WORK_SAVE_ACK), "value": VAULT_SETUP_WORK_SAVE_ACK, "bytes": 32},
            {"name": rec_work_name(VAULT_SETUP_WORK_BIOMETRIC_RETIRE), "value": VAULT_SETUP_WORK_BIOMETRIC_RETIRE, "bytes": 17},
            {"name": rec_work_name(VAULT_SETUP_WORK_SAVE_RELEASE), "value": VAULT_SETUP_WORK_SAVE_RELEASE, "bytes": 32},
            {"name": rec_work_name(VAULT_SETUP_WORK_RELEASE_GRANT), "value": VAULT_SETUP_WORK_RELEASE_GRANT, "bytes": 32},
        ],
        "flows": [
            {"name": "setup.create", "steps": create_steps},
            {"name": "setup.restore", "steps": restore_steps},
            {"name": "setup.teardown", "steps": teardown_steps},
        ],
    });
    // Every action bit and work kind has a handler in the recorded flows.
    let mut seen_actions = 0u32;
    for action in value["actions"].as_array().unwrap() {
        let bit = action["bit"].as_u64().unwrap() as u32;
        let bits = action["value"].as_u64().unwrap() as u32;
        assert_eq!(bits, 1 << bit);
        seen_actions |= bits;
    }
    assert_eq!(seen_actions, 0x27);
    let bytes = format!("{}\n", serde_json::to_string_pretty(&value).unwrap()).into_bytes();
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/app/setup_steps_v1.json");
    crate::adapter_contracts::check_file(&path, &bytes);
}

#[test]
fn ending_setup_ticket_with_leftover_grant_never_waits_for_wallet_gate() {
    let _guard = crate::lock_process_owner_for_test();
    crate::wallet_api::steps::reset_cancel_records();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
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
    let snap_while_held = snapshot(ticket);
    drop(gate);
    worker.join().unwrap();
    assert_eq!(
        fast,
        Some(VaultNativeStatus::Ok),
        "vault_work_end waited on the wallet gate for a setup token"
    );
    assert_eq!(snap_while_held.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(
        crate::viewing_api::setup_flow::retained_secret_lengths_for_test(ticket)
            .unwrap()
            .5,
        0,
        "the abandoned grant left the setup flow"
    );
    let records = crate::wallet_api::steps::cancel_records_for_test();
    let auth: Vec<_> = records
        .iter()
        .filter(|record| record.0.as_slice() == AUTH.as_slice())
        .collect();
    assert_eq!(auth.len(), 1, "the ended setup grant is released once");
    assert!(auth[0].1, "command 10 runs off the Viewing lock");
    assert_eq!(crate::vault_work_end(child), VaultNativeStatus::Ok);
}

#[test]
fn next_save_step_is_due_at_once_while_deadline_is_far_away() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let words = words_for_create(ticket, NOW);
    let packet = release_words(ticket, NOW);
    answer_all_quiz(ticket, &words, packet, NOW);
    start_save(ticket, NOW, false);
    let prepared = work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    assert_eq!(prepared.reply, VAULT_SETUP_OUTCOME_NONE);
    assert!(prepared.wake_ms > 100_000);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
    assert_eq!(snap.retry_delay_ms, 0, "the next save step is due at once");
    let _ = crate::vault_work_end(child);
}

#[test]
fn lifecycle_event_does_not_wait_on_wallet_gate_for_deferred_addition_decision() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = prepare_occupied_addition();
    let ticket = begin_create();
    let gate = crate::wallet_api::transition_gate().unwrap();
    let (sender, receiver) = std::sync::mpsc::channel();
    let worker = std::thread::spawn(move || {
        let _ = sender.send(crate::vault_lifecycle_event(
            LIFECYCLE_LOCK_NOW,
            NOW + 1,
            0,
            0,
        ));
    });
    let fast = receiver
        .recv_timeout(std::time::Duration::from_millis(300))
        .ok();
    drop(gate);
    worker.join().unwrap();
    assert!(
        fast.is_some(),
        "the lifecycle event waited on the wallet gate for finalize_deferred"
    );
    let snap = wait_for_addition_flag(ticket, VAULT_SETUP_FLAG_ADDITION_LOCKED);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_ADDITION_LOCKED, 0);
    retire_setup_for_next(ticket, NOW + 4);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn wake_only_driver_past_save_deadline_ends_the_setup_flow() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let child = credential_ticket();
    choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW);
    child_done(ticket, child, 1, Some(AUTH), NOW);
    let words = words_for_create(ticket, NOW);
    let packet = release_words(ticket, NOW);
    answer_all_quiz(ticket, &words, packet, NOW);
    drive_save_to_stage(ticket, NOW);
    let (kind, revision, _) = work(ticket);
    assert_eq!(kind, VAULT_SETUP_WORK_SAVE_COMMIT);
    let deadline = NOW + 300_000;
    let pending = work_done_with_revision(
        ticket,
        kind,
        VAULT_SETUP_WORK_RESULT_PENDING,
        revision,
        &[],
        deadline - 5,
    );
    assert_eq!(pending.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_eq!(snapshot(ticket).retry_delay_ms, 10);
    let mut now = deadline - 5;
    let mut ended = false;
    for _ in 0..16 {
        let snap = snapshot(ticket);
        if snap.action == 0 && snap.outcome != VAULT_SETUP_OUTCOME_NONE {
            ended = true;
            break;
        }
        if snap.retry_delay_ms > 0 {
            now = now.saturating_add(snap.retry_delay_ms);
            let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, now, FOREGROUND, 0);
            assert_eq!(wake.status, VaultNativeStatus::Ok);
        } else {
            match snap.action {
                VAULT_SETUP_ACTION_WORK => {
                    let (kind, revision, _) = work(ticket);
                    let bytes: &[u8] = if kind == VAULT_SETUP_WORK_BIOMETRIC_RETIRE {
                        &[]
                    } else {
                        &[0]
                    };
                    let done = work_done_with_revision(
                        ticket,
                        kind,
                        VAULT_SETUP_WORK_RESULT_OK,
                        revision,
                        bytes,
                        now,
                    );
                    assert_eq!(done.status, VaultNativeStatus::Ok);
                }
                VAULT_SETUP_ACTION_RETIRE => {
                    let _ = crate::vault_setup_effects_done(ticket, FOREGROUND, now);
                }
                other => panic!("unexpected setup action in WAKE driver: {other}"),
            }
        }
    }
    assert!(ended, "the setup flow must end inside the WAKE-only driver");
    assert_ne!(snapshot(ticket).outcome, VAULT_SETUP_OUTCOME_NONE);
    let _ = crate::vault_work_end(child);
}

#[test]
fn addition_decision_running_refuses_begin_busy_without_changing_permission_until_wake() {
    let _guard = crate::lock_process_owner_for_test();
    let _root = prepare_occupied_addition();
    let ticket = begin_create();
    let gate = crate::wallet_api::transition_gate().unwrap();
    let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    // The deferred renew/lock decision is running and blocked on the gate.
    let decision_snapshot = snapshot(ticket);
    assert!(
        decision_snapshot.retry_delay_ms > 0,
        "running addition decision reports a short wake"
    );
    let retired = crate::vault_setup_effects_done(ticket, FOREGROUND, NOW + 2);
    assert_eq!(retired.status, VaultNativeStatus::Ok);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);

    let second = setup_ticket();
    let refused = begin(second, VAULT_SETUP_MODE_CREATE, NOW + 3);
    assert_eq!(
        refused.reply, VAULT_SETUP_OUTCOME_BUSY,
        "begin must answer BUSY before touching the wallet while the decision runs"
    );
    let slot_ticket = crate::vault_work_begin(crate::VAULT_WORK_CREDENTIAL);
    assert_ne!(slot_ticket, 0);
    let protected = crate::viewing_api::protected::vault_protected_begin(
        slot_ticket,
        crate::viewing_api::protected::VAULT_PROTECTED_INTENT_INSPECT,
        NOW + 3,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE,
    );
    assert_eq!(
        protected.reply,
        crate::viewing_api::protected::VAULT_PROTECTED_OUTCOME_BUSY,
        "slot begin must refuse while the setup addition decision runs"
    );
    let _ = crate::vault_work_end(slot_ticket);
    assert_eq!(
        snapshot(ticket).flags
            & (VAULT_SETUP_FLAG_ADDITION_LOCKED | VAULT_SETUP_FLAG_ADDITION_RENEWED),
        0,
        "the running decision has not changed the permission result yet"
    );
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 4, FOREGROUND, 0);
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    assert!(wake.wake_ms > 0 && wake.wake_ms <= 10);

    drop(gate);
    let renewed = wait_for_addition_flag(ticket, VAULT_SETUP_FLAG_ADDITION_RENEWED);
    assert_ne!(
        renewed.flags & VAULT_SETUP_FLAG_ADDITION_RENEWED,
        0,
        "releasing the gate lets the deferred decision renew and signal"
    );
    assert!(renewed.revision > decision_snapshot.revision);
    let successor = begin_create();
    assert_eq!(snapshot(successor).phase, VAULT_SETUP_PHASE_CHOICE);
    let cancelled = action(successor, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 5);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    assert_ne!(
        wait_for_addition_flag(successor, VAULT_SETUP_FLAG_ADDITION_RENEWED).flags
            & VAULT_SETUP_FLAG_ADDITION_RENEWED,
        0
    );
    retire_setup_for_next(successor, NOW + 6);
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let _ = second;
}

#[test]
fn setup_begin_refuses_busy_while_addition_decision_waits_before_wake() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = prepare_occupied_addition();
    let ticket = begin_create();
    // Ending the ticket ends the active flow and leaves the deferred renew or
    // lock decision pending until the required WAKE runs it.
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
    assert_eq!(
        snapshot(ticket).flags
            & (VAULT_SETUP_FLAG_ADDITION_LOCKED | VAULT_SETUP_FLAG_ADDITION_RENEWED),
        0,
        "no decision has run before WAKE"
    );
    let second = setup_ticket();
    let refused = begin(second, VAULT_SETUP_MODE_CREATE, NOW + 1);
    assert_eq!(
        refused.reply, VAULT_SETUP_OUTCOME_BUSY,
        "begin must answer BUSY before touching the wallet while a decision waits"
    );
    assert_eq!(
        snapshot(ticket).flags
            & (VAULT_SETUP_FLAG_ADDITION_LOCKED | VAULT_SETUP_FLAG_ADDITION_RENEWED),
        0,
        "the refused begin did not run the waiting decision"
    );
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 2, FOREGROUND, 0);
    assert_eq!(wake.status, VaultNativeStatus::Ok);
    let locked = wait_for_addition_flag(ticket, VAULT_SETUP_FLAG_ADDITION_LOCKED);
    assert_ne!(
        locked.flags & VAULT_SETUP_FLAG_ADDITION_LOCKED,
        0,
        "WAKE runs the pending decision and locks the destroyed addition"
    );
    assert_eq!(locked.flags & VAULT_SETUP_FLAG_ADDITION_RENEWED, 0);
    let _ = crate::vault_work_end(second);
    let _ = call(6, [&[]; 8]);
}

#[test]
fn addition_decision_retries_busy_renew_with_shared_backoff_instead_of_locking() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = prepare_occupied_addition();
    let ticket = begin_create();
    let baseline = crate::wallet_api::setup_addition_renew_busy_attempts_for_test();
    crate::wallet_api::set_gate_busy_for_test(true);
    let cancelled = action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 1);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while crate::wallet_api::setup_addition_renew_busy_attempts_for_test() == baseline {
        assert!(
            std::time::Instant::now() < deadline,
            "the deferred addition decision did not retry a busy gate"
        );
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    assert_eq!(
        snapshot(ticket).flags
            & (VAULT_SETUP_FLAG_ADDITION_LOCKED | VAULT_SETUP_FLAG_ADDITION_RENEWED),
        0,
        "a busy gate keeps the decision waiting instead of locking the wallet"
    );
    crate::wallet_api::set_gate_busy_for_test(false);
    let renewed = wait_for_addition_flag(ticket, VAULT_SETUP_FLAG_ADDITION_RENEWED);
    assert_ne!(
        renewed.flags & VAULT_SETUP_FLAG_ADDITION_RENEWED,
        0,
        "the backoff retry renews once the gate is free"
    );
    assert_eq!(
        renewed.flags & VAULT_SETUP_FLAG_ADDITION_LOCKED,
        0,
        "the busy gate did not lock the wallet or cost the add permission"
    );
    retire_setup_for_next(ticket, NOW + 2);
    let successor = begin_create();
    assert_eq!(snapshot(successor).phase, VAULT_SETUP_PHASE_CHOICE);
    let cancelled = action(successor, VAULT_SETUP_COMMAND_CANCEL, 0, NOW + 4);
    assert_eq!(cancelled.reply, VAULT_SETUP_OUTCOME_CANCELLED);
    assert_ne!(
        wait_for_addition_flag(successor, VAULT_SETUP_FLAG_ADDITION_RENEWED).flags
            & VAULT_SETUP_FLAG_ADDITION_RENEWED,
        0
    );
    retire_setup_for_next(successor, NOW + 5);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn malformed_save_input_spends_the_matching_claim() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    start_save(ticket, NOW, false);
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    let claim = android_work(ticket);
    assert_eq!(claim.work, VAULT_SETUP_WORK_SAVE_STAGE);
    assert_eq!(claim.bytes.len, 0);
    let oversize = [0u8; 65];
    {
        // SAFETY: the oversize slice is live and the OS input is empty.
        let refused = unsafe {
            crate::vault_setup_save(
                ticket,
                claim.revision,
                claim.work,
                oversize.as_ptr(),
                oversize.len(),
                std::ptr::null(),
                0,
            )
        };
        assert!(refused.data.is_null());
        assert_eq!(refused.len, 0);
    }
    assert!(execute_save(ticket, claim.revision, claim.work, &[0; 64], b"2026-01").is_none());
}

#[test]
fn android_save_claim_hides_grants_and_rejects_stale_or_duplicate_execution() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    start_save(ticket, NOW, false);
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    let claim = android_work(ticket);
    assert_eq!(claim.work, VAULT_SETUP_WORK_SAVE_STAGE);
    assert_eq!(claim.bytes.len, 0);
    let stage = |revision| execute_save(ticket, revision, claim.work, &[0; 64], b"2026-01");
    assert!(stage(claim.revision - 1).is_none());
    assert!(
        execute_save(
            ticket,
            claim.revision,
            VAULT_SETUP_WORK_SAVE_COMMIT,
            &[],
            &[]
        )
        .is_none()
    );
    let refused = stage(claim.revision).unwrap();
    assert_ne!(refused[..4], VAULT_SETUP_WORK_RESULT_OK.to_be_bytes());
    assert!(stage(claim.revision).is_none());
}

#[test]
fn c_abi_setup_save_claim_hides_grants_and_rejects_stale_or_duplicate_execution() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    prepare_through_quiz(ticket, NOW);
    start_save(ticket, NOW, false);
    work_done(
        ticket,
        VAULT_SETUP_WORK_SAVE_PREPARE,
        VAULT_SETUP_WORK_RESULT_OK,
        &[],
        NOW,
    );
    let claim = crate::vault_setup_work_native(ticket);
    assert_eq!(claim.status, VaultNativeStatus::Ok);
    assert_eq!(claim.work, VAULT_SETUP_WORK_SAVE_STAGE);
    assert_eq!(claim.bytes.len, 0);
    let root = [0u8; 64];
    let month = b"2026-01";
    // SAFETY: root and month are live slices for the duration of each call.
    let stale = unsafe {
        crate::vault_setup_save(
            ticket,
            claim.revision - 1,
            claim.work,
            root.as_ptr(),
            root.len(),
            month.as_ptr(),
            month.len(),
        )
    };
    assert_eq!(stale.len, 0);
    assert!(stale.data.is_null());
    // SAFETY: null pointers with zero lengths are valid empty inputs.
    let wrong_work = unsafe {
        crate::vault_setup_save(
            ticket,
            claim.revision,
            VAULT_SETUP_WORK_SAVE_COMMIT,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
        )
    };
    assert_eq!(wrong_work.len, 0);
    // SAFETY: root and month are live slices; returned buffer is freed once.
    let refused = unsafe {
        crate::vault_setup_save(
            ticket,
            claim.revision,
            claim.work,
            root.as_ptr(),
            root.len(),
            month.as_ptr(),
            month.len(),
        )
    };
    assert!(refused.len >= 4 && !refused.data.is_null());
    // SAFETY: refused.data is valid for refused.len bytes until freed below.
    let head = unsafe { std::slice::from_raw_parts(refused.data, 4) }.to_vec();
    // SAFETY: free the exact allocation returned by vault_setup_save.
    unsafe { crate::vault_mobile_free(refused) };
    assert_ne!(head, VAULT_SETUP_WORK_RESULT_OK.to_be_bytes());
    // SAFETY: second execution of the same claim must return empty.
    let duplicate = unsafe {
        crate::vault_setup_save(
            ticket,
            claim.revision,
            claim.work,
            root.as_ptr(),
            root.len(),
            month.as_ptr(),
            month.len(),
        )
    };
    assert_eq!(duplicate.len, 0);
}

#[test]
fn android_save_claim_is_discarded_before_jni_conversion_returns_or_unwinds() {
    for panic in [false, true] {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin_create();
        prepare_through_quiz(ticket, NOW);
        start_save(ticket, NOW, false);
        work_done(
            ticket,
            VAULT_SETUP_WORK_SAVE_PREPARE,
            VAULT_SETUP_WORK_RESULT_OK,
            &[],
            NOW,
        );
        let claim = android_work(ticket);
        let result = std::panic::catch_unwind(|| {
            let _claim = AndroidSaveClaim(ticket, claim.revision, claim.work);
            if panic {
                panic!("input conversion");
            }
            None::<()>
        });
        assert_eq!(result.is_err(), panic);
        assert!(execute_save(ticket, claim.revision, claim.work, &[0; 64], b"2026-01").is_none());
    }
}
