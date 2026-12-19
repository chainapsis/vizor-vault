use super::*;
use crate::viewing_api::private_work::{VAULT_WORK_ADDRESS_SCAN, vault_work_begin, vault_work_end};
use vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, VaultDocument, WalletPlaintext,
};
use vault_store::native_vault::{VaultDraft, WORD_COUNT};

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
            owner.wallet = Some(std::sync::Arc::new(opened));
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
fn snapshot_geometry_and_ack_exact_revision() {
    assert_eq!(std::mem::size_of::<VaultAdditionSnapshot>(), 32);
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    let ticket = setup_active_ticket(1_000);
    let begun = vault_addition_begin(ticket, 1, 1_000, FRONT);
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_ne!(begun.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    let snap = vault_addition_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_ADDITION_PHASE_CAPACITY);
    assert_ne!(snap.flags & VAULT_ADDITION_FLAG_PAINTED, 0);
    assert_ne!(
        vault_addition_ack(ticket, snap.revision + 1).effects & LIFECYCLE_EFFECT_SETUP_CHANGED,
        0
    );
    assert_eq!(
        vault_addition_ack(ticket, snap.revision).effects & LIFECYCLE_EFFECT_SETUP_CHANGED,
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
    assert!(healthy_lock().unwrap().wallet.is_some());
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
    assert!(owner.wallet.is_none());
    assert!(matches!(
        owner.wallet_addition,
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
    vault_addition_step(ticket, cap_rev, 1_001);
    // Hold a real export claim so poll_switch stays Pending.
    healthy_lock().unwrap().export_worker_claims = 1;
    let r1 = vault_addition_snapshot(ticket).revision;
    let p1 = vault_addition_step(ticket, r1, 1_010);
    assert_eq!(p1.reply, VAULT_ADDITION_OUTCOME_NONE);
    assert_eq!(p1.wake_ms, 10);
    let w1 = vault_lifecycle_event(LIFECYCLE_WAKE, 1_020, FRONT, 0);
    assert_ne!(w1.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    let r2 = vault_addition_snapshot(ticket).revision;
    let p2 = vault_addition_step(ticket, r2, 1_020);
    assert_eq!(p2.wake_ms, 20);
    healthy_lock().unwrap().export_worker_claims = 0;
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
    healthy_lock().unwrap().wallet = None;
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
    assert!(healthy_lock().unwrap().wallet.is_none());
    assert!(healthy_lock().unwrap().wallet_addition.is_none());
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
    assert_ne!(lock.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    while vault_lifecycle_event(LIFECYCLE_WAKE, 1_002, FRONT, lock.ticket).reply == 0 {
        let drained = vault_lifecycle_event(LIFECYCLE_DRAIN, 1_002, FRONT, 0);
        if drained.wake_ms == 0 {
            break;
        }
        // Still waiting on registered work ticket.
        assert_eq!(
            vault_lifecycle_event(LIFECYCLE_WAKE, 1_002, FRONT, lock.ticket).reply,
            0
        );
        break;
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
    let exp = vault_addition_step(ticket, tr_rev, 121_000);
    assert_eq!(exp.reply, VAULT_ADDITION_OUTCOME_EXPIRED);
    assert_eq!(
        vault_addition_snapshot(ticket).phase,
        VAULT_ADDITION_PHASE_FAILED
    );
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);

    // Timeout during LOCKING latches CLEANUP_UNCERTAIN + fault.
    let (_root2, _doc2) = test_wallet_root_and_doc(1);
    let ticket2 = setup_active_ticket(2_000);
    assert_eq!(vault_addition_begin(ticket2, 0, 2_000, FRONT).reply, 0);
    let cap_rev2 = vault_addition_snapshot(ticket2).revision;
    vault_addition_step(ticket2, cap_rev2, 2_001);
    healthy_lock().unwrap().wallet = None;
    let tr_rev2 = vault_addition_snapshot(ticket2).revision;
    vault_addition_step(ticket2, tr_rev2, 2_002);
    assert_eq!(
        vault_addition_snapshot(ticket2).phase,
        VAULT_ADDITION_PHASE_LOCKING
    );
    let timed_out = vault_lifecycle_event(LIFECYCLE_WAKE, 122_002, FRONT, 0);
    assert_ne!(timed_out.effects & LIFECYCLE_EFFECT_SETUP_CHANGED, 0);
    assert_eq!(
        vault_addition_snapshot(ticket2).outcome,
        VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_ne!(vault_work_faults(), 0);
    assert_eq!(vault_work_end(ticket2), VaultNativeStatus::Ok);
}

#[test]
fn wrong_work_kind_is_refused() {
    let _global = crate::global_c_abi_test_guard();
    let (_root, _doc) = test_wallet_root_and_doc(1);
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 1_000, FRONT, 0);
    let bad = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    assert_eq!(
        vault_addition_begin(bad, 0, 1_000, FRONT).reply,
        VAULT_ADDITION_OUTCOME_STALE
    );
    assert_eq!(vault_work_end(bad), VaultNativeStatus::Ok);
}
