use super::*;
use vizor_vault_store::{native_vault::VaultDraft, passphrase::NativePassphrase};

fn material(last_word: u16) -> VaultMaterial {
    let mut words = Zeroizing::new(vec![0; vizor_vault_store::native_vault::WORD_COUNT]);
    words[23] = last_word;
    let draft = VaultDraft::restore_for_network(words.as_slice(), selected_network()).unwrap();

    draft.complete_restore().unwrap()
}

fn generated_material() -> VaultMaterial {
    let draft = VaultDraft::generate_for_network(selected_network()).unwrap();
    let words = draft.word_indices().unwrap();

    VaultDraft::restore_for_network(words.as_slice(), selected_network())
        .unwrap()
        .complete_restore()
        .unwrap()
}

fn select_vault(
    material: VaultMaterial,
    origin: vizor_vault_store::multi_wallet::SetupOrigin,
    month: Option<&str>,
) {
    use crate::viewing_api::wallet_selection as selection;
    use vizor_vault_store::multi_wallet::*;
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let clock = Clock {
        boot: [1; 16],
        milliseconds: 0,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), clock);
    let mut plain = WalletPlaintext::from_material(material, "Public fixture", 0).unwrap();
    plain.set_setup(origin, month).unwrap();
    let pin = Passcode::from_digits(b"123456").unwrap();
    let reserved = budget.begin(AttemptKind::Duplicate, clock, &root).unwrap();
    let persisted = reserved.checkpoint().to_vec();
    let mut attempt = budget.acknowledge_reserved(reserved, &persisted).unwrap();
    document.add(&pin, plain, &mut attempt).unwrap();
    budget.complete(attempt, clock).unwrap();
    let write = document.prepare_write(&root).unwrap();
    let stored = write.bytes().to_vec();
    let committed = write.acknowledge(&stored).unwrap();
    let reserved = budget.begin(AttemptKind::Unlock, clock, &root).unwrap();
    let persisted = reserved.checkpoint().to_vec();
    let mut attempt = budget.acknowledge_reserved(reserved, &persisted).unwrap();
    let opened = document.unlock(&pin, &mut attempt).unwrap();
    budget.complete(attempt, clock).unwrap();
    let switch = selection::begin_switch().unwrap();
    assert_eq!(
        selection::commit_switch(switch, opened, &committed),
        VaultNativeStatus::Ok
    );
}

fn select_restored(material: VaultMaterial) {
    use vizor_vault_store::multi_wallet::SetupOrigin;
    select_vault(material, SetupOrigin::Restored, Some("2026-11"));
}

// Disclosure needs selected-slot metadata even though it still reads no
// seed. These tests therefore install a real native slot, not a bare view.
fn select_stored_payload(payload: &[u8]) {
    let material =
        vizor_vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(payload)
            .unwrap()
            .derive_network_material(selected_network());
    select_restored(material);
}

#[test]
fn account_disclosure_without_a_selected_slot_fails_instead_of_omitting_a_name() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = material(102).protected_payload().unwrap();
    crate::install_viewing_for_test(payload.as_slice());
    let refused = export_for_test(ACCOUNT_EXPORT_KIND);
    assert_eq!(refused.status, VaultNativeStatus::ViewingUnavailable);
    assert!(refused.response.data.is_null());
}

#[test]
fn the_account_says_nothing_about_when_the_vault_was_set_up() {
    use vizor_vault_store::multi_wallet::SetupOrigin::*;
    let _guard = crate::global_c_abi_test_guard();
    let expected = Message::AccountExport(
        material(102)
            .account_export()
            .unwrap()
            .with_display_name(Some("Public fixture".to_owned()))
            .unwrap(),
    )
    .encode_zeroizing()
    .unwrap();
    for (origin, month) in [
        (Created, Some("2026-11")),
        (Restored, Some("2026-11")),
        (Unknown, None),
    ] {
        select_vault(material(102), origin, month);
        assert_eq!(
            copied(export_for_test(ACCOUNT_EXPORT_KIND)).as_slice(),
            expected.as_slice()
        );
        assert_eq!(
            crate::viewing_api::wallet_selection::lock(),
            VaultNativeStatus::Ok
        );
    }
}

#[test]
fn account_exports_omit_start_height_on_testnet_and_hidden_vaults() {
    use crate::viewing_api::wallet_selection as selection;
    use vizor_vault_store::multi_wallet::SetupOrigin::*;
    let _guard = crate::global_c_abi_test_guard();
    for (origin, month) in [
        (Created, Some("2026-11")),
        (Restored, Some("2026-11")),
        (Unknown, None),
    ] {
        select_vault(material(102), origin, month);
        let payload = material(102).protected_payload().unwrap();
        if selected_network() != NetworkId::Testnet {
            let generation = [1u8; 32];
            // SAFETY: All fixture buffers remain live for each bounded call.
            assert_eq!(
                unsafe { crate::vault_network_bind_current(generation.as_ptr(), 32) },
                VaultNativeStatus::Ok
            );
            let switch = crate::network_api::begin_with_verified_fixture(2, &generation);
            assert_eq!(switch.status, VaultNativeStatus::Ok);
            assert_eq!(
                unsafe {
                    crate::vault_network_switch_prepare(
                        switch.token.clone(),
                        payload.as_ptr(),
                        payload.len(),
                    )
                },
                VaultNativeStatus::Ok
            );
            assert_eq!(
                crate::vault_network_switch_commit(switch.token),
                VaultNativeStatus::Ok
            );
        }
        assert_eq!(selected_network(), NetworkId::Testnet);
        let Message::AccountExport(account) = decode(1) else {
            panic!("account")
        };
        let display = crate::display::account_display(&hex::encode(
            Message::AccountExport(account).encode_zeroizing().unwrap(),
        ))
        .unwrap();
        let (receipt, _) = crate::display::split_display(&display);
        assert!(receipt.get("walletStartHeight").is_none());
        // Product custody remains a Mainnet record after selecting Testnet.
        let mut words = [0u16; vizor_vault_store::native_vault::WORD_COUNT];
        words[23] = 102;
        let payload = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet)
            .unwrap()
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap();
        open_hidden(
            payload.as_slice(),
            b"public hidden fixture",
            b"public hidden fixture",
        );
        let Message::AccountExport(account) = decode(1) else {
            panic!("hidden")
        };
        let display = crate::display::account_display(&hex::encode(
            Message::AccountExport(account).encode_zeroizing().unwrap(),
        ))
        .unwrap();
        let (receipt, _) = crate::display::split_display(&display);
        assert!(receipt.get("walletStartHeight").is_none());
        assert_eq!(selection::lock(), VaultNativeStatus::Ok);
    }
}

#[test]
fn an_export_lease_does_not_survive_lock() {
    let _guard = crate::global_c_abi_test_guard();
    select_restored(material(102));
    let intent = [0x71; 32];
    // SAFETY: This immutable public intent remains readable for the call.
    let started = unsafe { vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::viewing_api::wallet_selection::lock(),
        VaultNativeStatus::Ok
    );
    let late = vault_custody_export_finish(started.lease);
    assert_ne!(late.status, VaultNativeStatus::Ok);
    assert!(late.response.data.is_null());
}

#[test]
fn wallet_switch_without_lock_exports_only_the_new_wallet() {
    let _guard = crate::global_c_abi_test_guard();
    select_restored(material(102));
    let Message::AccountExport(first) = decode(ACCOUNT_EXPORT_KIND) else {
        panic!("first account")
    };
    select_restored(generated_material());
    let Message::AccountExport(second) = decode(ACCOUNT_EXPORT_KIND) else {
        panic!("second account")
    };
    assert_ne!(second.account_commitment, first.account_commitment);
}

#[test]
fn export_lease_blocks_hidden_open_and_restores_the_same_base_after_close() {
    let _guard = crate::global_c_abi_test_guard();
    select_restored(material(102));
    let intent = [0x72; EXPORT_INTENT_BYTES];
    // SAFETY: This immutable public intent remains readable for the call.
    let started =
        unsafe { vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
    assert_eq!(started.status, VaultNativeStatus::Ok);

    let hidden = vault_passphrase_context_begin();
    assert_eq!(hidden.status, VaultNativeStatus::Pending);
    authorize_account_for_test(&started.lease);
    let bytes = copied(vault_custody_export_finish(started.lease.clone()));
    let Message::AccountExport(base) =
        Message::decode_for_kind(MessageKind::Account, bytes.as_slice()).unwrap()
    else {
        panic!("base account")
    };

    // The pending open was not admitted while export owned the base. Once
    // it drains, exercise a real hidden open/close and reject lease reuse.
    let payload = material(102).protected_payload().unwrap();
    open_hidden(payload.as_slice(), b"public fixture", b"public fixture");
    let Message::AccountExport(hidden) = decode(ACCOUNT_EXPORT_KIND) else {
        panic!("hidden account")
    };
    assert_ne!(hidden.account_commitment, base.account_commitment);
    let late = vault_custody_export_finish(started.lease);
    assert_ne!(late.status, VaultNativeStatus::Ok);
    assert!(late.response.data.is_null());
    let closing = vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::Ok
    );
    let Message::AccountExport(restored_base) = decode(ACCOUNT_EXPORT_KIND) else {
        panic!("restored base account")
    };
    assert!(restored_base.same_account_and_fingerprint(&base));
}

#[test]
fn selected_wallet_rejects_a_foreign_legacy_viewing_install() {
    let _guard = crate::global_c_abi_test_guard();
    select_restored(material(102));
    let foreign = generated_material().protected_payload().unwrap();
    let install = vault_viewing_install_begin();
    assert_eq!(install.status, VaultNativeStatus::Ok);
    assert_eq!(
        // SAFETY: The immutable fixture payload remains readable for this call.
        unsafe {
            crate::vault_custody_viewing_install_prepare(
                install.install.clone(),
                foreign.as_ptr(),
                foreign.len(),
            )
        },
        VaultNativeStatus::BindingMismatch
    );
    assert_eq!(
        vault_viewing_install_cancel(install.install),
        VaultNativeStatus::ViewingStale
    );
    let replacement = vault_viewing_install_begin();
    assert_eq!(replacement.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_viewing_install_cancel(replacement.install),
        VaultNativeStatus::Ok
    );
}

fn copied(result: VaultNativeFinishResult) -> Zeroizing<Vec<u8>> {
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert!(!result.response.data.is_null());
    let bytes = Zeroizing::new(
        // SAFETY: The Rust-owned result remains live until freed below.
        unsafe { std::slice::from_raw_parts(result.response.data, result.response.len) }.to_vec(),
    );
    // SAFETY: Every successful result is freed exactly once.
    unsafe { vault_mobile_free(result.response) };
    bytes
}

fn submit(context: VaultNativeToken, first: &[u8], confirmation: &[u8]) {
    assert_eq!(
        // SAFETY: Both test-owned entries remain readable for this call.
        unsafe {
            vault_passphrase_context_submit(
                context,
                first.as_ptr(),
                first.len(),
                confirmation.as_ptr(),
                confirmation.len(),
            )
        },
        VaultNativeStatus::Ok
    );
}

fn open_hidden(payload: &[u8], first: &[u8], confirmation: &[u8]) -> VaultNativeToken {
    let begun = vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    submit(begun.context.clone(), first, confirmation);
    assert_eq!(
        // SAFETY: The test-owned record remains readable for this call.
        unsafe {
            vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                payload.as_ptr(),
                payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_passphrase_context_commit(begun.context.clone()),
        VaultNativeStatus::Ok
    );
    begun.context
}

fn decode(kind: u32) -> Message {
    Message::decode_for_kind(
        MessageKind::Account,
        copied(export_for_test(kind)).as_slice(),
    )
    .unwrap()
}

#[test]
fn testnet_receive_disclosure_is_an_address_of_the_switched_key() {
    let _guard = crate::global_c_abi_test_guard();
    select_restored(material(102));
    let payload = material(102).protected_payload().unwrap();
    let generation = [1u8; 32];
    // SAFETY: All fixture buffers remain live for each bounded call.
    assert_eq!(
        unsafe { crate::vault_network_bind_current(generation.as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let switch = crate::network_api::begin_with_verified_fixture(2, &generation);
    assert_eq!(switch.status, VaultNativeStatus::Ok);
    assert_eq!(
        unsafe {
            crate::vault_network_switch_prepare(
                switch.token.clone(),
                payload.as_ptr(),
                payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_network_switch_commit(switch.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(selected_network(), NetworkId::Testnet);
    let selected = viewing_api::snapshot().unwrap();
    let account = selected.identity.signing_account().account_context();
    let bytes = copied(export_for_test(RECEIVE_ADDRESS_EXPORT_KIND));
    let (display, _) = crate::display::split_display(&bytes);
    assert_eq!(display["network"], "testnet");
    let address = display["address"].as_str().unwrap();
    let owner =
        vizor_vault_core::address_check::verify_address(account, address, |_| true).unwrap();
    assert_eq!(
        owner.verdict(),
        vizor_vault_core::address_check::AddressVerdict::OwnedReceive
    );
    // Only the switched key receives, as on Mainnet.
    assert_eq!(
        owner.evidence().orchard_keys,
        vizor_vault_core::address_check::OrchardKeys::Switched
    );
}

#[test]
fn receive_disclosure_uses_the_selected_viewing_context_and_plain_qr() {
    let _guard = crate::global_c_abi_test_guard();
    let network = selected_network();
    assert_ne!(
        export_for_test(RECEIVE_ADDRESS_EXPORT_KIND).status,
        VaultNativeStatus::Ok
    );
    select_restored(material(102));
    let selected = viewing_api::snapshot().unwrap();
    let account = selected.identity.signing_account().account_context();
    let mut addresses = Vec::new();
    for _ in 0..2 {
        let bytes = copied(export_for_test(RECEIVE_ADDRESS_EXPORT_KIND));
        let (display, mut packed) = crate::display::split_display(&bytes);
        assert_eq!(display["kind"], "receiveAddress");
        assert_eq!(
            display["network"],
            if network == NetworkId::Mainnet {
                "mainnet"
            } else {
                "testnet"
            }
        );
        let address = display["address"].as_str().unwrap();
        let owner =
            vizor_vault_core::address_check::verify_address(account, address, |_| true).unwrap();
        assert_eq!(
            owner.verdict(),
            vizor_vault_core::address_check::AddressVerdict::OwnedReceive
        );
        // Only the switched key receives, whichever network is selected.
        assert_eq!(
            owner.evidence().orchard_keys,
            vizor_vault_core::address_check::OrchardKeys::Switched
        );
        assert_ne!(address, account.orchard_receive_address([0; 11]));
        for entry in [&display, &display["quantumSafe"]] {
            let qr = qrcode::QrCode::with_error_correction_level(
                entry["address"].as_str().unwrap().as_bytes(),
                qrcode::EcLevel::M,
            )
            .unwrap();
            assert_eq!(entry["frameSize"], qr.width());
            let (modules, tail) = packed.split_at((qr.width() * qr.width()).div_ceil(8));
            assert_eq!(modules.last().unwrap() & 0x7f, 0);
            assert!(
                qr.into_colors()
                    .iter()
                    .enumerate()
                    .all(|(i, color)| (*color == qrcode::Color::Dark)
                        == (modules[i / 8] & (0x80 >> (i % 8)) != 0))
            );
            packed = tail;
        }
        assert!(packed.is_empty());
        addresses.push(address.to_owned());
    }
    assert_ne!(addresses[0], addresses[1]);
    assert_eq!(
        vizor_vault_core::address_check::verify_address(account, &addresses[0], |_| true)
            .unwrap()
            .verdict(),
        vizor_vault_core::address_check::AddressVerdict::OwnedReceive
    );
    assert_eq!(viewing_api::wallet_selection::lock(), VaultNativeStatus::Ok);
    assert_ne!(
        export_for_test(RECEIVE_ADDRESS_EXPORT_KIND).status,
        VaultNativeStatus::Ok
    );
}

#[test]
fn selected_base_and_nfkd_hidden_export_the_current_account() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(crate::one_time_policy::POLICY.set(1), VaultNativeStatus::Ok);
    let vault = material(102);
    let payload = vault.protected_payload().unwrap();
    select_stored_payload(payload.as_slice());

    let Message::AccountExport(base) = decode(ACCOUNT_EXPORT_KIND) else {
        panic!("kind 1 account export")
    };

    let context = open_hidden(payload.as_slice(), "Café".as_bytes(), b"Cafe\xcc\x81");
    let passphrase = NativePassphrase::from_utf8("Café".as_bytes().to_vec().into()).unwrap();
    let expected = vault.account_export_with_passphrase(&passphrase).unwrap();
    let Message::AccountExport(hidden) = decode(ACCOUNT_EXPORT_KIND) else {
        panic!("hidden kind 1 account export")
    };

    assert_eq!(hidden.account_commitment, expected.account_commitment);
    assert_eq!(hidden.canonical_ufvk, expected.canonical_ufvk);
    assert_ne!(hidden.account_commitment, base.account_commitment);

    let closing = vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_passphrase_context_cancel(context),
        VaultNativeStatus::ViewingStale
    );
}

#[test]
fn empty_hidden_is_explicitly_selected_and_never_falls_back() {
    let _guard = crate::global_c_abi_test_guard();
    let vault = material(102);
    let payload = vault.protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    let Message::AccountExport(base) = decode(ACCOUNT_EXPORT_KIND) else {
        panic!("base export")
    };
    open_hidden(payload.as_slice(), b"", b"");
    assert_eq!(vault_passphrase_context_status().kind, 2);
    let Message::AccountExport(hidden) = decode(ACCOUNT_EXPORT_KIND) else {
        panic!("empty hidden export")
    };
    assert!(hidden.same_account_and_fingerprint(&base));
}

#[test]
fn begin_validates_ready_kind_intent_exclusivity_and_exact_cancel() {
    let _guard = crate::global_c_abi_test_guard();
    let intent = [0x31; EXPORT_INTENT_BYTES];
    let invalid = unsafe {
        vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len() - 1)
    };
    assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
    assert_eq!(invalid.lease.bytes, [0; HANDLE_BYTES]);
    let invalid = unsafe { vault_custody_export_begin(17, intent.as_ptr(), intent.len()) };
    assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
    let unavailable =
        unsafe { vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
    assert_eq!(unavailable.status, VaultNativeStatus::ViewingUnavailable);

    let payload = material(102).protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    let begun =
        unsafe { vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    native_api::with_owner(|owner| {
        let SessionState::ExportAuthorizing(value) = &owner.state else {
            panic!("export authorizing")
        };
        assert_eq!(value.kind, ExportKind::Account);
        assert_eq!(*value.intent, intent);
    })
    .unwrap();
    for unsupported in [3, 6] {
        let refused =
            unsafe { vault_custody_export_begin(unsupported, intent.as_ptr(), intent.len()) };
        assert_eq!(refused.status, VaultNativeStatus::InvalidInput);
    }
    let mut stale = begun.lease.clone();
    stale.bytes[0] ^= 1;
    assert_eq!(
        vault_custody_export_cancel(stale),
        VaultNativeStatus::InvalidLease
    );
    assert_eq!(
        vault_custody_export_cancel(begun.lease.clone()),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_custody_export_cancel(begun.lease),
        VaultNativeStatus::InvalidLease
    );
}

#[test]
fn account_verification_cannot_follow_cancelled_or_hidden_successor_owner() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = material(102).protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    open_hidden(payload.as_slice(), b"first hidden", b"first hidden");
    let intent = [0x64; EXPORT_INTENT_BYTES];
    // SAFETY: The fixed public intent is readable for these synchronous calls.
    let first =
        unsafe { vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
    let proof = capture_account_authorization(&first.lease.bytes).unwrap();
    assert_eq!(
        vault_custody_export_cancel(first.lease),
        VaultNativeStatus::Ok
    );
    let closing = vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::Ok
    );
    open_hidden(payload.as_slice(), b"second hidden", b"second hidden");
    // SAFETY: The same fixed public intent remains readable for this call.
    let second =
        unsafe { vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
    assert_eq!(second.status, VaultNativeStatus::Ok);
    assert_eq!(
        authorize_account(proof),
        Err(VaultNativeStatus::InvalidLease)
    );
    assert_eq!(
        vault_custody_export_finish(second.lease.clone()).status,
        VaultNativeStatus::InvalidLease
    );
    authorize_account_for_test(&second.lease);
    let bytes = copied(vault_custody_export_finish(second.lease));
    assert!(!bytes.is_empty());
}

#[test]
fn account_verification_keeps_a_finite_action_budget_and_rejects_late_authorization() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = material(102).protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    let intent = [0x65; EXPORT_INTENT_BYTES];
    // SAFETY: The fixed public intent is readable for this call.
    let begun =
        unsafe { vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
    let before = Instant::now();
    let mut proof = capture_account_authorization(&begun.lease.bytes).unwrap();
    assert!(proof.deadline() > before);
    assert!(proof.deadline() <= Instant::now() + SESSION_TIMEOUT);
    proof.deadline = Instant::now() - Duration::from_secs(1);
    assert_eq!(authorize_account(proof), Err(VaultNativeStatus::Expired));
    assert_eq!(
        vault_custody_export_finish(begun.lease.clone()).status,
        VaultNativeStatus::InvalidLease
    );
    let proof = capture_account_authorization(&begun.lease.bytes).unwrap();
    authorize_account(proof).unwrap();
    let result = vault_custody_export_finish(begun.lease);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    // SAFETY: The exact one-use result owns this returned allocation.
    unsafe { vault_mobile_free(result.response) };
}

#[test]
fn account_release_deadline_retires_only_the_expired_disclosure() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = material(102).protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    let intent = [0x65; EXPORT_INTENT_BYTES];
    let start = || {
        // SAFETY: The fixed public intent remains readable for this call.
        let begun = unsafe {
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
        };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let proof = capture_account_authorization(&begun.lease.bytes).unwrap();
        let deadline = proof.deadline();
        authorize_account(proof).unwrap();
        (begun.lease, deadline)
    };
    let (lease, deadline) = start();
    RELEASE_TIME.set(Some(deadline));
    let late = vault_custody_export_finish(lease.clone());
    RELEASE_TIME.set(None);
    assert_eq!(late.status, VaultNativeStatus::Expired);
    assert!(late.response.data.is_null());
    assert_eq!(late.response.len, 0);
    let (next, _) = start();
    assert_eq!(
        vault_custody_export_finish(lease).status,
        VaultNativeStatus::InvalidLease
    );
    assert!(!copied(vault_custody_export_finish(next)).is_empty());
}

#[test]
fn finish_is_one_use_without_accepting_protected_material() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = material(102).protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    drop(payload);
    let intent = [0x44; EXPORT_INTENT_BYTES];
    let begun =
        unsafe { vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
    authorize_account_for_test(&begun.lease);
    let bytes = copied(vault_custody_export_finish(begun.lease.clone()));
    assert!(matches!(
        Message::decode_for_kind(MessageKind::Account, &bytes).unwrap(),
        Message::AccountExport(_)
    ));
    let retry = vault_custody_export_finish(begun.lease);
    assert_eq!(retry.status, VaultNativeStatus::InvalidLease);
    assert!(retry.response.data.is_null());
}

#[test]
fn hidden_export_cannot_fall_back_after_the_selected_context_closes() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = material(102).protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    open_hidden(payload.as_slice(), b"hidden", b"hidden");
    drop(payload);
    let intent = [0x45; EXPORT_INTENT_BYTES];
    let begun =
        unsafe { vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
    let closing = vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::Ok
    );
    let rejected = vault_custody_export_finish(begun.lease);
    assert_ne!(rejected.status, VaultNativeStatus::Ok);
    assert!(rejected.response.data.is_null());
    assert_eq!(rejected.response.len, 0);
}

#[test]
fn a_pending_account_disclosure_blocks_network_activation() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = material(102).protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    let intent = [0x46; 32];
    let begun = unsafe { vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let before = crate::network_api::vault_network_state();
    let target = if before.network == 1 { 2 } else { 1 };
    let rejected = unsafe {
        crate::network_api::vault_network_switch_begin(
            target,
            [1u8; 32].as_ptr(),
            32,
            std::ptr::null(),
            0,
        )
    };
    assert_eq!(rejected.status, VaultNativeStatus::Pending);
    assert_eq!(
        crate::network_api::vault_network_state().epoch,
        before.epoch
    );
    assert_eq!(
        crate::network_api::vault_network_state().network,
        before.network
    );
    assert_eq!(
        vault_custody_export_cancel(begun.lease),
        VaultNativeStatus::Ok
    );
}

#[test]
fn cancelled_export_cannot_publish_or_reuse_its_lease() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = material(102).protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    let intent = [0x55; EXPORT_INTENT_BYTES];
    let begun =
        unsafe { vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
    assert_eq!(
        vault_custody_export_cancel(begun.lease.clone()),
        VaultNativeStatus::Ok
    );
    let expired = vault_custody_export_finish(begun.lease.clone());
    assert_eq!(expired.status, VaultNativeStatus::InvalidLease);
    assert!(expired.response.data.is_null());
    assert_eq!(
        vault_custody_export_cancel(begun.lease),
        VaultNativeStatus::InvalidLease
    );
}

#[test]
fn in_flight_cancel_blocks_publication_and_drains_hidden_before_cleanup() {
    let _guard = crate::global_c_abi_test_guard();
    let vault = material(102);
    let payload = vault.protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    open_hidden(payload.as_slice(), b"hidden", b"hidden");
    let intent = [0x66; EXPORT_INTENT_BYTES];
    let begun =
        unsafe { vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    authorize_account_for_test(&begun.lease);
    let (authorization, kind) = take_authorization(&begun.lease).unwrap();
    assert_eq!(kind, ExportKind::Account);
    assert_eq!(
        vault_custody_export_cancel(begun.lease),
        VaultNativeStatus::Ok
    );

    let closing = vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close.clone()),
        VaultNativeStatus::Pending
    );
    let publication =
        viewing_api::publish_selected_disclosure(authorization.viewing(), |owner, current| {
            assert!(!current);
            assert!(matches!(owner.state, SessionState::Idle));
            Err::<(), _>(VaultNativeStatus::ViewingStale)
        })
        .unwrap();
    assert_eq!(publication, Err(VaultNativeStatus::ViewingStale));
    drop(authorization);
    assert_eq!(
        vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::Ok
    );
}

#[test]
fn full_invalidation_waits_for_base_export_worker_and_preserves_replacement() {
    let _guard = crate::global_c_abi_test_guard();
    let payload = material(102).protected_payload().unwrap();
    select_stored_payload(payload.as_slice());
    let first_intent = [0x71; EXPORT_INTENT_BYTES];
    let first = unsafe {
        vault_custody_export_begin(
            ACCOUNT_EXPORT_KIND,
            first_intent.as_ptr(),
            first_intent.len(),
        )
    };
    authorize_account_for_test(&first.lease);
    let (authorization, _) = take_authorization(&first.lease).unwrap();
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Pending);
    assert_eq!(
        vault_viewing_status(),
        VaultNativeStatus::ViewingUnavailable
    );
    assert_eq!(
        vault_custody_export_cancel(first.lease.clone()),
        VaultNativeStatus::InvalidLease
    );
    drop(authorization);
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);

    select_stored_payload(payload.as_slice());
    let replacement_intent = [0x72; EXPORT_INTENT_BYTES];
    let replacement = unsafe {
        vault_custody_export_begin(
            ACCOUNT_EXPORT_KIND,
            replacement_intent.as_ptr(),
            replacement_intent.len(),
        )
    };
    assert_eq!(replacement.status, VaultNativeStatus::Ok);
    assert_ne!(replacement.lease.bytes, first.lease.bytes);
    assert_eq!(
        vault_custody_export_cancel(first.lease),
        VaultNativeStatus::InvalidLease
    );
    assert_eq!(
        vault_custody_export_cancel(replacement.lease),
        VaultNativeStatus::Ok
    );
}
