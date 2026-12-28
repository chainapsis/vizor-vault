use super::*;
use crate::viewing_api::private_work::{VAULT_WORK_ADDRESS_SCAN, vault_work_begin, vault_work_end};
use vizor_vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, VaultDocument, WalletPlaintext,
};
use vizor_vault_store::native_vault::{VaultDraft, WORD_COUNT};

const FRONT: u32 = VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE;

fn test_wallet_root_and_doc(slots: usize) -> (RootRecord, Vec<u8>) {
    crate::storage::ensure_test_wallet_storage();
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let now = Clock {
        boot: [1; 16],
        milliseconds: 0,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), now);
    // Distinct valid 24-word BIP39 synthetic test fixtures.
    let mut words = [0u16; WORD_COUNT];
    words[23] = 102;
    for i in 0..slots {
        let plain = WalletPlaintext::from_material(
            VaultDraft::restore(&words)
                .unwrap()
                .complete_restore()
                .unwrap(),
            "public fixture",
            1,
        )
        .unwrap();
        let reserve = budget.begin(AttemptKind::Duplicate, now, &root).unwrap();
        let readback = reserve.checkpoint().to_vec();
        let mut attempt = budget.acknowledge_reserved(reserve, &readback).unwrap();
        let pin = format!("{:06}", 123456 + i);
        let opened = doc
            .add_opened(
                &Passcode::from_digits(pin.as_bytes()).unwrap(),
                plain,
                &mut attempt,
            )
            .unwrap()
            .into_parts()
            .0;
        budget.complete(attempt, now).unwrap();
        if i == 0 {
            let mut owner = healthy_lock().unwrap();
            owner.selection.wallet = Some(std::sync::Arc::new(opened));
        }
    }
    let bytes = doc.prepare_write(&root).unwrap().bytes().to_vec();
    crate::storage::with_wallet(|files| files.set_test_file("wallets.bin", &bytes)).unwrap();
    (root, bytes)
}

fn setup_active_ticket(now_ms: u64) -> u64 {
    vault_lifecycle_event(LIFECYCLE_ACTIVE, now_ms, FRONT, 0);
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    ticket
}

#[test]
fn effects_done_requires_the_exact_revision_for_clean_and_fault_reports() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 1, 1_000, FRONT).reply, 0);
    let active = vault_addition_snapshot(ticket);
    assert_eq!(
        vault_addition_effects_done(ticket, active.revision + 1, 0, 1_001).reply,
        VAULT_ADDITION_OUTCOME_STALE
    );
    assert_eq!(vault_addition_snapshot(ticket), active);
    assert_eq!(
        vault_addition_effects_done(ticket, active.revision + 1, VAULT_FACT_CLEANUP_FAULT, 1_001)
            .reply,
        VAULT_ADDITION_OUTCOME_STALE
    );
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(
        vault_addition_cancel(ticket, 1_002).reply,
        VAULT_ADDITION_OUTCOME_CANCELLED
    );
    let terminal = vault_addition_snapshot(ticket);
    assert_eq!(terminal.phase, VAULT_ADDITION_PHASE_CANCELLED);
    assert_eq!(
        vault_addition_effects_done(ticket, active.revision, 0, 1_003).reply,
        VAULT_ADDITION_OUTCOME_STALE
    );
    assert_ne!(
        vault_addition_effects_done(ticket, terminal.revision, 0, 1_004).reply,
        VAULT_ADDITION_OUTCOME_STALE
    );
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn snapshot_geometry_and_ack_exact_revision() {
    assert_eq!(std::mem::size_of::<VaultAdditionSnapshot>(), 40);
    assert_eq!(
        std::mem::offset_of!(VaultAdditionSnapshot, retry_delay_ms),
        32
    );
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    let begun = vault_addition_begin(ticket, 1, 1_000, FRONT);
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_ne!(
        begun.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let snap = vault_addition_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_ADDITION_PHASE_CAPACITY);
    assert_ne!(snap.flags & VAULT_ADDITION_FLAG_PAINTED, 0);
    assert_ne!(
        vault_addition_ack(ticket, snap.revision + 1, 1_001).dirty_owners
            & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    assert_eq!(
        vault_addition_ack(ticket, snap.revision, 1_001).dirty_owners
            & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    assert_eq!(
        vault_addition_cancel(ticket, 1_001).reply,
        VAULT_ADDITION_OUTCOME_CANCELLED
    );
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn capacity_full_returns_full_without_locking_source() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(5);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let rev = vault_addition_snapshot(ticket).revision;
    let stepped = vault_addition_step(ticket, rev, 1_001);
    assert_eq!(stepped.reply, VAULT_ADDITION_OUTCOME_FULL);
    assert_eq!(
        vault_addition_snapshot(ticket).phase,
        VAULT_ADDITION_PHASE_FULL
    );
    assert!(healthy_lock().unwrap().selection.wallet.is_some());
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn transfer_completes_and_registers_pending_addition_setup() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 1, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    let after_cap = vault_addition_step(ticket, cap_rev, 1_001);
    assert_eq!(after_cap.reply, VAULT_ADDITION_OUTCOME_NONE);
    let tr_snap = vault_addition_snapshot(ticket);
    assert_eq!(tr_snap.phase, VAULT_ADDITION_PHASE_TRANSFERRING);
    assert_eq!(tr_snap.action, VAULT_ADDITION_ACTION_TRANSFER);
    let done = vault_addition_step(ticket, tr_snap.revision, 1_002);
    assert_eq!(done.reply, VAULT_ADDITION_OUTCOME_LOCKED);
    assert_eq!(
        vault_addition_snapshot(ticket).phase,
        VAULT_ADDITION_PHASE_LOCKED
    );
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.wallet.is_none());
    assert!(matches!(
        owner.selection.wallet_addition,
        Some(wallet_selection::AdditionSetup::Pending(_))
    ));
    drop(owner);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn pending_transfer_waits_by_wake_with_backoff() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    let capacity = vault_addition_step(ticket, cap_rev, 1_001);
    assert_eq!(capacity.reply, VAULT_ADDITION_OUTCOME_NONE);
    assert!(capacity.wake_ms > 100_000);
    let transfer = vault_addition_snapshot(ticket);
    assert_eq!(transfer.action, VAULT_ADDITION_ACTION_TRANSFER);
    assert_eq!(
        transfer.retry_delay_ms, 0,
        "the next transfer is due at once"
    );
    // Hold a real export claim so poll_switch stays Pending.
    healthy_lock().unwrap().selection.export_worker_claims = 1;
    let r1 = transfer.revision;
    let p1 = vault_addition_step(ticket, r1, 1_010);
    assert_eq!(p1.reply, VAULT_ADDITION_OUTCOME_NONE);
    assert_eq!(p1.wake_ms, 10);
    assert_eq!(vault_addition_snapshot(ticket).retry_delay_ms, 10);
    let w1 = vault_lifecycle_event(LIFECYCLE_WAKE, 1_020, FRONT, 0);
    assert_ne!(
        w1.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let ready = vault_addition_snapshot(ticket);
    assert_eq!(ready.retry_delay_ms, 0, "WAKE consumes the retry hold");
    let r2 = ready.revision;
    let p2 = vault_addition_step(ticket, r2, 1_020);
    assert_eq!(p2.wake_ms, 20);
    healthy_lock().unwrap().selection.export_worker_claims = 0;
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 1_040, FRONT, 0);
    let r3 = vault_addition_snapshot(ticket).revision;
    let done = vault_addition_step(ticket, r3, 1_040);
    assert_eq!(done.reply, VAULT_ADDITION_OUTCOME_LOCKED);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn stale_transfer_transitions_to_locking_and_locks_selection() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, cap_rev, 1_001);
    // Clear selected wallet so begin_addition fails stale.
    healthy_lock().unwrap().selection.wallet = None;
    let tr_rev = vault_addition_snapshot(ticket).revision;
    let stale = vault_addition_step(ticket, tr_rev, 1_002);
    assert_eq!(stale.reply, VAULT_ADDITION_OUTCOME_STALE);
    let lock_snap = vault_addition_snapshot(ticket);
    assert_eq!(lock_snap.phase, VAULT_ADDITION_PHASE_LOCKING);
    assert_eq!(lock_snap.action, VAULT_ADDITION_ACTION_LOCK);
    let locked = vault_addition_step(ticket, lock_snap.revision, 1_003);
    assert_eq!(locked.reply, VAULT_ADDITION_OUTCOME_STALE);
    assert_eq!(
        vault_addition_snapshot(ticket).phase,
        VAULT_ADDITION_PHASE_FAILED
    );
    assert!(healthy_lock().unwrap().selection.wallet.is_none());
    assert!(healthy_lock().unwrap().selection.wallet_addition.is_none());
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn lock_waits_for_registered_addition_work_before_answering() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let lock = vault_lifecycle_event(LIFECYCLE_USER_LOCK, 1_001, FRONT, 0);
    assert_ne!(lock.ticket, 0);
    assert_ne!(
        lock.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    if vault_lifecycle_event(LIFECYCLE_WAKE, 1_002, FRONT, lock.ticket).reply == 0 {
        let drained = vault_lifecycle_event(LIFECYCLE_DRAIN, 1_002, FRONT, 0);
        if drained.wake_ms != 0 {
            // Still waiting on registered work ticket.
            assert_eq!(
                vault_lifecycle_event(LIFECYCLE_WAKE, 1_002, FRONT, lock.ticket).reply,
                0
            );
        }
    }
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    let answer = vault_lifecycle_event(LIFECYCLE_WAKE, 1_003, FRONT, lock.ticket);
    assert_eq!(answer.reply, LIFECYCLE_REPLY_LOCKED);
}

#[test]
fn expiry_on_sleep_inclusive_clock_and_lock_timeout_faults() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, cap_rev, 1_001);
    let tr_rev = vault_addition_snapshot(ticket).revision;
    // The transfer has its own 120-second drain window from entering the phase.
    let exp = vault_addition_step(ticket, tr_rev, 121_001);
    assert_eq!(exp.reply, VAULT_ADDITION_OUTCOME_STORAGE);
    let lock_snap = vault_addition_snapshot(ticket);
    assert_eq!(lock_snap.phase, VAULT_ADDITION_PHASE_LOCKING);
    assert_eq!(lock_snap.action, VAULT_ADDITION_ACTION_LOCK);
    let locked = vault_addition_step(ticket, lock_snap.revision, 121_002);
    assert_eq!(locked.reply, VAULT_ADDITION_OUTCOME_STORAGE);
    assert_eq!(
        vault_addition_snapshot(ticket).phase,
        VAULT_ADDITION_PHASE_FAILED
    );
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);

    // Start the second attempt after the first lock has settled.
    let second_start = 122_000;
    let (_root2, _doc2) = test_wallet_root_and_doc(1);
    let ticket2 = setup_active_ticket(second_start);
    assert_eq!(
        vault_addition_begin(ticket2, 0, second_start, FRONT).reply,
        0
    );
    let cap_rev2 = vault_addition_snapshot(ticket2).revision;
    vault_addition_step(ticket2, cap_rev2, second_start + 1);
    healthy_lock().unwrap().selection.wallet = None;
    let tr_rev2 = vault_addition_snapshot(ticket2).revision;
    vault_addition_step(ticket2, tr_rev2, second_start + 2);
    let locking = vault_addition_snapshot(ticket2);
    assert_eq!(locking.phase, VAULT_ADDITION_PHASE_LOCKING);
    // A sleep past the lock deadline asks for one lock attempt; when command 6
    // succeeds the outcome stays an ordinary storage failure with no fault.
    let deadline = second_start + 2 + ACTION_TIMEOUT_MS;
    let woke = vault_lifecycle_event(LIFECYCLE_WAKE, deadline, FRONT, 0);
    assert_ne!(
        woke.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let late = vault_addition_snapshot(ticket2);
    assert_eq!(late.phase, VAULT_ADDITION_PHASE_LOCKING);
    assert_eq!(late.revision, locking.revision + 1);
    let locked = vault_addition_step(ticket2, late.revision, deadline + 1);
    assert_eq!(locked.reply, VAULT_ADDITION_OUTCOME_STALE);
    assert_eq!(
        vault_addition_snapshot(ticket2).phase,
        VAULT_ADDITION_PHASE_FAILED
    );
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(vault_work_end(ticket2), VaultNativeStatus::Ok);
}

#[test]
fn late_lock_after_deadline_is_announced_once_and_keeps_its_revision() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, cap_rev, 1_001);
    let tr_rev = vault_addition_snapshot(ticket).revision;
    assert_eq!(
        vault_addition_step(ticket, tr_rev, 121_001).reply,
        VAULT_ADDITION_OUTCOME_STORAGE
    );
    let lock_snap = vault_addition_snapshot(ticket);
    assert_eq!(lock_snap.phase, VAULT_ADDITION_PHASE_LOCKING);
    assert_eq!(lock_snap.action, VAULT_ADDITION_ACTION_LOCK);
    // Acknowledge the expired result so only a fresh late announcement carries
    // the shared effect bit.
    vault_addition_ack(ticket, lock_snap.revision, 121_002);
    let first = vault_lifecycle_event(LIFECYCLE_WAKE, 241_002, FRONT, 0);
    assert_ne!(
        first.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    assert_eq!(
        first.wake_ms, 0,
        "a passed lock deadline must not schedule another wake"
    );
    let announced = vault_addition_snapshot(ticket);
    assert_eq!(announced.phase, VAULT_ADDITION_PHASE_LOCKING);
    assert_eq!(announced.action, VAULT_ADDITION_ACTION_LOCK);
    assert_eq!(announced.revision, lock_snap.revision + 1);
    // Native reads this revision for the late LOCK step; repeated wakes before
    // and while that step is scheduled must neither bump it nor spin at 1 ms.
    for now_ms in 241_003..=241_020 {
        let woke = vault_lifecycle_event(LIFECYCLE_WAKE, now_ms, FRONT, 0);
        assert_eq!(woke.wake_ms, 0);
        assert_eq!(vault_addition_snapshot(ticket).revision, announced.revision);
    }
    // Wakes also arrive while the LOCK command itself is in flight.
    let (entered_tx, entered_rx) = std::sync::mpsc::channel();
    let (release_tx, release_rx) = std::sync::mpsc::channel();
    *BEFORE_LOCK_STEP.lock().unwrap() = Some(Box::new(move || {
        entered_tx.send(()).unwrap();
        release_rx.recv().unwrap();
    }));
    let scheduled_revision = announced.revision;
    let worker =
        std::thread::spawn(move || vault_addition_step(ticket, scheduled_revision, 241_021));
    entered_rx
        .recv_timeout(std::time::Duration::from_secs(2))
        .unwrap();
    for now_ms in 241_022..=241_040 {
        let woke = vault_lifecycle_event(LIFECYCLE_WAKE, now_ms, FRONT, 0);
        assert_eq!(woke.wake_ms, 0);
        assert_eq!(vault_addition_snapshot(ticket).revision, announced.revision);
    }
    release_tx.send(()).unwrap();
    let locked = worker.join().unwrap();
    assert_eq!(locked.reply, VAULT_ADDITION_OUTCOME_STORAGE);
    let done = vault_addition_snapshot(ticket);
    assert_eq!(done.phase, VAULT_ADDITION_PHASE_FAILED);
    assert_eq!(done.outcome, VAULT_ADDITION_OUTCOME_STORAGE);
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn lock_timeout_after_the_attempt_latches_uncertain_when_lock_is_pending() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, cap_rev, 1_001);
    healthy_lock().unwrap().selection.wallet = None;
    let tr_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, tr_rev, 1_002);
    assert_eq!(
        vault_addition_snapshot(ticket).phase,
        VAULT_ADDITION_PHASE_LOCKING
    );
    // Keep command 6 pending across normal wakes up to the lock deadline: no
    // sleep gap, so the deadline itself latches cleanup uncertain.
    healthy_lock().unwrap().selection.export_worker_claims = 1;
    let mut now = 1_003;
    let mut timed_out = None;
    while now <= 121_003 {
        let _ = vault_lifecycle_event(LIFECYCLE_WAKE, now, FRONT, 0);
        let revision = vault_addition_snapshot(ticket).revision;
        let stepped = vault_addition_step(ticket, revision, now);
        if stepped.reply == VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN {
            timed_out = Some(stepped);
            break;
        }
        assert_eq!(stepped.reply, VAULT_ADDITION_OUTCOME_NONE);
        now += 1_000;
    }
    let timed_out = timed_out.expect("lock timeout still latches without a sleep gap");
    assert_eq!(timed_out.reply, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(
        vault_addition_snapshot(ticket).outcome,
        VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_ne!(vault_work_faults(), 0);
    healthy_lock().unwrap().selection.export_worker_claims = 0;
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn long_sleep_with_pending_lock_cleans_up_inside_one_new_budget() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, cap_rev, 1_001);
    healthy_lock().unwrap().selection.wallet = None;
    let tr_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, tr_rev, 1_002);
    healthy_lock().unwrap().selection.export_worker_claims = 1;
    // The process slept past the lock deadline. One late attempt is announced,
    // its Pending answer starts one 10 s budget instead of latching a fault.
    let woke = vault_lifecycle_event(LIFECYCLE_WAKE, 121_002, FRONT, 0);
    assert_ne!(
        woke.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let announced = vault_addition_snapshot(ticket);
    assert_eq!(announced.phase, VAULT_ADDITION_PHASE_LOCKING);
    let first = vault_addition_step(ticket, announced.revision, 121_002);
    assert_eq!(first.reply, VAULT_ADDITION_OUTCOME_NONE);
    assert_eq!(first.wake_ms, 10);
    assert_eq!(vault_work_faults(), 0);
    let waiting = vault_addition_snapshot(ticket);
    assert_eq!(waiting.phase, VAULT_ADDITION_PHASE_LOCKING);
    assert_eq!(waiting.outcome, VAULT_ADDITION_OUTCOME_NONE);
    // The claim drops inside the budget; the next back-off locks cleanly.
    healthy_lock().unwrap().selection.export_worker_claims = 0;
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 121_012, FRONT, 0);
    let lock_rev = vault_addition_snapshot(ticket).revision;
    let locked = vault_addition_step(ticket, lock_rev, 121_012);
    assert_eq!(locked.reply, VAULT_ADDITION_OUTCOME_STALE);
    assert_eq!(vault_work_faults(), 0);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn long_sleep_lock_budget_is_not_renewed_and_latches_at_its_end() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, cap_rev, 1_001);
    healthy_lock().unwrap().selection.wallet = None;
    let tr_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, tr_rev, 1_002);
    healthy_lock().unwrap().selection.export_worker_claims = 1;
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 121_002, FRONT, 0);
    let announced = vault_addition_snapshot(ticket);
    let first = vault_addition_step(ticket, announced.revision, 121_002);
    assert_eq!(first.reply, VAULT_ADDITION_OUTCOME_NONE);
    assert_eq!(vault_work_faults(), 0);
    // A second large gap inside the budget must not renew it.
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 131_001, FRONT, 0);
    let retry_rev = vault_addition_snapshot(ticket).revision;
    let retried = vault_addition_step(ticket, retry_rev, 131_001);
    assert_eq!(retried.reply, VAULT_ADDITION_OUTCOME_NONE);
    assert_eq!(vault_work_faults(), 0);
    // The fixed ten-second budget ends with the claim still held.
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, 131_002, FRONT, 0);
    let final_rev = vault_addition_snapshot(ticket).revision;
    let ended = vault_addition_step(ticket, final_rev, 131_002);
    assert_eq!(ended.reply, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(
        vault_addition_snapshot(ticket).outcome,
        VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_ne!(vault_work_faults(), 0);
    healthy_lock().unwrap().selection.export_worker_claims = 0;
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn ending_ticket_during_capacity_is_not_a_cleanup_fault() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    assert_eq!(
        vault_addition_snapshot(ticket).phase,
        VAULT_ADDITION_PHASE_CAPACITY
    );
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(vault_addition_snapshot(ticket).ticket, 0);
    assert_eq!(vault_work_faults(), 0);
    assert!(healthy_lock().unwrap().flows.addition.flow.is_none());
}

fn viewing_payload() -> Zeroizing<Vec<u8>> {
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet).unwrap();
    Zeroizing::new(
        draft
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
            .to_vec(),
    )
}

fn wallet_command(command: u32) -> (u32, Vec<u8>) {
    crate::storage::ensure_test_wallet_storage();
    let mut input = Vec::new();
    for _ in 0..8 {
        input.extend_from_slice(&0u32.to_be_bytes());
    }
    // SAFETY: The owned 32-byte bounded empty request stays live for this call.
    let result = unsafe { crate::vault_wallet_call(command, input.as_ptr(), input.len()) };
    assert_eq!(result.status, VaultNativeStatus::Ok);
    // SAFETY: Read the owned reply once and free the exact allocation below.
    let bytes =
        unsafe { std::slice::from_raw_parts(result.response.data, result.response.len).to_vec() };
    // SAFETY: The successful C call owns this allocation until this paired free.
    unsafe { crate::vault_mobile_free(result.response) };
    let code = u32::from_be_bytes(bytes[..4].try_into().unwrap());
    let mut cursor = 44;
    for _ in 0..2 {
        let len = u32::from_be_bytes(bytes[cursor..cursor + 4].try_into().unwrap()) as usize;
        cursor += 4 + len;
    }
    let len = u32::from_be_bytes(bytes[cursor..cursor + 4].try_into().unwrap()) as usize;
    cursor += 4;
    let extra = bytes[cursor..cursor + len].to_vec();
    (code, extra)
}

const SHARED_FACTS: u32 = FRONT | VAULT_FACT_UNCOVERED;

fn addition_effects_done(ticket: u64, facts: u32, now_ms: u64) -> VaultLifecycleResult {
    let revision = vault_addition_snapshot(ticket).revision;
    vault_addition_effects_done(ticket, revision, facts, now_ms)
}

fn extra_effects_done(ticket: u64, facts: u32, now_ms: u64) -> VaultLifecycleResult {
    let revision = crate::vault_passphrase_account_snapshot(ticket).revision;
    crate::vault_passphrase_account_effects_done(ticket, revision, facts, now_ms)
}

fn inject_addition_flow(ticket: u64, painted: bool, now_ms: u64) {
    healthy_lock().unwrap().flows.addition.flow = Some(AdditionFlow::new(
        ticket,
        painted,
        now_ms + ACTION_TIMEOUT_MS,
        now_ms,
    ));
}

#[test]
fn owners_refuse_each_other_while_active() {
    let _global = crate::global_c_abi_test_guard();
    let payload = viewing_payload();
    crate::install_viewing_for_test(&payload);
    let (_root, _doc) = test_wallet_root_and_doc(1);
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, 1_000, SHARED_FACTS, 0).status,
        VaultNativeStatus::Ok
    );
    let extra_ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let addition_ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        crate::vault_passphrase_account_begin(extra_ticket, 1_000, SHARED_FACTS).reply,
        0
    );
    assert_eq!(
        vault_addition_begin(addition_ticket, 0, 1_000, SHARED_FACTS).reply,
        VAULT_ADDITION_OUTCOME_BUSY
    );
    assert_eq!(
        crate::vault_passphrase_account_cancel(extra_ticket, 1_001).reply,
        0
    );
    extra_effects_done(extra_ticket, 0, 1_002);
    assert_eq!(vault_work_end(extra_ticket), VaultNativeStatus::Ok);
    assert_eq!(
        vault_addition_begin(addition_ticket, 0, 1_003, SHARED_FACTS).reply,
        0
    );
    let mut clock = [1u8; 24];
    clock[16..].copy_from_slice(&1_003u64.to_be_bytes());
    let session = [0u8; 8];
    assert_eq!(
        unsafe {
            crate::vault_settings_begin(
                addition_ticket,
                crate::wallet_api::biometric_settings::VAULT_SETTINGS_OPERATION_POLICY,
                crate::wallet_api::biometric_settings::VAULT_SETTINGS_POLICY_CREDENTIAL,
                session.as_ptr(),
                session.len(),
                1_003,
                SHARED_FACTS,
                clock.as_ptr(),
                clock.len(),
            )
        }
        .reply,
        crate::wallet_api::biometric_settings::VAULT_SETTINGS_OUTCOME_BUSY
    );
    assert_eq!(
        unsafe {
            crate::vault_presentation_write_begin(
                addition_ticket,
                session.as_ptr(),
                session.len(),
                b"Name".as_ptr(),
                4,
                1,
                1_003,
                SHARED_FACTS,
                clock.as_ptr(),
                clock.len(),
            )
        }
        .reply,
        crate::wallet_api::presentation::VAULT_PRESENTATION_WRITE_OUTCOME_BUSY
    );
    let second_extra = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        crate::vault_passphrase_account_begin(second_extra, 1_004, SHARED_FACTS).reply,
        crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_OUTCOME_BUSY
    );
    assert_eq!(vault_work_end(second_extra), VaultNativeStatus::Ok);
    assert_eq!(
        vault_addition_cancel(addition_ticket, 1_005).reply,
        VAULT_ADDITION_OUTCOME_CANCELLED
    );
    addition_effects_done(addition_ticket, 0, 1_006);
    assert_eq!(vault_work_end(addition_ticket), VaultNativeStatus::Ok);
}

#[test]
fn two_pending_owners_are_acknowledged_independently() {
    let _global = crate::global_c_abi_test_guard();
    let payload = viewing_payload();
    crate::install_viewing_for_test(&payload);
    let (_root, _doc) = test_wallet_root_and_doc(1);
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, 1_000, SHARED_FACTS, 0).status,
        VaultNativeStatus::Ok
    );
    let extra_ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let addition_ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(extra_ticket, 0);
    assert_ne!(addition_ticket, 0);
    let extra_begin = crate::vault_passphrase_account_begin(extra_ticket, 1_000, SHARED_FACTS);
    assert_eq!(extra_begin.reply, 0);
    assert_ne!(
        extra_begin.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    assert_eq!(
        vault_addition_begin(addition_ticket, 1, 1_000, SHARED_FACTS).reply,
        VAULT_ADDITION_OUTCOME_BUSY
    );
    inject_addition_flow(addition_ticket, true, 1_000);
    let extra_snap = crate::vault_passphrase_account_snapshot(extra_ticket);
    let addition_snap = vault_addition_snapshot(addition_ticket);
    assert_eq!(
        extra_snap.action,
        crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_ACTION_INPUT
    );
    assert_eq!(addition_snap.action, VAULT_ADDITION_ACTION_CHECK_CAPACITY);
    // An old ack changes nothing; the exact ack clears only its own owner and
    // the other owner still has a pending action.
    let old = crate::vault_passphrase_account_ack(extra_ticket, extra_snap.revision + 1, 1_001);
    assert_ne!(
        old.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    assert_ne!(old.dirty_owners & VAULT_DIRTY_PASSPHRASE_ACCOUNT, 0);
    let extra_acked = crate::vault_passphrase_account_ack(extra_ticket, extra_snap.revision, 1_001);
    assert_ne!(
        extra_acked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    assert_eq!(extra_acked.dirty_owners & VAULT_DIRTY_PASSPHRASE_ACCOUNT, 0);
    assert_eq!(vault_addition_snapshot(addition_ticket), addition_snap);
    let addition_acked = vault_addition_ack(addition_ticket, addition_snap.revision, 1_002);
    assert_eq!(
        addition_acked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    assert_eq!(
        crate::vault_passphrase_account_snapshot(extra_ticket),
        extra_snap
    );
    // Cleanup both owners through their own terminal retire confirmations.
    assert_eq!(
        vault_addition_cancel(addition_ticket, 1_002).reply,
        VAULT_ADDITION_OUTCOME_CANCELLED
    );
    assert_eq!(
        addition_effects_done(addition_ticket, 0, 1_002).reply,
        VAULT_ADDITION_OUTCOME_CANCELLED
    );
    assert_eq!(vault_work_end(addition_ticket), VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_passphrase_account_cancel(extra_ticket, 1_003).reply,
        0
    );
    assert_eq!(
        extra_effects_done(extra_ticket, 0, 1_004).reply,
        crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CANCELLED
    );
    assert_eq!(vault_work_end(extra_ticket), VaultNativeStatus::Ok);
}

#[test]
fn direct_results_carry_other_owners_effects_and_earliest_wake() {
    let _global = crate::global_c_abi_test_guard();
    let payload = viewing_payload();
    crate::install_viewing_for_test(&payload);
    let (_root, _doc) = test_wallet_root_and_doc(1);
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, 1_000, SHARED_FACTS, 0).status,
        VaultNativeStatus::Ok
    );
    let extra_ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let addition_ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        crate::vault_passphrase_account_begin(extra_ticket, 1_000, SHARED_FACTS).reply,
        0
    );
    assert_eq!(
        vault_addition_begin(addition_ticket, 0, 1_000, SHARED_FACTS).reply,
        VAULT_ADDITION_OUTCOME_BUSY
    );
    inject_addition_flow(addition_ticket, false, 1_000);
    let cap_rev = vault_addition_snapshot(addition_ticket).revision;
    assert_eq!(
        vault_addition_step(addition_ticket, cap_rev, 1_001).reply,
        VAULT_ADDITION_OUTCOME_NONE
    );
    let tr_snap = vault_addition_snapshot(addition_ticket);
    assert_eq!(tr_snap.phase, VAULT_ADDITION_PHASE_TRANSFERRING);
    healthy_lock().unwrap().selection.export_worker_claims = 1;
    let pending = vault_addition_step(addition_ticket, tr_snap.revision, 1_002);
    assert_eq!(pending.reply, VAULT_ADDITION_OUTCOME_NONE);
    assert_eq!(pending.wake_ms, 10);
    assert_ne!(
        pending.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let retry_rev = vault_addition_snapshot(addition_ticket).revision;
    assert_eq!(retry_rev, tr_snap.revision + 1);
    // Acking the addition while the passphrase-account owner is still pending returns
    // the passphrase-account dirty bit; the wake belongs to the addition retry timer.
    let addition_ack = vault_addition_ack(addition_ticket, retry_rev, 1_002);
    assert_ne!(
        addition_ack.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_PASSPHRASE_ACCOUNT,
        0
    );
    assert_eq!(addition_ack.wake_ms, 10);
    // Acking the passphrase-account owner while the addition has a pending timer
    // still carries that other owner's earliest wake in the direct result.
    let extra_rev = crate::vault_passphrase_account_snapshot(extra_ticket).revision;
    let extra_ack = crate::vault_passphrase_account_ack(extra_ticket, extra_rev, 1_002);
    assert_eq!(
        extra_ack.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    assert_eq!(extra_ack.wake_ms, 10);
    healthy_lock().unwrap().selection.export_worker_claims = 0;
    // Finish the cancelled transfer and lock the selection through real command 6.
    assert_eq!(
        vault_addition_cancel(addition_ticket, 1_020).reply,
        VAULT_ADDITION_OUTCOME_CANCELLED
    );
    let lock_snap = vault_addition_snapshot(addition_ticket);
    assert_eq!(lock_snap.phase, VAULT_ADDITION_PHASE_LOCKING);
    assert_eq!(
        vault_addition_step(addition_ticket, lock_snap.revision, 1_021).reply,
        VAULT_ADDITION_OUTCOME_CANCELLED
    );
    assert_eq!(
        addition_effects_done(addition_ticket, 0, 1_022).reply,
        VAULT_ADDITION_OUTCOME_CANCELLED
    );
    assert_eq!(vault_work_end(addition_ticket), VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_passphrase_account_cancel(extra_ticket, 1_023).reply,
        0
    );
    extra_effects_done(extra_ticket, 0, 1_024);
    assert_eq!(vault_work_end(extra_ticket), VaultNativeStatus::Ok);
}

#[test]
fn undelivered_finished_transfer_is_revoked_on_leave_but_delivered_is_kept() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, cap_rev, 1_001);
    let tr_rev = vault_addition_snapshot(ticket).revision;
    let locked = vault_addition_step(ticket, tr_rev, 1_002);
    assert_eq!(locked.reply, VAULT_ADDITION_OUTCOME_LOCKED);
    assert_ne!(
        locked.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    assert!(matches!(
        healthy_lock().unwrap().selection.wallet_addition,
        Some(wallet_selection::AdditionSetup::Pending(_))
    ));
    // The result was never acknowledged; losing the screen locks it back.
    let detached = vault_lifecycle_event(LIFECYCLE_DETACHED, 1_010, SHARED_FACTS, 0);
    assert_ne!(
        detached.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let revoked = vault_addition_snapshot(ticket);
    assert_eq!(revoked.phase, VAULT_ADDITION_PHASE_LOCKING);
    assert_eq!(revoked.action, VAULT_ADDITION_ACTION_LOCK);
    let locked_back = vault_addition_step(ticket, revoked.revision, 1_011);
    assert_eq!(locked_back.reply, VAULT_ADDITION_OUTCOME_INACTIVE);
    assert!(healthy_lock().unwrap().selection.wallet_addition.is_none());
    assert!(healthy_lock().unwrap().selection.wallet.is_none());
    addition_effects_done(ticket, 0, 1_012);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(vault_work_faults(), 0);

    // A delivered result keeps the setup permission across the same leave.
    let (_root2, _doc2) = test_wallet_root_and_doc(1);
    let ticket2 = setup_active_ticket(2_000);
    assert_eq!(vault_addition_begin(ticket2, 0, 2_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket2).revision;
    vault_addition_step(ticket2, cap_rev, 2_001);
    let tr_rev = vault_addition_snapshot(ticket2).revision;
    assert_eq!(
        vault_addition_step(ticket2, tr_rev, 2_002).reply,
        VAULT_ADDITION_OUTCOME_LOCKED
    );
    let locked = vault_addition_snapshot(ticket2);
    assert_eq!(
        vault_addition_ack(ticket2, locked.revision, 2_003).dirty_owners
            & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let _ = vault_lifecycle_event(LIFECYCLE_DETACHED, 2_010, SHARED_FACTS, 0);
    assert_eq!(
        vault_addition_snapshot(ticket2).phase,
        VAULT_ADDITION_PHASE_LOCKED
    );
    assert!(matches!(
        healthy_lock().unwrap().selection.wallet_addition,
        Some(wallet_selection::AdditionSetup::Pending(_))
    ));
    assert_eq!(vault_work_end(ticket2), VaultNativeStatus::Ok);
}

#[test]
fn lock_after_undelivered_finished_transfer_ends_inactive_without_extra_lock() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, cap_rev, 1_001);
    let tr_rev = vault_addition_snapshot(ticket).revision;
    assert_eq!(
        vault_addition_step(ticket, tr_rev, 1_002).reply,
        VAULT_ADDITION_OUTCOME_LOCKED
    );
    let lock = vault_lifecycle_event(LIFECYCLE_USER_LOCK, 1_010, FRONT, 0);
    assert_ne!(lock.ticket, 0);
    assert_ne!(
        lock.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let snap = vault_addition_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_ADDITION_PHASE_FAILED);
    assert_eq!(snap.outcome, VAULT_ADDITION_OUTCOME_INACTIVE);
    assert_eq!(snap.action, VAULT_ADDITION_ACTION_RETIRE);
    // The announced retire action does not execute another command 6; the
    // session Lock already removes the transferred permission.
    let stepped = vault_addition_step(ticket, snap.revision, 1_011);
    assert_eq!(stepped.reply, VAULT_ADDITION_OUTCOME_INACTIVE);
    addition_effects_done(ticket, 0, 1_012);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    let _ = vault_lifecycle_event(LIFECYCLE_DRAIN, 1_013, FRONT, 0);
    let answer = vault_lifecycle_event(LIFECYCLE_WAKE, 1_014, FRONT, lock.ticket);
    assert_eq!(answer.reply, LIFECYCLE_REPLY_LOCKED);
    assert_ne!(
        answer.effects & (LIFECYCLE_EFFECT_RESUME | LIFECYCLE_EFFECT_REFRESH_COVER),
        0
    );
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.wallet.is_none());
    assert!(owner.selection.wallet_addition.is_none());
    drop(owner);
    assert_eq!(vault_work_faults(), 0);
}

#[test]
fn active_credential_flow_and_addition_refuse_each_other() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    let credential = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let clock = [1u8; 24];
    let begun = unsafe {
        crate::vault_credential_begin(
            credential,
            crate::viewing_api::operation::VAULT_CREDENTIAL_KIND_UNLOCK,
            crate::viewing_api::operation::VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            crate::viewing_api::operation::VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            1_000,
            FRONT,
            0,
            clock.as_ptr(),
            clock.len(),
        )
    };
    assert_eq!(begun.reply, 0);
    assert_eq!(
        vault_addition_begin(ticket, 0, 1_001, FRONT).reply,
        VAULT_ADDITION_OUTCOME_BUSY
    );
    assert_eq!(
        crate::vault_credential_cancel(
            credential,
            crate::viewing_api::operation::VAULT_CREDENTIAL_REASON_USER,
            1_002
        )
        .reply,
        crate::viewing_api::operation::VAULT_CREDENTIAL_OUTCOME_CANCELLED
    );
    assert_eq!(vault_work_end(credential), VaultNativeStatus::Ok);

    assert_eq!(vault_addition_begin(ticket, 0, 1_010, FRONT).reply, 0);
    let second = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let clock = [1u8; 24];
    let refused = unsafe {
        crate::vault_credential_begin(
            second,
            crate::viewing_api::operation::VAULT_CREDENTIAL_KIND_UNLOCK,
            crate::viewing_api::operation::VAULT_CREDENTIAL_PURPOSE_UNLOCK,
            0,
            crate::viewing_api::operation::VAULT_CREDENTIAL_METHOD_PIN,
            std::ptr::null(),
            0,
            std::ptr::null(),
            0,
            1_010,
            FRONT,
            0,
            clock.as_ptr(),
            clock.len(),
        )
    };
    assert_eq!(
        refused.reply,
        crate::viewing_api::operation::VAULT_CREDENTIAL_OUTCOME_BUSY
    );
    assert_eq!(vault_work_end(second), VaultNativeStatus::Ok);
    assert_eq!(
        vault_addition_cancel(ticket, 1_011).reply,
        VAULT_ADDITION_OUTCOME_CANCELLED
    );
    addition_effects_done(ticket, 0, 1_012);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn real_wallet_addition_reaches_locked_and_claimable_setup_permission() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    let begun = vault_addition_begin(ticket, 1, 1_000, FRONT);
    assert_eq!(begun.reply, 0);
    assert_ne!(
        begun.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let cap_rev = vault_addition_snapshot(ticket).revision;
    let capacity = vault_addition_step(ticket, cap_rev, 1_001);
    assert_eq!(capacity.reply, VAULT_ADDITION_OUTCOME_NONE);
    let tr_snap = vault_addition_snapshot(ticket);
    assert_eq!(tr_snap.phase, VAULT_ADDITION_PHASE_TRANSFERRING);
    let transferred = vault_addition_step(ticket, tr_snap.revision, 1_002);
    assert_eq!(transferred.reply, VAULT_ADDITION_OUTCOME_LOCKED);
    let done = vault_addition_snapshot(ticket);
    assert_eq!(done.phase, VAULT_ADDITION_PHASE_LOCKED);
    assert_eq!(done.outcome, VAULT_ADDITION_OUTCOME_LOCKED);
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.wallet.is_none());
    assert!(matches!(
        owner.selection.wallet_addition,
        Some(wallet_selection::AdditionSetup::Pending(_))
    ));
    drop(owner);
    // The real wallet command 18 consumes the fresh one-use setup permission.
    let (code, extra) = wallet_command(18);
    assert_eq!(code, 0);
    assert_eq!(extra.len(), 8);
    assert_eq!(
        addition_effects_done(ticket, 0, 1_003).reply,
        VAULT_ADDITION_OUTCOME_LOCKED
    );
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[test]
fn lock_in_the_middle_of_a_real_transfer_waits_for_registered_work_and_locks() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    assert_eq!(
        vault_addition_step(ticket, cap_rev, 1_001).reply,
        VAULT_ADDITION_OUTCOME_NONE
    );
    let tr_snap = vault_addition_snapshot(ticket);
    healthy_lock().unwrap().selection.export_worker_claims = 1;
    let pending = vault_addition_step(ticket, tr_snap.revision, 1_002);
    assert_eq!(pending.reply, VAULT_ADDITION_OUTCOME_NONE);
    assert_eq!(pending.wake_ms, 10);
    let lock = vault_lifecycle_event(LIFECYCLE_USER_LOCK, 1_010, FRONT, 0);
    assert_ne!(lock.ticket, 0);
    assert_ne!(
        lock.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let locked_snap = vault_addition_snapshot(ticket);
    assert_eq!(locked_snap.phase, VAULT_ADDITION_PHASE_FAILED);
    assert_eq!(locked_snap.outcome, VAULT_ADDITION_OUTCOME_INACTIVE);
    assert_eq!(locked_snap.action, VAULT_ADDITION_ACTION_RETIRE);
    // Clear the old claims, let the session drain finish, then prove the Lock
    // answer still waits while the addition work ticket is registered.
    healthy_lock().unwrap().selection.export_worker_claims = 0;
    let _ = vault_lifecycle_event(LIFECYCLE_DRAIN, 1_011, FRONT, 0);
    let waiting = vault_lifecycle_event(LIFECYCLE_WAKE, 1_012, FRONT, lock.ticket);
    assert_eq!(
        waiting.reply, 0,
        "Lock waits for the registered addition work ticket"
    );
    // Native runs the terminal retire confirmation and ends its work ticket.
    assert_eq!(
        addition_effects_done(ticket, 0, 1_013).reply,
        VAULT_ADDITION_OUTCOME_INACTIVE
    );
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    let _ = vault_lifecycle_event(LIFECYCLE_DRAIN, 1_014, FRONT, 0);
    let answer = vault_lifecycle_event(LIFECYCLE_WAKE, 1_015, FRONT, lock.ticket);
    assert_eq!(answer.reply, LIFECYCLE_REPLY_LOCKED);
    assert_eq!(
        vault_addition_snapshot(ticket).ticket,
        0,
        "terminal retire clears the work owner after its exact cleanup"
    );
    let owner = healthy_lock().unwrap();
    assert!(owner.selection.wallet.is_none());
    assert!(owner.selection.wallet_addition.is_none());
}

#[test]
fn detached_revokes_every_pending_owner_without_short_circuit() {
    let _global = crate::global_c_abi_test_guard();
    let payload = viewing_payload();
    crate::install_viewing_for_test(&payload);
    let (_root, _doc) = test_wallet_root_and_doc(1);
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, 1_000, SHARED_FACTS, 0).status,
        VaultNativeStatus::Ok
    );
    let extra_ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let addition_ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        crate::vault_passphrase_account_begin(extra_ticket, 1_000, SHARED_FACTS).reply,
        0
    );
    assert_eq!(
        vault_addition_begin(addition_ticket, 0, 1_000, SHARED_FACTS).reply,
        VAULT_ADDITION_OUTCOME_BUSY
    );
    inject_addition_flow(addition_ticket, false, 1_000);
    let detached = vault_lifecycle_event(LIFECYCLE_DETACHED, 1_010, SHARED_FACTS, 0);
    assert_ne!(
        detached.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let extra = crate::vault_passphrase_account_snapshot(extra_ticket);
    assert_eq!(
        extra.phase,
        crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_PHASE_CANCELLING
    );
    assert_eq!(
        extra.flags & crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_FLAG_CAPABILITY_READY,
        0
    );
    let addition = vault_addition_snapshot(addition_ticket);
    assert_eq!(addition.phase, VAULT_ADDITION_PHASE_FAILED);
    assert_eq!(addition.outcome, VAULT_ADDITION_OUTCOME_INACTIVE);
    // Both owners clean up through their own confirmations and tickets.
    assert_eq!(
        extra_effects_done(extra_ticket, 0, 1_011).reply,
        crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_OUTCOME_INACTIVE
    );
    assert_eq!(
        addition_effects_done(addition_ticket, 0, 1_012).reply,
        VAULT_ADDITION_OUTCOME_INACTIVE
    );
    assert_eq!(vault_work_end(addition_ticket), VaultNativeStatus::Ok);
    assert_eq!(vault_work_end(extra_ticket), VaultNativeStatus::Ok);
}

#[test]
fn wrong_work_kind_is_refused() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 1_000, FRONT, 0);
    let bad = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    // The unrelated registered kind makes admission busy before ticket checks.
    assert_eq!(
        vault_addition_begin(bad, 0, 1_000, FRONT).reply,
        VAULT_ADDITION_OUTCOME_BUSY
    );
    assert_eq!(vault_work_end(bad), VaultNativeStatus::Ok);
    let unknown = setup_active_ticket(1_001);
    assert_eq!(vault_work_end(unknown), VaultNativeStatus::Ok);
    assert_eq!(
        vault_addition_begin(unknown, 0, 1_002, FRONT).reply,
        VAULT_ADDITION_OUTCOME_STALE
    );
}

fn addition_deadline_case(deadline: u64, wake: u64, grace: bool) {
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let start = deadline - 120_002;
    let ticket = setup_active_ticket(start);
    assert_eq!(vault_addition_begin(ticket, 0, start, FRONT).reply, 0);
    let cap = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, cap, start + 1);
    healthy_lock().unwrap().selection.wallet = None;
    let tr = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, tr, start + 2);
    healthy_lock().unwrap().selection.export_worker_claims = 1;
    if !grace {
        let mut owner = healthy_lock().unwrap();
        let flow = owner.flows.addition.flow.as_mut().unwrap();
        flow.lock_deadline = Some(CleanupDeadline::new(deadline - 500, deadline));
        flow.retry_at_ms = deadline + 10_000;
    }
    let before = vault_addition_snapshot(ticket);
    let woke = vault_lifecycle_event(LIFECYCLE_WAKE, wake, FRONT, 0);
    assert_ne!(
        woke.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let announced = vault_addition_snapshot(ticket);
    assert!(
        announced.revision > before.revision,
        "WAKE must announce the late lock revision"
    );
    let first = vault_addition_step(ticket, announced.revision, wake);
    if !grace {
        assert_eq!(first.reply, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
    } else {
        assert_eq!(first.reply, VAULT_ADDITION_OUTCOME_NONE);
        let mut owner = healthy_lock().unwrap();
        let flow = owner.flows.addition.flow.as_mut().unwrap();
        flow.retry_at_ms = 999_999;
        drop(owner);
        let before_grace = vault_addition_snapshot(ticket);
        let woke = vault_lifecycle_event(LIFECYCLE_WAKE, wake + 10_000, FRONT, 0);
        assert_ne!(
            woke.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
            0
        );
        let final_rev = vault_addition_snapshot(ticket).revision;
        assert!(
            final_rev > before_grace.revision,
            "WAKE at grace end must announce the final lock revision"
        );
        let ended = vault_addition_step(ticket, final_rev, wake + 10_000);
        assert_eq!(ended.reply, VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN);
    }
    healthy_lock().unwrap().selection.export_worker_claims = 0;
    let _ = vault_work_end(ticket);
}

#[test]
fn wake_exactly_at_lock_deadline_acts_while_retry_is_still_ahead() {
    let _global = crate::global_c_abi_test_guard();
    addition_deadline_case(121_002, 121_002, false);
}

#[test]
fn wake_at_sleep_budget_deadline_acts_while_lock_retry_is_still_ahead() {
    let _global = crate::global_c_abi_test_guard();
    addition_deadline_case(222_002, 222_002, true);
}

fn addition_report_case(event: u32, facts: u32, delay: u32, phase: u32, outcome: u32) {
    crate::viewing_api::set_auto_lock_delay_seconds(delay);
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap = vault_addition_snapshot(ticket).revision;
    vault_addition_step(ticket, cap, 1_001);
    let tr = vault_addition_snapshot(ticket).revision;
    assert_eq!(
        vault_addition_step(ticket, tr, 1_002).reply,
        VAULT_ADDITION_OUTCOME_LOCKED
    );
    let result = vault_lifecycle_event(event, 1_010, facts, 0);
    assert_ne!(
        result.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_ADDITION,
        0
    );
    let snap = vault_addition_snapshot(ticket);
    assert_eq!(snap.phase, phase, "event {event}");
    assert_eq!(snap.outcome, outcome, "event {event}");
    if phase == VAULT_ADDITION_PHASE_LOCKING {
        assert_eq!(snap.action, VAULT_ADDITION_ACTION_LOCK);
    } else {
        assert_eq!(snap.action, VAULT_ADDITION_ACTION_RETIRE);
    }
    let _ = vault_work_end(ticket);
    crate::viewing_api::set_auto_lock_delay_seconds(0);
}

#[test]
fn addition_report_background_without_lock_keeps_locking_with_bit_31() {
    let _global = crate::global_c_abi_test_guard();
    addition_report_case(
        LIFECYCLE_BACKGROUND,
        FRONT,
        30,
        VAULT_ADDITION_PHASE_LOCKING,
        VAULT_ADDITION_OUTCOME_INACTIVE,
    );
}

#[test]
fn addition_report_lock_now_ends_inactive_with_bit_31() {
    let _global = crate::global_c_abi_test_guard();
    addition_report_case(
        LIFECYCLE_LOCK_NOW,
        FRONT,
        0,
        VAULT_ADDITION_PHASE_FAILED,
        VAULT_ADDITION_OUTCOME_INACTIVE,
    );
}

#[test]
fn addition_report_auto_lock_on_active_ends_inactive_with_bit_31() {
    let _global = crate::global_c_abi_test_guard();
    addition_report_case(
        LIFECYCLE_ACTIVE,
        VAULT_FACT_FOREGROUND | VAULT_FACT_UNCOVERED,
        0,
        VAULT_ADDITION_PHASE_FAILED,
        VAULT_ADDITION_OUTCOME_INACTIVE,
    );
}

#[test]
fn wake_only_driver_past_transfer_deadline_ends_the_addition_flow() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    assert_eq!(vault_addition_begin(ticket, 0, 1_000, FRONT).reply, 0);
    let cap_rev = vault_addition_snapshot(ticket).revision;
    assert_eq!(
        vault_addition_step(ticket, cap_rev, 1_001).reply,
        VAULT_ADDITION_OUTCOME_NONE
    );
    let deadline = 1_001 + 120_000;
    healthy_lock().unwrap().selection.export_worker_claims = 1;
    let transfer_rev = vault_addition_snapshot(ticket).revision;
    let pending = vault_addition_step(ticket, transfer_rev, deadline - 5);
    assert_eq!(pending.reply, VAULT_ADDITION_OUTCOME_NONE);
    assert_eq!(pending.wake_ms, 5);
    assert_eq!(vault_addition_snapshot(ticket).retry_delay_ms, 10);
    healthy_lock().unwrap().selection.export_worker_claims = 0;
    let mut now = deadline - 5;
    let mut ended = false;
    for _ in 0..16 {
        let snap = vault_addition_snapshot(ticket);
        if snap.phase >= VAULT_ADDITION_PHASE_LOCKED {
            ended = true;
            break;
        }
        if snap.retry_delay_ms > 0 {
            now = now.saturating_add(snap.retry_delay_ms);
            let wake = vault_lifecycle_event(LIFECYCLE_WAKE, now, FRONT, 0);
            assert_eq!(wake.status, VaultNativeStatus::Ok);
        } else if snap.action != 0 && snap.action != VAULT_ADDITION_ACTION_RETIRE {
            let _ = vault_addition_step(ticket, snap.revision, now);
        } else {
            now = now.saturating_add(1);
            let _ = vault_lifecycle_event(LIFECYCLE_WAKE, now, FRONT, 0);
        }
    }
    assert!(
        ended,
        "the addition flow must end inside the WAKE-only driver"
    );
    let snap = vault_addition_snapshot(ticket);
    assert!(
        matches!(
            snap.phase,
            VAULT_ADDITION_PHASE_LOCKED
                | VAULT_ADDITION_PHASE_FULL
                | VAULT_ADDITION_PHASE_CANCELLED
                | VAULT_ADDITION_PHASE_FAILED
        ),
        "unexpected terminal addition phase {}",
        snap.phase
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}
