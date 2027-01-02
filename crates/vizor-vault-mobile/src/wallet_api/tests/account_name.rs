use super::*;
use vizor_vault_protocol::{AccountExport, QrFrameEncoder};

fn edit_name(root: &[u8], current: &mut Reply, name: &str) {
    let staged = call(
        12,
        [
            root,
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
    *current = staged;
}

fn plain_account() -> (Zeroizing<Vec<u8>>, AccountExport) {
    let bytes = copied_native(crate::export_api::export_for_test(1));
    let Message::AccountExport(account) =
        Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, &bytes).unwrap()
    else {
        panic!("account")
    };
    (bytes, account)
}

fn record_vector(id: &str, message: Message, actual_display: &[u8]) {
    let bytes = message.encode_sensitive().unwrap();
    let session = crate::viewing_api::wallet_selection::session().unwrap();
    let generation = crate::viewing_api::snapshot()
        .unwrap()
        .generation
        .to_le_bytes();
    let projection =
        crate::viewing_api::wallet_selection::selected_display_identity(&session, &generation)
            .unwrap();
    let title = std::str::from_utf8(&projection[10..]).unwrap();
    let (value, _) = crate::display::split_display(actual_display);
    let levels = std::iter::once(value["frameSizes"].as_array().unwrap()).chain(
        value["coarserFrameSizes"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_array().unwrap()),
    );
    let mut densities = Vec::new();
    let mut carriers = Vec::new();
    for (count, frames) in [2, 4, 8].into_iter().zip(levels) {
        assert_eq!(frames.len(), count);
        let piece = bytes.len().div_ceil(count);
        let mut encoder = QrFrameEncoder::for_account_multipart(&message, piece).unwrap();
        assert_eq!(encoder.fragment_count(), count);
        carriers.push(serde_json::json!({"frames":count,"parts":(0..count).map(|_| encoder.next_frame().unwrap().to_vec()).collect::<Vec<_>>()}));
        assert!(frames.iter().all(|frame| frame.as_u64().unwrap() <= 117));
        densities.push(serde_json::json!({"frames": count, "piece_bytes": piece, "sides": frames.iter().map(|frame| frame.as_u64().unwrap()).collect::<Vec<_>>() }));
    }
    assert!(actual_display.len() <= 96 * 1024);
    assert!(value.get("walletStartHeight").is_none());
    if id.starts_with("stability-only") {
        return;
    }
    if let Ok(root) = std::env::var("VAULT_ACCOUNT_NAME_VECTORS") {
        // Only this test's explicitly public fixed BIP-39 fixture is written.
        let root = std::path::Path::new(&root);
        std::fs::create_dir_all(root).unwrap();
        std::fs::write(root.join(format!("{id}.pb")), &bytes).unwrap();
        std::fs::write(root.join(format!("{id}.display.bin")), actual_display).unwrap();
        std::fs::write(
            root.join(format!("{id}.frames.json")),
            serde_json::to_vec_pretty(&carriers).unwrap(),
        )
        .unwrap();
        std::fs::write(root.join(format!("{id}.sizes.json")), serde_json::to_vec_pretty(&serde_json::json!({"id":id,"body_bytes":bytes.len(),"display_bytes":actual_display.len(),"context_title":title,"title_bytes":title.len(),"densities":densities})).unwrap()).unwrap();
    }
}

fn assert_forms(
    root: &[u8],
    current: &mut Reply,
    expected: Option<&str>,
    hidden: Option<&str>,
    id: &str,
) {
    let (plain, account) = plain_account();
    if let Some(expected) = expected {
        assert_eq!(account.display_name.as_deref(), Some(expected));
    } else {
        let name = account
            .display_name
            .as_deref()
            .expect("every account QR carries a name");
        let (adjective, archetype) = name.split_once(' ').unwrap();
        assert!(VAULT_NAME_ADJECTIVES.contains(&adjective));
        assert!(VAULT_NAME_ARCHETYPES.contains(&archetype));
    }
    let session = crate::viewing_api::wallet_selection::session().unwrap();
    let generation = crate::viewing_api::snapshot()
        .unwrap()
        .generation
        .to_le_bytes();
    let projection =
        crate::viewing_api::wallet_selection::selected_display_identity(&session, &generation)
            .unwrap();
    let title = std::str::from_utf8(&projection[10..]).unwrap();
    assert!(
        !title.is_empty(),
        "selected context must project its native title"
    );
    if hidden.is_some() || id.contains("cleared") {
        assert_eq!(
            Some(title),
            account.display_name.as_deref(),
            "UI and QR persona must match"
        );
    } else {
        assert!(title.starts_with(account.display_name.as_deref().unwrap()));
    }
    let display = crate::display::account_bytes_display(&plain).unwrap();
    record_vector(
        &format!("{id}-plain"),
        Message::AccountExport(account.clone()),
        &display,
    );
    let (record, _) = account_qr_read(root, current);
    let selected = crate::viewing_api::snapshot().unwrap();
    let material =
        vizor_vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(&record)
            .unwrap()
            .derive_network_material(NetworkId::Testnet);
    let passphrase = hidden.map(|text| {
        vizor_vault_store::passphrase::NativePassphrase::from_utf8(Zeroizing::new(
            text.as_bytes().to_vec(),
        ))
        .unwrap()
    });
    let keys = material
        .pq_account_keys(passphrase.as_ref(), &selected.identity)
        .unwrap();
    let expected_message = Message::AccountExport(account.with_pq_keys(Some(keys)));
    let canonical = expected_message.encode_sensitive().unwrap();
    if id == "testnet-named64" {
        assert_eq!(plain.len(), 654 + 144);
        assert_eq!(canonical.len(), 768 + 144);
    }
    let actual = copied_native(unsafe {
        // SAFETY: The test-owned protected record lives for this synchronous call.
        crate::vault_custody_pq_account_qr(record.as_ptr(), record.len())
    });
    assert_eq!(
        actual.as_slice(),
        crate::display::account_bytes_display(&canonical).unwrap()
    );
    record_vector(&format!("{id}-pq"), expected_message, &actual);
}

fn open_hidden(record: &[u8], text: &str) {
    let begun = crate::vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    // Each by-value ABI call owns a zeroizing copy; retain the caller token until commit.
    // SAFETY: Immutable public fixture buffers live through each call.
    unsafe {
        assert_eq!(
            crate::vault_passphrase_context_submit(
                begun.context.clone(),
                text.as_ptr(),
                text.len(),
                text.as_ptr(),
                text.len()
            ),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                record.as_ptr(),
                record.len()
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
fn both_account_qr_forms_name_generated_and_empty_slots_and_keep_the_account_id() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut current) = open_quantum_safe_wallet();
    let (_, before) = plain_account();
    let (generated, _) = presentation_name_avatar(&call(11, [&[]; 8]).extra);
    assert_forms(
        &root,
        &mut current,
        Some(&generated),
        None,
        "testnet-generated",
    );
    edit_name(&root, &mut current, &generated);
    assert_forms(
        &root,
        &mut current,
        Some(&generated),
        None,
        "testnet-explicit-generated-text",
    );
    edit_name(&root, &mut current, "");
    assert_forms(&root, &mut current, None, None, "testnet-cleared");
    let name = "😀".repeat(16);
    edit_name(&root, &mut current, &name);
    assert_forms(&root, &mut current, Some(&name), None, "testnet-named64");
    let (_, after) = plain_account();
    assert_eq!(before.account_commitment, after.account_commitment);
    assert_eq!(before.canonical_ufvk, after.canonical_ufvk);
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn hidden_account_qrs_have_stable_personas_without_reusing_the_base_label() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut current) = open_quantum_safe_wallet();
    edit_name(&root, &mut current, "Public vault");
    for (word, id) in [
        ("", "hidden-empty"),
        ("public extra word", "hidden-nonempty"),
    ] {
        open_hidden(material().as_slice(), word);
        assert_forms(&root, &mut current, None, Some(word), id);
        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
    }
    assert_forms(
        &root,
        &mut current,
        Some("Public vault"),
        None,
        "testnet-named",
    );
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn mainnet_generated_and_named64_producers_keep_all_three_density_bounds() {
    let _serial = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra.to_vec();
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (current, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    assert_eq!(crate::selected_network(), NetworkId::Mainnet);
    let (plain, account) = plain_account();
    let (generated, _) = presentation_name_avatar(&call(11, [&[]; 8]).extra);
    assert_eq!(account.display_name.as_deref(), Some(generated.as_str()));
    record_vector(
        "mainnet-generated-plain",
        Message::AccountExport(account),
        &crate::display::account_bytes_display(&plain).unwrap(),
    );
    // Native action 12 edits the same Mainnet slot.
    let mut current = current;
    let name = "😀".repeat(16);
    edit_name(&root, &mut current, &name);
    let (plain, account) = plain_account();
    assert_eq!(account.display_name.as_deref(), Some(name.as_str()));
    assert_eq!(plain.len(), 650 + 144);
    record_vector(
        "mainnet-named64-plain",
        Message::AccountExport(account),
        &crate::display::account_bytes_display(&plain).unwrap(),
    );
    edit_name(&root, &mut current, "");
    let (plain, account) = plain_account();
    assert!(
        account
            .display_name
            .as_deref()
            .is_some_and(|name| !name.is_empty())
    );
    record_vector(
        "mainnet-cleared-plain",
        Message::AccountExport(account),
        &crate::display::account_bytes_display(&plain).unwrap(),
    );
    assert_eq!(call(6, [&[]; 8]).code, OK);
}

#[test]
fn derived_personas_are_stable_for_base_empty_and_hidden_across_both_networks() {
    let _serial = crate::global_c_abi_test_guard();
    let (root, mut current) = open_quantum_safe_wallet();
    edit_name(&root, &mut current, "");
    let mut reference = std::collections::BTreeMap::new();
    // Vault ID, fallback avatar and derived name, as Home and Settings read them.
    let mut displays = std::collections::BTreeMap::new();
    let mut assert_same_display = |context: &'static str, name: &str| {
        let session = crate::viewing_api::wallet_selection::session().unwrap();
        let generation = crate::viewing_api::snapshot()
            .unwrap()
            .generation
            .to_le_bytes();
        let display =
            crate::viewing_api::wallet_selection::selected_display_identity(&session, &generation)
                .unwrap()
                .to_vec();
        assert_eq!(&display[10..], name.as_bytes());
        assert_eq!(displays.entry(context).or_insert(display.clone()), &display);
    };
    for network in [NetworkId::Testnet, NetworkId::Mainnet, NetworkId::Testnet] {
        if crate::selected_network() != network {
            let switch =
                crate::viewing_api::network::begin_with_verified_fixture(network as u32, &[1; 32]);
            assert_eq!(switch.status, VaultNativeStatus::Ok);
            if switch.requires_read != 0 {
                let record = material();
                // Keep the caller token for commit; the ABI owns and clears this copy.
                // SAFETY: The fixed public record remains live for the call.
                assert_eq!(
                    unsafe {
                        crate::vault_network_switch_prepare(
                            switch.token.clone(),
                            record.as_ptr(),
                            record.len(),
                        )
                    },
                    VaultNativeStatus::Ok
                );
            }
            assert_eq!(
                crate::vault_network_switch_commit(switch.token),
                VaultNativeStatus::Ok
            );
        }
        let (_, account) = plain_account();
        let name = account.display_name.as_deref().unwrap().to_owned();
        assert_same_display("base-empty", &name);
        if let Some(before) = reference.get("base-empty") {
            assert_eq!(&name, before);
        } else {
            reference.insert("base-empty", name);
        }
        for word in ["", "public extra word"] {
            let stored_document = current.doc.clone();
            open_hidden(material().as_slice(), word);
            let (_, first) = plain_account();
            let (_, second) = plain_account();
            assert_eq!(first.display_name, second.display_name);
            let name = first.display_name.as_deref().unwrap().to_owned();
            assert_same_display(word, &name);
            if let Some(before) = reference.get(word) {
                assert_eq!(&name, before);
            } else {
                reference.insert(word, name);
            }
            if network == NetworkId::Testnet {
                assert_forms(
                    &root,
                    &mut current,
                    first.display_name.as_deref(),
                    Some(word),
                    "stability-only",
                );
            }
            let close = crate::vault_passphrase_context_close_begin();
            assert_eq!(close.status, VaultNativeStatus::Ok);
            assert_eq!(
                crate::vault_passphrase_context_close_commit(close.close),
                VaultNativeStatus::Ok
            );
            assert_eq!(stored_document, current.doc);
        }
    }
    assert_eq!(reference.get("base-empty"), reference.get("")); // same seed/fingerprint, no context-origin distinguisher
    assert_eq!(call(6, [&[]; 8]).code, OK);
}
