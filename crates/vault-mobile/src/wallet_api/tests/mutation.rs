use super::*;

fn assert_selected_payload_readable(root: &[u8], doc: &[u8], counter: &mut Vec<u8>) {
    let mut intent = [0x35; 33];
    intent[0] = 1;
    let session = call(15, [&[]; 8]).extra;
    let (prepared, grant) = reauthorize(root, doc, counter, b"012345", &intent, &session);
    assert_eq!(grant.code, OK);
    *counter = prepared.counter;
    let read = call(5, [root, doc, &[], &[], &intent, &[], &[], &grant.token]);
    assert_eq!(
        read.code, OK,
        "the selected wallet must still permit a fresh authorized read"
    );
    assert_eq!(read.extra.as_slice(), material().as_slice());
    assert_eq!(
        call(5, [root, doc, &[], &[], &intent, &[], &[], &grant.token]).code,
        STALE
    );
}

#[test]
fn native_add_change_delete_use_durable_acks_and_fresh_root_reads() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    assert_eq!(root.len(), 64);
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (mut added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let now = clock();
    assert_eq!(
        call(
            8,
            [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[]]
        )
        .code,
        OK
    );
    let mut corrupt_counter = added.counter.clone();
    corrupt_counter[20] ^= 1;
    assert_eq!(
        call(
            8,
            [
                &root,
                &added.doc,
                &corrupt_counter,
                &[],
                &[],
                &now,
                &[],
                &[]
            ]
        )
        .code,
        OK
    );
    let mut intent = [23; 33];
    intent[0] = 1;
    let session = call(15, [&[]; 8]).extra;
    let (authorized, grant) = reauthorize(
        &root,
        &added.doc,
        &added.counter,
        b"012345",
        &intent,
        &session,
    );
    assert_eq!(grant.code, OK);
    added.counter = authorized.counter;
    let read = call(
        5,
        [&root, &added.doc, &[], &[], &intent, &[], &[], &grant.token],
    );
    assert_eq!(read.code, OK);
    assert!(read.extra.as_slice() == material().as_slice());
    let (old, auth) = round(&root, &added.doc, &added.counter, b"012345", &[], 3, &[]);
    assert_eq!(auth.code, OK);
    let (changed, done) = round(
        &root,
        &old.doc,
        &old.counter,
        b"123456",
        &[],
        4,
        &auth.token,
    );
    assert_eq!(done.code, OK);
    let (wrong, refused) = round(
        &root,
        &changed.doc,
        &changed.counter,
        b"012345",
        &[],
        5,
        &[],
    );
    assert_eq!(refused.code, MISMATCH);
    assert_eq!(wrong.doc, changed.doc);
    let (removed, done) = round(&root, &wrong.doc, &wrong.counter, b"123456", &[], 5, &[]);
    assert_eq!(done.code, OK);
    let doc = VaultDocument::open(
        &RootRecord::from_protected_record(&root).unwrap(),
        &removed.doc,
    )
    .unwrap();
    assert_eq!(doc.occupied(), 0);
    assert!(selection::begin_action().is_err());
    call(6, [&[]; 8]);
}

#[test]
fn capacity_command_returns_only_a_full_boolean() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let mut document = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let mut counter = Vec::new();
    for (index, passcode) in [b"100000", b"200000", b"300000", b"400000", b"500000"]
        .into_iter()
        .enumerate()
    {
        if index != 0 {
            admit_next_addition();
        }
        let (prepared, done) = round(
            &root,
            &document,
            &counter,
            passcode,
            material().as_slice(),
            6,
            &[],
        );
        assert_eq!(done.code, OK);
        document = prepared.doc;
        counter = prepared.counter;
        let hint = call(16, [&[], &document, &[], &[], &[], &[], &[], &[]]);
        assert_eq!(hint.code, OK);
        assert_eq!(hint.extra.as_slice(), &[u8::from(index == 4)]);
    }
    call(6, [&[]; 8]);
}

#[test]
fn exact_unchanged_document_abort_preserves_selection_without_refunding_counter() {
    let _serial = crate::global_c_abi_test_guard();
    for removal in [false, true] {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let staged = if removal {
            staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[])
        } else {
            call(
                12,
                [
                    &root,
                    &added.doc,
                    &added.counter,
                    &[],
                    b"Public fixture",
                    &clock(),
                    &call(15, [&[]; 8]).extra,
                    &[2],
                ],
            )
        };
        assert_eq!(staged.code, PENDING);
        let mut settled_counter = staged.counter.clone();
        // Native provides this only while its writer owns exact unchanged disk readback.
        let closed = call(
            10,
            [&[], &added.doc, &[], &[], &[], &[], &staged.token, &[]],
        );
        assert_eq!(closed.code, OK);
        assert!(selection::begin_action().is_ok());
        assert_selected_payload_readable(&root, &added.doc, &mut settled_counter);
        assert_eq!(call(13, [&[]; 8]).code, OK);
        let (removed, done) = round(&root, &added.doc, &settled_counter, b"012345", &[], 5, &[]);
        assert_eq!(done.code, OK);
        assert_eq!(
            call(7, [&[], &removed.doc, &[], &[], &[], &[], &[], &[]])
                .extra
                .as_slice(),
            &[0]
        );
    }
    call(6, [&[]; 8]);
}

#[test]
fn mismatched_unwritten_abort_proof_locks_and_reports_storage() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[]);
    crate::storage::with_wallet(|files| files.set_test_file("wallets.bin", &staged.doc)).unwrap();
    let closed = call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(closed.code, OK);
    assert_eq!(closed.extra.as_slice(), &[UNCERTAIN]);
    assert!(selection::begin_action().is_err());
    call(6, [&[]; 8]);
}

#[test]
fn pre_ack_mutation_cancel_and_wrong_stage_lock_the_old_selection() {
    let _serial = crate::global_c_abi_test_guard();
    for command in [10, 3] {
        for removal in [false, true] {
            call(6, [&[]; 8]);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            let staged = if removal {
                staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[])
            } else {
                call(
                    12,
                    [
                        &root,
                        &added.doc,
                        &added.counter,
                        &[],
                        b"Public fixture",
                        &clock(),
                        &call(15, [&[]; 8]).extra,
                        &[2],
                    ],
                )
            };
            assert_eq!(staged.code, PENDING);
            assert!(staged.doc != added.doc);
            // Commit may already have published these bytes before cancel or a wrong call
            // reaches Rust; Rust derives the unchanged-document proof from its own writer.
            crate::storage::with_wallet(|files| files.set_test_file("wallets.bin", &staged.doc))
                .unwrap();
            let failed = call(command, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
            if command == 10 {
                assert_eq!(failed.code, OK);
                assert_eq!(
                    failed.extra.as_slice(),
                    &[UNCERTAIN],
                    "post-write status cannot be harmless cancellation"
                );
            } else {
                assert_eq!(failed.code, STORAGE);
            }
            assert!(
                selection::begin_action().is_err(),
                "a former selected key must be invalidated"
            );
            assert!(call(5, [&root, &added.doc, &[], &[], &[], &[], &[], &[]]).code != OK);
        }
    }
    call(6, [&[]; 8]);
}

#[test]
fn late_changed_publication_failure_locks_old_selected_key() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let staged = call(
        12,
        [
            &root,
            &added.doc,
            &added.counter,
            &[],
            b"Public fixture",
            &clock(),
            &call(15, [&[]; 8]).extra,
            &[2],
        ],
    );
    assert_eq!(staged.code, PENDING);
    // Simulate a post-write owner revocation without the caller's later full Lock.
    selection::revoke_action_epoch_for_test();
    let failed = call(
        4,
        [
            &[],
            &staged.doc,
            &staged.counter,
            &[],
            &[],
            &[],
            &staged.token,
            &[],
        ],
    );
    assert_eq!(failed.code, STALE);
    assert!(
        selection::begin_action().is_err(),
        "old key must not survive a committed publication failure"
    );
    assert!(call(13, [&[]; 8]).code != OK);
    call(6, [&[]; 8]);
}

#[test]
fn wrong_new_pin_authorization_token_does_not_consume_the_real_one() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let (old, auth) = round(&root, &added.doc, &added.counter, b"012345", &[], 3, &[]);
    let now = clock();
    let wrong = call(
        2,
        [
            &root,
            &old.doc,
            &old.counter,
            &[],
            &[],
            &now,
            &[9; 32],
            &[4],
        ],
    );
    assert_eq!(wrong.code, STALE);
    let (_, done) = round(
        &root,
        &old.doc,
        &old.counter,
        b"123456",
        &[],
        4,
        &auth.token,
    );
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
}

#[test]
fn duplicate_change_retry_preserves_the_original_authorization_deadline() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (first, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    admit_next_addition();
    let (second, done) = round(
        &root,
        &first.doc,
        &first.counter,
        b"123456",
        material().as_slice(),
        6,
        &[],
    );
    assert_eq!(done.code, OK);
    let (authorized, authorization) =
        round(&root, &second.doc, &second.counter, b"123456", &[], 3, &[]);
    assert_eq!(authorization.code, OK);
    let original_deadline = gate().unwrap().change.as_ref().unwrap().1.deadline;

    let (unchanged, duplicate) = round(
        &root,
        &authorized.doc,
        &authorized.counter,
        b"012345",
        &[],
        4,
        &authorization.token,
    );
    assert_eq!(duplicate.code, DUPLICATE);
    assert_eq!(unchanged.doc, authorized.doc);
    assert_eq!(
        gate().unwrap().change.as_ref().unwrap().1.deadline,
        original_deadline
    );

    let now = clock();
    let reserved = call(
        2,
        [
            &root,
            &unchanged.doc,
            &unchanged.counter,
            &[],
            &[],
            &now,
            &duplicate.token,
            &[4],
        ],
    );
    assert_eq!(reserved.code, OK);
    let active_gate = gate().unwrap();
    assert_eq!(active_gate.entry_deadline, Some(original_deadline));
    assert!(matches!(
        active_gate.entry.as_ref(),
        Some((_, Entry::Reserved(Reserved {
            operation: Operation::Change(Authorization { deadline, .. }),
            ..
        }))) if *deadline == original_deadline
    ));
    drop(active_gate);
    expire_pending(original_deadline).unwrap();
    assert!(gate().unwrap().entry.is_none());
    call(6, [&[]; 8]);
}

#[test]
fn expired_authorizations_do_not_block_a_fresh_reservation() {
    let _serial = crate::global_c_abi_test_guard();
    for kind in [3, 6] {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        if kind == 6 {
            admit_next_addition();
        }
        let (prepared, _) = if kind == 6 {
            // Authorize only; do not stage the material or consume an original draft.
            let staged = staged_action(&root, &added.doc, &added.counter, b"123456", 6, &[]);
            let auth = call(
                4,
                [
                    &[],
                    &staged.doc,
                    &staged.counter,
                    &[],
                    &[],
                    &[],
                    &staged.token,
                    &[],
                ],
            );
            assert_eq!(auth.code, OK);
            (staged, auth)
        } else {
            round(&root, &added.doc, &added.counter, b"012345", &[], 3, &[])
        };
        {
            let mut gate = gate().unwrap();
            if let Some((_, auth)) = gate.change.as_mut() {
                auth.deadline = Instant::now();
            }
            if let Some((_, auth)) = gate.addition.as_mut() {
                auth.deadline = Some(Instant::now());
            }
        }
        let now = clock();
        let next = call(
            2,
            [
                &root,
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &now,
                &[],
                &[kind],
            ],
        );
        if kind == 6 {
            assert_eq!(
                next.code, STALE,
                "an expired native add cannot recreate setup authority"
            );
            let (opened, unlocked) = round(
                &root,
                &prepared.doc,
                &prepared.counter,
                b"012345",
                &[],
                1,
                &[],
            );
            assert_eq!(unlocked.code, OK, "expiry must not hold the admission gate");
            admit_next_addition();
            let renewed = call(
                2,
                [
                    &root,
                    &opened.doc,
                    &opened.counter,
                    &[],
                    &[],
                    &now,
                    &[],
                    &[6],
                ],
            );
            assert_eq!(renewed.code, OK);
        } else {
            assert_eq!(
                next.code, OK,
                "expired authorization must not hold admission"
            );
        }
    }
    call(6, [&[]; 8]);
}

#[test]
fn presentation_input_errors_use_invalid_outcome_without_locking_wallet() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let bad = call(
        12,
        [
            &root,
            &added.doc,
            &added.counter,
            &[],
            b"name\t",
            &clock(),
            &call(15, [&[]; 8]).extra,
            &[2],
        ],
    );
    assert_eq!(bad.code, INVALID);
    assert_selected_payload_readable(&root, &added.doc, &mut added.counter.clone());
    assert_eq!(call(13, [&[]; 8]).code, OK);
    call(6, [&[]; 8]);
}

#[test]
fn cross_wallet_pin_cannot_remove_selected_or_become_its_new_pin() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (first, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    admit_next_addition();
    let (second, done) = round(
        &root,
        &first.doc,
        &first.counter,
        b"123456",
        material().as_slice(),
        6,
        &[],
    );
    assert_eq!(done.code, OK);
    let second_binding = call(13, [&[]; 8]).extra;
    call(6, [&[]; 8]);
    let (opened, done) = round(&root, &second.doc, &second.counter, b"012345", &[], 1, &[]);
    assert_eq!(done.code, OK);
    let first_binding = call(13, [&[]; 8]).extra;
    assert!(first_binding.as_slice() != second_binding.as_slice());
    let now = clock();
    for kind in [3, 5] {
        assert_eq!(
            call(
                2,
                [
                    &root,
                    &first.doc,
                    &opened.counter,
                    &[],
                    &[],
                    &now,
                    &[],
                    &[kind]
                ]
            )
            .code,
            STALE,
            "an old document cannot authorize a current selected slot"
        );
    }
    assert_eq!(
        call(5, [&root, &first.doc, &[], &[], &[], &[], &[], &[]]).code,
        STALE
    );
    assert_eq!(
        call(
            12,
            [
                &root,
                &first.doc,
                &opened.counter,
                &[],
                b"Public fixture",
                &clock(),
                &[],
                &[2]
            ]
        )
        .code,
        STALE
    );

    let now = clock();
    assert_eq!(
        call(
            2,
            [
                &root,
                &opened.doc,
                &opened.counter,
                &[],
                &[],
                &now,
                &[],
                &[1]
            ]
        )
        .code,
        STALE,
        "two wallets must not be selected simultaneously"
    );
    let (wrong, denied) = round(&root, &opened.doc, &opened.counter, b"123456", &[], 5, &[]);
    assert_eq!(denied.code, MISMATCH);
    assert!(wrong.doc == opened.doc);
    assert!(call(13, [&[]; 8]).extra.as_slice() == first_binding.as_slice());
    let (old, auth) = round(&root, &wrong.doc, &wrong.counter, b"012345", &[], 3, &[]);
    let (duplicate, retry) = round(
        &root,
        &old.doc,
        &old.counter,
        b"123456",
        &[],
        4,
        &auth.token,
    );
    assert_eq!(retry.code, DUPLICATE);
    assert!(duplicate.doc == old.doc);
    let (_, done) = round(
        &root,
        &duplicate.doc,
        &duplicate.counter,
        b"234567",
        &[],
        4,
        &retry.token,
    );
    assert_eq!(done.code, OK);
    assert!(call(13, [&[]; 8]).extra.as_slice() == first_binding.as_slice());
    call(6, [&[]; 8]);
}

#[test]
fn presentation_write_recovers_missing_attempts_with_maximum_delay() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let session = call(15, [&[]; 8]).extra;
    crate::storage::with_wallet(|files| files.set_test_file("attempts.bin", &[])).unwrap();
    let prepared = call(
        12,
        [
            &root,
            &added.doc,
            &[],
            &[],
            b"Public",
            &clock(),
            &session,
            &[2],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    assert_eq!(prepared.counter.len(), 128);
    let done = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let probe = call(
        2,
        [
            &root,
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &clock(),
            &[],
            &[1],
        ],
    );
    assert_eq!(probe.code, DELAYED);
    assert_eq!(probe.wait, vault_store::multi_wallet::FAILURE_DECAY_MS);
    call(6, [&[]; 8]);
}

#[test]
fn stale_editor_session_cannot_mutate_even_the_same_reopened_slot() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let old = call(15, [&[]; 8]).extra;
    assert_eq!(old.len(), 8);
    assert_eq!(&call(11, [&[]; 8]).extra[141..], old.as_slice());
    call(6, [&[]; 8]);
    let (_, done) = round(&root, &added.doc, &added.counter, b"012345", &[], 1, &[]);
    assert_eq!(done.code, OK);
    assert_ne!(call(15, [&[]; 8]).extra, old);
    let stale = call(
        12,
        [
            &root,
            &added.doc,
            &added.counter,
            &[],
            b"Old",
            &clock(),
            &old,
            &[1],
        ],
    );
    assert_eq!(stale.code, STALE);
    assert_eq!(call(11, [&[]; 8]).extra[0], 0);
    call(6, [&[]; 8]);
}

#[test]
fn exact_cancellation_and_presentation_ack_preserve_the_selected_wallet() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (mut added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let binding = call(13, [&[]; 8]).extra;
    let (_, old) = round(&root, &added.doc, &added.counter, b"012345", &[], 3, &[]);
    assert_eq!(old.code, OK);
    assert_eq!(
        call(10, [&[], &[], &[], &[], &[], &[], &old.token, &[]]).code,
        OK
    );
    assert_selected_payload_readable(&root, &added.doc, &mut added.counter);
    assert_eq!(call(13, [&[]; 8]).code, OK);
    let original_presentation = call(11, [&[]; 8]).extra;
    let staged = call(
        12,
        [
            &root,
            &added.doc,
            &[],
            &[],
            b"Public fixture",
            &clock(),
            &call(15, [&[]; 8]).extra,
            &[3],
        ],
    );
    assert_eq!(staged.code, PENDING);
    let before = call(11, [&[]; 8]);
    assert_eq!(&before.extra[..131], &original_presentation[..131]);
    let done = call(
        4,
        [
            &[],
            &staged.doc,
            &staged.counter,
            &[],
            &[],
            &[],
            &staged.token,
            &[],
        ],
    );
    assert_eq!(done.code, OK);
    let shown = call(11, [&[]; 8]);
    assert_eq!(&shown.extra[2..16], b"Public fixture");
    assert_eq!(shown.extra[130], 3);
    assert!(binding.as_slice() == call(13, [&[]; 8]).extra.as_slice());
    call(6, [&[]; 8]);
    assert_eq!(call(11, [&[]; 8]).code, STALE);
    let (opened, unlocked) = round(&root, &staged.doc, &added.counter, b"012345", &[], 1, &[]);
    assert_eq!(unlocked.code, OK);
    added.counter = opened.counter;
    admit_next_addition();
    let clock = clock();
    let reserve = call(
        2,
        [
            &root,
            &staged.doc,
            &added.counter,
            &[],
            &[],
            &clock,
            &[],
            &[6],
        ],
    );
    assert_eq!(reserve.code, OK);
    let foreign = [1u8; 32];
    let unknown = call(10, [&[], &[], &[], &[], &[], &[], &foreign, &[]]);
    assert_eq!(unknown.code, OK);
    assert_eq!(unknown.extra.as_slice(), &[UNKNOWN_HANDLE]);
    assert_eq!(
        call(
            2,
            [
                &root,
                &staged.doc,
                &added.counter,
                &[],
                &[],
                &clock,
                &[],
                &[6]
            ]
        )
        .code,
        PENDING
    );
    assert_eq!(
        call(10, [&[], &[], &[], &[], &[], &[], &reserve.token, &[]]).code,
        OK
    );
    let next = call(
        2,
        [
            &root,
            &staged.doc,
            &reserve.counter,
            &[],
            &[],
            &clock,
            &[],
            &[6],
        ],
    );
    assert_eq!(next.code, STALE, "exact cancel consumes this add entry");
    let (_, unlocked) = round(&root, &staged.doc, &reserve.counter, b"012345", &[], 1, &[]);
    assert_eq!(
        unlocked.code, OK,
        "cancel must release admission for a fresh unlock"
    );
    call(6, [&[]; 8]);
}
#[test]
fn failed_or_cancelled_unlock_can_retry_without_another_global_lock() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let (wrong, refused) = round(&root, &added.doc, &added.counter, b"999999", &[], 1, &[]);
    assert_eq!(refused.code, MISMATCH);
    let (opened, done) = round(&root, &wrong.doc, &wrong.counter, b"012345", &[], 1, &[]);
    assert_eq!(done.code, OK);
    // Keep one real, already-revoked worker alive through a replacement's ACK.
    let document = VaultDocument::open(
        &RootRecord::from_protected_record(&root).unwrap(),
        &opened.doc,
    )
    .unwrap();
    let read = selection::read_selected(&document).unwrap();
    assert_eq!(call(6, [&[]; 8]).code, PENDING);
    let now = clock();
    let reserved = call(
        2,
        [
            &root,
            &opened.doc,
            &opened.counter,
            &[],
            &[],
            &now,
            &[],
            &[1],
        ],
    );
    assert_eq!(reserved.code, OK);
    let prepared = call(
        3,
        [
            &root,
            &opened.doc,
            &reserved.counter,
            b"012345",
            &[],
            &now,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    let pending = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    assert_eq!(pending.code, PENDING);
    assert_eq!(
        call(10, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
        PENDING
    );
    drop(read);
    assert_eq!(
        call(10, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
        OK
    );
    let (_, done) = round(
        &root,
        &prepared.doc,
        &prepared.counter,
        b"012345",
        &[],
        1,
        &[],
    );
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
}

#[test]
fn ack_pending_polls_keep_the_commit_receipt_until_completion() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let (wrong, refused) = round(&root, &added.doc, &added.counter, b"999999", &[], 1, &[]);
    assert_eq!(refused.code, MISMATCH);
    let (opened, done) = round(&root, &wrong.doc, &wrong.counter, b"012345", &[], 1, &[]);
    assert_eq!(done.code, OK);
    let document = VaultDocument::open(
        &RootRecord::from_protected_record(&root).unwrap(),
        &opened.doc,
    )
    .unwrap();
    let read = selection::read_selected(&document).unwrap();
    assert_eq!(call(6, [&[]; 8]).code, PENDING);
    let now = clock();
    let reserved = call(
        2,
        [
            &root,
            &opened.doc,
            &opened.counter,
            &[],
            &[],
            &now,
            &[],
            &[1],
        ],
    );
    assert_eq!(reserved.code, OK);
    let prepared = call(
        3,
        [
            &root,
            &opened.doc,
            &reserved.counter,
            b"012345",
            &[],
            &now,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    // Commit once, then poll only command 4 across both pending switches.
    let committed = raw_call(33, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
    assert_eq!(committed.code, OK);
    assert_eq!(
        raw_call(4, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
        PENDING
    );
    assert_eq!(
        raw_call(4, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
        PENDING
    );
    drop(read);
    assert_eq!(
        raw_call(4, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
        OK
    );
    call(6, [&[]; 8]);
}

#[test]
fn presentation_write_reads_document_and_counter_from_rust_storage() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let session = call(15, [&[]; 8]).extra;
    let mut stale = added.counter.clone();
    stale[20] ^= 1;
    let refused = raw_call(
        12,
        [
            &root,
            &added.doc,
            &stale,
            &[],
            b"Public fixture",
            &clock(),
            &session,
            &[2],
        ],
    );
    assert_eq!(
        refused.code, INVALID,
        "document and counter fields are owned by Rust storage"
    );
    let staged = raw_call(
        12,
        [
            &root,
            &[],
            &[],
            &[],
            b"Public fixture",
            &clock(),
            &session,
            &[2],
        ],
    );
    assert_eq!(staged.code, PENDING);
    assert_eq!(staged.counter, added.counter);
    assert_ne!(staged.doc, added.doc);
    let committed = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(committed.code, OK);
    let acked = raw_call(4, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(acked.code, OK);
    let shown = call(11, [&[]; 8]);
    assert_eq!(&shown.extra[2..16], b"Public fixture");
    assert_eq!(shown.extra[130], 2);
    call(6, [&[]; 8]);
}

#[test]
fn commit_refuses_changed_document_or_counter_on_disk() {
    let _serial = crate::global_c_abi_test_guard();
    for alter_document in [false, true] {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let session = call(15, [&[]; 8]).extra;
        let staged = call(
            12,
            [
                &root,
                &[],
                &[],
                &[],
                b"Public fixture",
                &clock(),
                &session,
                &[2],
            ],
        );
        assert_eq!(staged.code, PENDING);
        let mut altered_counter = added.counter.clone();
        altered_counter[20] ^= 1;
        let mut altered_document = added.doc.clone();
        altered_document[20] ^= 1;
        let (disk_counter, disk_document) = if alter_document {
            (added.counter.clone(), altered_document)
        } else {
            (altered_counter, added.doc.clone())
        };
        crate::storage::with_wallet(|files| {
            files.set_test_file("wallets.bin", &disk_document)?;
            files.set_test_file("attempts.bin", &disk_counter)
        })
        .unwrap();
        let refused = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
        assert_eq!(refused.code, STALE, "alter_document={alter_document}");
        assert_eq!(
            crate::storage::with_wallet(|files| files.counter())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(disk_counter),
            "alter_document={alter_document}"
        );
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(disk_document),
            "alter_document={alter_document}"
        );
    }
    call(6, [&[]; 8]);
}

#[test]
fn commit_retry_covers_counter_and_document_faults_for_rename_missing_counter() {
    use crate::storage::files::{FaultStage, arm_fault, arm_fault_after};
    let _serial = crate::global_c_abi_test_guard();
    for mode in 0..3 {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let session = call(15, [&[]; 8]).extra;
        crate::storage::with_wallet(|files| files.set_test_file("attempts.bin", &[])).unwrap();
        let staged = raw_call(
            12,
            [
                &root,
                &[],
                &[],
                &[],
                b"Retry rename",
                &clock(),
                &session,
                &[2],
            ],
        );
        assert_eq!(staged.code, PENDING);
        match mode {
            0 => arm_fault(FaultStage::BeforeRename, || {
                Err(std::io::Error::other("injected counter failure"))
            }),
            1 => arm_fault(FaultStage::AfterRename, || {
                Err(std::io::Error::other("injected counter sync failure"))
            }),
            _ => arm_fault_after(FaultStage::BeforeRename, 1, || {
                Err(std::io::Error::other("injected document failure"))
            }),
        }
        let failed = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
        assert_eq!(failed.code, STORAGE, "mode {mode}");
        assert_eq!(failed.extra.as_slice(), &[UNCHANGED], "mode {mode}");
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec())
                .as_deref(),
            Some(added.doc.as_slice()),
            "mode {mode}"
        );
        if mode == 0 {
            assert_eq!(
                crate::storage::with_wallet(|files| files.counter())
                    .unwrap()
                    .map(|value| value.to_vec()),
                None,
                "failure before the counter rename leaves the missing counter missing"
            );
        } else {
            assert_eq!(
                crate::storage::with_wallet(|files| files.counter())
                    .unwrap()
                    .map(|value| value.to_vec()),
                Some(staged.counter.clone()),
                "mode {mode}"
            );
        }
        let retried = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
        assert_eq!(retried.code, OK, "mode {mode}");
        assert_eq!(
            retried.extra.as_slice(),
            &[COMMITTED_CHANGED],
            "mode {mode}"
        );
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(staged.doc.clone()),
            "mode {mode}"
        );
        assert_eq!(
            crate::storage::with_wallet(|files| files.counter())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(staged.counter.clone()),
            "mode {mode}"
        );
    }
    call(6, [&[]; 8]);
}

#[test]
fn commit_retry_covers_counter_and_document_faults_for_passcode_change() {
    use crate::storage::files::{FaultStage, arm_fault, arm_fault_after};
    let _serial = crate::global_c_abi_test_guard();
    for mode in 0..3 {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let (old, auth) = round(&root, &added.doc, &added.counter, b"012345", &[], 3, &[]);
        assert_eq!(auth.code, OK);
        let now = clock();
        let reserved = call(
            2,
            [
                &root,
                &old.doc,
                &old.counter,
                &[],
                &[],
                &now,
                &auth.token,
                &[4],
            ],
        );
        assert_eq!(reserved.code, OK);
        let prepared = call(
            3,
            [
                &root,
                &old.doc,
                &reserved.counter,
                b"123456",
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        let before_commit = crate::storage::with_wallet(|files| files.counter())
            .unwrap()
            .map(|value| value.to_vec());
        match mode {
            0 => arm_fault(FaultStage::BeforeRename, || {
                Err(std::io::Error::other("injected counter failure"))
            }),
            1 => arm_fault(FaultStage::AfterRename, || {
                Err(std::io::Error::other("injected counter sync failure"))
            }),
            _ => arm_fault_after(FaultStage::BeforeRename, 1, || {
                Err(std::io::Error::other("injected document failure"))
            }),
        }
        let failed = raw_call(33, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
        assert_eq!(failed.code, STORAGE, "mode {mode}");
        assert_eq!(failed.extra.as_slice(), &[UNCHANGED], "mode {mode}");
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(old.doc.clone()),
            "mode {mode}"
        );
        if mode == 0 {
            assert_eq!(
                crate::storage::with_wallet(|files| files.counter())
                    .unwrap()
                    .map(|value| value.to_vec()),
                before_commit,
                "mode 0"
            );
        } else {
            assert_eq!(
                crate::storage::with_wallet(|files| files.counter())
                    .unwrap()
                    .map(|value| value.to_vec()),
                Some(prepared.counter.clone()),
                "mode {mode}"
            );
        }
        let retried = raw_call(33, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
        assert_eq!(retried.code, OK, "mode {mode}");
        assert_eq!(
            retried.extra.as_slice(),
            &[COMMITTED_CHANGED],
            "mode {mode}"
        );
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(prepared.doc.clone()),
            "mode {mode}"
        );
        assert_eq!(
            crate::storage::with_wallet(|files| files.counter())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(prepared.counter.clone()),
            "mode {mode}"
        );
    }
    call(6, [&[]; 8]);
}

#[test]
fn commit_retry_covers_counter_faults_for_wrong_pin() {
    use crate::storage::files::{FaultStage, arm_fault};
    let _serial = crate::global_c_abi_test_guard();
    for mode in 0..2 {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let now = clock();
        let reserved = call(
            2,
            [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[1]],
        );
        assert_eq!(reserved.code, OK);
        let prepared = call(
            3,
            [
                &root,
                &added.doc,
                &reserved.counter,
                b"999999",
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        let before_commit = crate::storage::with_wallet(|files| files.counter())
            .unwrap()
            .map(|value| value.to_vec());
        match mode {
            0 => arm_fault(FaultStage::BeforeRename, || {
                Err(std::io::Error::other("injected counter failure"))
            }),
            _ => arm_fault(FaultStage::AfterRename, || {
                Err(std::io::Error::other("injected counter sync failure"))
            }),
        }
        let failed = raw_call(33, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
        assert_eq!(failed.code, STORAGE, "mode {mode}");
        assert_eq!(failed.extra.as_slice(), &[UNCHANGED], "mode {mode}");
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(added.doc.clone()),
            "mode {mode}"
        );
        if mode == 0 {
            assert_eq!(
                crate::storage::with_wallet(|files| files.counter())
                    .unwrap()
                    .map(|value| value.to_vec()),
                before_commit,
                "mode 0"
            );
        } else {
            assert_eq!(
                crate::storage::with_wallet(|files| files.counter())
                    .unwrap()
                    .map(|value| value.to_vec()),
                Some(prepared.counter.clone()),
                "mode 1"
            );
        }
        let retried = raw_call(33, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
        assert_eq!(retried.code, OK, "mode {mode}");
        assert_eq!(retried.extra.as_slice(), &[UNCHANGED], "mode {mode}");
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(added.doc.clone()),
            "mode {mode}"
        );
        assert_eq!(
            crate::storage::with_wallet(|files| files.counter())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(prepared.counter.clone()),
            "mode {mode}"
        );
    }
    call(6, [&[]; 8]);
}

#[test]
fn cancel_result_survives_another_command_finishing_pending_retirement() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let (wrong, refused) = round(&root, &added.doc, &added.counter, b"999999", &[], 1, &[]);
    assert_eq!(refused.code, MISMATCH);
    let (opened, done) = round(&root, &wrong.doc, &wrong.counter, b"012345", &[], 1, &[]);
    assert_eq!(done.code, OK);
    let document = VaultDocument::open(
        &RootRecord::from_protected_record(&root).unwrap(),
        &opened.doc,
    )
    .unwrap();
    let read = selection::read_selected(&document).unwrap();
    assert_eq!(call(6, [&[]; 8]).code, PENDING);
    let now = clock();
    let reserved = call(
        2,
        [
            &root,
            &opened.doc,
            &opened.counter,
            &[],
            &[],
            &now,
            &[],
            &[1],
        ],
    );
    assert_eq!(reserved.code, OK);
    let prepared = call(
        3,
        [
            &root,
            &opened.doc,
            &reserved.counter,
            b"012345",
            &[],
            &now,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    let pending = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    assert_eq!(pending.code, PENDING);
    assert_eq!(
        call(10, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
        PENDING
    );
    drop(read);
    // An unrelated command completes the cancelled transition before the next
    // cancel poll arrives; the remembered result is still the real one.
    assert_eq!(
        call(7, [&[], &opened.doc, &[], &[], &[], &[], &[], &[]]).code,
        OK
    );
    let remembered = call(10, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
    assert_eq!(remembered.code, OK);
    assert_eq!(remembered.extra.as_slice(), &[UNCHANGED]);
    let unknown = call(10, [&[], &[], &[], &[], &[], &[], &[7u8; 32], &[]]);
    assert_eq!(unknown.code, OK);
    assert_eq!(unknown.extra.as_slice(), &[UNKNOWN_HANDLE]);
    call(6, [&[]; 8]);
}

#[test]
fn validate_rejects_malformed_root_as_invalid_input_without_touching_document() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let before =
        crate::storage::with_wallet(|files| Ok(files.document()?.unwrap().to_vec())).unwrap();
    let malformed = [0xffu8; 64];
    assert_eq!(
        call(8, [&malformed, &[], &[], &[], &[], &clock(), &[], &[]]).code,
        INVALID
    );
    assert_eq!(
        crate::storage::with_wallet(|files| Ok(files.document()?.unwrap().to_vec())).unwrap(),
        before
    );
    assert_eq!(
        call(8, [&root, &empty, &[], &[], &[], &clock(), &[], &[]]).code,
        OK
    );
    call(6, [&[]; 8]);
}

#[test]
fn validate_refuses_staged_entry_and_skips_missing_document_discard() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let staged = call(
        12,
        [
            &root,
            &added.doc,
            &added.counter,
            &[],
            b"Staged validate",
            &clock(),
            &call(15, [&[]; 8]).extra,
            &[2],
        ],
    );
    assert_eq!(staged.code, PENDING);
    let before = crate::storage::with_wallet(|files| {
        Ok((
            files.document()?.unwrap().to_vec(),
            files.counter()?.unwrap().to_vec(),
        ))
    })
    .unwrap();
    let refused = call(8, [&root, &[], &[], &[], &[], &clock(), &[], &[]]);
    assert_eq!(refused.code, PENDING);
    let after = crate::storage::with_wallet(|files| {
        Ok((
            files.document()?.unwrap().to_vec(),
            files.counter()?.unwrap().to_vec(),
        ))
    })
    .unwrap();
    assert_eq!(before, after);
    assert!(gate().unwrap().entry.is_some());
    call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);

    // A missing document skips the counter discard and latch clear entirely.
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let damaged = vec![9u8; 128];
    crate::storage::with_wallet(|files| {
        files.set_test_file("attempts.bin", &damaged)?;
        files.latch_uncertainty();
        Ok(())
    })
    .unwrap();
    let validated = call(8, [&root, &[], &[], &[], &[], &clock(), &[], &[]]);
    assert_eq!(validated.code, OK);
    assert_eq!(
        crate::storage::with_wallet(|files| files.counter())
            .unwrap()
            .map(|value| value.to_vec()),
        Some(damaged)
    );
    assert!(crate::storage::with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    call(6, [&[]; 8]);
}

#[test]
fn removal_ack_polls_through_pending_to_ok_without_replaying_commit() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let document = VaultDocument::open(
        &RootRecord::from_protected_record(&root).unwrap(),
        &added.doc,
    )
    .unwrap();
    let read = selection::read_selected(&document).unwrap();
    let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[]);
    let pending = call(
        4,
        [
            &[],
            &staged.doc,
            &staged.counter,
            &[],
            &[],
            &[],
            &staged.token,
            &[],
        ],
    );
    assert_eq!(pending.code, PENDING);
    drop(read);
    let done = call(
        4,
        [
            &[],
            &staged.doc,
            &staged.counter,
            &[],
            &[],
            &[],
            &staged.token,
            &[],
        ],
    );
    assert_eq!(done.code, OK);
    assert_eq!(
        crate::storage::with_wallet(|files| files.document())
            .unwrap()
            .map(|value| value.to_vec()),
        Some(staged.doc)
    );
    call(6, [&[]; 8]);
}

#[derive(Clone, Copy)]
enum RecheckTrigger {
    Lock,
    Selection,
}

fn arm_recheck_trigger(trigger: RecheckTrigger) {
    use crate::storage::files::{FaultStage, arm_fault};
    arm_fault(FaultStage::AfterRename, move || {
        match trigger {
            RecheckTrigger::Lock => selection::request_lock_for_test(),
            RecheckTrigger::Selection => selection::revoke_action_epoch_for_test(),
        }
        Ok(())
    });
}

#[test]
fn staged_recheck_refuses_document_write_after_lock_for_add_rename_passcode_delete() {
    let _serial = crate::global_c_abi_test_guard();
    for trigger in [RecheckTrigger::Lock, RecheckTrigger::Selection] {
        // Add (setup ticket, Publication::Open).
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let prepared = staged_action(&root, &empty, &[], b"012345", 6, &[]);
        let authorized = call(
            4,
            [
                &[],
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &[],
                &prepared.token,
                &[],
            ],
        );
        assert_eq!(authorized.code, OK);
        let staged = call(
            9,
            [
                &root,
                &prepared.doc,
                &prepared.counter,
                &[],
                material().as_slice(),
                &[],
                &authorized.token,
                &[],
            ],
        );
        assert_eq!(staged.code, PENDING);
        arm_recheck_trigger(trigger);
        let refused = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
        assert_eq!(refused.code, STALE);
        assert_eq!(refused.extra.as_slice(), &[UNCHANGED]);
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(empty)
        );

        // Rename (WalletAction, Publication::Changed).
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let staged = call(
            12,
            [
                &root,
                &added.doc,
                &added.counter,
                &[],
                b"Retry rename",
                &clock(),
                &call(15, [&[]; 8]).extra,
                &[2],
            ],
        );
        assert_eq!(staged.code, PENDING);
        arm_recheck_trigger(trigger);
        let refused = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
        assert_eq!(refused.code, STALE);
        assert_eq!(refused.extra.as_slice(), &[UNCHANGED]);
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(added.doc)
        );

        // Passcode change (WalletAction, Publication::Changed).
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let (old, auth) = round(&root, &added.doc, &added.counter, b"012345", &[], 3, &[]);
        assert_eq!(auth.code, OK);
        let now = clock();
        let reserved = call(
            2,
            [
                &root,
                &old.doc,
                &old.counter,
                &[],
                &[],
                &now,
                &auth.token,
                &[4],
            ],
        );
        assert_eq!(reserved.code, OK);
        let prepared = call(
            3,
            [
                &root,
                &old.doc,
                &reserved.counter,
                b"123456",
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        arm_recheck_trigger(trigger);
        let refused = raw_call(33, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]);
        assert_eq!(refused.code, STALE);
        assert_eq!(refused.extra.as_slice(), &[UNCHANGED]);
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(old.doc)
        );

        // Delete (WalletAction, Publication::Removal).
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[]);
        arm_recheck_trigger(trigger);
        let refused = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
        assert_eq!(refused.code, STALE);
        assert_eq!(refused.extra.as_slice(), &[UNCHANGED]);
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(added.doc)
        );
        call(6, [&[]; 8]);
    }
}

#[test]
fn expired_durable_add_remembers_committed_changed_for_cancel() {
    use std::time::Duration;
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let prepared = staged_action(&root, &empty, &[], b"012345", 6, &[]);
    let authorized = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    assert_eq!(authorized.code, OK);
    let staged = call(
        9,
        [
            &root,
            &prepared.doc,
            &prepared.counter,
            &[],
            material().as_slice(),
            &[],
            &authorized.token,
            &[],
        ],
    );
    assert_eq!(staged.code, PENDING);
    let committed = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(committed.code, OK);
    assert_eq!(committed.extra.as_slice(), &[COMMITTED_CHANGED]);
    gate().unwrap().entry_deadline = Some(Instant::now() - Duration::from_secs(1));
    let next = call(15, [&[]; 8]);
    assert_ne!(
        next.code, STORAGE,
        "expiry must not wedge an unrelated command"
    );
    let remembered = call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(remembered.code, OK);
    assert_eq!(remembered.extra.as_slice(), &[COMMITTED_CHANGED]);
    call(6, [&[]; 8]);
}

#[test]
fn commit_publish_failure_after_durable_document_returns_result_byte() {
    use std::time::Duration;
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let staged = call(
        12,
        [
            &root,
            &added.doc,
            &added.counter,
            &[],
            b"Publish fence",
            &clock(),
            &call(15, [&[]; 8]).extra,
            &[2],
        ],
    );
    assert_eq!(staged.code, PENDING);
    // The document write completes after this short deadline; publish then
    // fails and must still return one explicit settlement byte.
    gate().unwrap().entry_deadline = Some(Instant::now() + Duration::from_millis(250));
    use crate::storage::files::{FaultStage, arm_fault_after};
    arm_fault_after(FaultStage::AfterRename, 1, || {
        std::thread::sleep(Duration::from_millis(500));
        Ok(())
    });
    let committed = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(committed.code, STORAGE);
    assert_eq!(committed.extra.as_slice(), &[COMMITTED_CHANGED]);
    assert_eq!(
        crate::storage::with_wallet(|files| files.document())
            .unwrap()
            .map(|value| value.to_vec()),
        Some(staged.doc)
    );
    let remembered = call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(remembered.code, OK);
    assert_eq!(remembered.extra.as_slice(), &[COMMITTED_CHANGED]);
    call(6, [&[]; 8]);
}

#[test]
fn staged_uncommitted_add_and_delete_remain_unchanged_across_lock_and_expiry() {
    use std::time::Duration;
    let _serial = crate::global_c_abi_test_guard();
    for expire in [false, true] {
        // Staged add (Publication::Open) not yet committed.
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let prepared = staged_action(&root, &empty, &[], b"012345", 6, &[]);
        let authorized = call(
            4,
            [
                &[],
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &[],
                &prepared.token,
                &[],
            ],
        );
        assert_eq!(authorized.code, OK);
        let staged = call(
            9,
            [
                &root,
                &prepared.doc,
                &prepared.counter,
                &[],
                material().as_slice(),
                &[],
                &authorized.token,
                &[],
            ],
        );
        assert_eq!(staged.code, PENDING);
        if expire {
            gate().unwrap().entry_deadline = Some(Instant::now() - Duration::from_secs(1));
            let _ = call(15, [&[]; 8]);
        } else {
            assert_eq!(call(6, [&[]; 8]).code, OK);
        }
        let closed = call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
        assert_eq!(closed.code, OK, "add expire={expire}");
        assert_eq!(closed.extra.as_slice(), &[UNCHANGED], "add expire={expire}");
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(empty),
            "add expire={expire}"
        );
        call(6, [&[]; 8]);

        // Staged delete (Publication::Removal) not yet committed.
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[]);
        assert_eq!(staged.code, PENDING);
        if expire {
            gate().unwrap().entry_deadline = Some(Instant::now() - Duration::from_secs(1));
            let _ = call(15, [&[]; 8]);
        } else {
            assert_eq!(call(6, [&[]; 8]).code, OK);
        }
        let closed = call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
        assert_eq!(closed.code, OK, "delete expire={expire}");
        assert_eq!(
            closed.extra.as_slice(),
            &[UNCHANGED],
            "delete expire={expire}"
        );
        assert_eq!(
            crate::storage::with_wallet(|files| files.document())
                .unwrap()
                .map(|value| value.to_vec()),
            Some(added.doc),
            "delete expire={expire}"
        );
        call(6, [&[]; 8]);
    }
}

#[test]
fn user_lock_event_returns_during_commit_then_locks_and_reports_settlement() {
    use crate::storage::files::{FaultStage, arm_fault_after};
    use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
    use crate::viewing_api::lifecycle::{
        LIFECYCLE_DRAIN, LIFECYCLE_EFFECT_COVER, LIFECYCLE_EFFECT_REFRESH_COVER,
        LIFECYCLE_EFFECT_RESUME, LIFECYCLE_EFFECT_RETIRE, LIFECYCLE_FLAG_DRAIN,
        LIFECYCLE_REPLY_LOCKED, LIFECYCLE_USER_LOCK, LIFECYCLE_WAKE,
    };
    use crate::viewing_api::vault_lifecycle_event;
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    };
    use std::time::Duration;
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let prepared = staged_action(&root, &empty, &[], b"012345", 6, &[]);
    let authorized = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    assert_eq!(authorized.code, OK);
    let staged = call(
        9,
        [
            &root,
            &prepared.doc,
            &prepared.counter,
            &[],
            material().as_slice(),
            &[],
            &authorized.token,
            &[],
        ],
    );
    assert_eq!(staged.code, PENDING);
    let expected_document = staged.doc.clone();
    let (entered_tx, entered_rx) = mpsc::channel();
    let release = Arc::new(AtomicBool::new(false));
    let commit_release = Arc::clone(&release);
    let commit_done = Arc::new(AtomicBool::new(false));
    let commit_done_flag = Arc::clone(&commit_done);
    let token = staged.token.clone();
    let commit_thread = std::thread::spawn(move || {
        arm_fault_after(FaultStage::AfterRename, 1, move || {
            let _ = entered_tx.send(());
            while !commit_release.load(Ordering::SeqCst) {
                std::thread::yield_now();
            }
            Ok(())
        });
        let reply = raw_call(33, [&[], &[], &[], &[], &[], &[], &token, &[]]);
        commit_done_flag.store(true, Ordering::SeqCst);
        reply
    });
    entered_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("commit reached the document write under GATE");
    let (event_tx, event_rx) = mpsc::channel();
    let mut event_thread = Some(std::thread::spawn(move || {
        let event = vault_lifecycle_event(
            LIFECYCLE_USER_LOCK,
            0,
            VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND,
            0,
        );
        let _ = event_tx.send(event);
    }));
    let event = match event_rx.recv_timeout(Duration::from_secs(2)) {
        Ok(event) => event,
        Err(_) => {
            release.store(true, Ordering::SeqCst);
            let _ = commit_thread.join();
            if let Some(thread) = event_thread.take() {
                let _ = thread.join();
            }
            panic!("USER_LOCK waited on the commit's GATE");
        }
    };
    assert_eq!(event.status, VaultNativeStatus::Ok);
    assert_eq!(event.reply, 0);
    assert_ne!(event.ticket, 0);
    assert_eq!(
        event.effects,
        LIFECYCLE_EFFECT_COVER | LIFECYCLE_EFFECT_RETIRE
    );
    assert_ne!(event.flags & LIFECYCLE_FLAG_DRAIN, 0);
    assert!(!commit_done.load(Ordering::SeqCst));
    event_thread.take().unwrap().join().unwrap();
    assert!(
        selection::begin_action().is_err(),
        "the published fence must block secret use while commit is still held"
    );
    release.store(true, Ordering::SeqCst);
    let committed = commit_thread.join().unwrap();
    assert_eq!(committed.code, OK);
    assert_eq!(committed.extra.as_slice(), &[COMMITTED_CHANGED]);
    assert_eq!(
        crate::storage::with_wallet(|files| files.document())
            .unwrap()
            .map(|value| value.to_vec()),
        Some(expected_document)
    );
    assert!(
        selection::begin_action().is_err(),
        "a commit finishing behind the fence must not reopen the wallet"
    );
    let mut settled = None;
    for now in 1..64 {
        vault_lifecycle_event(LIFECYCLE_DRAIN, now, 0, 0);
        let wake = vault_lifecycle_event(
            LIFECYCLE_WAKE,
            now,
            VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND,
            event.ticket,
        );
        if wake.reply != 0 {
            settled = Some(wake);
            break;
        }
    }
    let settled = settled.expect("USER_LOCK did not settle");
    assert_eq!(settled.reply, LIFECYCLE_REPLY_LOCKED);
    assert_eq!(
        settled.effects,
        LIFECYCLE_EFFECT_RESUME | LIFECYCLE_EFFECT_REFRESH_COVER
    );
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(selection::begin_action().is_err());
    call(6, [&[]; 8]);
}

#[test]
fn user_lock_during_counter_write_with_waiting_drain_locks_without_writing_document() {
    use crate::storage::files::{FaultStage, arm_fault_after};
    use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
    use crate::viewing_api::lifecycle::{
        LIFECYCLE_DRAIN, LIFECYCLE_FLAG_DRAIN, LIFECYCLE_REPLY_LOCKED, LIFECYCLE_USER_LOCK,
        LIFECYCLE_WAKE,
    };
    use crate::viewing_api::vault_lifecycle_event;
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    };
    use std::time::Duration;
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let prepared = staged_action(&root, &empty, &[], b"012345", 6, &[]);
    let authorized = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    assert_eq!(authorized.code, OK);
    let staged = call(
        9,
        [
            &root,
            &prepared.doc,
            &prepared.counter,
            &[],
            material().as_slice(),
            &[],
            &authorized.token,
            &[],
        ],
    );
    assert_eq!(staged.code, PENDING);
    let (entered_tx, entered_rx) = mpsc::channel();
    let release = Arc::new(AtomicBool::new(false));
    let commit_release = Arc::clone(&release);
    let commit_done = Arc::new(AtomicBool::new(false));
    let commit_done_flag = Arc::clone(&commit_done);
    let token = staged.token.clone();
    let commit_thread = std::thread::spawn(move || {
        arm_fault_after(FaultStage::AfterRename, 0, move || {
            let _ = entered_tx.send(());
            while !commit_release.load(Ordering::SeqCst) {
                std::thread::yield_now();
            }
            Ok(())
        });
        let reply = raw_call(33, [&[], &[], &[], &[], &[], &[], &token, &[]]);
        commit_done_flag.store(true, Ordering::SeqCst);
        reply
    });
    entered_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("commit reached the counter write under GATE");
    let (event_tx, event_rx) = mpsc::channel();
    let event_thread = std::thread::spawn(move || {
        let event = vault_lifecycle_event(
            LIFECYCLE_USER_LOCK,
            0,
            VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND,
            0,
        );
        let _ = event_tx.send(event);
    });
    let event = match event_rx.recv_timeout(Duration::from_secs(2)) {
        Ok(event) => event,
        Err(_) => {
            release.store(true, Ordering::SeqCst);
            let _ = commit_thread.join();
            let _ = event_thread.join();
            panic!("USER_LOCK waited on the commit's counter GATE");
        }
    };
    assert_eq!(event.reply, 0);
    assert_ne!(event.ticket, 0);
    assert_ne!(event.flags & LIFECYCLE_FLAG_DRAIN, 0);
    assert!(!commit_done.load(Ordering::SeqCst));
    event_thread.join().unwrap();
    assert!(
        selection::begin_action().is_err(),
        "the fence must block new secret use while the counter write is held"
    );
    let (drain_started_tx, drain_started_rx) = mpsc::channel();
    let (drain_done_tx, drain_done_rx) = mpsc::channel();
    let drain_thread = std::thread::spawn(move || {
        let _ = drain_started_tx.send(());
        let ok = vault_lifecycle_event(LIFECYCLE_DRAIN, 1, 0, 0).status == VaultNativeStatus::Ok;
        let _ = drain_done_tx.send(ok);
    });
    drain_started_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("drain worker started");
    assert!(
        drain_done_rx
            .recv_timeout(Duration::from_millis(50))
            .is_err(),
        "drain worker must wait for the commit's GATE"
    );
    release.store(true, Ordering::SeqCst);
    let committed = commit_thread.join().unwrap();
    assert_eq!(committed.extra.as_slice(), &[UNCHANGED]);
    assert_eq!(
        crate::storage::with_wallet(|files| files.document())
            .unwrap()
            .map(|value| value.to_vec()),
        Some(empty.clone()),
        "a fence during the counter write must stop before the document write"
    );
    let drain_ok = drain_done_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("drain worker returned after commit released GATE");
    assert!(drain_ok);
    drain_thread.join().unwrap();
    let front = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
    let mut settled = None;
    for now in 2..64 {
        vault_lifecycle_event(LIFECYCLE_DRAIN, now, 0, 0);
        let wake = vault_lifecycle_event(LIFECYCLE_WAKE, now, front, event.ticket);
        if wake.reply != 0 {
            settled = Some(wake);
            break;
        }
    }
    let settled = settled.expect("user lock did not settle");
    assert_eq!(settled.reply, LIFECYCLE_REPLY_LOCKED);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(selection::begin_action().is_err());
    call(6, [&[]; 8]);
}

#[test]
fn ack_behind_user_lock_fence_cannot_reopen_renamed_wallet() {
    use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
    use crate::viewing_api::lifecycle::{
        LIFECYCLE_DRAIN, LIFECYCLE_REPLY_LOCKED, LIFECYCLE_USER_LOCK, LIFECYCLE_WAKE,
    };
    use crate::viewing_api::vault_lifecycle_event;
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let staged = call(
        12,
        [
            &root,
            &added.doc,
            &added.counter,
            &[],
            b"Renamed fixture",
            &clock(),
            &call(15, [&[]; 8]).extra,
            &[2],
        ],
    );
    assert_eq!(staged.code, PENDING);
    let committed = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(committed.code, OK);
    assert_eq!(committed.extra.as_slice(), &[COMMITTED_CHANGED]);
    let front = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
    let lock = vault_lifecycle_event(LIFECYCLE_USER_LOCK, 1, front, 0);
    assert_ne!(lock.ticket, 0);
    assert_eq!(lock.reply, 0);
    let ack = raw_call(4, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(ack.code, STALE);
    assert!(
        selection::begin_action().is_err(),
        "ACK behind the fence must not install the renamed selection"
    );
    assert_ne!(
        raw_call(11, [&[], &[], &[], &[], &[], &[], &[], &[]]).code,
        OK,
        "presentation must stay unavailable after the fence"
    );
    let mut settled = None;
    for now in 2..64 {
        vault_lifecycle_event(LIFECYCLE_DRAIN, now, 0, 0);
        let wake = vault_lifecycle_event(LIFECYCLE_WAKE, now, front, lock.ticket);
        if wake.reply != 0 {
            settled = Some(wake);
            break;
        }
    }
    let settled = settled.expect("user lock did not settle");
    assert_eq!(settled.reply, LIFECYCLE_REPLY_LOCKED);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(selection::begin_action().is_err());
    call(6, [&[]; 8]);
}

#[test]
fn background_during_held_commit_returns_without_waiting_for_gate() {
    use crate::storage::files::{FaultStage, arm_fault_after};
    use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
    use crate::viewing_api::lifecycle::{
        LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_DRAIN, LIFECYCLE_EFFECT_STOP,
        LIFECYCLE_REPLY_LOCKED, LIFECYCLE_USER_LOCK, LIFECYCLE_WAKE,
    };
    use crate::viewing_api::vault_lifecycle_event;
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    };
    use std::time::Duration;
    let _serial = crate::global_c_abi_test_guard();
    crate::viewing_api::set_auto_lock_delay_seconds(0);
    let front = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
    vault_lifecycle_event(LIFECYCLE_ACTIVE, 0, front, 0);
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let prepared = staged_action(&root, &empty, &[], b"012345", 6, &[]);
    let authorized = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    assert_eq!(authorized.code, OK);
    let staged = call(
        9,
        [
            &root,
            &prepared.doc,
            &prepared.counter,
            &[],
            material().as_slice(),
            &[],
            &authorized.token,
            &[],
        ],
    );
    assert_eq!(staged.code, PENDING);
    let (entered_tx, entered_rx) = mpsc::channel();
    let release = Arc::new(AtomicBool::new(false));
    let commit_release = Arc::clone(&release);
    let commit_done = Arc::new(AtomicBool::new(false));
    let commit_done_flag = Arc::clone(&commit_done);
    let token = staged.token.clone();
    let commit_thread = std::thread::spawn(move || {
        arm_fault_after(FaultStage::AfterRename, 1, move || {
            let _ = entered_tx.send(());
            while !commit_release.load(Ordering::SeqCst) {
                std::thread::yield_now();
            }
            Ok(())
        });
        let reply = raw_call(33, [&[], &[], &[], &[], &[], &[], &token, &[]]);
        commit_done_flag.store(true, Ordering::SeqCst);
        reply
    });
    entered_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("commit reached the document write under GATE");
    let lock = vault_lifecycle_event(LIFECYCLE_USER_LOCK, 1, front, 0);
    assert_ne!(lock.ticket, 0);
    let (event_tx, event_rx) = mpsc::channel();
    let event_thread = std::thread::spawn(move || {
        let event = vault_lifecycle_event(LIFECYCLE_BACKGROUND, 2, front, 0);
        let _ = event_tx.send(event);
    });
    let background = match event_rx.recv_timeout(Duration::from_secs(2)) {
        Ok(event) => event,
        Err(_) => {
            release.store(true, Ordering::SeqCst);
            let _ = commit_thread.join();
            let _ = event_thread.join();
            panic!("BACKGROUND waited on the commit's GATE");
        }
    };
    assert_eq!(background.status, VaultNativeStatus::Ok);
    assert_ne!(background.effects & LIFECYCLE_EFFECT_STOP, 0);
    assert!(!commit_done.load(Ordering::SeqCst));
    event_thread.join().unwrap();
    release.store(true, Ordering::SeqCst);
    let committed = commit_thread.join().unwrap();
    assert_eq!(committed.code, OK);
    assert_eq!(committed.extra.as_slice(), &[COMMITTED_CHANGED]);
    let mut settled = None;
    for now in 3..64 {
        vault_lifecycle_event(LIFECYCLE_DRAIN, now, 0, 0);
        let wake = vault_lifecycle_event(LIFECYCLE_WAKE, now, front, lock.ticket);
        if wake.reply != 0 {
            settled = Some(wake);
            break;
        }
    }
    let settled = settled.expect("user lock did not settle");
    assert_eq!(settled.reply, LIFECYCLE_REPLY_LOCKED);
    assert!(selection::begin_action().is_err());
    call(6, [&[]; 8]);
}

#[test]
fn wake_at_deadline_during_held_commit_returns_and_worker_retires_failed_lock() {
    use crate::storage::files::{FaultStage, arm_fault_after};
    use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
    use crate::viewing_api::lifecycle::{
        LIFECYCLE_DRAIN, LIFECYCLE_EFFECT_LOCK_FAILED, LIFECYCLE_REPLY_BUSY,
        LIFECYCLE_REPLY_LOCKED, LIFECYCLE_USER_LOCK, LIFECYCLE_WAKE,
    };
    use crate::viewing_api::vault_lifecycle_event;
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    };
    use std::time::Duration;
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let prepared = staged_action(&root, &empty, &[], b"012345", 6, &[]);
    let authorized = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    assert_eq!(authorized.code, OK);
    let staged = call(
        9,
        [
            &root,
            &prepared.doc,
            &prepared.counter,
            &[],
            material().as_slice(),
            &[],
            &authorized.token,
            &[],
        ],
    );
    assert_eq!(staged.code, PENDING);
    let (entered_tx, entered_rx) = mpsc::channel();
    let release = Arc::new(AtomicBool::new(false));
    let commit_release = Arc::clone(&release);
    let commit_done = Arc::new(AtomicBool::new(false));
    let commit_done_flag = Arc::clone(&commit_done);
    let token = staged.token.clone();
    let commit_thread = std::thread::spawn(move || {
        arm_fault_after(FaultStage::AfterRename, 1, move || {
            let _ = entered_tx.send(());
            while !commit_release.load(Ordering::SeqCst) {
                std::thread::yield_now();
            }
            Ok(())
        });
        let reply = raw_call(33, [&[], &[], &[], &[], &[], &[], &token, &[]]);
        commit_done_flag.store(true, Ordering::SeqCst);
        reply
    });
    entered_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("commit reached the document write under GATE");
    let front = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
    let lock = vault_lifecycle_event(LIFECYCLE_USER_LOCK, 0, front, 0);
    assert_ne!(lock.ticket, 0);
    let (event_tx, event_rx) = mpsc::channel();
    let event_thread = std::thread::spawn(move || {
        let event = vault_lifecycle_event(LIFECYCLE_WAKE, 120_000, front, lock.ticket);
        let _ = event_tx.send(event);
    });
    let expired = match event_rx.recv_timeout(Duration::from_secs(2)) {
        Ok(event) => event,
        Err(_) => {
            release.store(true, Ordering::SeqCst);
            let _ = commit_thread.join();
            let _ = event_thread.join();
            panic!("WAKE at the deadline waited on the commit's GATE");
        }
    };
    assert_eq!(expired.reply, LIFECYCLE_REPLY_BUSY);
    assert_eq!(expired.effects, LIFECYCLE_EFFECT_LOCK_FAILED);
    assert!(!commit_done.load(Ordering::SeqCst));
    event_thread.join().unwrap();
    release.store(true, Ordering::SeqCst);
    let committed = commit_thread.join().unwrap();
    assert_eq!(committed.code, OK);
    assert_eq!(committed.extra.as_slice(), &[COMMITTED_CHANGED]);
    // The worker retires the expired executor under GATE; a fresh user Lock settles.
    vault_lifecycle_event(LIFECYCLE_DRAIN, 120_001, 0, 0);
    let retry = vault_lifecycle_event(LIFECYCLE_USER_LOCK, 120_002, front, 0);
    assert_ne!(retry.ticket, 0);
    let mut settled = None;
    for now in 120_003..120_064 {
        vault_lifecycle_event(LIFECYCLE_DRAIN, now, 0, 0);
        let wake = vault_lifecycle_event(LIFECYCLE_WAKE, now, front, retry.ticket);
        if wake.reply != 0 {
            settled = Some(wake);
            break;
        }
    }
    let settled = settled.expect("retry did not settle");
    assert_eq!(settled.reply, LIFECYCLE_REPLY_LOCKED);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(selection::begin_action().is_err());
    call(6, [&[]; 8]);
}

#[test]
fn lock_overlaps_a_commit_and_settles_without_losing_the_durable_result() {
    use crate::storage::files::{FaultStage, arm_fault_after};
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    };
    use std::time::Duration;
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let prepared = staged_action(&root, &empty, &[], b"012345", 6, &[]);
    let authorized = call(
        4,
        [
            &[],
            &prepared.doc,
            &prepared.counter,
            &[],
            &[],
            &[],
            &prepared.token,
            &[],
        ],
    );
    assert_eq!(authorized.code, OK);
    let staged = call(
        9,
        [
            &root,
            &prepared.doc,
            &prepared.counter,
            &[],
            material().as_slice(),
            &[],
            &authorized.token,
            &[],
        ],
    );
    assert_eq!(staged.code, PENDING);
    let expected_document = staged.doc.clone();
    let (entered_tx, entered_rx) = mpsc::channel();
    let release = Arc::new(AtomicBool::new(false));
    let worker_release = Arc::clone(&release);
    let token = staged.token.clone();
    let commit_thread = std::thread::spawn(move || {
        arm_fault_after(FaultStage::AfterRename, 1, move || {
            let _ = entered_tx.send(());
            while !worker_release.load(Ordering::SeqCst) {
                std::thread::yield_now();
            }
            Ok(())
        });
        raw_call(33, [&[], &[], &[], &[], &[], &[], &token, &[]])
    });
    entered_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("commit reached the document write under GATE");
    let (lock_started_tx, lock_started_rx) = mpsc::channel();
    let (lock_tx, lock_rx) = mpsc::channel();
    let lock_thread = std::thread::spawn(move || {
        let _ = lock_started_tx.send(());
        let code = raw_call(6, [&[]; 8]).code;
        let _ = lock_tx.send(code);
    });
    lock_started_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("Lock requester started");
    assert!(
        lock_rx.recv_timeout(Duration::from_millis(50)).is_err(),
        "Lock execution must wait while commit holds GATE"
    );
    release.store(true, Ordering::SeqCst);
    let committed = commit_thread.join().unwrap();
    assert!(matches!(committed.code, OK | STALE), "{}", committed.code);
    assert_eq!(committed.extra.as_slice(), &[COMMITTED_CHANGED]);
    assert_eq!(
        crate::storage::with_wallet(|files| files.document())
            .unwrap()
            .map(|value| value.to_vec()),
        Some(expected_document)
    );
    let first_lock = lock_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("Lock returned after commit released GATE");
    assert!(matches!(first_lock, OK | PENDING), "{first_lock}");
    lock_thread.join().unwrap();
    for _ in 0..64 {
        let settled = raw_call(6, [&[]; 8]);
        if settled.code == OK {
            break;
        }
        assert_eq!(settled.code, PENDING);
    }
    assert_eq!(raw_call(6, [&[]; 8]).code, OK);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(selection::begin_action().is_err());
    call(6, [&[]; 8]);
}
