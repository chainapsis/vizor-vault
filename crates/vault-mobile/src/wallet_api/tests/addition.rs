use super::*;

#[test]
fn draft_addition_keeps_original_until_exact_durable_ack() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    crate::vault_api::reset_draft();
    let root = call(0, [&[]; 8]).extra;
    let doc = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let mut indices = [0; 48];
    indices[47] = 102;
    // SAFETY: This immutable public-fixture word packet has exactly 24 u16 indices.
    let draft = unsafe { crate::vault_custody_restore(indices.as_ptr(), indices.len()) };
    assert_eq!(draft.status, VaultNativeStatus::Ok);
    let now = clock();
    let mut counter = Vec::new();
    for disposition in ["cancel", "invalid-readback", "commit"] {
        let reserved = call(2, [&root, &doc, &counter, &[], &[], &now, &[], &[6]]);
        assert_eq!(reserved.code, OK);
        counter = reserved.counter;
        let checked = call(
            3,
            [
                &root,
                &doc,
                &counter,
                b"012345",
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(checked.code, PENDING);
        counter = checked.counter;
        let authorized = call(
            4,
            [
                &[],
                &checked.doc,
                &counter,
                &[],
                &[],
                &[],
                &checked.token,
                &[],
            ],
        );
        assert_eq!(authorized.code, OK);
        let staged = call(
            14,
            [
                &root,
                &doc,
                &counter,
                &[],
                &draft.lease.bytes,
                &[],
                &authorized.token,
                b"\x022026-11",
            ],
        );
        assert_eq!(staged.code, PENDING);
        let words = crate::vault_custody_words(draft.lease.clone());
        assert_eq!(
            words.status,
            VaultNativeStatus::Ok,
            "staging is not consumption"
        );
        // SAFETY: Free the exact allocation returned by the native words primitive once.
        unsafe { crate::vault_mobile_free(words.response) };
        if disposition == "cancel" {
            assert_eq!(
                call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]).code,
                OK
            );
        } else if disposition == "invalid-readback" {
            // ACK carries no readback bytes; an uncommitted receipt is refused.
            let refused = raw_call(4, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
            assert_ne!(refused.code, OK);
            let words = crate::vault_custody_words(draft.lease.clone());
            assert_eq!(
                words.status,
                VaultNativeStatus::Ok,
                "invalid readback cannot consume draft"
            );
            // SAFETY: Free this exact successful native words result once.
            unsafe { crate::vault_mobile_free(words.response) };
        } else {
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
            let presentation = call(11, [&[]; 8]);
            assert_eq!(presentation.code, OK);
            assert_eq!(presentation.extra.len(), 149);
            assert_eq!(&presentation.extra[132..141], b"\x02\x012026-11");
            assert_eq!(
                &presentation.extra[141..],
                call(15, [&[]; 8]).extra.as_slice()
            );
            let words = crate::vault_custody_words(draft.lease.clone());
            assert_ne!(
                words.status,
                VaultNativeStatus::Ok,
                "exact ACK consumes the original draft"
            );
            // SAFETY: Native failure buffers are also owned by this one result.
            unsafe { crate::vault_mobile_free(words.response) };
        }
    }
    call(6, [&[]; 8]);
}

#[test]
fn addition_entry_occupied_store_cannot_reserve_without_a_claimed_permission() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    call(6, [&[]; 8]);
    let now = clock();
    let refused = call(
        2,
        [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[6]],
    );
    assert_eq!(refused.code, STALE);
    assert!(refused.counter.is_empty());
    assert!(refused.extra.is_empty());
    assert_eq!(call(18, [&[]; 8]).code, STALE);
    call(6, [&[]; 8]);
}

#[test]
fn addition_entry_pending_permission_requires_claim_before_reservation() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    assert_eq!(call(17, [&[]; 8]).code, OK);
    let now = clock();
    let unclaimed = call(
        2,
        [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[6]],
    );
    assert_eq!(unclaimed.code, STALE);
    assert!(unclaimed.counter.is_empty());
    assert!(unclaimed.token.iter().all(|byte| *byte == 0));
    assert_eq!(call(18, [&[]; 8]).code, OK);
    let claimed = call(
        2,
        [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[6]],
    );
    assert_eq!(claimed.code, OK);
    assert_eq!(call(18, [&[]; 8]).code, STALE);
    call(6, [&[]; 8]);
    assert_eq!(call(18, [&[]; 8]).code, STALE);
}

#[test]
fn addition_entry_transfers_once_and_preserves_the_admitted_duplicate_retry() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    assert_eq!(call(17, [&[]; 8]).code, OK);
    assert_eq!(call(13, [&[]; 8]).code, STALE);
    assert_eq!(call(17, [&[]; 8]).code, STALE);
    assert_eq!(call(18, [&[]; 8]).code, OK);
    assert_eq!(call(18, [&[]; 8]).code, STALE);
    let (charged, duplicate) = round(&root, &added.doc, &added.counter, b"012345", &[], 6, &[]);
    assert_eq!(duplicate.code, DUPLICATE);
    assert_eq!(charged.doc, added.doc);
    assert_ne!(charged.counter, added.counter);
    let (_, done) = round(
        &root,
        &charged.doc,
        &charged.counter,
        b"123456",
        material().as_slice(),
        6,
        &[],
    );
    assert_eq!(done.code, OK);
    assert_eq!(call(18, [&[]; 8]).code, STALE);
    assert_eq!(call(13, [&[]; 8]).code, OK);
    call(6, [&[]; 8]);
}

#[test]
fn recovery_pin_check_charges_once_without_a_draft_and_retires_with_its_owner() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    admit_next_addition();
    let now = clock();
    let check = |counter: &[u8], pin: &[u8]| {
        let reserved = call(
            2,
            [&root, &added.doc, counter, &[], &[], &now, &[], &[6, 1]],
        );
        assert_eq!(reserved.code, OK);
        let settled = call(
            3,
            [
                &root,
                &added.doc,
                &reserved.counter,
                pin,
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(settled.code, PENDING);
        assert_eq!(settled.doc, added.doc);
        assert_ne!(settled.counter, counter);
        let grant = call(
            4,
            [
                &[],
                &settled.doc,
                &settled.counter,
                &[],
                &[],
                &[],
                &settled.token,
                &[],
            ],
        );
        (settled, grant)
    };
    let (charged, duplicate) = check(&added.counter, b"012345");
    assert_eq!(duplicate.code, DUPLICATE);
    assert_eq!(duplicate.token, EMPTY_TOKEN);
    let (_, grant) = check(&charged.counter, b"123456");
    assert_eq!(grant.code, OK);
    assert_ne!(grant.token, EMPTY_TOKEN);
    expire_pending(Instant::now() + Duration::from_secs(10_000)).unwrap();
    {
        let gate = gate().unwrap();
        assert_eq!(
            &gate.addition.as_ref().unwrap().0.bytes[..],
            grant.token.as_slice()
        );
        assert!(gate.entry.is_none());
    }
    assert_eq!(call(6, [&[]; 8]).code, OK);
    assert!(gate().unwrap().addition.is_none());
    assert_eq!(call(18, [&[]; 8]).code, STALE);
}

#[test]
fn cancelled_addition_yields_only_one_fresh_keyless_attempt() {
    let _serial = crate::global_c_abi_test_guard();
    for taken in [false, true] {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        assert_eq!(call(17, [&[]; 8]).code, OK);
        let attempt = call(18, [&[]; 8]);
        assert_eq!(attempt.code, OK);
        assert_eq!(attempt.extra.len(), 8);
        if taken {
            let now = clock();
            let reserved = call(
                2,
                [
                    &root,
                    &added.doc,
                    &added.counter,
                    &[],
                    &[],
                    &now,
                    &[],
                    &[6, 1],
                ],
            );
            assert_eq!(reserved.code, OK);
            assert_eq!(
                call(
                    26,
                    [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]]
                )
                .code,
                PENDING
            );
            assert_eq!(
                call(10, [&[], &[], &[], &[], &[], &[], &reserved.token, &[]]).code,
                OK
            );
        }
        assert_eq!(
            call(
                26,
                [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]]
            )
            .code,
            OK
        );
        assert_eq!(
            call(
                26,
                [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]]
            )
            .code,
            STALE
        );
        assert_eq!(call(13, [&[]; 8]).code, STALE);
        assert_eq!(call(15, [&[]; 8]).code, STALE);
        let successor = call(18, [&[]; 8]);
        assert_eq!(successor.code, OK);
        assert_ne!(successor.extra, attempt.extra);
        assert_eq!(
            call(
                26,
                [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]]
            )
            .code,
            STALE
        );
        assert_eq!(call(18, [&[]; 8]).code, STALE);
        assert_eq!(
            call(
                26,
                [&[], &added.doc, &[], &[], &[], &[], &successor.extra, &[]]
            )
            .code,
            OK
        );
    }
    call(6, [&[]; 8]);
}

#[test]
fn addition_renewal_waits_for_draft_and_workers_and_cannot_survive_lock() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    assert_eq!(call(17, [&[]; 8]).code, OK);
    let attempt = call(18, [&[]; 8]);
    let renew = || {
        call(
            26,
            [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]],
        )
        .code
    };
    let draft = crate::vault_api::vault_custody_create();
    assert_eq!(draft.status, VaultNativeStatus::Ok);
    assert_eq!(renew(), PENDING);
    assert_eq!(
        crate::vault_api::vault_custody_abort(draft.lease),
        VaultNativeStatus::Ok
    );
    let worker = Worker::begin();
    assert_eq!(renew(), PENDING);
    drop(worker);
    assert_eq!(call(6, [&[]; 8]).code, OK);
    assert_eq!(renew(), STALE);
    assert_eq!(call(18, [&[]; 8]).code, STALE);
}

#[test]
fn invalid_document_revokes_only_its_exact_addition_retry() {
    let _serial = crate::global_c_abi_test_guard();
    for malformed in [false, true] {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (_, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        assert_eq!(call(17, [&[]; 8]).code, OK);
        let attempt = call(18, [&[]; 8]);
        assert_eq!(attempt.code, OK);
        let bad = if malformed {
            vec![0u8; vault_store::multi_wallet::DOCUMENT_BYTES]
        } else {
            Vec::new()
        };
        crate::storage::with_wallet(|files| files.set_test_file("wallets.bin", &bad)).unwrap();
        assert_eq!(
            call(26, [&[], &[], &[], &[], &[], &[], &attempt.extra, &[]]).code,
            STORAGE,
            "malformed={malformed}"
        );
        assert_eq!(call(18, [&[]; 8]).code, STALE, "malformed={malformed}");
        call(6, [&[]; 8]);
    }
}

#[test]
fn addition_entry_is_untimed_but_lock_revokes_pending_and_claimed_permission() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let mut counter = added.counter;
    for claim in [false, true] {
        assert_eq!(call(17, [&[]; 8]).code, OK);
        expire_pending(Instant::now() + Duration::from_secs(10_000)).unwrap();
        if claim {
            assert_eq!(call(18, [&[]; 8]).code, OK);
        }
        assert_eq!(call(6, [&[]; 8]).code, OK);
        assert_eq!(call(18, [&[]; 8]).code, STALE);
        let (opened, reopened) = round(&root, &added.doc, &counter, b"012345", &[], 1, &[]);
        assert_eq!(reopened.code, OK);
        counter = opened.counter;
    }
    call(6, [&[]; 8]);
}

#[test]
fn addition_entry_waits_for_the_exact_old_read_and_lock_revokes_its_drain() {
    let _serial = crate::global_c_abi_test_guard();
    for cancel in [false, true] {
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
        assert_eq!(call(17, [&[]; 8]).code, PENDING);
        assert_eq!(call(18, [&[]; 8]).code, STALE);
        assert_eq!(call(13, [&[]; 8]).code, STALE);
        if cancel {
            assert_eq!(call(6, [&[]; 8]).code, PENDING);
        }
        drop(read);
        if cancel {
            assert_eq!(call(6, [&[]; 8]).code, OK);
            assert_eq!(call(17, [&[]; 8]).code, STALE);
            assert_eq!(call(18, [&[]; 8]).code, STALE);
        } else {
            assert_eq!(call(17, [&[]; 8]).code, OK);
            assert_eq!(call(18, [&[]; 8]).code, OK);
        }
        call(6, [&[]; 8]);
    }
}

#[test]
fn addition_entry_refuses_nonempty_fields_and_new_selection_revokes_permission() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    for command in [17, 18] {
        for index in 0..8 {
            let mut fields: [&[u8]; 8] = [&[]; 8];
            fields[index] = &[1];
            assert_eq!(call(command, fields).code, INVALID);
            assert_eq!(call(13, [&[]; 8]).code, OK);
        }
    }
    assert_eq!(call(17, [&[]; 8]).code, OK);
    let attempt = call(18, [&[]; 8]);
    assert_eq!(attempt.code, OK);
    let (_, reopened) = round(&root, &added.doc, &added.counter, b"012345", &[], 1, &[]);
    assert_eq!(reopened.code, OK);
    assert_eq!(call(18, [&[]; 8]).code, STALE);
    assert_eq!(
        call(
            26,
            [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]]
        )
        .code,
        STALE
    );
    assert_eq!(call(13, [&[]; 8]).code, OK);
    call(6, [&[]; 8]);
}

#[test]
fn addition_entry_preserves_active_hidden_support_but_refuses_pending_hidden() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let begun = crate::vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    // SAFETY: Only these fixed public fixture bytes are supplied for this bounded call.
    assert_eq!(
        unsafe {
            crate::vault_passphrase_context_submit(
                begun.context.clone(),
                b"hidden".as_ptr(),
                6,
                b"hidden".as_ptr(),
                6,
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(call(17, [&[]; 8]).code, STALE);
    let selected = call(
        5,
        [
            &root,
            &added.doc,
            &[],
            &[],
            &[],
            &[],
            &begun.context.bytes,
            &[],
        ],
    );
    assert_eq!(selected.code, OK);
    // SAFETY: The native owned public-fixture packet remains live throughout preparation.
    assert_eq!(
        unsafe {
            crate::vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                selected.extra.as_ptr(),
                selected.extra.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    drop(selected);
    assert_eq!(
        crate::vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
    admit_next_addition();
    assert_eq!(call(13, [&[]; 8]).code, STALE);
    let (_, done) = round(
        &root,
        &added.doc,
        &added.counter,
        b"123456",
        material().as_slice(),
        6,
        &[],
    );
    assert_eq!(done.code, OK);
    assert_eq!(call(13, [&[]; 8]).code, OK);
    call(6, [&[]; 8]);
}

#[test]
fn full_capacity_is_terminal_for_the_unused_native_draft() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let mut doc = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let mut counter = Vec::new();
    for (index, pin) in [b"012345", b"123456", b"234567", b"345678", b"456789"]
        .into_iter()
        .enumerate()
    {
        if index != 0 {
            admit_next_addition();
        }
        let (added, done) = round(&root, &doc, &counter, pin, material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        doc = added.doc;
        counter = added.counter;
    }
    assert_eq!(call(17, [&[]; 8]).code, OK);
    let attempt = call(18, [&[]; 8]);
    assert_eq!(attempt.code, OK);
    assert_eq!(
        call(26, [&[], &doc, &[], &[], &[], &[], &attempt.extra, &[]]).code,
        FULL
    );
    assert_eq!(call(18, [&[]; 8]).code, STALE);
    let (opened, done) = round(&root, &doc, &counter, b"456789", &[], 1, &[]);
    assert_eq!(done.code, OK);
    counter = opened.counter;
    admit_next_addition();
    let mut words = [0; 48];
    words[47] = 102;
    // SAFETY: Public BIP39 fixture indices, exactly 48 immutable bytes.
    let draft = unsafe { crate::vault_custody_restore(words.as_ptr(), words.len()) };
    assert_eq!(draft.status, VaultNativeStatus::Ok);
    assert!(crate::vault_api::has_draft(Instant::now()));
    let (_, full) = round(&root, &doc, &counter, b"567890", &[], 6, &[]);
    assert_eq!(full.code, FULL);
    assert!(
        !crate::vault_api::has_draft(Instant::now()),
        "full capacity must discard only the unused setup draft"
    );
    call(6, [&[]; 8]);
}

#[test]
fn duplicate_check_preserves_the_real_native_restore_draft() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    admit_next_addition();
    let mut words = [0u8; 48];
    words[47] = 102;
    let draft = unsafe { crate::vault_api::vault_custody_restore(words.as_ptr(), words.len()) };
    assert_eq!(draft.status, VaultNativeStatus::Ok);
    assert!(crate::vault_api::has_draft(Instant::now()));
    let (refused, duplicate) = round(&root, &added.doc, &added.counter, b"012345", &[], 6, &[]);
    assert_eq!(duplicate.code, DUPLICATE);
    assert!(crate::vault_api::has_draft(Instant::now()));
    let clock = clock();
    let reserve = call(
        2,
        [
            &root,
            &refused.doc,
            &refused.counter,
            &[],
            &[],
            &clock,
            &call(15, [&[]; 8]).extra,
            &[6],
        ],
    );
    let prepared = call(
        3,
        [
            &root,
            &refused.doc,
            &reserve.counter,
            b"123456",
            &[],
            &clock,
            &reserve.token,
            &[],
        ],
    );
    let checked = call(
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
    assert_eq!(checked.code, OK);
    assert!(crate::vault_api::has_draft(Instant::now()));
    let completed = crate::vault_api::vault_custody_complete_restore(draft.lease);
    assert_eq!(completed.status, VaultNativeStatus::Ok);
    let material = completed.response;
    // No secret buffer or error Debug is printed by this assertion.
    let bytes = unsafe { std::slice::from_raw_parts(material.data, material.len) };
    let staged = call(
        9,
        [
            &root,
            &prepared.doc,
            &prepared.counter,
            &[],
            bytes,
            &[],
            &checked.token,
            b"\x022026-11",
        ],
    );
    unsafe {
        vault_mobile_free(material);
    }
    assert_eq!(staged.code, PENDING);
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
    assert_eq!(shown.code, OK);
    assert_eq!(&shown.extra[132..141], b"\x02\x012026-11");
    assert!(!crate::vault_api::has_draft(Instant::now()));
    call(6, [&[]; 8]);
}

#[test]
fn addition_continuation_recovers_only_an_absent_auxiliary_checkpoint() {
    let _serial = crate::global_c_abi_test_guard();
    for absent in [true, false] {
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
        let other = [9; 128];
        let supplied: &[u8] = if absent { &[] } else { &other };
        let staged = call(
            9,
            [
                &root,
                &prepared.doc,
                supplied,
                &[],
                material().as_slice(),
                &[],
                &authorized.token,
                &[],
            ],
        );
        if absent {
            assert_eq!(staged.code, PENDING);
            assert_eq!(staged.counter, prepared.counter);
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
            assert_eq!(call(11, [&[]; 8]).code, OK);
        } else {
            assert_eq!(staged.code, STALE);
        }
    }
    call(6, [&[]; 8]);
}

#[test]
fn addition_continuation_and_commit_refuse_a_lost_counter_with_one_rule() {
    let _serial = crate::global_c_abi_test_guard();
    // Command 9 refuses before publishing when the on-disk counter is lost.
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
    crate::storage::with_wallet(|files| files.set_test_file("attempts.bin", &[])).unwrap();
    let lost = call(
        9,
        [
            &root,
            &prepared.doc,
            &[],
            &[],
            material().as_slice(),
            &[],
            &authorized.token,
            &[],
        ],
    );
    assert_eq!(lost.code, STALE);
    assert_eq!(
        crate::storage::with_wallet(|files| files.counter())
            .unwrap()
            .map(|value| value.to_vec()),
        None
    );
    // Commit also refuses the same lost counter and leaves the document alone.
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
    crate::storage::with_wallet(|files| files.set_test_file("attempts.bin", &[])).unwrap();
    let refused = raw_call(33, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(refused.code, STALE);
    assert_eq!(refused.extra.as_slice(), &[UNCERTAIN]);
    assert_eq!(
        crate::storage::with_wallet(|files| files.counter())
            .unwrap()
            .map(|value| value.to_vec()),
        None
    );
    assert_eq!(
        crate::storage::with_wallet(|files| files.document())
            .unwrap()
            .map(|value| value.to_vec()),
        Some(empty)
    );
    call(6, [&[]; 8]);
}
