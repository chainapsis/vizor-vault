use super::*;

fn authorize_network_fixture(root: &[u8], added: &Reply, binding: &[u8]) -> VaultNativeToken {
    // SAFETY: The fixture binding remains live for this synchronous call.
    let challenge =
        unsafe { crate::vault_network_authorization_begin(binding.as_ptr(), binding.len()) };
    assert_eq!(challenge.status, VaultNativeStatus::Ok);
    let prepared = verification_prepared(root, added, b"012345", &challenge.token.bytes, 9);
    assert_eq!(reveal_ack(&prepared).code, OK);
    challenge.token
}

#[test]
fn testnet_activation_requires_exact_fresh_credential_ack_even_for_cached_views() {
    let _serial = crate::global_c_abi_test_guard();
    for pin in [b"012345".as_slice(), b"ExactCase1!".as_slice()] {
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (mut added, done) = round(&root, &empty, &[], pin, material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let binding = call(13, [&[]; 8]).extra;
        // SAFETY: The owned fixture binding is immutable for these calls.
        assert_eq!(
            unsafe { crate::vault_network_bind_current(binding.as_ptr(), binding.len()) },
            VaultNativeStatus::Ok
        );
        for cached in [false, true] {
            assert_eq!(crate::selected_network(), NetworkId::Mainnet);
            // An open vault, a prior unlock and a cached target are insufficient.
            assert_eq!(
                unsafe {
                    crate::vault_network_switch_begin(
                        2,
                        binding.as_ptr(),
                        binding.len(),
                        std::ptr::null(),
                        0,
                    )
                }
                .status,
                VaultNativeStatus::InvalidLease
            );
            let challenge = unsafe {
                crate::vault_network_authorization_begin(binding.as_ptr(), binding.len())
            };
            assert_eq!(challenge.status, VaultNativeStatus::Ok);
            assert_eq!(
                unsafe {
                    crate::vault_network_switch_begin(
                        2,
                        binding.as_ptr(),
                        binding.len(),
                        std::ptr::null(),
                        0,
                    )
                }
                .status,
                VaultNativeStatus::InvalidLease
            );
            let prepared = verification_prepared(&root, &added, pin, &challenge.token.bytes, 9);
            // Prepared PIN verification and biometric preparation cannot activate.
            assert_eq!(
                unsafe {
                    crate::vault_network_switch_begin(
                        2,
                        binding.as_ptr(),
                        binding.len(),
                        std::ptr::null(),
                        0,
                    )
                }
                .status,
                VaultNativeStatus::InvalidLease
            );
            let ack = reveal_ack(&prepared);
            assert_eq!(ack.code, OK);
            assert!(ack.extra.is_empty());
            assert_eq!(
                ack.token, &EMPTY_TOKEN,
                "verification must issue no read grant"
            );
            added.counter = prepared.counter.clone();
            assert_eq!(
                unsafe {
                    crate::vault_network_switch_begin(
                        2,
                        binding.as_ptr(),
                        binding.len(),
                        [7u8; 32].as_ptr(),
                        32,
                    )
                }
                .status,
                VaultNativeStatus::InvalidLease
            );
            let pending = unsafe {
                crate::vault_network_switch_begin(
                    2,
                    binding.as_ptr(),
                    binding.len(),
                    challenge.token.bytes.as_ptr(),
                    32,
                )
            };
            assert_eq!(pending.status, VaultNativeStatus::Ok);
            assert_eq!(pending.requires_read, u32::from(!cached));
            assert_ne!(reveal_ack(&prepared).code, OK, "credential ACK is one-use");
            if !cached {
                let payload = call(
                    5,
                    [
                        &root,
                        &added.doc,
                        &[],
                        &[],
                        &[],
                        &[],
                        &pending.token.bytes,
                        &[],
                    ],
                );
                assert_eq!(payload.code, OK);
                assert_eq!(
                    unsafe {
                        crate::vault_network_switch_prepare(
                            pending.token.clone(),
                            payload.extra.as_ptr(),
                            payload.extra.len(),
                        )
                    },
                    VaultNativeStatus::Ok
                );
            }
            assert_eq!(
                crate::vault_network_switch_commit(pending.token),
                VaultNativeStatus::Ok
            );
            let back = unsafe {
                crate::vault_network_switch_begin(
                    1,
                    binding.as_ptr(),
                    binding.len(),
                    std::ptr::null(),
                    0,
                )
            };
            assert_eq!(
                back.status,
                VaultNativeStatus::Ok,
                "Mainnet needs no credential"
            );
            assert_eq!(back.requires_read, 0);
            assert_eq!(
                crate::vault_network_switch_commit(back.token),
                VaultNativeStatus::Ok
            );
            assert_ne!(
                crate::vault_network_switch_cancel(challenge.token),
                VaultNativeStatus::Ok
            );
        }
    }
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn cancelling_testnet_authorization_before_or_after_preparation_never_changes_mainnet() {
    let _serial = crate::global_c_abi_test_guard();
    for phase in 0..=2 {
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let binding = call(13, [&[]; 8]).extra;
        // SAFETY: Every binding is owned and unchanged throughout the call.
        assert_eq!(
            unsafe { crate::vault_network_bind_current(binding.as_ptr(), binding.len()) },
            VaultNativeStatus::Ok
        );
        let challenge =
            unsafe { crate::vault_network_authorization_begin(binding.as_ptr(), binding.len()) };
        assert_eq!(challenge.status, VaultNativeStatus::Ok);
        let prepared = (phase > 0)
            .then(|| verification_prepared(&root, &added, b"012345", &challenge.token.bytes, 9));
        if phase == 2 {
            assert_eq!(reveal_ack(prepared.as_ref().unwrap()).code, OK);
        }
        assert_eq!(
            crate::vault_network_switch_cancel(challenge.token),
            VaultNativeStatus::Ok
        );
        if let Some(prepared) = prepared {
            assert_ne!(reveal_ack(&prepared).code, OK);
        }
        assert_eq!(crate::selected_network(), NetworkId::Mainnet);
        assert_eq!(
            call(13, [&[]; 8]).code,
            OK,
            "the original viewing context remains usable"
        );
        assert_eq!(
            unsafe {
                crate::vault_network_switch_begin(
                    2,
                    binding.as_ptr(),
                    binding.len(),
                    std::ptr::null(),
                    0,
                )
            }
            .status,
            VaultNativeStatus::InvalidLease
        );
    }
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn wrong_testnet_credential_and_lock_cannot_activate_the_target() {
    let _serial = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (mut added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let binding = call(13, [&[]; 8]).extra;
    // SAFETY: Every fixture buffer remains live and immutable for its bounded call.
    assert_eq!(
        unsafe { crate::vault_network_bind_current(binding.as_ptr(), binding.len()) },
        VaultNativeStatus::Ok
    );
    let challenge =
        unsafe { crate::vault_network_authorization_begin(binding.as_ptr(), binding.len()) };
    assert_eq!(challenge.status, VaultNativeStatus::Ok);
    let session = call(15, [&[]; 8]).extra;
    let reserved = call(
        2,
        [
            &root,
            &added.doc,
            &added.counter,
            &[],
            &challenge.token.bytes,
            &clock(),
            &session,
            &[9],
        ],
    );
    assert_eq!(reserved.code, OK);
    let wrong = call(
        3,
        [
            &root,
            &added.doc,
            &reserved.counter,
            b"999999",
            &[],
            &clock(),
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(wrong.code, PENDING);
    assert_eq!(reveal_ack(&wrong).code, MISMATCH);
    assert_ne!(
        wrong.counter, added.counter,
        "A wrong Testnet credential uses the shared attempt budget"
    );
    added.counter = wrong.counter.clone();
    assert_eq!(
        unsafe {
            crate::vault_network_switch_begin(
                2,
                binding.as_ptr(),
                binding.len(),
                challenge.token.bytes.as_ptr(),
                32,
            )
        }
        .status,
        VaultNativeStatus::InvalidLease
    );
    assert_eq!(
        crate::vault_network_switch_cancel(challenge.token),
        VaultNativeStatus::Ok
    );
    let proof = authorize_network_fixture(&root, &added, &binding);
    assert_eq!(call(6, [&[]; 8]).code, OK);
    assert_ne!(
        unsafe {
            crate::vault_network_switch_begin(
                2,
                binding.as_ptr(),
                binding.len(),
                proof.bytes.as_ptr(),
                32,
            )
        }
        .status,
        VaultNativeStatus::Ok
    );
    assert_eq!(crate::vault_network_state().network, 1);
}

fn verified_plain_account(root: &[u8], current: &mut Reply) -> Zeroizing<Vec<u8>> {
    let reads = selection::reopen_attempts_on_this_thread();
    let intent = [0x61; 32];
    // SAFETY: This fixed test intent is readable for the entire call.
    let begun = unsafe { crate::vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    // Operation 8 verifies the exact kind-1 lease without a command-5 read.
    let prepared = reveal_prepared(root, current, b"012345", &begun.lease.bytes);
    let ack = reveal_ack(&prepared);
    assert_eq!(ack.code, OK);
    assert!(ack.token.iter().all(|b| *b == 0) && ack.extra.is_empty());
    assert!(gate().unwrap().read.is_none());
    *current = prepared;
    let result = crate::vault_custody_export_finish(begun.lease.clone());
    assert_eq!(
        result.status,
        VaultNativeStatus::Ok,
        "verified plain export"
    );
    let plain = copied_native(result);
    let replay = crate::vault_custody_export_finish(begun.lease);
    assert_eq!(replay.status, VaultNativeStatus::InvalidLease);
    assert!(replay.response.data.is_null() && replay.response.len == 0);
    assert_eq!(selection::reopen_attempts_on_this_thread(), reads);
    plain
}

#[test]
fn plain_verification_and_keyed_reads_are_separate_for_each_selected_account() {
    use vizor_vault_store::passphrase::NativePassphrase;
    use vizor_vault_test_host::pq_wallet::PqWallet;

    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut current) = open_account_wallet(network);
        assert_eq!(crate::selected_network(), network);
        let record = material();
        for word in ["", "public extra word"] {
            if !word.is_empty() {
                open_hidden_account(&record[..], word);
            }
            let selected = crate::viewing_api::snapshot().unwrap();
            let plain = verified_plain_account(&root, &mut current);
            let Message::AccountExport(account) =
                Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, &plain)
                    .unwrap()
            else {
                panic!("expected account export")
            };
            assert_eq!(account.network, network);
            assert!(
                account.same_account_and_fingerprint(&selected.identity.account_export().unwrap())
            );
            assert!(account.pq_keys.is_none() && account.display_name.is_some());
            let rendered = crate::display::account_bytes_display(&plain).unwrap();
            let (plain_display, _) = crate::display::split_display(&rendered);
            assert!(plain_display.get("quantumStorage").is_none());
            let ungranted = reveal_account_qr(&record[..]);

            let before = selection::reopen_attempts_on_this_thread();
            let (payload, _) = account_qr_read(&root, &mut current);
            assert_eq!(selection::reopen_attempts_on_this_thread(), before + 1);
            assert!(payload.as_slice() == &record[..]);
            // SAFETY: The one-use read's owned record stays live through this call.
            let result =
                unsafe { crate::vault_custody_pq_account_qr(payload.as_ptr(), payload.len()) };
            assert_eq!(result.status, VaultNativeStatus::Ok, "purpose 6 account QR");
            let actual = copied_native(result);
            assert_eq!(ungranted, VaultNativeStatus::BindingMismatch);
            assert_eq!(
                reveal_account_qr(&payload),
                VaultNativeStatus::BindingMismatch
            );
            assert_eq!(selection::reopen_attempts_on_this_thread(), before + 1);

            // Build the expected map from the exact plain export, including
            // its native name, and the host's two independently derived keys.
            let keys = PqWallet::public_on(network, word)
                .unwrap()
                .public_keys(0, 1)
                .unwrap();
            let phrase = (!word.is_empty()).then(|| {
                NativePassphrase::from_utf8(Zeroizing::new(word.as_bytes().to_vec())).unwrap()
            });
            let bound =
                vizor_vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(
                    &record[..],
                )
                .unwrap()
                .derive_network_material(network)
                .pq_account_keys(phrase.as_ref(), &selected.identity)
                .unwrap();
            assert!(bound.public_keys() == keys);
            assert!(bound.binding_signature().is_some());
            let keyed = Message::AccountExport(account.with_pq_keys(Some(bound)));
            let canonical = keyed.encode_sensitive().unwrap();
            let expected = crate::display::account_bytes_display(&canonical).unwrap();
            assert!(actual.as_slice() == expected.as_slice());
            let (shown, _) = crate::display::split_display(&actual);
            assert!(shown["quantumStorage"] == true);
            assert_eq!(shown["frameSizes"].as_array().unwrap().len(), 2);
            assert_eq!(shown["coarserFrameSizes"][0].as_array().unwrap().len(), 4);
            assert_eq!(shown["coarserFrameSizes"][1].as_array().unwrap().len(), 8);
        }
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }
}

#[test]
fn account_qr_truncates_an_edited_multibyte_name_at_64_bytes() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, current) = open_quantum_safe_wallet();
    let name = "😀".repeat(20);
    let staged = call(
        12,
        [
            &root,
            &current.doc,
            &current.counter,
            &[],
            name.as_bytes(),
            &clock(),
            &call(15, [&[]; 8]).extra,
            &[3],
        ],
    );
    assert_eq!(staged.code, PENDING);
    assert_eq!(
        call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[]
            ]
        )
        .code,
        OK
    );
    let exported = copied_native(crate::export_api::export_for_test(1));
    let Message::AccountExport(account) =
        Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, &exported).unwrap()
    else {
        panic!("account")
    };
    assert_eq!(account.display_name, Some("😀".repeat(16)));
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn account_qr_exports_the_stored_generated_name_in_both_forms() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, current) = open_quantum_safe_wallet();
    let original = call(11, [&[]; 8]).extra;
    let (name, avatar) = presentation_name_avatar(&original);
    let exported = copied_native(crate::export_api::export_for_test(1));
    let Message::AccountExport(account) =
        Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, &exported).unwrap()
    else {
        panic!("account")
    };
    assert_eq!(account.display_name.as_deref(), Some(name.as_str()));
    let staged = call(
        12,
        [
            &root,
            &current.doc,
            &current.counter,
            &[],
            name.as_bytes(),
            &clock(),
            &call(15, [&[]; 8]).extra,
            &[avatar],
        ],
    );
    assert_eq!(staged.code, PENDING);
    let committed = call(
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
    assert_eq!(committed.code, OK);
    let exported = copied_native(crate::export_api::export_for_test(1));
    let Message::AccountExport(account) =
        Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, &exported).unwrap()
    else {
        panic!("account")
    };
    assert_eq!(account.display_name.as_deref(), Some(name.as_str()));
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn a_quantum_safe_reveal_needs_the_read_action_still_current() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut current) = open_quantum_safe_wallet();
    // A real read reveals once.
    let (record, _) = account_qr_read(&root, &mut current);
    assert_eq!(reveal_account_qr(&record), VaultNativeStatus::Ok);
    // A profile rewrite of the same vault, acknowledged between the read and the
    // reveal, ends the read's wallet action, so the reveal is refused.
    let (record, _) = account_qr_read(&root, &mut current);
    let staged = call(
        12,
        [
            &root,
            &current.doc,
            &[],
            &[],
            b"Public fixture",
            &clock(),
            &call(15, [&[]; 8]).extra,
            &[3],
        ],
    );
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
    assert_eq!(
        reveal_account_qr(&record),
        VaultNativeStatus::BindingMismatch
    );
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

fn open_hidden_account(record: &[u8], word: &str) {
    let begun = crate::vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    // SAFETY: The public extra word and record remain readable for each call.
    unsafe {
        assert_eq!(
            crate::vault_passphrase_context_submit(
                begun.context.clone(),
                word.as_ptr(),
                word.len(),
                word.as_ptr(),
                word.len(),
            ),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                record.as_ptr(),
                record.len(),
            ),
            VaultNativeStatus::Ok
        );
    }
    assert_eq!(
        crate::vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
}

#[test]
fn a_hidden_close_during_the_read_leaves_no_quantum_safe_reveal() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut current) = open_quantum_safe_wallet();
    open_hidden_account(&material()[..], "public extra word");
    // The hidden vault closes after the read's last currentness check and before
    // the read leaves its grant. The record is the same for the base vault, so
    // only the read's own action can tell that the base session never read it.
    fn close_hidden() {
        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
    }
    AFTER_SELECTED_PAYLOAD.with(|hook| hook.set(Some(close_hidden)));
    let (record, _) = account_qr_read(&root, &mut current);
    // The hook ran: the base vault is selected again.
    assert_eq!(crate::vault_passphrase_context_status().kind, 1);
    assert_eq!(
        reveal_account_qr(&record),
        VaultNativeStatus::BindingMismatch
    );
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn cancelling_a_read_withdraws_its_quantum_safe_reveal() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut current) = open_quantum_safe_wallet();
    let (record, token) = account_qr_read(&root, &mut current);
    // Native code releases the read's token after command 5, as on cancel before
    // the reveal derives. That withdraws the reveal the read allowed, while an
    // already-consumed read handle never reports an unchanged custody proof.
    let released = call(10, [&[], &[], &[], &[], &[], &[], &token, &[]]);
    assert_eq!(released.code, OK);
    assert_eq!(released.extra.as_slice(), &[UNKNOWN_HANDLE]);
    assert_eq!(
        reveal_account_qr(&record),
        VaultNativeStatus::BindingMismatch
    );
    // Another read's token leaves the grant alone.
    let (record, _) = account_qr_read(&root, &mut current);
    let unknown = call(10, [&[], &[], &[], &[], &[], &[], &[9; 32], &[]]);
    assert_eq!(unknown.code, OK);
    assert_eq!(unknown.extra.as_slice(), &[UNKNOWN_HANDLE]);
    assert_eq!(reveal_account_qr(&record), VaultNativeStatus::Ok);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn network_switch_reads_and_binding_require_the_exact_pending_token() {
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
    let binding = call(13, [&[]; 8]).extra;
    // SAFETY: Public native fixture metadata remains immutable for each bounded call.
    assert_eq!(
        unsafe { crate::vault_network_bind_current(binding.as_ptr(), binding.len()) },
        VaultNativeStatus::Ok
    );
    let authorization = authorize_network_fixture(&root, &added, &binding);
    let pending = unsafe {
        crate::vault_network_switch_begin(
            2,
            binding.as_ptr(),
            binding.len(),
            authorization.bytes.as_ptr(),
            authorization.bytes.len(),
        )
    };
    assert_eq!(pending.status, VaultNativeStatus::Ok);
    assert_eq!(pending.requires_read, 1);
    let token = pending.token.bytes;
    assert!(
        selection::read_selected(&parsed_document).is_err(),
        "ordinary scope, which read successfully before this intent, must be refused while it is pending"
    );
    assert_eq!(call(13, [&[]; 8]).code, STALE);
    assert_eq!(
        call(5, [&root, &added.doc, &[], &[], &[], &[], &[7; 32], &[]]).code,
        STALE
    );
    let selected = call(5, [&root, &added.doc, &[], &[], &[], &[], &token, &[]]);
    assert_eq!(
        selected.code, OK,
        "the exact network intent must be able to read its selected wallet"
    );
    assert_eq!(selected.extra.len(), 80);
    let bound = call(13, [&[], &[], &[], &[], &[], &[], &token, &[]]);
    assert_eq!(
        call(13, [&[], &[], &[], &[], &[], &[], &[7; 32], &[]]).code,
        STALE
    );
    assert_eq!(
        call(13, [&[], &[], &[], &[], &[], &[], &[7; 31], &[]]).code,
        INVALID
    );
    assert_eq!(
        call(5, [&root, &added.doc, &[], &[], &[], &[], &[7; 31], &[]]).code,
        INVALID
    );
    assert_eq!(call(11, [&[]; 8]).code, STALE);
    assert_eq!(bound.code, OK);
    assert_eq!(bound.extra.as_slice(), binding.as_slice());
    assert_eq!(
        unsafe {
            crate::vault_network_switch_prepare(
                pending.token.clone(),
                selected.extra.as_ptr(),
                selected.extra.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        call(13, [&[], &[], &[], &[], &[], &[], &token, &[]]).code,
        OK
    );
    assert_eq!(
        crate::vault_network_switch_commit(pending.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(crate::selected_network(), NetworkId::Testnet);
    assert_eq!(
        call(5, [&root, &added.doc, &[], &[], &[], &[], &token, &[]]).code,
        STALE
    );
    assert_eq!(
        call(13, [&[], &[], &[], &[], &[], &[], &token, &[]]).code,
        STALE
    );
    assert_eq!(call(13, [&[]; 8]).code, OK);
    // Returning to the already authorized network needs no fresh payload read,
    // but still proves the same selected wallet under its exact pending intent.
    // SAFETY: The fixture binding remains immutable throughout this bounded call.
    let cached = unsafe {
        crate::vault_network_switch_begin(1, binding.as_ptr(), binding.len(), std::ptr::null(), 0)
    };
    assert_eq!(cached.status, VaultNativeStatus::Ok);
    assert_eq!(cached.requires_read, 0);
    assert_eq!(
        call(
            5,
            [
                &root,
                &added.doc,
                &[],
                &[],
                &[],
                &[],
                &cached.token.bytes,
                &[]
            ]
        )
        .code,
        STALE
    );
    assert_eq!(
        call(13, [&[], &[], &[], &[], &[], &[], &cached.token.bytes, &[]]).code,
        OK
    );
    assert_eq!(
        crate::vault_network_switch_commit(cached.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(crate::selected_network(), NetworkId::Mainnet);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}
#[test]
fn cancelled_network_read_claim_and_lock_never_preserve_payload_authority() {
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
        let binding = call(13, [&[]; 8]).extra;
        // SAFETY: The public fixture binding remains valid and unchanged for each call.
        assert_eq!(
            unsafe { crate::vault_network_bind_current(binding.as_ptr(), binding.len()) },
            VaultNativeStatus::Ok
        );
        let target = if crate::selected_network() == NetworkId::Mainnet {
            2
        } else {
            1
        };
        let authorization =
            (target == 2).then(|| authorize_network_fixture(&root_bytes, &added, &binding));
        // SAFETY: The fixture metadata remains immutable for the bounded call.
        let pending = unsafe {
            crate::vault_network_switch_begin(
                target,
                binding.as_ptr(),
                binding.len(),
                authorization
                    .as_ref()
                    .map_or(std::ptr::null(), |value| value.bytes.as_ptr()),
                authorization.as_ref().map_or(0, |value| value.bytes.len()),
            )
        };
        assert_eq!(pending.status, VaultNativeStatus::Ok);
        let root = RootRecord::from_protected_record(&root_bytes).unwrap();
        let doc = VaultDocument::open(&root, &added.doc).unwrap();
        let read = selection::read_selected_for_network(&doc, Some(pending.token.clone())).unwrap();
        assert!(read.canonical_payload().is_ok());
        if lock {
            // An in-flight plaintext owner holds the drain, but loses authority immediately.
            assert_eq!(call(6, [&[]; 8]).code, PENDING);
        } else {
            assert_eq!(
                crate::vault_network_switch_cancel(pending.token.clone()),
                VaultNativeStatus::Ok
            );
        }
        assert!(!read.is_current());
        assert!(read.canonical_payload().is_err());
        drop(read);
        assert_eq!(
            call(
                13,
                [&[], &[], &[], &[], &[], &[], &pending.token.bytes, &[]]
            )
            .code,
            STALE
        );
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }
}
