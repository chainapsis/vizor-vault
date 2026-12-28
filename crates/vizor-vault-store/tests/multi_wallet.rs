use vizor_vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, Clock, MultiWalletError, Passcode, RootRecord, VaultDocument,
    WalletPlaintext,
};

// Only public, unfunded synthetic entropy and passcodes are used in this file.
fn clock(ms: u64) -> Clock {
    Clock {
        boot: [1; 16],
        milliseconds: ms,
    }
}
fn pin(value: &[u8]) -> Passcode {
    Passcode::from_digits(value).unwrap()
}
fn wallet() -> WalletPlaintext {
    let mut words = [0; 24];
    words[23] = 102;
    let material = vizor_vault_store::native_vault::VaultDraft::restore(&words)
        .unwrap()
        .complete_restore()
        .unwrap();
    WalletPlaintext::from_material(material, "", 0).unwrap()
}

fn reserve(
    budget: &mut AttemptBudget,
    root: &RootRecord,
    kind: AttemptKind,
    ms: u64,
) -> vizor_vault_store::multi_wallet::Attempt {
    let reservation = budget.begin(kind, clock(ms), root).unwrap();
    let persisted = reservation.checkpoint().to_vec(); // Test-only in-memory persistence acknowledgement.
    budget
        .acknowledge_reserved(reservation, &persisted)
        .unwrap()
}

fn add(
    doc: &mut VaultDocument,
    budget: &mut AttemptBudget,
    root: &RootRecord,
    passcode: &[u8],
    ms: u64,
) {
    let mut attempt = reserve(budget, root, AttemptKind::Duplicate, ms);
    doc.add(&pin(passcode), wallet(), &mut attempt).unwrap();
    budget.complete(attempt, clock(ms)).unwrap();
}

#[test]
fn a_correct_wallet_resets_shared_failures_only_once_per_hour() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    add(&mut doc, &mut budget, &root, b"123456", 0);
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Unlock, 1);
    assert!(matches!(
        doc.unlock(&pin(b"654321"), &mut attempt),
        Err(MultiWalletError::PasscodeMismatch)
    ));
    budget.complete(attempt, clock(1)).unwrap();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Unlock, 2);
    drop(doc.unlock(&pin(b"123456"), &mut attempt).unwrap());
    budget.complete(attempt, clock(2)).unwrap();
    assert_eq!(budget.failures(), 0);
    for ms in 3..=7 {
        let mut attempt = reserve(&mut budget, &root, AttemptKind::Unlock, ms);
        assert!(matches!(
            doc.unlock(&pin(b"654321"), &mut attempt),
            Err(MultiWalletError::PasscodeMismatch)
        ));
        budget.complete(attempt, clock(ms)).unwrap();
        let mut attempt = reserve(&mut budget, &root, AttemptKind::Unlock, ms);
        drop(doc.unlock(&pin(b"123456"), &mut attempt).unwrap());
        budget.complete(attempt, clock(ms)).unwrap();
        assert_eq!(budget.failures(), (ms - 2) as u32);
    }
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Unlock, 8);
    assert!(matches!(
        doc.unlock(&pin(b"654321"), &mut attempt),
        Err(MultiWalletError::PasscodeMismatch)
    ));
    budget.complete(attempt, clock(8)).unwrap();
    assert!(matches!(
        budget.begin(AttemptKind::Unlock, clock(8), &root),
        Err(MultiWalletError::Delayed(60_000))
    ));
}

#[test]
fn checking_an_available_new_passcode_consumes_the_shared_budget() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    add(&mut doc, &mut budget, &root, b"123456", 0);
    assert_eq!(budget.failures(), 1);
}

#[test]
fn another_wallets_passcode_cannot_remove_the_selected_wallet() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    add(&mut doc, &mut budget, &root, b"123456", 0);
    add(&mut doc, &mut budget, &root, b"234567", 1);
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Unlock, 2);
    let selected = doc
        .unlock(&pin(b"123456"), &mut attempt)
        .unwrap()
        .selection();
    budget.complete(attempt, clock(2)).unwrap();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Delete, 3);
    assert!(matches!(
        doc.remove(selected, &pin(b"234567"), &mut attempt),
        Err(MultiWalletError::PasscodeMismatch)
    ));
    budget.complete(attempt, clock(3)).unwrap();
    assert_eq!(doc.occupied(), 2);
}

#[test]
fn deleting_a_wallet_preserves_other_slots_and_reuse_rejects_old_selection() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    add(&mut doc, &mut budget, &root, b"123456", 0);
    add(&mut doc, &mut budget, &root, b"234567", 1);
    let untouched = doc.slot_record(1).unwrap().to_vec();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Unlock, 2);
    let old = doc
        .unlock(&pin(b"123456"), &mut attempt)
        .unwrap()
        .selection();
    budget.complete(attempt, clock(2)).unwrap();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Delete, 3);
    doc.remove(old, &pin(b"123456"), &mut attempt).unwrap();
    budget.complete(attempt, clock(3)).unwrap();
    assert_eq!(doc.slot_record(1).unwrap(), untouched);
    add(&mut doc, &mut budget, &root, b"345678", 4);
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Delete, 5);
    assert!(matches!(
        doc.remove(old, &pin(b"345678"), &mut attempt),
        Err(MultiWalletError::StaleSelection)
    ));
}

#[test]
fn damaged_document_is_never_an_empty_vault_and_root_format_is_distinct() {
    let root = RootRecord::generate().unwrap();
    assert!(RootRecord::from_protected_record(&[0; 80]).is_err());
    let doc = VaultDocument::empty(&root).unwrap();
    let mut bytes = doc.seal(&root).unwrap();
    let last = bytes.len() - 1;
    bytes[last] ^= 1;
    assert!(matches!(
        VaultDocument::open(&root, &bytes),
        Err(MultiWalletError::AuthenticationFailed)
    ));
}

#[test]
fn missing_attempt_record_with_existing_wallets_is_not_a_fresh_budget() {
    let root = RootRecord::generate().unwrap();
    let mut budget = AttemptBudget::restore(&root, None, true, clock(0)).unwrap();
    assert!(matches!(
        budget.begin(AttemptKind::Unlock, clock(0), &root),
        Err(MultiWalletError::Delayed(_))
    ));
}

#[test]
fn five_wallet_limit_preserves_existing_bytes_and_allows_same_recovery_words() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    for (i, value) in [b"111111", b"222222", b"333333", b"444444", b"555555"]
        .into_iter()
        .enumerate()
    {
        add(&mut doc, &mut budget, &root, value, i as u64);
    }
    assert_eq!(doc.occupied(), 5);
    let before: Vec<_> = (0..5)
        .map(|i| doc.slot_record(i).unwrap().to_vec())
        .collect();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Duplicate, 5);
    assert!(matches!(
        doc.add(&pin(b"666666"), wallet(), &mut attempt),
        Err(MultiWalletError::Full)
    ));
    budget.complete(attempt, clock(5)).unwrap();
    for (i, bytes) in before.iter().enumerate() {
        assert_eq!(doc.slot_record(i).unwrap(), bytes);
    }
}

#[test]
fn passcode_change_keeps_old_selection_until_write_ack_and_preserves_other_wallet() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    add(&mut doc, &mut budget, &root, b"123456", 0);
    add(&mut doc, &mut budget, &root, b"234567", 1);
    let untouched = doc.slot_record(1).unwrap().to_vec();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Unlock, 2);
    let (old_selection, _) = doc
        .unlock(&pin(b"123456"), &mut attempt)
        .unwrap()
        .into_parts();
    budget.complete(attempt, clock(2)).unwrap();
    let previous = doc.prepare_write(&root).unwrap();
    let readback = previous.bytes().to_vec();
    let old_ack = previous.acknowledge(&readback).unwrap();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Change, 3);
    let mut change = doc
        .begin_passcode_change(old_selection.selection(), &pin(b"123456"), &mut attempt)
        .unwrap();
    budget.complete(attempt, clock(3)).unwrap();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Duplicate, 4);
    let replacement = doc
        .finish_passcode_change(&mut change, &old_selection, &pin(b"345678"), &mut attempt)
        .unwrap();
    budget.complete(attempt, clock(4)).unwrap();
    assert!(old_selection.confirmed_by(&old_ack));
    assert!(!replacement.confirmed_by(&old_ack));
    assert_eq!(doc.slot_record(1).unwrap(), untouched);
    assert!(doc.reopen(&old_selection).is_err());
    let pending = doc.prepare_write(&root).unwrap();
    let mut wrong = pending.bytes().to_vec();
    wrong[100] ^= 1;
    assert!(pending.acknowledge(&wrong).is_err());
    let bytes = doc.seal(&root).unwrap();
    let (restored, confirmed) = VaultDocument::open_committed(&root, &bytes).unwrap();
    assert!(replacement.confirmed_by(&confirmed));
    assert!(restored.reopen(&replacement).is_ok());
}

#[test]
fn duplicate_passcode_is_rejected_and_reservation_cannot_be_reused() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    add(&mut doc, &mut budget, &root, b"123456", 0);
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Duplicate, 1);
    assert!(matches!(
        doc.add(&pin(b"123456"), wallet(), &mut attempt),
        Err(MultiWalletError::DuplicatePasscode)
    ));
    assert!(matches!(
        doc.add(&pin(b"345678"), wallet(), &mut attempt),
        Err(MultiWalletError::InvalidAttempt)
    ));
    budget.complete(attempt, clock(1)).unwrap();
    assert_eq!(doc.occupied(), 1);
    assert_eq!(budget.failures(), 0);
}

#[test]
fn startup_after_deletion_depends_only_on_remaining_occupancy() {
    use vizor_vault_store::multi_wallet::StartupScreen;
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    add(&mut doc, &mut budget, &root, b"123456", 0);
    add(&mut doc, &mut budget, &root, b"234567", 1);
    for (i, value) in [b"123456", b"234567"].into_iter().enumerate() {
        let ms = 2 + i as u64 * 2;
        let mut attempt = reserve(&mut budget, &root, AttemptKind::Unlock, ms);
        let selected = doc.unlock(&pin(value), &mut attempt).unwrap().selection();
        budget.complete(attempt, clock(ms)).unwrap();
        let mut attempt = reserve(&mut budget, &root, AttemptKind::Delete, ms + 1);
        doc.remove(selected, &pin(value), &mut attempt).unwrap();
        budget.complete(attempt, clock(ms + 1)).unwrap();
        let expected = if i == 0 {
            StartupScreen::Passcode
        } else {
            StartupScreen::Welcome
        };
        assert!(doc.startup() == expected);
        assert!(
            VaultDocument::startup_hint(&doc.seal(&root).unwrap())
                .unwrap()
                .screen()
                == expected
        );
    }
}

#[test]
fn a_zero_occupancy_startup_hint_does_not_authenticate_the_document() {
    use vizor_vault_store::multi_wallet::StartupScreen;
    let root = RootRecord::generate().unwrap();
    let document = VaultDocument::empty(&root).unwrap();
    let mut sealed = document.seal(&root).unwrap();
    *sealed.last_mut().unwrap() ^= 1;

    assert!(VaultDocument::startup_hint(&sealed).unwrap().screen() == StartupScreen::Welcome);
    assert!(matches!(
        VaultDocument::open(&root, &sealed),
        Err(MultiWalletError::AuthenticationFailed)
    ));
}

#[test]
fn public_capacity_hint_distinguishes_partial_and_full_without_authentication() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    assert!(!VaultDocument::capacity_reached_hint(&doc.seal(&root).unwrap()).unwrap());
    for (index, passcode) in [b"100000", b"200000", b"300000", b"400000", b"500000"]
        .into_iter()
        .enumerate()
    {
        add(&mut doc, &mut budget, &root, passcode, index as u64 + 1);
        let sealed = doc.seal(&root).unwrap();
        assert_eq!(
            VaultDocument::capacity_reached_hint(&sealed).unwrap(),
            index == 4
        );
    }
    let mut unauthenticated = doc.seal(&root).unwrap();
    *unauthenticated.last_mut().unwrap() ^= 1;
    assert!(VaultDocument::capacity_reached_hint(&unauthenticated).unwrap());
}

#[test]
fn ascii_digits_and_leading_zero_are_exact() {
    assert!(Passcode::from_digits(b"000001").is_ok());
    for value in [
        b"12345".as_slice(),
        b"1234567",
        b"12345x",
        "１２３４５６".as_bytes(),
    ] {
        assert!(matches!(
            Passcode::from_digits(value),
            Err(MultiWalletError::InvalidPasscode)
        ));
    }
}

#[test]
fn presentation_rewrite_uses_new_nonce_and_preserves_other_slots() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
    add(&mut doc, &mut budget, &root, b"123456", 0);
    add(&mut doc, &mut budget, &root, b"234567", 1);
    let untouched = doc.slot_record(1).unwrap().to_vec();
    let old_nonce = doc.slot_record(0).unwrap()[28..40].to_vec();
    let mut attempt = reserve(&mut budget, &root, AttemptKind::Unlock, 2);
    let (selected, _) = doc
        .unlock(&pin(b"123456"), &mut attempt)
        .unwrap()
        .into_parts();
    budget.complete(attempt, clock(2)).unwrap();
    let updated = doc
        .rewrite_presentation(&selected, "Public fixture", 2)
        .unwrap();
    assert_eq!(doc.reopen(&updated).unwrap().name(), "Public fixture");
    assert_eq!(doc.reopen(&updated).unwrap().avatar(), 2);
    assert_eq!(doc.slot_record(1).unwrap(), untouched);
    assert!(doc.slot_record(0).unwrap()[28..40] != old_nonce);
    assert!(doc.reopen(&selected).is_err());
}
