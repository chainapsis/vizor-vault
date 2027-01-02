use super::*;
use vizor_vault_store::native_vault::{PAYLOAD_BYTES, VaultDraft, WORD_COUNT};

fn compute_payload(
    payload: &[u8],
    address: &str,
) -> Result<VaultAddressVerificationResult, VaultNativeStatus> {
    let identity = vault_api::selected_material(payload)?
        .into_process_viewing_identity()
        .map_err(|_| VaultNativeStatus::Internal)?;
    compute(&identity, address, |_| true)
}

fn payload() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), selected_network()).unwrap();

    draft
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap()
}

fn vectors() -> serde_json::Value {
    serde_json::from_slice(include_bytes!(
        "../../../../fixtures/native-vault/receive-addresses.json"
    ))
    .unwrap()
}

fn address() -> String {
    vectors()["cases"][0]["address"]
        .as_str()
        .unwrap()
        .to_owned()
}

fn synthetic_completed() -> VaultAddressVerificationResult {
    compute_payload(payload().as_slice(), &address()).unwrap()
}

#[test]
fn actual_protected_vault_distinguishes_rotation_internal_and_other_account() {
    let _process_owner = crate::global_c_abi_test_guard();
    let payload = payload();
    if selected_network() == NetworkId::Mainnet {
        let own = crate::public_orchard_address(
            NetworkId::Mainnet,
            &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            [0; 11],
        )
        .unwrap();
        candidate(own.as_bytes()).unwrap();
        assert_eq!(
            compute_payload(payload.as_slice(), &own).unwrap().verdict,
            1
        );
        let other = crate::public_orchard_address(NetworkId::Mainnet, &[1; 64], [0; 11]).unwrap();
        candidate(other.as_bytes()).unwrap();
        assert_eq!(
            compute_payload(payload.as_slice(), &other).unwrap().verdict,
            4
        );
        return;
    }
    for case in vectors()["cases"].as_array().unwrap() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner.address_begin(now).unwrap();
        let address = case["address"].as_str().unwrap();
        candidate(address.as_bytes()).unwrap();
        owner.address_claim(&token, now).unwrap();
        let result = owner
            .address_commit(&token, compute_payload(payload.as_slice(), address), now)
            .unwrap();
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert_eq!(
            result.verdict,
            match case["ownership"].as_str().unwrap() {
                "external" => 1,
                "internal" => 2,
                "not_owned" => 4,
                _ => unreachable!(),
            }
        );
        assert_eq!(
            &result.original_address[..result.address_len as usize],
            address.as_bytes()
        );
        assert!(
            result.original_address[result.address_len as usize..]
                .iter()
                .all(|byte| *byte == 0)
        );
        assert_eq!(
            owner.address_claim(&token, now),
            Err(VaultNativeStatus::Pending)
        );
        assert_eq!(owner.active_handle(), Some(&token.bytes));
        owner.cancel_handle(&token.bytes, now).unwrap();
    }
}

#[test]
fn switched_receivers_follow_the_selected_vault() {
    let _process_owner = crate::global_c_abi_test_guard();
    // Public BIP39 entropy-zero vector, switched FVK index 9, external then internal.
    let receivers = match selected_network() {
        NetworkId::Mainnet => [
            "u1mr24cphn20ulfmke5hygg64yxe2qpps7fnuggms20gh5lmdnqvrpgv3zvk7a2yf3dvzwq95phe830uduxw55thk8n8fcrtkdwqacntyj",
            "u1ydq76k7wdzj402cuury0tg9j8uuxau25mugfq8sy9r2jevqnpgp7au6sxjed3m9ks274kkg7ha4k22y6m7unddtpkrndmpxy5chtxzq2",
        ],
        NetworkId::Testnet => [
            "utest1euv2vcfcsrk0lpv0c2kep0qf2hg0js484q9t6q5nzzrzskepjqpwtvwn06deqn79k99w6g9qm95y3y2vkxvaz5v7uglmvvyacyz6v4lm",
            "utest1kq5mu5ak3uaqpljcncf9hrn04k4ywwm4sf9cf0fzsfdsjmjueqnes2u56w8f0g8qelqkfxmd7rs6as89tv6cgs34t2rjtt28cvafurn6",
        ],
    };
    let identity = vault_api::selected_material(payload().as_slice())
        .unwrap()
        .into_process_viewing_identity()
        .unwrap();
    for (address, verdict) in receivers.into_iter().zip([1, 2]) {
        candidate(address.as_bytes()).unwrap();
        let result = compute(&identity, address, |_| true).unwrap();
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert_eq!(result.verdict, verdict);
    }
}

fn scan_hybrid_address(address: &str) -> VaultAddressVerificationResult {
    use crate::viewing_api::{address_flow::*, camera};

    let ticket = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
    assert_ne!(ticket, 0);
    let send = |event| {
        vault_lifecycle_event(
            event,
            1,
            VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND,
            ticket,
        )
    };
    assert_eq!(send(LIFECYCLE_SCAN_START).status, VaultNativeStatus::Ok);
    assert_ne!(
        camera::test_start_flow_camera(ticket, camera::VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS),
        0
    );
    // SAFETY: The borrowed address remains readable throughout the call.
    let accepted = unsafe { vault_flow_fragment(ticket, address.as_ptr(), address.len()) };
    assert_eq!(accepted.scan_commands(), LIFECYCLE_EFFECT_CAMERA_CLOSE);
    camera::test_finish_flow_camera(ticket);
    assert_eq!(send(LIFECYCLE_CAMERA_CLOSED).status, VaultNativeStatus::Ok);
    assert_eq!(
        send(LIFECYCLE_ADDRESS_VERIFY).scan_commands(),
        LIFECYCLE_EFFECT_ADDRESS_VERIFY
    );
    let result = vault_address_verify(ticket);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    send(LIFECYCLE_WORK_DONE);
    assert_eq!(vault_flow_snapshot(ticket).phase, FLOW_PRESENTING);
    send(LIFECYCLE_SCAN_CANCEL);
    send(LIFECYCLE_EFFECTS_DONE);
    send(LIFECYCLE_HIDDEN);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
    result
}

#[test]
fn pir_prefixes_are_refused_independently_of_the_inline_address_lengths() {
    for prefix in ["zpir1", "zpirtest1"] {
        for len in [
            MAINNET_HYBRID_ADDRESS_BYTES,
            TESTNET_HYBRID_ADDRESS_BYTES,
            TESTNET_HYBRID_ADDRESS_BYTES + 2,
        ] {
            let mut bytes = prefix.as_bytes().to_vec();
            bytes.resize(len, b'q');
            assert_eq!(
                candidate(&bytes),
                Err(VaultNativeStatus::HybridNotSupported)
            );
            assert_eq!(
                classify_bytes(&bytes),
                VaultAddressClassificationResult::failure(VaultNativeStatus::HybridNotSupported)
            );
        }
    }
}

#[test]
fn hybrid_addresses_preserve_ownership_and_bytes_through_c_and_android() {
    use vizor_vault_core::address_check::PQ_HYBRID_IRONWOOD;
    use vizor_vault_test_host::receive_fixture::hybrid_receive_address;

    let _guard = crate::global_c_abi_test_guard();
    let payload = payload();
    crate::install_viewing_for_test(payload.as_slice());
    let vectors: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../fixtures/native-vault/hybrid-receive-addresses.json"
    ))
    .unwrap();
    for (network, name, length, fixture) in [
        (
            NetworkId::Mainnet,
            "mainnet",
            2621,
            include_str!("../../../../fixtures/app/nu9/mainnet_hybrid_payment.json"),
        ),
        (
            NetworkId::Testnet,
            "testnet",
            2625,
            include_str!("../../../../fixtures/app/nu9/hybrid_payment.json"),
        ),
    ] {
        if network == NetworkId::Testnet {
            let switch =
                viewing_api::network::begin_with_verified_fixture(network as u32, &[1; 32]);
            assert_eq!(switch.status, VaultNativeStatus::Ok);
            // SAFETY: The public test record remains readable for this call.
            let status = unsafe {
                vault_network_switch_prepare(switch.token.clone(), payload.as_ptr(), payload.len())
            };
            assert_eq!(status, VaultNativeStatus::Ok);
            assert_eq!(
                vault_network_switch_commit(switch.token),
                VaultNativeStatus::Ok
            );
        }
        assert_eq!(selected_network(), network);
        let owned =
            hybrid_receive_address(viewing_api::snapshot().unwrap().identity.signing_account())
                .unwrap();
        assert_eq!(owned, vectors[name].as_str().unwrap());
        let payment: serde_json::Value = serde_json::from_str(fixture).unwrap();
        let foreign = payment["content"]["payment"]["address"].as_str().unwrap();
        // The ABI encodes owned receive with switched keys, or foreign with no key.
        for (address, verdict, state, keys) in [(owned.as_str(), 1, 1, 2), (foreign, 4, 3, 0)] {
            assert_eq!(address.len(), length);
            let result = scan_hybrid_address(address);
            assert_eq!(result.active_network, network as u32);
            assert_eq!(result.detected_network, network as u32);
            assert_eq!(result.verdict, verdict);
            assert_eq!(result.receiver_mask, PQ_HYBRID_IRONWOOD);
            assert_eq!(result.orchard_state, state);
            assert_eq!(result.orchard_keys, keys);
            assert_eq!(result.address_len as usize, length);
            assert_eq!(&result.original_address[..length], address.as_bytes());
            assert!(
                result.original_address[length..]
                    .iter()
                    .all(|byte| *byte == 0)
            );
            let delivered = deliver_address_result(
                result,
                (),
                |status, bytes| {
                    assert_eq!(status, VaultNativeStatus::Ok);
                    assert_eq!(bytes.len(), 2676);
                    let word = |index: usize| {
                        u32::from_be_bytes(bytes[index * 4..][..4].try_into().unwrap())
                    };
                    assert_eq!(word(0), verdict);
                    assert_eq!(word(4), PQ_HYBRID_IRONWOOD);
                    assert_eq!(word(5), state);
                    assert_eq!(word(10), keys);
                    assert_eq!(word(11) as usize, length);
                    assert_eq!(&bytes[48..48 + length], address.as_bytes());
                    assert!(bytes[48 + length..].iter().all(|byte| *byte == 0));
                    Ok(())
                },
                |_| VaultNativeStatus::Internal,
            );
            assert_eq!(delivered, Ok(()));
        }
    }
}

fn network_payload(network: NetworkId) -> Zeroizing<[u8; PAYLOAD_BYTES]> {
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), network).unwrap();

    draft
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap()
}

#[test]
fn foreign_network_address_is_a_domain_verdict_without_ownership_derivation() {
    let _process_owner = crate::global_c_abi_test_guard();
    // Published BIP39 entropy-zero seed with an empty passphrase.
    let seed: [u8; 64] = [
        0x40, 0x8b, 0x28, 0x5c, 0x12, 0x38, 0x36, 0x00, 0x4f, 0x4b, 0x88, 0x42, 0xc8, 0x93, 0x24,
        0xc1, 0xf0, 0x13, 0x82, 0x45, 0x0c, 0x0d, 0x43, 0x9a, 0xf3, 0x45, 0xba, 0x7f, 0xc4, 0x9a,
        0xcf, 0x70, 0x54, 0x89, 0xc6, 0xfc, 0x77, 0xdb, 0xd4, 0xe3, 0xdc, 0x1d, 0xd8, 0xcc, 0x6b,
        0xc9, 0xf0, 0x43, 0xdb, 0x8a, 0xda, 0x1e, 0x24, 0x3c, 0x4a, 0x0e, 0xaf, 0xb2, 0x90, 0xd3,
        0x99, 0x48, 0x08, 0x40,
    ];
    let address = crate::public_orchard_address(selected_network(), &seed, [0; 11]).unwrap();
    candidate(address.as_bytes()).unwrap();
    let own = network_payload(NetworkId::Mainnet);
    let result = compute_payload(own.as_slice(), &address).unwrap();
    assert_eq!(result.verdict, 1);

    let foreign_network = match selected_network() {
        NetworkId::Mainnet => NetworkId::Testnet,
        NetworkId::Testnet => NetworkId::Mainnet,
    };
    let foreign_address = crate::public_orchard_address(foreign_network, &seed, [0; 11]).unwrap();
    let result = compute_payload(own.as_slice(), &foreign_address).unwrap();
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.verdict, 9);
    assert_eq!(result.search_limit, 0);
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let token = owner.address_begin(now).unwrap();
    owner.address_claim(&token, now).unwrap();
    let result = owner
        .address_commit(
            &token,
            compute_payload(own.as_slice(), &foreign_address),
            now,
        )
        .unwrap();
    assert_eq!(result.verdict, 9);
    assert!(matches!(owner.state, SessionState::Address(_)));
}

#[test]
fn candidate_preflight_rejects_uri_case_whitespace_nonutf8_and_bounds() {
    let address = address();
    let inputs = vec![
        Vec::new(),
        vec![b'a'; MAX_SCANNED_ADDRESS_BYTES],
        vec![255],
        format!("zcash:{address}").into_bytes(),
        format!(" {address}").into_bytes(),
        format!("{address}\n").into_bytes(),
        address.to_uppercase().into_bytes(),
    ];
    for input in inputs {
        assert_eq!(candidate(&input), Err(VaultNativeStatus::InvalidInput));
    }
    assert_eq!(
        candidate(&vec![b'a'; MAX_SCANNED_ADDRESS_BYTES + 1]),
        Err(VaultNativeStatus::ResourceLimit)
    );
}

#[test]
fn address_verification_reports_over_limit_before_claiming_owner() {
    let _guard = crate::global_c_abi_test_guard();
    let begun = address_scan_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let address = vec![b'a'; MAX_SCANNED_ADDRESS_BYTES + 1];
    let result = verify(&begun.lease, &address);
    assert_eq!(result.status, VaultNativeStatus::ResourceLimit);
    assert_eq!(
        crate::vault_native_cancel_handle(begun.lease),
        VaultNativeStatus::Ok
    );
}

#[test]
fn wrong_handle_and_duplicate_claim_preserve_the_current_address_owner() {
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let token = owner.address_begin(now).unwrap();
    assert_eq!(
        owner.address_claim(&VaultNativeToken { bytes: [0; 32] }, now),
        Err(VaultNativeStatus::InvalidHandle)
    );
    owner.address_claim(&token, now).unwrap();
    assert_eq!(
        owner.address_claim(&token, now),
        Err(VaultNativeStatus::Pending)
    );
    assert!(
        matches!(&owner.state, SessionState::Address(current) if current.stage == AddressStage::Verifying)
    );
    assert_eq!(owner.active_handle(), Some(&token.bytes));
}

#[test]
fn address_presentation_survives_elapsed_time_until_explicit_retirement() {
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let token = owner.address_begin(now).unwrap();
    owner.address_claim(&token, now + SESSION_TIMEOUT).unwrap();
    owner
        .address_commit(&token, Ok(synthetic_completed()), now + SESSION_TIMEOUT * 2)
        .unwrap();
    assert_eq!(owner.active_handle(), Some(&token.bytes));
    owner
        .cancel_handle(&token.bytes, now + SESSION_TIMEOUT * 3)
        .unwrap();
    assert!(matches!(owner.state, SessionState::Idle));
}

#[test]
fn cancelled_derivation_cannot_publish_or_clear_a_replacement() {
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let old = owner.address_begin(now).unwrap();
    owner.address_claim(&old, now).unwrap();
    let computed = compute_payload(payload().as_slice(), &address());
    owner.cancel_handle(&old.bytes, now).unwrap();
    let replacement = owner.address_begin(now).unwrap();
    assert_ne!(old.bytes, replacement.bytes);
    assert_eq!(
        owner.address_commit(&old, computed, now).err(),
        Some(VaultNativeStatus::InvalidHandle)
    );
    assert_eq!(owner.active_handle(), Some(&replacement.bytes));
    assert!(owner.cancel_handle(&old.bytes, now).is_err());
    assert_eq!(owner.active_handle(), Some(&replacement.bytes));
}

#[test]
fn cooperative_cancellation_reports_stale_without_clearing_a_replacement() {
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let stale = owner.address_begin(now).unwrap();
    owner.address_claim(&stale, now).unwrap();
    owner.cancel_handle(&stale.bytes, now).unwrap();
    let replacement = owner.address_begin(now).unwrap();

    assert_eq!(
        owner
            .address_publish(&stale, Err(VaultNativeStatus::ViewingStale), true, now,)
            .err(),
        Some(VaultNativeStatus::ViewingStale)
    );
    assert_eq!(owner.active_handle(), Some(&replacement.bytes));
}

#[test]
fn corrupted_protected_payload_is_terminal_and_failure_shape_is_zero() {
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let token = owner.address_begin(now).unwrap();
    owner.address_claim(&token, now).unwrap();
    let mut bytes = payload();
    bytes[48] ^= 1;
    assert_eq!(
        owner
            .address_commit(&token, compute_payload(bytes.as_slice(), &address()), now)
            .err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    assert!(matches!(owner.state, SessionState::Idle));
    let result = VaultAddressVerificationResult::failure(VaultNativeStatus::InvalidInput);
    assert_eq!(result.verdict, 0);
    assert_eq!(result.address_len, 0);
    assert!(result.original_address.iter().all(|byte| *byte == 0));
    assert_eq!(std::mem::size_of::<VaultAddressVerificationResult>(), 2680);
    assert_eq!(std::mem::align_of::<VaultAddressVerificationResult>(), 4);
    assert_eq!(
        std::mem::offset_of!(VaultAddressVerificationResult, original_address),
        52
    );
}

#[test]
fn address_owner_cannot_be_replaced_by_another_address_scan() {
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let token = owner.address_begin(now).unwrap();
    assert_eq!(
        owner.address_begin(now,).err(),
        Some(VaultNativeStatus::Pending)
    );
    assert_eq!(owner.active_handle(), Some(&token.bytes));
}

#[test]
fn failed_result_packaging_cancels_only_a_successfully_completed_address() {
    for completed in [false, true] {
        let handle = VaultNativeToken { bytes: [7; 32] };
        let result = if completed {
            synthetic_completed()
        } else {
            VaultAddressVerificationResult::failure(VaultNativeStatus::InvalidHandle)
        };
        let mut cancelled = false;
        let delivered: Result<(), _> = deliver_address_result(
            result,
            handle.clone(),
            |_, bytes| {
                assert_eq!(bytes.len(), 2676);
                Err(VaultNativeStatus::Internal)
            },
            |exact| {
                assert_eq!(exact.bytes, handle.bytes);
                cancelled = true;
                VaultNativeStatus::Ok
            },
        );
        assert_eq!(delivered, Err(VaultNativeStatus::Internal));
        assert_eq!(cancelled, completed);
    }
}

#[test]
fn failed_result_packaging_reports_uncertain_or_panicking_cleanup() {
    for cleaned in [
        VaultNativeStatus::Ok,
        VaultNativeStatus::Expired,
        VaultNativeStatus::InvalidHandle,
        VaultNativeStatus::Internal,
        VaultNativeStatus::Pending,
    ] {
        let delivered: Result<(), _> = deliver_address_result(
            synthetic_completed(),
            VaultNativeToken { bytes: [7; 32] },
            |_, _| Err(VaultNativeStatus::Unavailable),
            |_| cleaned,
        );
        assert_eq!(
            delivered,
            Err(
                if matches!(
                    cleaned,
                    VaultNativeStatus::Ok
                        | VaultNativeStatus::Expired
                        | VaultNativeStatus::InvalidHandle
                ) {
                    VaultNativeStatus::Unavailable
                } else {
                    VaultNativeStatus::Internal
                }
            )
        );
    }
    let delivered: Result<(), _> = deliver_address_result(
        synthetic_completed(),
        VaultNativeToken { bytes: [7; 32] },
        |_, _| Err(VaultNativeStatus::Unavailable),
        |_| panic!("synthetic cleanup failure"),
    );
    assert_eq!(delivered, Err(VaultNativeStatus::Internal));
}

#[test]
fn failed_result_packaging_preserves_a_replacement_owner() {
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let stale = owner.address_begin(now).unwrap();
    owner.cancel_handle(&stale.bytes, now).unwrap();
    let replacement = owner.address_begin(now).unwrap();
    let delivered: Result<(), _> = deliver_address_result(
        synthetic_completed(),
        stale,
        |_, _| Err(VaultNativeStatus::Unavailable),
        |exact| {
            owner
                .cancel_handle(&exact.bytes, now)
                .map(|_| VaultNativeStatus::Ok)
                .unwrap_or_else(|error| match error {
                    StableError::InvalidHandle => VaultNativeStatus::InvalidHandle,
                    _ => VaultNativeStatus::Internal,
                })
        },
    );
    assert_eq!(delivered, Err(VaultNativeStatus::Unavailable));
    assert_eq!(owner.active_handle(), Some(&replacement.bytes));
}
