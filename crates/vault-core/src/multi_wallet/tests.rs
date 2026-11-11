use super::*;

fn now(ms: u64) -> Clock {
    Clock {
        boot: [1; 16],
        milliseconds: ms,
    }
}
fn pin() -> Passcode {
    Passcode::from_digits(b"012345").unwrap()
}
fn plain() -> WalletPlaintext {
    let mut words = [0; 24];
    words[23] = 102;
    WalletPlaintext::from_material(
        crate::native_vault::VaultDraft::restore(&words)
            .unwrap()
            .complete_restore()
            .unwrap(),
        "public fixture",
        1,
    )
    .unwrap()
}

#[test]
fn two_matching_slots_are_a_storage_error_not_the_first_wallet() {
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    let keys = doc.keys(&pin()).unwrap();
    for i in 0..2 {
        doc.slots[i] = doc
            .encrypt_slot(
                i,
                [i as u8 + 1; 16],
                1,
                keys[i * 32..(i + 1) * 32].try_into().unwrap(),
                &plain(),
            )
            .unwrap();
    }
    doc.generation = 1;
    let restored = VaultDocument::open(&root, &doc.seal(&root).unwrap()).unwrap();
    assert!(matches!(
        restored.probe(&keys),
        Err(MultiWalletError::Ambiguous)
    ));
}

#[test]
fn owned_secret_types_erase_in_place_and_moves_preserve_the_allocation() {
    fn erases_on_drop<T: Zeroize + ZeroizeOnDrop>() {}
    erases_on_drop::<Passcode>();
    erases_on_drop::<RootRecord>();
    erases_on_drop::<WalletPlaintext>();
    erases_on_drop::<SelectedWallet>();
    let mut passcode = pin();
    passcode.zeroize();
    assert!(passcode.0.iter().all(|b| *b == 0));
    let mut root = RootRecord::generate().unwrap();
    let pointer = root.secret.as_ptr();
    let mut pending = Some(root);
    root = pending.take().unwrap();
    assert!(root.secret.as_ptr() == pointer);
    root.zeroize();
    assert!(root.secret.iter().all(|b| *b == 0));
    assert!(root.key().is_err());
    let mut value = plain();
    value.zeroize();
    assert!(value.0.iter().all(|b| *b == 0));
    assert!(value.into_material(NetworkId::Mainnet).is_err());
    let mut workspace = Zeroizing::new(vec![Block::new(); 2]);
    workspace[0].as_mut().fill(7);
    workspace.zeroize();
    // Vec's Zeroize clears then truncates; capacity is erased by the trait's implementation.
    assert!(workspace.is_empty());
}

#[test]
fn passcode_change_waiting_for_input_has_no_secret_owner() {
    let change = PasscodeChange {
        selection: WalletSelection {
            store: [1; 16],
            wallet: [2; 16],
            slot: 3,
            generation: 4,
        },
        document_generation: 5,
        used: false,
    };
    // Exhaustive destructuring pins the complete field inventory and each current type.
    // It cannot prove that a future scalar/domain type is non-secret, so field changes still
    // require an explicit custody review.
    let PasscodeChange {
        selection,
        document_generation,
        used,
    } = change;
    let _: WalletSelection = selection;
    let _: u64 = document_generation;
    let _: bool = used;
}

#[test]
fn selected_wallet_rejects_same_selection_from_a_divergent_document() {
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let selected_pin = pin();
    let selected_keys = document.keys(&selected_pin).unwrap();
    let other_pin = Passcode::from_digits(b"123456").unwrap();
    let other_keys = document.keys(&other_pin).unwrap();
    document.slots[0] = document
        .encrypt_slot(
            0,
            [1; 16],
            1,
            selected_keys[..32].try_into().unwrap(),
            &plain(),
        )
        .unwrap();
    document.slots[1] = document
        .encrypt_slot(
            1,
            [2; 16],
            1,
            other_keys[32..64].try_into().unwrap(),
            &plain(),
        )
        .unwrap();
    document.generation = 1;
    let selected = document
        .probe(&selected_keys)
        .unwrap()
        .unwrap()
        .into_parts()
        .0;

    let fork = || VaultDocument::open(&root, &document.seal(&root).unwrap()).unwrap();
    let mut changed_selected_slot = fork();
    let mut changed_plaintext = plain();
    changed_plaintext
        .set_presentation("changed selected slot", 2)
        .unwrap();
    changed_selected_slot.slots[0] = changed_selected_slot
        .encrypt_slot(
            0,
            [1; 16],
            1,
            selected_keys[..32].try_into().unwrap(),
            &changed_plaintext,
        )
        .unwrap();
    assert!(matches!(
        changed_selected_slot.reopen(&selected),
        Err(MultiWalletError::StaleSelection)
    ));

    let mut changed_other_slot = fork();
    changed_plaintext
        .set_presentation("changed other slot", 3)
        .unwrap();
    changed_other_slot.slots[1] = changed_other_slot
        .encrypt_slot(
            1,
            [2; 16],
            1,
            other_keys[32..64].try_into().unwrap(),
            &changed_plaintext,
        )
        .unwrap();
    assert!(matches!(
        changed_other_slot.reopen(&selected),
        Err(MultiWalletError::StaleSelection)
    ));
    assert!(matches!(
        changed_other_slot.rewrite_presentation(&selected, "renamed", 4),
        Err(MultiWalletError::StaleSelection)
    ));

    let mut change = PasscodeChange {
        selection: selected.selection(),
        document_generation: changed_other_slot.generation(),
        used: false,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
    let reservation = budget.begin(AttemptKind::Duplicate, now(0), &root).unwrap();
    let checkpoint = reservation.checkpoint().to_vec();
    let mut attempt = budget
        .acknowledge_reserved(reservation, &checkpoint)
        .unwrap();
    let replacement_pin = Passcode::from_digits(b"654321").unwrap();
    assert!(matches!(
        changed_other_slot.finish_passcode_change(
            &mut change,
            &selected,
            &replacement_pin,
            &mut attempt,
        ),
        Err(MultiWalletError::StaleSelection)
    ));
    budget.complete(attempt, now(0)).unwrap();
}

#[test]
fn public_header_is_authenticated_and_unknown_formats_never_become_empty() {
    let root = RootRecord::generate().unwrap();
    let doc = VaultDocument::empty(&root).unwrap();
    let encoded = doc.seal(&root).unwrap();
    assert_eq!(encoded.len(), DOCUMENT_BYTES);
    for offset in [12, 28, 36, 52, 64, HEADER_BYTES - 1] {
        let mut changed = encoded.clone();
        changed[offset] ^= 1;
        assert!(matches!(
            VaultDocument::open(&root, &changed),
            Err(MultiWalletError::AuthenticationFailed)
        ));
    }
    let mut changed = encoded;
    changed[9] = 2;
    assert!(matches!(
        VaultDocument::open(&root, &changed),
        Err(MultiWalletError::UnsupportedFormat)
    ));
}

#[test]
fn reservation_ack_is_exact_and_abandoned_permits_cannot_probe_again() {
    let root = RootRecord::generate().unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
    let reservation = budget.begin(AttemptKind::Duplicate, now(0), &root).unwrap();
    let mut incorrect = reservation.checkpoint().to_vec();
    incorrect[0] ^= 1;
    assert!(matches!(
        budget.acknowledge_reserved(reservation, &incorrect),
        Err(MultiWalletError::InvalidAttempt)
    ));
    budget.abandon().unwrap();
    assert_eq!(budget.failures(), 1);
    let reservation = budget.begin(AttemptKind::Duplicate, now(1), &root).unwrap();
    let persisted = reservation.checkpoint().to_vec();
    let mut permit = budget
        .acknowledge_reserved(reservation, &persisted)
        .unwrap();
    budget.abandon().unwrap();
    // Settlement is rejected after abandon even if the caller retained an old permit.
    assert!(matches!(
        permit.claim(root.store_id(), AttemptKind::Duplicate),
        Err(MultiWalletError::InvalidAttempt)
    ));
    assert!(matches!(
        budget.complete(permit, now(1)),
        Err(MultiWalletError::InvalidAttempt)
    ));
}

#[test]
fn crash_is_charged_reboot_restarts_remaining_wait_and_only_time_decays_failures() {
    let root = RootRecord::generate().unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
    for i in 0..6 {
        let _interrupted = budget.begin(AttemptKind::Unlock, now(i), &root).unwrap();
        let stored = budget.seal(&root).unwrap();
        budget = AttemptBudget::restore(&root, Some(&stored), true, now(i)).unwrap();
    }
    assert_eq!(budget.failures(), 6);
    let stored = budget.seal(&root).unwrap();
    let boot = Clock {
        boot: [2; 16],
        milliseconds: 50,
    };
    let mut rebooted = AttemptBudget::restore(&root, Some(&stored), true, boot).unwrap();
    assert!(matches!(
        rebooted.begin(AttemptKind::Unlock, boot, &root),
        Err(MultiWalletError::Delayed(60_000))
    ));
    let stored = rebooted.seal(&root).unwrap();
    let decayed = AttemptBudget::restore(
        &root,
        Some(&stored),
        true,
        Clock {
            boot: boot.boot,
            milliseconds: 50 + FAILURE_DECAY_MS,
        },
    )
    .unwrap();
    assert_eq!(decayed.failures(), 5);
}

#[test]
fn damaged_counter_is_not_reset_and_os_cancel_before_reservation_is_free() {
    let root = RootRecord::generate().unwrap();
    let budget = AttemptBudget::fresh(root.store_id(), now(0));
    assert_eq!(budget.failures(), 0); // No begin until the native OS authorization succeeds.
    let mut stored = budget.seal(&root).unwrap();
    stored[40] ^= 1;
    assert!(matches!(
        AttemptBudget::restore(&root, Some(&stored), true, now(0)),
        Err(MultiWalletError::AuthenticationFailed)
    ));
}

#[test]
fn same_boot_clock_regression_restarts_remaining_wait_without_permanent_lockout() {
    let root = RootRecord::generate().unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), now(100));
    for i in 0..6 {
        let _reserved = budget
            .begin(AttemptKind::Unlock, now(100 + i), &root)
            .unwrap();
        budget = AttemptBudget::restore(
            &root,
            Some(&budget.seal(&root).unwrap()),
            true,
            now(100 + i),
        )
        .unwrap();
    }
    let stored = budget.seal(&root).unwrap();
    let mut restored = AttemptBudget::restore(&root, Some(&stored), true, now(10)).unwrap();
    assert_eq!(restored.failures(), 6);
    assert!(matches!(
        restored.begin(AttemptKind::Unlock, now(10), &root),
        Err(MultiWalletError::Delayed(60_000))
    ));
    let stored = restored.seal(&root).unwrap();
    let mut restored = AttemptBudget::restore(&root, Some(&stored), true, now(60_010)).unwrap();
    assert!(
        restored
            .begin(AttemptKind::Unlock, now(60_010), &root)
            .is_ok()
    );

    let mut budget = AttemptBudget::fresh(root.store_id(), now(100));
    let reserved = budget.begin(AttemptKind::Unlock, now(100), &root).unwrap();
    let stored = reserved.checkpoint().to_vec();
    let mut permit = budget.acknowledge_reserved(reserved, &stored).unwrap();
    permit.claim(root.store_id(), AttemptKind::Unlock).unwrap();
    permit.finish().unwrap();
    budget.complete(permit, now(10)).unwrap();
    let stored = budget.seal(&root).unwrap();
    assert!(AttemptBudget::restore(&root, Some(&stored), true, now(11)).is_ok());
}

#[test]
fn claimed_attempt_cannot_be_abandoned_and_budget_drop_revokes_publication() {
    let root = RootRecord::generate().unwrap();
    let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
    let reservation = budget.begin(AttemptKind::Unlock, now(0), &root).unwrap();
    let persisted = reservation.checkpoint().to_vec();
    let mut permit = budget
        .acknowledge_reserved(reservation, &persisted)
        .unwrap();
    permit.claim(root.store_id(), AttemptKind::Unlock).unwrap();
    assert!(matches!(
        budget.abandon(),
        Err(MultiWalletError::AttemptInProgress)
    ));
    assert!(matches!(
        budget.begin(AttemptKind::Unlock, now(1), &root),
        Err(MultiWalletError::InvalidAttempt)
    ));
    drop(budget);
    assert!(matches!(
        permit.finish(),
        Err(MultiWalletError::InvalidAttempt)
    ));
}

#[test]
fn candidate_classifications_finish_before_returning_including_negative_results() {
    fn classified(root: &RootRecord, kind: AttemptKind, body: impl FnOnce(&mut Attempt)) {
        let mut budget = AttemptBudget::fresh(root.store_id(), now(0));
        let reserved = budget.begin(kind, now(0), root).unwrap();
        let stored = reserved.checkpoint().to_vec();
        let mut permit = budget.acknowledge_reserved(reserved, &stored).unwrap();
        body(&mut permit);
        // A classification may not bypass the same atomic boundary as a successful mutation.
        assert!(matches!(
            permit.finish(),
            Err(MultiWalletError::InvalidAttempt)
        ));
        budget.complete(permit, now(0)).unwrap();
    }
    let root = RootRecord::generate().unwrap();
    let mut doc = VaultDocument::empty(&root).unwrap();
    for i in 0..SLOT_COUNT {
        let pin = Passcode::from_digits(&[b'1' + i as u8; 6]).unwrap();
        let keys = doc.keys(&pin).unwrap();
        doc.slots[i] = doc
            .encrypt_slot(
                i,
                [i as u8 + 1; 16],
                1,
                keys[i * 32..(i + 1) * 32].try_into().unwrap(),
                &plain(),
            )
            .unwrap();
    }
    doc.generation = 1;
    let selected = doc.selection(0);
    let wrong = Passcode::from_digits(b"999999").unwrap();
    let first = Passcode::from_digits(b"111111").unwrap();
    let other = Passcode::from_digits(b"222222").unwrap();
    classified(&root, AttemptKind::Unlock, |attempt| {
        assert!(matches!(
            doc.unlock(&wrong, attempt),
            Err(MultiWalletError::PasscodeMismatch)
        ));
    });
    classified(&root, AttemptKind::Delete, |attempt| {
        assert!(matches!(
            doc.remove(selected, &other, attempt),
            Err(MultiWalletError::PasscodeMismatch)
        ));
    });
    classified(&root, AttemptKind::Change, |attempt| {
        assert!(matches!(
            doc.begin_passcode_change(selected, &wrong, attempt),
            Err(MultiWalletError::PasscodeMismatch)
        ));
    });
    classified(&root, AttemptKind::Duplicate, |attempt| {
        assert!(matches!(
            doc.add(&first, plain(), attempt),
            Err(MultiWalletError::DuplicatePasscode)
        ));
    });
    classified(&root, AttemptKind::Duplicate, |attempt| {
        assert!(matches!(
            doc.add(&wrong, plain(), attempt),
            Err(MultiWalletError::Full)
        ));
    });
    let mut change = None;
    let session = doc
        .probe(&doc.keys(&first).unwrap())
        .unwrap()
        .unwrap()
        .into_parts()
        .0;
    classified(&root, AttemptKind::Change, |attempt| {
        change = Some(
            doc.begin_passcode_change(selected, &first, attempt)
                .unwrap(),
        );
    });
    classified(&root, AttemptKind::Duplicate, |attempt| {
        assert!(matches!(
            doc.finish_passcode_change(change.as_mut().unwrap(), &session, &other, attempt),
            Err(MultiWalletError::DuplicatePasscode)
        ));
    });
    let keys = doc.keys(&first).unwrap();
    doc.slots[1] = doc
        .encrypt_slot(1, [2; 16], 1, keys[32..64].try_into().unwrap(), &plain())
        .unwrap();
    classified(&root, AttemptKind::Unlock, |attempt| {
        assert!(matches!(
            doc.unlock(&first, attempt),
            Err(MultiWalletError::Ambiguous)
        ));
    });
}

#[test]
fn startup_is_only_occupancy_and_root_roundtrip_does_not_use_seed_decoder() {
    let root = RootRecord::generate().unwrap();
    let bytes = root.protected_record().unwrap();
    assert_eq!(bytes.len(), 64);
    let decoded = RootRecord::from_protected_record(bytes.as_slice()).unwrap();
    let doc = VaultDocument::empty(&decoded).unwrap();
    assert!(doc.startup() == StartupScreen::Welcome);
    assert!(VaultDocument::open(&decoded, &doc.seal(&root).unwrap()).is_ok());
}
