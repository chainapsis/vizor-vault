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

fn begin(ticket: u64, mode: u32, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_setup_begin(ticket, mode, now_ms, FOREGROUND)
}

fn begin_create() -> u64 {
    let ticket = setup_ticket();
    let result = begin(ticket, VAULT_SETUP_MODE_CREATE, NOW);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.reply, VAULT_SETUP_OUTCOME_NONE);
    assert_ne!(result.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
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
    let facts = FOREGROUND | (params << 16);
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
    assert_ne!(result.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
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

fn answer_all_quiz(ticket: u64, words: &[u8], mut packet: Vec<u8>, now_ms: u64) {
    for question in 0..24 {
        let snap = snapshot(ticket);
        assert_eq!(
            snap.phase, VAULT_SETUP_PHASE_QUIZ_READY,
            "question {question}"
        );
        assert_eq!(snap.round, question + 1);
        let answer = correct_position(&packet, words);
        let chosen = action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, answer, now_ms);
        assert_eq!(chosen.reply, VAULT_SETUP_OUTCOME_NONE);
        assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_SECRET_ERASE);
        let done = erased(ticket, SETUP_CAUSE_NONE, true, now_ms);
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
    assert_ne!(wake.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    // Old and foreign acknowledgements are ignored and keep the effect.
    assert_ne!(
        crate::vault_setup_ack(ticket, 0).effects & LIFECYCLE_EFFECT_SETUP_CHANGED,
        0
    );
    assert_eq!(
        crate::vault_setup_ack(ticket + 500, 1).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).action, VAULT_SETUP_ACTION_PROMPT);
    let acknowledged = ack(ticket);
    assert_eq!(acknowledged.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    assert_eq!(snapshot(ticket).action, 0);
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, NOW, 0, 0);
    assert_eq!(wake.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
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
        let _ = crate::vault_work_end(child);
        let _ = crate::vault_work_end(ticket);
    }
}

#[test]
fn completed_child_without_a_valid_grant_fails_storage() {
    let _guard = crate::lock_process_owner_for_test();
    for grant in [None, Some([0u8; 32])] {
        let ticket = begin_create();
        let child = credential_ticket();
        assert_eq!(
            choose_method(ticket, child, VAULT_SETUP_METHOD_PIN, false, NOW).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        let result = child_done(ticket, child, 1, grant, NOW);
        assert_eq!(result.reply, VAULT_SETUP_OUTCOME_STORAGE);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_FAILED);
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
}

#[test]
fn wrong_quiz_answer_retries_same_question_with_fewer_tries_and_exhaustion_returns_to_words() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (words, packet) = drive_to_quiz(ticket, NOW);
    let correct = correct_position(&packet, &words);
    let wrong = (correct + 1) % 5;
    // First wrong answer: same question, two tries left.
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, wrong, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(
        erased(ticket, SETUP_CAUSE_NONE, true, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_QUIZ_READY);
    assert_eq!(snap.round, 1);
    assert_eq!(snap.tries_left, 2);
    let packet = quiz_packet(ticket, NOW);
    let wrong = (correct_position(&packet, &words) + 1) % 5;
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, wrong, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    erased(ticket, SETUP_CAUSE_NONE, true, NOW);
    let packet = quiz_packet(ticket, NOW);
    let wrong = (correct_position(&packet, &words) + 1) % 5;
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, wrong, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    erased(ticket, SETUP_CAUSE_NONE, true, NOW);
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
    assert_eq!(reread, words, "the same draft words are shown again");
    assert_eq!(
        action(ticket, VAULT_SETUP_COMMAND_CANCEL, 0, NOW).reply,
        VAULT_SETUP_OUTCOME_CANCELLED
    );
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CANCELLED);
}

#[test]
fn cancel_after_quiz_exhaustion_reports_the_exhausted_outcome() {
    let _guard = crate::lock_process_owner_for_test();
    let ticket = begin_create();
    let (words, mut packet) = drive_to_quiz(ticket, NOW);
    for _ in 0..3 {
        let wrong = (correct_position(&packet, &words) + 1) % 5;
        assert_eq!(
            action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, wrong, NOW).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
        assert_eq!(
            erased(ticket, SETUP_CAUSE_NONE, true, NOW).reply,
            VAULT_SETUP_OUTCOME_NONE
        );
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
    let (_words, _packet) = drive_to_quiz(ticket, NOW);
    let chosen = action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, 0, NOW);
    assert_eq!(chosen.reply, VAULT_SETUP_OUTCOME_NONE);
    let failed = erased(ticket, SETUP_CAUSE_EXPOSURE, false, NOW);
    assert_eq!(failed.reply, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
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
    // First erase reports capture; the next lower-ranked expiry cannot replace it.
    let answer = correct_position(&packet, &words);
    action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, answer, NOW);
    assert_eq!(
        erased(ticket, SETUP_CAUSE_CAPTURE, true, NOW).reply,
        VAULT_SETUP_OUTCOME_NONE
    );
    assert_eq!(snapshot(ticket).quiz_end, SETUP_CAUSE_CAPTURE);
    let packet = quiz_packet(ticket, NOW);
    let answer = correct_position(&packet, &words);
    action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, answer, NOW);
    erased(ticket, SETUP_CAUSE_EXPIRED, true, NOW);
    assert_eq!(
        snapshot(ticket).quiz_end,
        SETUP_CAUSE_CAPTURE,
        "expiry must not downgrade an earlier capture"
    );
    let packet = quiz_packet(ticket, NOW);
    let answer = correct_position(&packet, &words);
    action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, answer, NOW);
    erased(ticket, SETUP_CAUSE_EXPOSURE, true, NOW);
    assert_eq!(
        snapshot(ticket).quiz_end,
        SETUP_CAUSE_EXPOSURE,
        "exposure outranks capture"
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
    assert_ne!(suspended.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    let snap = snapshot(ticket);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_SUSPENDED, 0);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_SECRET_ERASE);
    let erased_clean = erased(ticket, SETUP_CAUSE_NONE, true, NOW + 10);
    assert_eq!(erased_clean.reply, VAULT_SETUP_OUTCOME_NONE);
    let current = snapshot(ticket);
    assert_eq!(current.action, 0);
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
    // Checksum failure spends the token and leaves no draft behind.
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
    valid[47] = 102;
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
    assert_ne!(suspended.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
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
    let (kind, _, handle) = work(ticket);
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
    let done =
        crate::vault_lifecycle_event(LIFECYCLE_SETUP_EFFECTS_DONE, NOW + 1, FOREGROUND, ticket);
    assert_eq!(done.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let snap = snapshot(ticket);
    assert_eq!(snap.cleanup, 1);
    assert_ne!(snap.flags & VAULT_SETUP_FLAG_RETIRED, 0);
    let _ = crate::vault_work_end(child);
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
    assert!(snap.revision > before.revision);
    assert_eq!(pending.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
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
    assert_ne!(wake.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    let snap = snapshot(ticket);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_WORK);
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
fn save_deadline_skips_sleep_and_late_durable_ack_wins_over_uncertain_ending() {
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
    let deadline = NOW + 300_000;
    let wake = crate::vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FOREGROUND, 0);
    assert_ne!(wake.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.cleanup, 2);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
    // The late, durable acknowledgement still wins with its committed byte.
    let late = work_done_with_revision(
        ticket,
        VAULT_SETUP_WORK_SAVE_ACK,
        VAULT_SETUP_WORK_RESULT_STORAGE,
        before_deadline.revision,
        &[1],
        deadline + 1,
    );
    assert_eq!(late.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_COMPLETED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
    let _ = crate::vault_work_end(child);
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
    assert_ne!(wake.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    let snap = snapshot(ticket);
    assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_EXPIRED);
    assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE);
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
    let fault = crate::vault_lifecycle_event(
        LIFECYCLE_SETUP_EFFECTS_DONE,
        NOW + 1,
        FOREGROUND | crate::VAULT_FACT_CLEANUP_FAULT,
        ticket,
    );
    assert_eq!(fault.reply, VAULT_SETUP_OUTCOME_COMPLETED);
    let snap = snapshot(ticket);
    assert_eq!(snap.cleanup, 2);
    assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_COMPLETED);
    assert_eq!(snap.refusal, VAULT_SETUP_REFUSAL_STORAGE);
    let _ = crate::vault_work_end(child);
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
            assert_ne!(result.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "{stage}");
            assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED, "{stage}");
            assert_eq!(snap.action, VAULT_SETUP_ACTION_RETIRE, "{stage}");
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
            assert_ne!(result.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "{stage}");
            assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED, "{stage}");
            continue;
        }
        let words = words_for_create(ticket, NOW);
        if stage == "words" {
            let result = crate::vault_lifecycle_event(LIFECYCLE_DETACHED, NOW + 1, 0, 1);
            assert_ne!(result.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "{stage}");
            assert_ne!(snap.action, 0);
            continue;
        }
        let packet = release_words(ticket, NOW);
        if stage == "quiz" {
            let result = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 1, 0, 0);
            assert_ne!(result.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
            let snap = snapshot(ticket);
            assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "{stage}");
            assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
            // The open quiz cause is recorded; the borrow is fenced only
            // after native reports the actual erasure result.
            assert_eq!(snap.quiz_end, SETUP_CAUSE_INTERRUPTED);
            continue;
        }
        answer_all_quiz(ticket, &words, packet, NOW);
        assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_CONFIRMED);
        let result = crate::vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 1, 0, 0);
        assert_ne!(result.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, VAULT_SETUP_PHASE_FAILED, "{stage}");
        assert_eq!(snap.outcome, VAULT_SETUP_OUTCOME_INTERRUPTED);
    }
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
    let (_, _) = drive_to_words(ticket, NOW);
    let before = snapshot(ticket);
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
    assert_eq!(snapshot(ticket).revision, before.revision);
    assert_eq!(snapshot(ticket).phase, VAULT_SETUP_PHASE_WORDS_READY);
}
