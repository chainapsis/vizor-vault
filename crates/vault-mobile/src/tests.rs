use super::*;

fn account_for(network: NetworkId) -> vault_protocol::AccountExport {
    use vault_store::native_vault::{VaultDraft, WORD_COUNT};
    let mut words = [0; WORD_COUNT];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network).unwrap();

    draft.complete_restore().unwrap().account_export().unwrap()
}

pub(crate) fn selected_vault_wires() -> &'static (Vec<u8>, Vec<u8>) {
    static WIRES: OnceLock<(Vec<u8>, Vec<u8>)> = OnceLock::new();
    WIRES.get_or_init(|| match selected_network() {
        NetworkId::Testnet => (
            include_bytes!("../../../fixtures/native-vault/account-export.cbor").to_vec(),
            include_bytes!("../../../fixtures/native-vault/request.cbor").to_vec(),
        ),
        NetworkId::Mainnet => {
            let account = account_for(NetworkId::Mainnet);
            let fixture =
                vault_test_host::fixture::build_vault_fixture_for_network(NetworkId::Mainnet)
                    .unwrap();
            assert_eq!(account.canonical_ufvk, fixture.account_ufvk);
            let request = vault_protocol::SigningRequest::new(
                vault_protocol::RequestId::new([0x6d; 32]),
                NetworkId::Mainnet,
                account.account_commitment,
                fixture.signer_pczt,
            )
            .unwrap();
            (
                Message::AccountExport(account).encode().unwrap(),
                vault_test_host::round_fixture::single_request(request)
                    .unwrap()
                    .encode()
                    .unwrap(),
            )
        }
    })
}

#[test]
fn shared_reset_rejects_retired_commands_and_preserves_a_live_round() {
    let _serial = global_c_abi_test_guard();
    let parsed =
        |input: &[u8]| serde_json::from_slice::<serde_json::Value>(&reset_bytes(input)).unwrap();
    for command in [
        "open",
        "scanbegin",
        "scanframe",
        "review",
        "cancel",
        "displayaccount",
    ] {
        let input = format!(r#"{{"op":"{command}"}}"#);
        assert_eq!(parsed(input.as_bytes())["error"], "invalid_json");
    }
    assert_eq!(
        parsed(br#"{"op":"reset","extra":true}"#)["error"],
        "invalid_json"
    );
    assert_eq!(parsed(br#"{"op":"reset"}"#)["ok"], true);
    let mut words = [0; 24];
    words[23] = 102;
    let material =
        vault_store::native_vault::VaultDraft::restore_for_network(&words, selected_network())
            .unwrap()
            .complete_restore()
            .unwrap();
    install_viewing_for_test(material.protected_payload().unwrap().as_slice());
    let scan = vault_custody_round_scan_begin();
    assert_eq!(scan.status, VaultNativeStatus::Ok);
    assert_eq!(parsed(br#"{"op":"reset"}"#)["error"], "session_pending");
    assert_eq!(
        vault_round_scan_status(scan.scan.clone()).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_round_cancel_intake(scan.scan), VaultNativeStatus::Ok);
    assert_eq!(vault_viewing_status(), VaultNativeStatus::Ok);
}

#[test]
fn retired_flat_entry_points_are_absent_from_the_public_header() {
    let header = include_str!("../include/vault_mobile.h");
    for symbol in [
        "vault_request_profile(",
        "vault_native_begin(",
        "vault_native_begin_independent_batch(",
        "vault_native_status(",
        "vault_native_rollback(",
        "vault_native_abort(",
        "vault_native_finish(",
        "vault_native_render_response(",
        "vault_spend_",
        "vault_custody_spend_",
        "vault_custody_independent_batch_review(",
        "vault_custody_begin_review_scan(",
        "vault_custody_begin_multiple_recipient_review_scan(",
        "vault_custody_begin_independent_batch_review_scan(",
    ] {
        assert!(!header.contains(symbol), "retired symbol remains: {symbol}");
    }
}
thread_local! {
    static OUTPUT_SOURCE_DROPS: std::cell::Cell<(usize, usize)> = const {
        std::cell::Cell::new((0, 0))
    };
}

pub(super) fn record_output_source_drop(cleared: bool) {
    OUTPUT_SOURCE_DROPS.with(|counts| {
        let (drops, uncleared) = counts.get();
        counts.set((drops + 1, uncleared + usize::from(!cleared)));
    });
}

use serde_json::{Value, json};

#[test]
fn owned_output_source_is_erased_before_spare_capacity_is_released() {
    let mut source = Vec::with_capacity(128);
    source.extend_from_slice(&[0x53; 32]);
    let original = source.as_ptr();
    OUTPUT_SOURCE_DROPS.with(|counts| counts.set((0, 0)));
    let output = into_buffer(source);
    assert_eq!(output.len, 32);
    // The original allocation must remain owned until the exact box exists.
    assert_ne!(output.data.cast_const(), original);
    // SAFETY: This is the live allocation returned by into_buffer above.
    assert_eq!(
        unsafe { std::slice::from_raw_parts(output.data, output.len) },
        &[0x53; 32]
    );
    OUTPUT_SOURCE_DROPS.with(|counts| assert_eq!(counts.get(), (1, 0)));
    // SAFETY: The unchanged allocation is returned exactly once.
    unsafe { vault_mobile_free(output) };
}

#[test]
fn owned_output_source_is_erased_when_output_is_rejected() {
    for source in [Vec::with_capacity(64), vec![0x53; MAX_OUTPUT_BYTES + 1]] {
        OUTPUT_SOURCE_DROPS.with(|counts| counts.set((0, 0)));
        let output = into_buffer(source);
        assert!(output.data.is_null());
        assert_eq!(output.len, 0);
        OUTPUT_SOURCE_DROPS.with(|counts| assert_eq!(counts.get(), (1, 0)));
    }
}

#[test]
fn owned_output_exact_allocation_is_transferred_without_copying() {
    let source = vec![0x53; 32];
    assert_eq!(source.len(), source.capacity());
    let original = source.as_ptr();
    let output = into_buffer(source);
    assert_eq!(output.data.cast_const(), original);
    assert_eq!(output.len, 32);
    // SAFETY: The unchanged allocation is returned exactly once.
    unsafe { vault_mobile_free(output) };
}

#[test]
fn runtime_network_defaults_to_mainnet() {
    let _guard = global_c_abi_test_guard();
    assert_eq!(vault_signer_network(), NetworkId::Mainnet as u32);
}

#[test]
fn supported_network_upgrade_metadata_is_public_owned_and_read_only() {
    let _guard = lock_process_owner_for_test();
    let before = vault_network_state();
    let output = vault_supported_network_upgrade_name();
    assert!(!output.data.is_null() && output.len > 0 && output.len <= 80);
    // SAFETY: This is the unchanged live allocation returned above.
    let bytes = unsafe { std::slice::from_raw_parts(output.data, output.len) };
    assert_eq!(
        bytes,
        vault_core::SupportedConsensusBranch::latest()
            .display_name()
            .as_bytes()
    );
    assert!(bytes.iter().all(|byte| (32..=126).contains(byte)));
    // SAFETY: Return the exact allocation once; no borrow is used afterward.
    unsafe { vault_mobile_free(output) };
    let after = vault_network_state();
    assert_eq!(
        (before.status, before.network, before.epoch),
        (after.status, after.network, after.epoch)
    );
    assert_eq!(VaultNativeStatus::UnsupportedRequest as u32, 22);
    assert_eq!(VaultNativeStatus::UnsupportedVersion as u32, 23);
}

#[test]
fn retired_headers_ask_for_a_wallet_update_without_decoding_the_body() {
    for name in [
        "sign-request",
        "sign-response",
        "batch-request",
        "batch-response",
    ] {
        let header = format!("ur:vv-{name}");
        let mixed = (0..header.len()).map(|index| {
            let mut variant = header.clone().into_bytes();
            variant[index].make_ascii_uppercase();
            String::from_utf8(variant).unwrap()
        });
        for variant in mixed.chain([header.clone(), header.to_ascii_uppercase()]) {
            let frame = format!("{variant}/not-a-body");
            assert_eq!(native_ur_message_type(frame.as_bytes()), 9, "{frame}");
            assert_eq!(
                unsupported_request_status(&frame),
                VaultNativeStatus::RetiredRequest
            );
        }
    }
    assert_eq!(VaultNativeStatus::RetiredRequest as u32, 35);
    for frame in [
        "ur:vv-future/body",
        "ur:vv-pq-request/body",
        "ur:vv-pq-response/body",
    ] {
        assert_eq!(native_ur_message_type(frame.as_bytes()), 8);
        assert_eq!(
            unsupported_request_status(frame),
            VaultNativeStatus::UnsupportedVersion
        );
    }
    for frame in [
        "ur:vv-sign-request",
        "ur:vv-sign-request!/body",
        "/ur:vv-sign-request/body",
        " ur:vv-batch-request/body",
        "ur:other-sign-request/body",
    ] {
        assert_eq!(native_ur_message_type(frame.as_bytes()), 0);
        assert_eq!(
            unsupported_request_status(frame),
            VaultNativeStatus::UnsupportedRequest
        );
    }
}

#[test]
fn oversized_known_frame_retains_its_typed_classification() {
    let _global = crate::global_c_abi_test_guard();
    let header = format!("ur:{}/", "vv-sign-request");
    let frame = [
        header.as_bytes(),
        &[0xff; vault_protocol::MAX_UR_FRAGMENT_BYTES],
    ]
    .concat();
    // SAFETY: The owned input remains readable throughout this call.
    assert_eq!(
        unsafe { super::vault_ur_message_type(frame.as_ptr(), frame.len()) },
        9
    );
}

#[test]
fn c_abi_returns_owned_bounded_json_and_free_accepts_it() {
    let _process_owner = lock_process_owner_for_test();
    let reset = br#"{"op":"reset"}"#;
    // SAFETY: Test inputs remain readable for the duration of each call,
    // and every returned allocation is copied then freed exactly once.
    unsafe {
        let reset_buffer = vault_mobile_call(reset.as_ptr(), reset.len());
        assert!(!reset_buffer.data.is_null());
        assert!(reset_buffer.len <= MAX_OUTPUT_BYTES);
        let reset_json = std::slice::from_raw_parts(reset_buffer.data, reset_buffer.len).to_vec();
        assert_eq!(
            serde_json::from_slice::<Value>(&reset_json).unwrap(),
            json!({"ok": true})
        );
        vault_mobile_free(reset_buffer);

        let invalid = vault_mobile_call(ptr::null(), 0);
        let invalid_json = std::slice::from_raw_parts(invalid.data, invalid.len).to_vec();
        assert_eq!(
            serde_json::from_slice::<Value>(&invalid_json).unwrap(),
            json!({"ok": false, "error": "invalid_input"})
        );
        vault_mobile_free(invalid);

        let oversized = vault_mobile_call(reset.as_ptr(), MAX_INPUT_BYTES + 1);
        let oversized_json = std::slice::from_raw_parts(oversized.data, oversized.len).to_vec();
        assert_eq!(
            serde_json::from_slice::<Value>(&oversized_json).unwrap(),
            json!({"ok": false, "error": "input_too_large"})
        );
        vault_mobile_free(oversized);
    }
}
