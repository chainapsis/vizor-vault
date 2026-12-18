use super::*;

#[test]
fn display_identity_command_requires_current_selection_and_exact_fields() {
    let _serial = crate::global_c_abi_test_guard();
    let _ = selection::lock();
    let mut fields: [&[u8]; 8] = [&[]; 8];
    fields[6] = &[0; 8];
    assert_eq!(execute(27, fields), Err(MultiWalletError::InvalidInput));
    fields[7] = &[0; 8];
    assert_eq!(execute(27, fields), Err(MultiWalletError::StaleSelection));
    fields[0] = &[1];
    assert_eq!(execute(27, fields), Err(MultiWalletError::InvalidInput));
    fields[0] = &[];
    fields[6] = &[0; 7];
    assert_eq!(execute(27, fields), Err(MultiWalletError::InvalidInput));
}

fn assert_generated_presentation(bytes: &[u8]) -> (String, u8) {
    let (name, avatar) = presentation_name_avatar(bytes);
    let (adjective, archetype) = name.split_once(' ').unwrap();
    assert!(VAULT_NAME_ADJECTIVES.contains(&adjective));
    assert!(VAULT_NAME_ARCHETYPES.contains(&archetype));
    assert!((1..=VAULT_AVATAR_COUNT as u8).contains(&avatar));
    (name, avatar)
}

#[test]
fn every_vizor_vault_persona_combination_is_unique_and_within_native_bounds() {
    let mut names = std::collections::BTreeSet::new();
    for adjective in 0..VAULT_NAME_ADJECTIVES.len() {
        for archetype in 0..VAULT_NAME_ARCHETYPES.len() {
            let name = vault_persona_name(adjective, archetype);
            assert!(name.is_ascii());
            // Every ASCII byte is one extended grapheme cluster.
            assert!(name.len() <= 20, "{name:?}");
            assert!(is_valid_wallet_name(&name));
            assert!(!name.chars().any(char::is_control));
            assert!(names.insert(name));
        }
    }
    assert_eq!(names.len(), 400);
}

#[test]
fn addition_metadata_is_an_origin_and_a_month() {
    for bytes in [
        &[][..],
        &[2],
        b"\x022026-1",
        b"\x022026-11\x00",
        b"\x022026-11\x00\x00\x00\x00\x00",
        b"\x002026-11",
        b"\x032026-11",
        b"\x022026-13",
        b"\x020000-11",
    ] {
        assert!(setup_metadata(bytes).is_err());
    }
    let (origin, month) = setup_metadata(b"\x022026-11").unwrap();
    assert!(origin == SetupOrigin::Restored);
    assert_eq!(month, "2026-11");
}

#[test]
fn created_draft_command_14_accepts_exact_8_byte_metadata() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    crate::vault_api::reset_draft();
    let root = call(0, [&[]; 8]).extra;
    let doc = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let created = crate::vault_custody_create();
    assert_eq!(created.status, VaultNativeStatus::Ok);
    let words = copied_native(crate::vault_custody_words(created.lease.clone()));
    assert_eq!(
        crate::vault_api::prepare_wallet_storage(&created.lease, false, &[]).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    let mut quiz = copied_native(crate::vault_custody_quiz_begin(created.lease.clone()));
    for (index, word) in words.chunks_exact(2).enumerate() {
        assert_eq!(usize::from(quiz[2]), index);
        let generation = u64::from_be_bytes(quiz[4..12].try_into().unwrap());
        let option = quiz[12..]
            .chunks_exact(2)
            .position(|option| option == word)
            .unwrap();
        quiz = copied_native(crate::vault_custody_quiz_choose(
            created.lease.clone(),
            generation,
            option as u8,
        ));
    }
    assert_eq!(&quiz[..4], &[1, 4, 23, 3]);
    assert_eq!(
        crate::vault_api::prepare_wallet_storage(&created.lease, false, &[0; 6]).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );

    let reserved = call(2, [&root, &doc, &[], &[], &[], &clock(), &[], &[6]]);
    assert_eq!(reserved.code, OK);
    let checked = call(
        3,
        [
            &root,
            &doc,
            &reserved.counter,
            b"012345",
            &[],
            &clock(),
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(checked.code, PENDING);
    let authorized = call(
        4,
        [
            &[],
            &checked.doc,
            &checked.counter,
            &[],
            &[],
            &[],
            &checked.token,
            &[],
        ],
    );
    assert_eq!(authorized.code, OK);
    let metadata = b"\x012026-11";
    assert_eq!(metadata.len(), 8);
    let staged = call(
        14,
        [
            &root,
            &doc,
            &checked.counter,
            &[],
            &created.lease.bytes,
            &[],
            &authorized.token,
            metadata,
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
    let presentation = call(11, [&[]; 8]).extra;
    assert_eq!(presentation.len(), 149);
    assert_generated_presentation(&presentation);
    assert_eq!(presentation[132], SetupOrigin::Created as u8);
    assert_eq!(&presentation[133..141], b"\x012026-11");
    let session = &presentation[141..];
    assert_eq!(session, call(15, [&[]; 8]).extra.as_slice());
    // Formerly the wallet-start height.
    assert_eq!(
        call(19, [&[], &[], &[], &[], &[], &[], session, &[]]).code,
        INVALID
    );
    call(6, [&[]; 8]);
}

#[test]
fn setup_persona_survives_hidden_context_reopen_and_rename() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (mut added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    let original = call(11, [&[]; 8]).extra;
    let (_, avatar) = assert_generated_presentation(&original);

    call(6, [&[]; 8]);
    let (opened, unlocked) = round(&root, &added.doc, &added.counter, b"012345", &[], 1, &[]);
    assert_eq!(unlocked.code, OK);
    added.counter = opened.counter;
    let reopened = call(11, [&[]; 8]).extra;
    assert_eq!(&reopened[..131], &original[..131]);

    let hidden = crate::vault_passphrase_context_begin();
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let passphrase = b"hidden";
    // SAFETY: Both immutable passphrase buffers remain readable for this call.
    assert_eq!(
        unsafe {
            crate::vault_passphrase_context_submit(
                hidden.context.clone(),
                passphrase.as_ptr(),
                passphrase.len(),
                passphrase.as_ptr(),
                passphrase.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    let hidden_material = material();
    // SAFETY: The protected fixture remains readable for this call.
    assert_eq!(
        unsafe {
            crate::vault_custody_passphrase_context_prepare(
                hidden.context.clone(),
                hidden_material.as_ptr(),
                hidden_material.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_passphrase_context_commit(hidden.context),
        VaultNativeStatus::Ok
    );
    assert_eq!(call(11, [&[]; 8]).code, STALE);
    let closing = crate::vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::Ok
    );
    let after_hidden = call(11, [&[]; 8]).extra;
    assert_eq!(&after_hidden[..131], &original[..131]);

    for rejected in ["line\nbreak", " padded", "e\u{301}", "left\u{202E}right"] {
        let refused = call(
            12,
            [
                &root,
                &added.doc,
                &added.counter,
                &[],
                rejected.as_bytes(),
                &clock(),
                &call(15, [&[]; 8]).extra,
                &[avatar],
            ],
        );
        assert_eq!(refused.code, INVALID, "{rejected:?}");
    }
    // One rule on both platforms: emoji, variation selectors and Thai marks.
    let renamed_name = "Renamed \u{1F600}\u{2764}\u{FE0F} \u{0E2A}\u{0E27}\u{0E31}";
    let renamed = renamed_name.as_bytes();
    let staged = call(
        12,
        [
            &root,
            &added.doc,
            &added.counter,
            &[],
            renamed,
            &clock(),
            &call(15, [&[]; 8]).extra,
            &[avatar],
        ],
    );
    assert_eq!(staged.code, PENDING);
    assert_eq!(&call(11, [&[]; 8]).extra[..131], &original[..131]);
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
    let shown = call(11, [&[]; 8]).extra;
    assert_eq!(
        presentation_name_avatar(&shown),
        (renamed_name.to_owned(), avatar)
    );

    call(6, [&[]; 8]);
    let (_, unlocked) = round(&root, &staged.doc, &staged.counter, b"012345", &[], 1, &[]);
    assert_eq!(unlocked.code, OK);
    assert_eq!(
        presentation_name_avatar(&call(11, [&[]; 8]).extra),
        (renamed_name.to_owned(), avatar)
    );
    call(6, [&[]; 8]);
}

#[test]
fn activity_abi_is_bounded_and_fenced_to_exact_open_vault() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (_, opened) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(opened.code, OK);
    let session = call(15, [&[]; 8]).extra;
    let identity = call(22, [&[]; 8]).extra;
    // Signed request on day 20000, count 1.
    let event = [3, 0, 0, 0x4e, 0x20, 1];
    let day = [0, 0, 0x4e, 0x20];
    let append = [
        &[][..],
        &[],
        &[],
        &[],
        &[],
        &event,
        session.as_slice(),
        &identity[1..],
    ];
    let mut current = append;
    current[5] = &[];
    assert_eq!(call(25, current).code, OK);
    assert_ne!(call(25, append).code, OK);
    let sealed = call(28, append);
    assert_eq!(sealed.code, OK);
    assert_eq!(sealed.extra.len(), 211);
    let mut read = append;
    read[4] = &sealed.extra;
    read[5] = &day;
    assert_eq!(
        call(29, read).extra.as_slice(),
        &[1, 1, 3, 0, 0, 0x4e, 0x20, 1]
    );
    let mut again = append;
    again[4] = &sealed.extra;
    let merged = call(28, again);
    assert_eq!(merged.code, OK);
    read[4] = &merged.extra;
    assert_eq!(
        call(29, read).extra.as_slice(),
        &[1, 1, 3, 0, 0, 0x4e, 0x20, 2]
    );
    // The retired v1 commands no longer exist.
    assert_ne!(call(23, append).code, OK);
    assert_ne!(call(24, read).code, OK);
    let mut wrong = append;
    wrong[7] = &[0; 16];
    assert_ne!(call(28, wrong).code, OK);
    wrong = append;
    wrong[0] = &[1];
    assert_ne!(call(28, wrong).code, OK);
    wrong = append;
    wrong[4] = &[0; 212];
    assert_ne!(call(28, wrong).code, OK);
    wrong = append;
    wrong[5] = &day;
    assert_ne!(call(28, wrong).code, OK);
    wrong = read;
    wrong[5] = &event;
    assert_ne!(call(29, wrong).code, OK);
    for invalid in [
        [0, 0, 0, 0x4e, 0x20, 1],
        [9, 0, 0, 0x4e, 0x20, 1],
        [3, 0, 0, 0x4e, 0x20, 0],
    ] {
        wrong = append;
        wrong[5] = &invalid;
        assert_ne!(call(28, wrong).code, OK);
    }
    // Without an open extra-word vault the binding and the in-memory commands refuse.
    let mut binding = current;
    binding[7] = &[];
    assert_ne!(call(32, binding).code, OK);
    let mut hidden = append;
    hidden[7] = &[0; 8];
    assert_ne!(call(30, hidden).code, OK);
    let mut hidden_read = hidden;
    hidden_read[5] = &day;
    assert_ne!(call(31, hidden_read).code, OK);
    wrong = hidden;
    wrong[4] = &sealed.extra;
    assert_ne!(call(30, wrong).code, OK);
    call(6, [&[]; 8]);
    assert_ne!(call(28, append).code, OK);
    assert_ne!(call(29, read).code, OK);
    assert_ne!(call(25, current).code, OK);
}

#[test]
fn extra_word_log_commands_work_through_the_abi_with_the_context_binding() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let root = call(0, [&[]; 8]).extra;
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (_, opened) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(opened.code, OK);
    let session = call(15, [&[]; 8]).extra;
    let identity = call(22, [&[]; 8]).extra;
    let hidden = crate::vault_passphrase_context_begin();
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let passphrase = b"public extra word";
    // SAFETY: Both immutable passphrase buffers remain readable for this call.
    assert_eq!(
        unsafe {
            crate::vault_passphrase_context_submit(
                hidden.context.clone(),
                passphrase.as_ptr(),
                passphrase.len(),
                passphrase.as_ptr(),
                passphrase.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    let hidden_material = material();
    // SAFETY: The protected fixture remains readable for this call.
    assert_eq!(
        unsafe {
            crate::vault_custody_passphrase_context_prepare(
                hidden.context.clone(),
                hidden_material.as_ptr(),
                hidden_material.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_passphrase_context_commit(hidden.context),
        VaultNativeStatus::Ok
    );
    let mut ask = [&[][..]; 8];
    ask[6] = &session;
    let binding = call(32, ask);
    assert_eq!(binding.code, OK);
    assert_eq!(binding.extra.len(), 8);
    let event = [3, 0, 0, 0x4e, 0x20, 1];
    let day = [0, 0, 0x4e, 0x20];
    let append = [
        &[][..],
        &[],
        &[],
        &[],
        &[],
        &event,
        session.as_slice(),
        binding.extra.as_slice(),
    ];
    let mut read = append;
    read[5] = &day;
    assert_eq!(call(30, append).code, OK);
    assert_eq!(call(30, append).code, OK);
    assert_eq!(
        call(31, read).extra.as_slice(),
        &[1, 1, 3, 0, 0, 0x4e, 0x20, 2]
    );
    // The standard log is out of reach while the extra-word vault is open.
    let mut standard = append;
    standard[7] = &identity[1..];
    assert_ne!(call(28, standard).code, OK);
    let closing = crate::vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::Ok
    );
    assert_ne!(call(31, read).code, OK);
    assert_ne!(call(30, append).code, OK);
    assert_ne!(call(32, ask).code, OK);
    assert_eq!(call(28, standard).code, OK);
    call(6, [&[]; 8]);
}

#[test]
fn cleared_failures_are_reported_from_three_and_saturate() {
    assert_eq!(reported_failures(0), 0);
    assert_eq!(reported_failures(2), 0);
    assert_eq!(reported_failures(3), 3);
    assert_eq!(reported_failures(255), 255);
    assert_eq!(reported_failures(300), 255);
    assert_eq!(reported_failures(u32::MAX), 255);
    assert!(cleared_extra(0).is_empty());
    assert_eq!(cleared_extra(3), [3]);
}

fn wrong_then_right(
    root: &[u8],
    doc: &[u8],
    counter: &[u8],
    wrong: usize,
    intent: &[u8],
    session: &[u8],
) -> (Reply, Reply) {
    let (mut doc, mut counter) = (doc.to_vec(), counter.to_vec());
    for _ in 0..wrong {
        let (prepared, refused) = reauthorize(root, &doc, &counter, b"999999", intent, session);
        assert_eq!(refused.code, MISMATCH);
        (doc, counter) = (prepared.doc.clone(), prepared.counter.clone());
    }
    reauthorize(root, &doc, &counter, b"012345", intent, session)
}

#[test]
fn a_successful_pin_check_reports_the_wrong_entries_since_the_last_one() {
    let _serial = crate::global_c_abi_test_guard();
    let mut intent = [17; 33];
    intent[0] = 3;
    // Creating the vault leaves its new-PIN uniqueness check charged; it is not a wrong entry.
    for (wrong, reported) in [(2, &[][..]), (3, &[3][..]), (4, &[4][..])] {
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (opened, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let session = call(15, [&[]; 8]).extra;
        let (cleared, granted) = wrong_then_right(
            &root,
            &opened.doc,
            &opened.counter,
            wrong,
            &intent,
            &session,
        );
        assert_eq!(granted.code, OK);
        assert_eq!(granted.extra.as_slice(), reported, "{wrong} wrong entries");
        // Release the read grant this check produced before the next check.
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &granted.token, &[]]).code,
            OK
        );
        if wrong == 3 {
            // Wrong entries are reported again even though the hourly budget reset is not.
            let (_, again) =
                wrong_then_right(&root, &cleared.doc, &cleared.counter, 3, &intent, &session);
            assert_eq!(again.code, OK);
            assert_eq!(again.extra.as_slice(), [3]);
        }
    }
    call(6, [&[]; 8]);
}

#[test]
fn corrupt_counter_is_repaired_by_the_actual_abi_before_waiting() {
    let _serial = crate::global_c_abi_test_guard();
    for malformed_length in [false, true] {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let mut corrupted = added.counter.clone();
        if malformed_length {
            corrupted.truncate(17);
        } else {
            corrupted[20] ^= 1;
        }
        crate::storage::with_wallet(|files| files.set_test_file("attempts.bin", &corrupted))
            .unwrap();
        let now = clock();
        assert_eq!(
            call(8, [&root, &[], &[], &[], &[], &now, &[], &[]]).code,
            OK
        );
        assert_eq!(
            crate::storage::with_wallet(|files| files.counter())
                .unwrap()
                .map(|value| value.to_vec()),
            if malformed_length {
                None
            } else {
                Some(corrupted.clone())
            },
            "authenticated validate removes only structurally unreadable counters"
        );
        let delayed = call(2, [&root, &[], &[], &[], &[], &now, &[], &[1]]);
        assert_eq!(delayed.code, DELAYED);
        assert_eq!(delayed.counter.len(), 128);
        assert_eq!(delayed.token, EMPTY_TOKEN);
        // The adapter persists this returned checkpoint before showing the delay.
        let mut later = clock();
        later[16..].copy_from_slice(&vault_store::multi_wallet::FAILURE_DECAY_MS.to_be_bytes());
        let admitted = call(
            2,
            [
                &root,
                &added.doc,
                &delayed.counter,
                &[],
                &[],
                &later,
                &[],
                &[1],
            ],
        );
        assert_eq!(admitted.code, OK);
        let checked = call(
            3,
            [
                &root,
                &added.doc,
                &admitted.counter,
                b"012345",
                &[],
                &later,
                &admitted.token,
                &[],
            ],
        );
        assert_eq!(checked.code, PENDING);
        assert_eq!(
            call(
                4,
                [
                    &[],
                    &checked.doc,
                    &checked.counter,
                    &[],
                    &[],
                    &[],
                    &checked.token,
                    &[]
                ]
            )
            .code,
            OK
        );
        // The relaxation is only for auxiliary state, never a damaged custody document.
        let mut corrupt_doc = added.doc.clone();
        corrupt_doc[200] ^= 1;
        assert_eq!(
            call(
                8,
                [&root, &corrupt_doc, &corrupted, &[], &[], &now, &[], &[]]
            )
            .code,
            STORAGE
        );
    }
    call(6, [&[]; 8]);
}

#[test]
fn ambiguous_public_slots_are_refused_by_the_actual_abi_without_selection() {
    let _serial = crate::global_c_abi_test_guard();
    call(6, [&[]; 8]);
    let fixture: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../../fixtures/mobile/multi-wallet-ambiguous-public.json"
    ))
    .unwrap();
    assert_eq!(fixture["public_fixture_only"], true);
    let root = Zeroizing::new(hex::decode(fixture["root64_hex"].as_str().unwrap()).unwrap());
    let doc = hex::decode(fixture["document_hex"].as_str().unwrap()).unwrap();
    let pin = Zeroizing::new(
        fixture["public_pin"]["value"]
            .as_str()
            .unwrap()
            .as_bytes()
            .to_vec(),
    );
    let now = clock();
    let waiting = call(2, [&root, &doc, &[], &[], &[], &now, &[], &[1]]);
    assert_eq!(waiting.code, DELAYED);
    assert_eq!(waiting.counter.len(), 128);
    let mut later = clock();
    later[16..].copy_from_slice(&vault_store::multi_wallet::FAILURE_DECAY_MS.to_be_bytes());
    let reserved = call(
        2,
        [&root, &doc, &waiting.counter, &[], &[], &later, &[], &[1]],
    );
    assert_eq!(reserved.code, OK);
    let refused = call(
        3,
        [
            &root,
            &doc,
            &reserved.counter,
            &pin,
            &[],
            &later,
            &reserved.token,
            &[],
        ],
    );
    assert_eq!(refused.code, PENDING);
    assert!(refused.extra.is_empty());
    assert_eq!(refused.doc, doc);
    // Even a refused probe durably settles its reserved attempt before its outcome.
    let settled = call(
        4,
        [
            &[],
            &refused.doc,
            &refused.counter,
            &[],
            &[],
            &[],
            &refused.token,
            &[],
        ],
    );
    assert_eq!(settled.code, STORAGE);
    assert!(settled.extra.is_empty());
    assert!(selection::begin_action().is_err());
    assert_ne!(
        call(5, [&root, &doc, &[], &[], &[], &[], &[], &[]]).code,
        OK
    );
    assert_ne!(call(13, [&[]; 8]).code, OK);
    call(6, [&[]; 8]);
}

#[test]
fn abi_persists_restarted_delay_before_reporting_reboot_or_clock_rollback() {
    use std::io::Write;
    let _serial = crate::global_c_abi_test_guard();
    fn at(boot: u8, milliseconds: u64) -> [u8; 24] {
        let mut bytes = [boot; 24];
        bytes[16..].copy_from_slice(&milliseconds.to_be_bytes());
        bytes
    }
    fn persist(path: &std::path::Path, bytes: &[u8]) -> Vec<u8> {
        let temporary = path.with_extension("tmp");
        let mut file = std::fs::File::create(&temporary).unwrap();
        file.write_all(bytes).unwrap();
        file.sync_all().unwrap();
        drop(file);
        std::fs::rename(&temporary, path).unwrap();
        std::fs::File::open(path.parent().unwrap())
            .unwrap()
            .sync_all()
            .unwrap();
        std::fs::read(path).unwrap()
    }
    for (case, boot, start) in [("reboot", 2, 10), ("rollback", 1, 4)] {
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let directory =
            std::env::temp_dir().join(format!("vault-delay-{}-{case}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("attempts.bin");
        let mut disk = persist(&path, &added.counter);
        for offset in 0..5 {
            let now = at(1, 1_000 + offset);
            let reserved = call(2, [&root, &added.doc, &disk, &[], &[], &now, &[], &[1]]);
            assert_eq!(reserved.code, OK);
            disk = persist(&path, &reserved.counter);
            let checked = call(
                3,
                [
                    &root,
                    &added.doc,
                    &disk,
                    b"999999",
                    &[],
                    &now,
                    &reserved.token,
                    &[],
                ],
            );
            assert_eq!(checked.code, PENDING);
            disk = persist(&path, &checked.counter);
            let done = call(
                4,
                [&[], &checked.doc, &disk, &[], &[], &[], &checked.token, &[]],
            );
            assert_eq!(done.code, MISMATCH);
            assert_eq!(
                done.wait,
                if offset == 4 { 60_000 } else { 0 },
                "the triggering wrong PIN carries its committed remaining wait"
            );
        }
        let now = at(boot, start);
        let delayed = call(2, [&root, &added.doc, &disk, &[], &[], &now, &[], &[1]]);
        assert_eq!(delayed.code, DELAYED);
        assert_eq!(
            delayed.counter.len(),
            128,
            "{case}: changed clock checkpoint must be durably published"
        );
        disk = persist(&path, &delayed.counter);
        let now = at(boot, start + 60_000);
        let reserved = call(2, [&root, &added.doc, &disk, &[], &[], &now, &[], &[1]]);
        assert_eq!(
            reserved.code, OK,
            "{case}: waiting once must admit a new attempt"
        );
        disk = persist(&path, &reserved.counter);
        let checked = call(
            3,
            [
                &root,
                &added.doc,
                &disk,
                b"012345",
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(checked.code, PENDING);
        disk = persist(&path, &checked.counter);
        let done = call(
            4,
            [&[], &checked.doc, &disk, &[], &[], &[], &checked.token, &[]],
        );
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        std::fs::remove_dir_all(directory).unwrap();
    }
}
