use super::*;

#[test]
fn ordinary_selected_payload_requires_fresh_passcode_authorization() {
    let _serial = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let unsigned = call(5, [&root, &added.doc, &[], &[], &[], &[], &[], &[]]);
    assert_eq!(
        unsigned.code, STALE,
        "selected secret material must not be returned without fresh passcode approval"
    );
    assert!(unsigned.extra.is_empty());
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn account_reveal_verifies_both_methods_without_a_read_grant_and_is_one_use() {
    let _serial = crate::global_c_abi_test_guard();
    for pin in [b"012345".as_slice(), b"ExactCase1!".as_slice()] {
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], pin, material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let intent = [0x61; 32];
        // SAFETY: The fixed public intent is readable for this call.
        let begun = unsafe { crate::vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let denied = crate::vault_custody_export_finish(begun.lease.clone());
        assert_eq!(denied.status, VaultNativeStatus::InvalidLease);
        assert!(denied.response.data.is_null());
        let prepared = reveal_prepared(&root, &added, pin, &begun.lease.bytes);
        assert!(gate().unwrap().read.is_none());
        let ack = reveal_ack(&prepared);
        assert_eq!(ack.code, OK);
        assert!(ack.token.iter().all(|b| *b == 0));
        assert!(ack.extra.is_empty() && ack.doc.is_empty() && ack.counter.is_empty());
        assert!(gate().unwrap().read.is_none());
        for token in [&prepared.token, &ack.token] {
            let read = call(5, [&root, &added.doc, &[], &[], &[], &[], token, &[]]);
            assert_eq!(read.code, STALE);
            assert!(read.extra.is_empty());
        }
        assert_eq!(reveal_ack(&prepared).code, STALE);
        let finished = crate::vault_custody_export_finish(begun.lease.clone());
        assert_eq!(finished.status, VaultNativeStatus::Ok);
        assert!(!finished.response.data.is_null());
        // SAFETY: Finish transfers its unique native buffer to the caller.
        unsafe { crate::vault_mobile_free(finished.response) };
        assert_eq!(
            crate::vault_custody_export_finish(begun.lease).status,
            VaultNativeStatus::InvalidLease
        );
    }
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn account_reveal_rejects_foreign_receive_cancelled_tampered_and_late_claims() {
    let _serial = crate::global_c_abi_test_guard();
    for failure in 0..7 {
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, _) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        let intent = [0x62; 32];
        let kind = if failure == 0 { 2 } else { 1 };
        // SAFETY: The fixed public intent is readable for this call.
        let begun =
            unsafe { crate::vault_custody_export_begin(kind, intent.as_ptr(), intent.len()) };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        if failure <= 1 {
            let selected = call(15, [&[]; 8]);
            let foreign = [0xFF; 32];
            let lease = if failure == 0 {
                &begun.lease.bytes
            } else {
                &foreign
            };
            let rejected = call(
                2,
                [
                    &root,
                    &added.doc,
                    &added.counter,
                    &[],
                    lease,
                    &clock(),
                    &selected.extra,
                    &[8],
                ],
            );
            assert_ne!(rejected.code, OK);
            if failure == 0 {
                let received = crate::vault_custody_export_finish(begun.lease);
                assert_eq!(received.status, VaultNativeStatus::Ok);
                // SAFETY: Finish transfers this unique buffer to the caller.
                unsafe { crate::vault_mobile_free(received.response) };
            } else {
                assert_eq!(
                    crate::vault_custody_export_cancel(begun.lease),
                    VaultNativeStatus::Ok
                );
            }
            continue;
        }
        let mut prepared = reveal_prepared(&root, &added, b"012345", &begun.lease.bytes);
        match failure {
            2 => assert_eq!(
                crate::vault_custody_export_cancel(begun.lease.clone()),
                VaultNativeStatus::Ok
            ),
            3 => {
                prepared.counter[0] ^= 1;
                // Native readback bytes are no longer ACK fields.
                assert_eq!(
                    raw_call(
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
                        ]
                    )
                    .code,
                    INVALID
                );
                // An uncommitted ACK drops the staged export authorization.
                assert_ne!(
                    raw_call(4, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
                    OK
                );
            }
            4 => gate().unwrap().entry_deadline = Some(Instant::now() - Duration::from_secs(1)),
            5 => {
                assert_eq!(call(6, [&[]; 8]).code, OK);
            }
            6 => {
                assert_eq!(
                    call(10, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
                    OK
                );
            }
            _ => unreachable!(),
        }
        assert_ne!(reveal_ack(&prepared).code, OK);
        assert!(gate().unwrap().read.is_none());
        assert_eq!(
            crate::vault_custody_export_finish(begun.lease.clone()).status,
            VaultNativeStatus::InvalidLease
        );
        let _ = crate::vault_custody_export_cancel(begun.lease);
    }
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn password_method_and_wallet_id_are_provisional_and_selected_scoped() {
    let _serial = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let password = b"ExactCase1!";
    let (added, done) = round(&root, &empty, &[], password, material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    assert_eq!(added.extra.len(), 17);
    assert_eq!(added.extra[0], 2);
    assert!(added.extra[1..].iter().any(|byte| *byte != 0));
    let selected = call(22, [&[]; 8]);
    assert_eq!(selected.code, OK);
    assert_eq!(selected.extra.as_slice(), added.extra.as_slice());

    let session = call(15, [&[]; 8]).extra;
    let mut intent = [7; 33];
    intent[0] = 1;
    let (prepared, grant) = reauthorize(
        &root,
        &added.doc,
        &added.counter,
        password,
        &intent,
        &session,
    );
    assert_eq!(prepared.extra.as_slice(), selected.extra.as_slice());
    assert_eq!(grant.code, OK);
    assert_eq!(
        call(10, [&[], &[], &[], &[], &[], &[], &grant.token, &[]]).code,
        OK
    );
    assert_eq!(call(6, [&[]; 8]).code, OK);
    assert_eq!(call(22, [&[]; 8]).code, STALE);
}

#[test]
fn read_release_deadline_matches_the_original_reservation() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, current) = open_quantum_safe_wallet();
    let session = call(15, [&[]; 8]).extra;
    let mut intent = [42; 33];
    intent[0] = 3;
    let now = clock();
    let reserved = call(
        2,
        [
            &root,
            &current.doc,
            &current.counter,
            &[],
            &intent,
            &now,
            &session,
            &[7],
        ],
    );
    assert_eq!(reserved.code, OK);
    let deadline = gate().unwrap().entry_deadline.unwrap();
    let prepared = call(
        3,
        [
            &root,
            &current.doc,
            &reserved.counter,
            b"012345",
            &[],
            &now,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(prepared.code, PENDING);
    let grant = call(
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
    assert_eq!(grant.code, OK);
    let actual = gate().unwrap().read.as_ref().unwrap().1.deadline;
    assert_eq!(actual, deadline);
    expire_pending(deadline).unwrap();
    assert!(gate().unwrap().read.is_none());
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn read_release_deadline_refuses_late_payload_and_reveal() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut current) = open_quantum_safe_wallet();
    for purpose in [1, 2, 3, 6] {
        let session = call(15, [&[]; 8]).extra;
        let mut intent = [42; 33];
        intent[0] = purpose;
        let (next, grant) = reauthorize(
            &root,
            &current.doc,
            &current.counter,
            b"012345",
            &intent,
            &session,
        );
        assert_eq!(grant.code, OK);
        let deadline = gate().unwrap().read.as_ref().unwrap().1.deadline;
        let read = || {
            call(
                5,
                [&root, &next.doc, &[], &[], &intent, &[], &[], &grant.token],
            )
        };
        RELEASE_TIME.set(Some(deadline));
        let late = read();
        RELEASE_TIME.set(None);
        assert_eq!(late.code, STALE);
        assert!(late.extra.is_empty());
        assert_eq!(read().code, STALE);
        assert_eq!(
            reveal_account_qr(&material()[..]),
            VaultNativeStatus::BindingMismatch
        );
        current = next;
    }
    let (record, _) = account_qr_read(&root, &mut current);
    assert_eq!(reveal_account_qr(&record), VaultNativeStatus::Ok);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn selected_secret_read_grant_requires_durable_ack_and_is_exact_and_one_use() {
    let _serial = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (mut current, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    for purpose in [1, 2, 3, 6] {
        let mut intent = [42; 33];
        intent[0] = purpose;
        let session = call(15, [&[]; 8]).extra;
        let now = clock();
        let reservation = call(
            2,
            [
                &root,
                &current.doc,
                &current.counter,
                &[],
                &intent,
                &now,
                &session,
                &[7],
            ],
        );
        assert_eq!(reservation.code, OK);
        let unacknowledged = call(
            3,
            [
                &root,
                &current.doc,
                &current.counter,
                b"012345",
                &[],
                &now,
                &reservation.token,
                &[],
            ],
        );
        assert_eq!(
            unacknowledged.code, STALE,
            "PIN cannot be probed without the persisted reservation"
        );
        // Wrong readback consumes the exact reservation; it never grants a payload.
        assert_eq!(
            call(
                5,
                [
                    &root,
                    &current.doc,
                    &[],
                    &[],
                    &intent,
                    &[],
                    &[],
                    &reservation.token
                ]
            )
            .code,
            STALE
        );
        let (next, granted) = reauthorize(
            &root,
            &current.doc,
            &reservation.counter,
            b"012345",
            &intent,
            &session,
        );
        assert_eq!(granted.code, OK);
        assert!(granted.extra.is_empty());
        let mut other = intent;
        other[32] ^= 1;
        assert_eq!(
            call(
                5,
                [&root, &next.doc, &[], &[], &other, &[], &[], &granted.token]
            )
            .code,
            STALE
        );
        // The same operation under another purpose, such as the Quantum-Safe
        // address for the account QR with keys, is another intent.
        let mut other_purpose = intent;
        other_purpose[0] = if purpose == 6 { 5 } else { 6 };
        assert_eq!(
            call(
                5,
                [
                    &root,
                    &next.doc,
                    &[],
                    &[],
                    &other_purpose,
                    &[],
                    &[],
                    &granted.token
                ]
            )
            .code,
            STALE
        );
        let read = call(
            5,
            [
                &root,
                &next.doc,
                &[],
                &[],
                &intent,
                &[],
                &[],
                &granted.token,
            ],
        );
        assert_eq!(read.code, OK);
        assert_eq!(read.extra.len(), 80);
        assert_eq!(
            call(
                5,
                [
                    &root,
                    &next.doc,
                    &[],
                    &[],
                    &intent,
                    &[],
                    &[],
                    &granted.token
                ]
            )
            .code,
            STALE
        );
        current = next;
    }
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn selected_secret_read_refuses_an_unknown_purpose() {
    let _serial = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (current, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let session = call(15, [&[]; 8]).extra;
    let now = clock();
    let reserve = |purpose: u8| {
        let mut intent = [42; 33];
        intent[0] = purpose;
        let fields: [&[u8]; 8] = [
            &root,
            &current.doc,
            &current.counter,
            &[],
            &intent,
            &now,
            &session,
            &[7],
        ];
        call(2, fields).code
    };
    for purpose in [0, 5, 7, u8::MAX] {
        assert_eq!(reserve(purpose), INVALID, "purpose {purpose}");
    }
    assert_eq!(reserve(6), OK);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn selected_reauthorization_charges_another_wallet_pin_and_rejects_cancel_lock_and_stale_session() {
    let _serial = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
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
    let session = call(15, [&[]; 8]).extra;
    let binding = call(13, [&[]; 8]).extra;
    let mut intent = [17; 33];
    intent[0] = 3;
    let (mut current, wrong) = reauthorize(
        &root,
        &second.doc,
        &second.counter,
        b"012345",
        &intent,
        &session,
    );
    assert_eq!(wrong.code, MISMATCH);
    assert_ne!(
        current.counter, second.counter,
        "wrong selected-wallet PIN must consume the shared budget"
    );
    assert!(
        call(13, [&[]; 8]).extra.as_slice() == binding.as_slice(),
        "a valid PIN for another wallet must not switch wallets"
    );
    let root_record = RootRecord::from_protected_record(&root).unwrap();
    let failures = |counter: &[u8]| {
        AttemptBudget::restore(
            &root_record,
            Some(counter),
            true,
            Clock {
                boot: [1; 16],
                milliseconds: 0,
            },
        )
        .unwrap()
        .failures()
    };
    assert_eq!(failures(&current.counter), failures(&second.counter) + 1);
    while failures(&current.counter) < 6 {
        let (next, wrong) = reauthorize(
            &root,
            &current.doc,
            &current.counter,
            b"012345",
            &intent,
            &session,
        );
        assert_eq!(wrong.code, MISMATCH);
        current = next;
        if failures(&current.counter) == 6 {
            assert_eq!(wrong.wait, 60_000);
        }
    }
    // A different native intent still sees the same durable delay.
    intent[32] ^= 1;
    assert_eq!(
        call(
            2,
            [
                &root,
                &current.doc,
                &current.counter,
                &[],
                &intent,
                &clock(),
                &session,
                &[7]
            ]
        )
        .code,
        DELAYED
    );
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn selected_read_authorization_cancel_or_lock_never_returns_payload() {
    let _serial = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (mut current, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let mut intent = [31; 33];
    intent[0] = 4;
    assert!(matches!(
        super::super::authorization::reserve([&root, &[], &[], &[], &intent, &clock(), &[], &[7]]),
        Err(MultiWalletError::InvalidInput)
    ));
    intent[0] = READ_PQ_ACCOUNT_QR;
    let session = call(15, [&[]; 8]).extra;
    let (next, granted) = reauthorize(
        &root,
        &current.doc,
        &current.counter,
        b"012345",
        &intent,
        &session,
    );
    assert_eq!(granted.code, OK);
    current = next;
    assert_eq!(
        call(10, [&[], &[], &[], &[], &[], &[], &granted.token, &[]]).code,
        OK
    );
    assert_eq!(
        call(
            5,
            [
                &root,
                &current.doc,
                &[],
                &[],
                &intent,
                &[],
                &[],
                &granted.token
            ]
        )
        .code,
        STALE
    );
    let (next, granted) = reauthorize(
        &root,
        &current.doc,
        &current.counter,
        b"012345",
        &intent,
        &session,
    );
    assert_eq!(granted.code, OK);
    current = next;
    assert_eq!(call(6, [&[]; 8]).code, OK);
    assert_eq!(
        call(
            5,
            [
                &root,
                &current.doc,
                &[],
                &[],
                &intent,
                &[],
                &[],
                &granted.token
            ]
        )
        .code,
        STALE
    );
    let (opened, done) = round(
        &root,
        &current.doc,
        &current.counter,
        b"012345",
        &[],
        1,
        &[],
    );
    assert_eq!(done.code, OK);
    assert_eq!(
        call(
            2,
            [
                &root,
                &opened.doc,
                &opened.counter,
                &[],
                &intent,
                &clock(),
                &session,
                &[7]
            ]
        )
        .code,
        STALE
    );
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn passphrase_payload_read_requires_the_exact_submitted_native_intent() {
    let _serial = crate::global_c_abi_test_guard();
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let parsed_root = RootRecord::from_protected_record(&root).unwrap();
    let parsed_document = VaultDocument::open(&parsed_root, &added.doc).unwrap();
    let ordinary = selection::read_selected(&parsed_document).unwrap();
    assert!(ordinary.canonical_payload().is_ok());
    drop(ordinary);
    let begun = crate::vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let token = begun.context.bytes;
    assert_eq!(
        call(5, [&root, &added.doc, &[], &[], &[], &[], &token, &[]]).code,
        STALE
    );
    // SAFETY: These public fixture bytes remain unchanged during each bounded call.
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
    assert!(
        selection::read_selected(&parsed_document).is_err(),
        "ordinary scope, which read successfully before this intent, must be refused while it is pending"
    );
    assert_eq!(
        call(5, [&root, &added.doc, &[], &[], &[], &[], &[7; 32], &[]]).code,
        STALE
    );
    assert_eq!(
        call(5, [&root, &added.doc, &[], &[], &[], &[], &[7; 31], &[]]).code,
        INVALID
    );
    // A protected read token is not authority for presentation or a network binding.
    assert_eq!(
        call(13, [&[], &[], &[], &[], &[], &[], &token, &[]]).code,
        STALE
    );
    assert_eq!(call(11, [&[]; 8]).code, STALE);
    let selected = call(5, [&root, &added.doc, &[], &[], &[], &[], &token, &[]]);
    assert_eq!(
        selected.code, OK,
        "the exact submitted passphrase owner must read its wallet"
    );
    assert_eq!(selected.extra.len(), 80);
    // SAFETY: The selected native packet is retained through this bounded prepare call.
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
    assert_eq!(
        crate::vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
    let selected_credential = call(22, [&[]; 8]);
    assert_eq!(selected_credential.code, OK);
    assert_eq!(selected_credential.extra.as_slice(), added.extra.as_slice());
    assert_eq!(
        call(5, [&root, &added.doc, &[], &[], &[], &[], &token, &[]]).code,
        STALE
    );
    assert_eq!(call(6, [&[]; 8]).code, OK);
}
#[test]
fn cancelled_or_locked_passphrase_read_cannot_keep_payload_authority() {
    let _serial = crate::global_c_abi_test_guard();
    for lock in [false, true] {
        let root_bytes = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root_bytes, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(
            &root_bytes,
            &empty,
            &[],
            b"012345",
            material().as_slice(),
            6,
            &[],
        );
        assert_eq!(done.code, OK);
        let begun = crate::vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        // SAFETY: These public fixture bytes remain immutable for the call.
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
        let root = RootRecord::from_protected_record(&root_bytes).unwrap();
        let doc = VaultDocument::open(&root, &added.doc).unwrap();
        let read = selection::read_selected_for_protected_intent(&doc, Some(begun.context.clone()))
            .unwrap();
        assert!(read.canonical_payload().is_ok());
        if lock {
            assert_eq!(call(6, [&[]; 8]).code, PENDING);
        } else {
            assert_eq!(
                crate::vault_passphrase_context_cancel(begun.context.clone()),
                VaultNativeStatus::Ok
            );
        }
        assert!(!read.is_current());
        assert!(read.canonical_payload().is_err());
        drop(read);
        assert_eq!(
            call(
                5,
                [
                    &root_bytes,
                    &added.doc,
                    &[],
                    &[],
                    &[],
                    &[],
                    &begun.context.bytes,
                    &[]
                ]
            )
            .code,
            STALE
        );
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }
}
