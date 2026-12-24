use super::*;
use vault_store::multi_wallet::{
    Attempt, AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, UnlockedWallet,
    WalletPlaintext,
};

#[test]
fn display_identity_shows_fingerprint_bytes_in_order_and_keeps_the_avatar() {
    let commitment = std::array::from_fn(|i| i as u8);
    let mut fingerprint = [0xff; 32];
    fingerprint[..4].copy_from_slice(&[0x0a, 0xb1, 0x02, 0xcd]);
    let projection = display_identity(&fingerprint, &commitment);
    // Leading zeros stay, and byte order is not reversed.
    assert_eq!(&projection[..9], b"0AB1 02CD");
    assert_eq!(projection[9], 15);
    // Only the first four bytes are shown.
    fingerprint[4..].fill(0);
    assert_eq!(projection, display_identity(&fingerprint, &commitment));
    // The ID follows the seed and the avatar follows the account.
    let other_account = display_identity(&fingerprint, &[0; 32]);
    assert_eq!(&other_account[..9], &projection[..9]);
    assert_ne!(other_account[9], projection[9]);
    let other_seed = display_identity(&[0; 32], &commitment);
    assert_eq!(&other_seed[..9], b"0000 0000");
    assert_eq!(other_seed[9], projection[9]);
    assert!(
        projection[..9]
            .iter()
            .enumerate()
            .all(|(i, byte)| if i == 4 {
                *byte == b' '
            } else {
                byte.is_ascii_digit() || (b'A'..=b'F').contains(byte)
            })
    );
    assert!((1..=15).contains(&projection[9]));
}

fn clock(ms: u64) -> Clock {
    Clock {
        boot: [1; 16],
        milliseconds: ms,
    }
}
fn pin(bytes: &[u8]) -> Passcode {
    Passcode::from_digits(bytes).unwrap()
}
fn reserve(budget: &mut AttemptBudget, root: &RootRecord, kind: AttemptKind, ms: u64) -> Attempt {
    let reservation = budget.begin(kind, clock(ms), root).unwrap();
    let persisted = reservation.checkpoint().to_vec();
    budget
        .acknowledge_reserved(reservation, &persisted)
        .unwrap()
}
fn fixture() -> (RootRecord, VaultDocument, AttemptBudget) {
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    for (i, value) in [b"123456", b"234567"].into_iter().enumerate() {
        let mut words = [0; 24];
        words[23] = 102;
        let material = vault_store::native_vault::VaultDraft::restore(&words)
            .unwrap()
            .complete_restore()
            .unwrap();
        let plaintext = WalletPlaintext::from_material(material, "", 0).unwrap();
        let mut attempt = reserve(&mut budget, &root, AttemptKind::Duplicate, i as u64);
        document.add(&pin(value), plaintext, &mut attempt).unwrap();
        budget.complete(attempt, clock(i as u64)).unwrap();
    }
    (root, document, budget)
}
fn receipt(document: &VaultDocument, root: &RootRecord) -> CommittedDocument {
    let pending = document.prepare_write(root).unwrap();
    let persisted = pending.bytes().to_vec(); // Public-fixture, in-memory durable adapter stand-in.
    pending.acknowledge(&persisted).unwrap()
}
fn open(
    document: &mut VaultDocument,
    budget: &mut AttemptBudget,
    root: &RootRecord,
    value: &[u8],
    ms: u64,
) -> UnlockedWallet {
    let mut attempt = reserve(budget, root, AttemptKind::Unlock, ms);
    let opened = document.unlock(&pin(value), &mut attempt).unwrap();
    budget.complete(attempt, clock(ms)).unwrap();
    opened
}
#[test]
fn selected_wallet_summary_is_bound_to_the_selected_wallet_across_lock() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut doc, mut budget) = fixture();
    let mut select = |digits: &[u8], time: u64| {
        let ticket = begin_switch().unwrap();
        let wallet = open(&mut doc, &mut budget, &root, digits, time);
        assert_eq!(
            commit_switch(ticket, wallet, &receipt(&doc, &root)),
            VaultNativeStatus::Ok
        );
        session().unwrap()
    };
    let first = select(b"123456", 2);
    assert_eq!(selected_wallet_summary(&first), Ok([1, 2]));
    let first_generation = healthy_lock().unwrap().selection.generation.to_le_bytes();
    let first_display = selected_display_identity(&first, &first_generation).unwrap();
    // The ZIP 32 fingerprint of the public words' seed, computed outside Rust.
    assert_eq!(&first_display[..9], b"E628 55DC");
    assert_eq!(lock(), VaultNativeStatus::Ok);
    assert!(selected_display_identity(&first, &first_generation).is_err());
    let other = select(b"234567", 3);
    let other_generation = healthy_lock().unwrap().selection.generation.to_le_bytes();
    assert_eq!(selected_wallet_summary(&other), Ok([2, 2]));
    // Both fixture slots restore the same public words: identity follows
    // the key, not a slot, credential or selection generation. The name
    // additionally depends on the device-local selected-slot key.
    assert_eq!(
        &selected_display_identity(&other, &other_generation).unwrap()[..10],
        &first_display[..10]
    );
    assert!(selected_display_identity(&first, &first_generation).is_err());
    assert!(selected_wallet_summary(&first).is_err());
    assert_eq!(lock(), VaultNativeStatus::Ok);
    let reopened = select(b"123456", 4);
    let reopened_generation = healthy_lock().unwrap().selection.generation.to_le_bytes();
    assert_ne!(first, reopened);
    assert_eq!(selected_wallet_summary(&reopened), Ok([1, 2]));
    assert_eq!(
        selected_display_identity(&reopened, &reopened_generation).unwrap(),
        first_display
    );
    assert!(selected_wallet_summary(&other).is_err());
    assert_eq!(lock(), VaultNativeStatus::Ok);
}

#[test]
fn wallet_selection_lock_drains_entropy_and_blocks_stale_delete_after_switch() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut doc, mut budget) = fixture();
    let ticket = begin_switch().unwrap();
    let opened = open(&mut doc, &mut budget, &root, b"123456", 2);
    assert_eq!(
        commit_switch(ticket, opened, &receipt(&doc, &root)),
        VaultNativeStatus::Ok
    );
    let stale = begin_action().unwrap();
    let before = reopen_attempts_on_this_thread();
    let read = read_selected(&doc).unwrap();
    assert_eq!(reopen_attempts_on_this_thread(), before + 1);
    assert_eq!(lock(), VaultNativeStatus::Pending);
    assert!(!read.is_current());
    assert!(read.with_material(|_| ()).is_err());
    let ticket = begin_switch().unwrap();
    assert_eq!(poll_switch(&ticket), VaultNativeStatus::Pending);
    drop(read);
    assert_eq!(poll_switch(&ticket), VaultNativeStatus::Ok);
    let opened = open(&mut doc, &mut budget, &root, b"234567", 3);
    assert_eq!(
        commit_switch(ticket, opened, &receipt(&doc, &root)),
        VaultNativeStatus::Ok
    );
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Delete, 4);
    assert!(matches!(
        prepare_remove(stale, &mut doc, &root, &pin(b"123456"), &mut attempt),
        Err(MultiWalletError::StaleSelection)
    ));
    assert_eq!(doc.occupied(), 2);
    budget.abandon().unwrap();
    assert_eq!(lock(), VaultNativeStatus::Ok);
}
#[test]
fn wallet_selection_late_unlock_cannot_publish_after_lock() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut doc, mut budget) = fixture();
    let ticket = begin_switch().unwrap();
    let opened = open(&mut doc, &mut budget, &root, b"123456", 2);
    assert_eq!(lock(), VaultNativeStatus::Ok);
    assert_eq!(
        commit_switch(ticket, opened, &receipt(&doc, &root)),
        VaultNativeStatus::ViewingStale
    );
    assert!(begin_action().is_err());
}
#[test]
fn wallet_selection_delete_commit_revokes_owner_before_reporting_drain_complete() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut doc, mut budget) = fixture();
    let ticket = begin_switch().unwrap();
    let opened = open(&mut doc, &mut budget, &root, b"123456", 2);
    assert_eq!(
        commit_switch(ticket, opened, &receipt(&doc, &root)),
        VaultNativeStatus::Ok
    );
    let activation = network::activation_epoch();
    let action = begin_action().unwrap();
    let read = read_selected(&doc).unwrap();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Delete, 3);
    let pending = prepare_remove(action, &mut doc, &root, &pin(b"123456"), &mut attempt).unwrap();
    budget.complete(attempt, clock(3)).unwrap();
    assert!(pending.is_current());
    let persisted = pending.bytes().to_vec();
    let mut removal = pending.acknowledge(&persisted).unwrap();
    assert_eq!(commit_remove(&mut removal), VaultNativeStatus::Pending);
    assert!(!read.is_current());
    assert!(begin_action().is_err());
    drop(read);
    assert_eq!(commit_remove(&mut removal), VaultNativeStatus::Ok);
    assert!(begin_action().is_err());
    assert_eq!(network::activation_epoch(), activation);
    assert_eq!(doc.occupied(), 1);
    assert_eq!(
        commit_remove(&mut removal),
        VaultNativeStatus::InvalidHandle
    );
}
#[test]
fn wallet_selection_new_key_is_not_live_until_exact_write_ack() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut doc, mut budget) = fixture();
    let ticket = begin_switch().unwrap();
    let opened = open(&mut doc, &mut budget, &root, b"123456", 2);
    let old_commit = receipt(&doc, &root);
    assert_eq!(
        commit_switch(ticket, opened, &old_commit),
        VaultNativeStatus::Ok
    );
    let action = begin_action().unwrap();
    let mut old_attempt = reserve(&mut budget, &root, AttemptKind::Change, 3);
    let mut change = doc
        .begin_passcode_change(action.selection, &pin(b"123456"), &mut old_attempt)
        .unwrap();
    budget.complete(old_attempt, clock(3)).unwrap();
    let mut new_attempt = reserve(&mut budget, &root, AttemptKind::Duplicate, 4);
    let replacement = finish_passcode_change(
        &action,
        &mut doc,
        &mut change,
        &pin(b"345678"),
        &mut new_attempt,
    )
    .unwrap();
    budget.complete(new_attempt, clock(4)).unwrap();
    assert!(!replacement.confirmed_by(&old_commit));
    assert!(matches!(
        read_selected(&doc),
        Err(MultiWalletError::StaleSelection)
    ));
    let committed = receipt(&doc, &root);
    assert_eq!(
        commit_passcode_change(action, replacement, &committed),
        VaultNativeStatus::Ok
    );
    let read = read_selected(&doc).unwrap();
    assert!(read.is_current());
    drop(read);
    assert_eq!(lock(), VaultNativeStatus::Ok);
}

#[test]
fn passcode_change_waiting_for_input_is_revoked_by_lock_and_switch() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut doc, mut budget) = fixture();
    let ticket = begin_switch().unwrap();
    let opened = open(&mut doc, &mut budget, &root, b"123456", 2);
    assert_eq!(
        commit_switch(ticket, opened, &receipt(&doc, &root)),
        VaultNativeStatus::Ok
    );
    let action = begin_action().unwrap();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Change, 3);
    let mut change = doc
        .begin_passcode_change(action.selection, &pin(b"123456"), &mut attempt)
        .unwrap();
    budget.complete(attempt, clock(3)).unwrap();
    assert_eq!(lock(), VaultNativeStatus::Ok);
    assert!(!action_is_current(&action));
    let ticket = begin_switch().unwrap();
    let opened = open(&mut doc, &mut budget, &root, b"234567", 4);
    assert_eq!(
        commit_switch(ticket, opened, &receipt(&doc, &root)),
        VaultNativeStatus::Ok
    );
    let before = doc.slot_record(0).unwrap().to_vec();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Duplicate, 5);
    assert!(matches!(
        finish_passcode_change(
            &action,
            &mut doc,
            &mut change,
            &pin(b"345678"),
            &mut attempt
        ),
        Err(MultiWalletError::StaleSelection)
    ));
    assert_eq!(doc.slot_record(0).unwrap(), before);
    budget.abandon().unwrap();
    assert_eq!(lock(), VaultNativeStatus::Ok);
}
