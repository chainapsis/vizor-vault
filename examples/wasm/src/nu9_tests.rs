//! The real Vault reviews, signs and answers every NU9 request of the demo.
use super::*;
use std::sync::{Mutex, MutexGuard};
use vizor_vault_core::{
    address_check::{AddressVerdict, verify_hybrid_address},
    shielded_pq::{KeySwitchMode, ReviewedRequest},
};
use vizor_vault_protocol::{
    Message, NetworkId, ReviewHash, SeedFingerprint, signing_round::SigningRoundResponseItem,
};
use vizor_vault_store::native_vault::{VaultDraft, VaultMaterial, VaultProcessViewingIdentity};

const AMOUNT: u64 = 25_000_000;
const MEMO: &str = "Vizor Vault demo";

/// Public BIP-39 zero-entropy test vector.
fn vault(network: NetworkId) -> VaultMaterial {
    let mut words = [0; 24];
    words[23] = 102;
    VaultDraft::restore_for_network(&words, network)
        .unwrap()
        .complete_restore()
        .unwrap()
}

// The device prover runs one proof at a time.
fn enter_key_switch() -> MutexGuard<'static, ()> {
    static PROVER: Mutex<()> = Mutex::new(());
    PROVER
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

pub(crate) fn scanned_account(network: NetworkId) -> (VaultProcessViewingIdentity, Vec<u8>) {
    let identity = vault(network).process_viewing_identity().unwrap();
    let export = identity.account_export().unwrap();
    assert!(export.shielded_pq_keys.is_some());
    let qr = Message::AccountExport(export).encode_zeroizing().unwrap();
    (identity, qr.to_vec())
}

fn request(built: &BuiltHwksOutput) -> SigningRoundRequest {
    SigningRoundRequest::decode(&hex::decode(&built.request_protobuf_hex).unwrap()).unwrap()
}

fn commitment(built: &BuiltHwksOutput) -> Option<[u8; 64]> {
    built
        .key_commitment_hex
        .as_ref()
        .map(|text| hex::decode(text).unwrap().try_into().unwrap())
}

/// Approve exactly what the Vault rebuilt, then sign with the restored seed.
pub(crate) fn vault_response(
    network: NetworkId,
    identity: &VaultProcessViewingIdentity,
    built: &BuiltHwksOutput,
) -> SigningRoundResponse {
    let request = request(built);
    let prepared = identity.prepare_hwks_request(request.clone()).unwrap();
    let binding = prepared.binding();
    let operation = prepared.approve(binding).unwrap();
    let lease = *operation.lease_bytes();
    let signed = vault(network)
        .finish_hwks_authorized(operation, &lease, None, identity, enter_key_switch)
        .unwrap();
    let bytes = signed.response().encode().unwrap();
    SigningRoundResponse::decode_for_request(&bytes, &request, false).unwrap()
}

fn verify(
    qr: &[u8],
    built: &BuiltHwksOutput,
    response: &SigningRoundResponse,
) -> CryptoVerifyOutput {
    verify_hwks_response(
        qr,
        &hex::decode(&built.request_protobuf_hex).unwrap(),
        &response.encode().unwrap(),
        commitment(built).as_ref(),
    )
    .unwrap()
}

/// The same response with one bit of its authorization flipped.
fn tampered(built: &BuiltHwksOutput, response: &SigningRoundResponse) -> SigningRoundResponse {
    let item = match response.children()[0].authorization().unwrap() {
        ShieldedAuthorization::PqShielded(bytes) => {
            let mut bytes = bytes.to_vec();
            bytes[100] ^= 1;
            SigningRoundResponseItem::pq_shielded(bytes)
        }
        ShieldedAuthorization::KeySwitch(bytes) => {
            let mut bytes = bytes.to_vec();
            bytes[100] ^= 1;
            SigningRoundResponseItem::key_switch(bytes)
        }
    }
    .unwrap();
    SigningRoundResponse::new(
        &request(built),
        ReviewHash::new(*response.aggregate_review_hash().as_bytes()),
        vec![item],
    )
    .unwrap()
}

#[test]
fn vault_reviews_and_signs_nu9_payments() {
    for (network, hybrid_len) in [(NetworkId::Mainnet, 2622), (NetworkId::Testnet, 2626)] {
        let (identity, qr) = scanned_account(network);
        let (_, other_qr) = scanned_account(match network {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        });
        for hybrid in [false, true] {
            let built = build_nu9_payment_request(&qr, AMOUNT, MEMO, hybrid).unwrap();
            let body = hex::decode(&built.hwks_hex).unwrap();
            assert!(body.starts_with(b"HWKS\x10\x03") && body.ends_with(&[0, 0]));
            let prepared = identity.prepare_hwks_request(request(&built)).unwrap();
            let ReviewedRequest::PqShielded(review) = prepared.review() else {
                panic!("expected a payment review");
            };
            let shown = review.summary();
            let recipient = built.recipient_address.as_deref().unwrap();
            assert_eq!(shown.recipient, recipient);
            assert_eq!(shown.hybrid_encrypted, hybrid);
            if hybrid {
                assert_eq!(recipient.len(), hybrid_len);
            }
            assert_eq!(shown.amount, AMOUNT);
            assert_eq!(shown.memo.as_deref(), Some(MEMO));
            assert_eq!(shown.change, built.change_zat);
            assert_eq!(shown.input_value, built.input_zat);
            assert_eq!(
                (shown.fee, shown.rule_min_fee),
                (built.fee_zat, built.fee_zat)
            );
            assert_eq!(shown.total_leaving_zat, AMOUNT + built.fee_zat);
            assert_eq!(
                (shown.joinsplits, shown.total_inputs),
                (1, built.total_inputs)
            );
            assert_eq!(shown.expiry, built.expiry_height);
            assert_eq!(hex::encode(shown.sighash), built.sighash_hex);

            let response = vault_response(network, &identity, &built);
            let checked = verify(&qr, &built, &response);
            assert!(
                checked.ok && checked.crypto_verified,
                "{:?}",
                checked.reason
            );
            assert_eq!((checked.pool, checked.signature_count), ("pq-shielded", 1));

            let bad = verify(&qr, &built, &tampered(&built, &response));
            assert!(!bad.ok && !bad.crypto_verified);
            assert_eq!(
                bad.reason.as_deref(),
                Some("Bonsai payment signature verification failed")
            );
            // A response for another amount is bound to another request.
            let other = build_nu9_payment_request(&qr, AMOUNT + 1, MEMO, hybrid).unwrap();
            let unbound = verify(&qr, &other, &response);
            assert!(!unbound.ok && !unbound.crypto_verified);
            let foreign = verify(&other_qr, &built, &response);
            assert!(!foreign.ok && !foreign.crypto_verified);
            // The PCZT verifier never accepts an opaque authorization.
            let refused = crate::verify_round_response(
                &hex::decode(&built.request_protobuf_hex).unwrap(),
                &response.encode().unwrap(),
                None,
            );
            assert!(
                refused
                    .err()
                    .is_some_and(|error| error.contains("original wallet transaction"))
            );
        }
        // An empty memo stays empty in the review.
        let built = build_nu9_payment_request(&qr, 1, "  ", false).unwrap();
        let prepared = identity.prepare_hwks_request(request(&built)).unwrap();
        let ReviewedRequest::PqShielded(review) = prepared.review() else {
            panic!("expected a payment review");
        };
        assert_eq!(
            (review.summary().amount, &review.summary().memo),
            (1, &None)
        );
    }
}

#[test]
fn vault_reviews_and_proves_key_upgrades() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let (identity, qr) = scanned_account(network);
        let built = build_key_upgrade_request(&qr, AMOUNT).unwrap();
        assert!(
            hex::decode(&built.hwks_hex)
                .unwrap()
                .starts_with(b"HWKS\x10\x01")
        );
        let prepared = identity.prepare_hwks_request(request(&built)).unwrap();
        let ReviewedRequest::KeySwitch(review) = prepared.review() else {
            panic!("expected a key switch review");
        };
        let shown = review.summary();
        assert_eq!(shown.mode(), KeySwitchMode::SelfUpgrade);
        assert!(shown.external_outputs.is_empty());
        assert_eq!(shown.moved_to_new_keys_zat, AMOUNT);
        assert_eq!(shown.input_value, built.input_zat);
        assert_eq!(
            (shown.fee, shown.rule_min_fee),
            (built.fee_zat, built.fee_zat)
        );
        assert_eq!(shown.total_leaving_zat, built.fee_zat);
        assert_eq!((shown.joinsplits, shown.orchard_spends), (1, 0));
        assert_eq!(review.funded_notes(), 1);
        assert_eq!(shown.expiry, built.expiry_height);
        assert_eq!(hex::encode(shown.sighash), built.sighash_hex);

        let response = vault_response(network, &identity, &built);
        let checked = verify(&qr, &built, &response);
        assert!(
            checked.ok && checked.crypto_verified,
            "{:?}",
            checked.reason
        );
        assert_eq!((checked.pool, checked.signature_count), ("key-switch", 1));

        let bad = verify(&qr, &built, &tampered(&built, &response));
        assert!(!bad.ok && !bad.crypto_verified);
        // The proof opens only the commitment of this key switch.
        let mut wrong = commitment(&built).unwrap();
        wrong[0] ^= 1;
        let unopened = verify_hwks_response(
            &qr,
            &hex::decode(&built.request_protobuf_hex).unwrap(),
            &response.encode().unwrap(),
            Some(&wrong),
        )
        .unwrap();
        assert!(!unopened.ok && !unopened.crypto_verified);
    }
}

#[test]
fn vault_owns_the_hybrid_receive_address() {
    let mut addresses = vec![];
    for (network, prefix, len) in [
        (NetworkId::Mainnet, "zu1", 2622),
        (NetworkId::Testnet, "zutest1", 2626),
    ] {
        let (identity, qr) = scanned_account(network);
        let address = derive_hybrid_address(&qr).unwrap();
        assert_eq!(address.len(), len);
        assert!(address.starts_with(prefix));
        assert!(
            address
                .bytes()
                .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
        );
        let account = identity.signing_account().account_context();
        assert_eq!(
            verify_hybrid_address(account, &address, |_| true)
                .unwrap()
                .verdict(),
            AddressVerdict::OwnedReceive
        );
        // The recipient of the synthetic hybrid payment is somebody else.
        let paid = build_nu9_payment_request(&qr, AMOUNT, "", true).unwrap();
        assert_eq!(
            verify_hybrid_address(account, paid.recipient_address.as_deref().unwrap(), |_| {
                true
            })
            .unwrap()
            .verdict(),
            AddressVerdict::Foreign
        );
        addresses.push((identity, address));
    }
    let [(mainnet, _), (_, testnet)] = &addresses[..] else {
        unreachable!()
    };
    assert_ne!(
        verify_hybrid_address(mainnet.signing_account().account_context(), testnet, |_| {
            true
        })
        .unwrap()
        .verdict(),
        AddressVerdict::OwnedReceive
    );
}

#[test]
fn nu9_builders_fail_closed() {
    let (_, qr) = scanned_account(NetworkId::Testnet);
    assert!(build_nu9_payment_request(&qr, 0, "", false).is_err());
    assert!(build_key_upgrade_request(&qr, 0).is_err());
    assert!(build_key_upgrade_request(&qr, MAX_MONEY).is_err());
    assert!(build_nu9_payment_request(&qr, MAX_MONEY, "", true).is_err());
    let unprintable = build_nu9_payment_request(&qr, AMOUNT, "caf\u{e9}", false).err();
    assert!(unprintable.is_some_and(|error| error.contains("ASCII")));
    assert!(build_nu9_payment_request(&qr, AMOUNT, &"m".repeat(513), false).is_err());

    // An export from before the key upgrade has nothing to build from.
    let params = schedule(NetworkId::Testnet);
    let seed = [0x99; 32];
    let ufvk =
        zcash_keys::keys::UnifiedSpendingKey::from_seed(&params, &seed, zip32::AccountId::ZERO)
            .unwrap()
            .to_unified_full_viewing_key()
            .encode(&params)
            .unwrap();
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&seed).unwrap();
    let export = AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint(fingerprint.to_bytes()),
        ufvk,
    )
    .unwrap();
    let old = Message::AccountExport(export).encode().unwrap();
    for error in [
        build_key_upgrade_request(&old, AMOUNT).err(),
        build_nu9_payment_request(&old, AMOUNT, "", false).err(),
        build_nu9_payment_request(&old, AMOUNT, "", true).err(),
        derive_hybrid_address(&old).err(),
    ] {
        assert_eq!(error.as_deref(), Some(MISSING_KEYS));
    }

    // A tampered account QR loses its key binding.
    let mut forged = qr.clone();
    *forged.last_mut().unwrap() ^= 1;
    assert!(derive_hybrid_address(&forged).is_err());
}

/// Request and response QR frames for the TypeScript tests. The Vault's
/// review and authorization of every request are checked again on each run.
#[test]
fn nu9_fixtures_match_binary_qr_frames() {
    use vizor_vault_protocol::{
        QrFrameEncoder,
        signing_limits::RESPONSE_FRAGMENT_BYTES,
        signing_round::{
            SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
            SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus,
        },
    };

    let fixtures = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../tests/fixtures");
    let update = std::env::var_os("UPDATE_DEMO_FIXTURES").is_some();
    let frames = |encoder: QrFrameEncoder| -> Vec<String> {
        (1..=encoder.fragment_count() as u32)
            .map(|seq| hex::encode(encoder.frame_with_sequence(seq).unwrap().as_slice()))
            .collect()
    };
    let list = |value: &serde_json::Value| -> Vec<Vec<u8>> {
        (value.as_array().unwrap().iter())
            .map(|frame| hex::decode(frame.as_str().unwrap()).unwrap())
            .collect()
    };

    for (name, network) in [
        ("mainnet-key-upgrade", NetworkId::Mainnet),
        ("mainnet-nu9-shielded", NetworkId::Mainnet),
        ("testnet-hybrid-send", NetworkId::Testnet),
    ] {
        let (identity, qr) = scanned_account(network);
        let built = match name {
            "mainnet-key-upgrade" => build_key_upgrade_request(&qr, AMOUNT),
            "mainnet-nu9-shielded" => build_nu9_payment_request(&qr, AMOUNT, MEMO, false),
            _ => build_nu9_payment_request(&qr, AMOUNT, MEMO, true),
        }
        .unwrap();
        let request = request(&built);
        let hybrid_address = derive_hybrid_address(&qr).unwrap();
        let path = fixtures.join(format!("{name}.json"));
        if update {
            let response = vault_response(network, &identity, &built);
            let payload = serde_json::json!({
                "account": hex::encode(&qr),
                "hybridAddr": hybrid_address,
                "req": frames(QrFrameEncoder::for_signing_round_request(&request, 360).unwrap()),
                "resp": frames(
                    QrFrameEncoder::for_signing_round_response(&response, RESPONSE_FRAGMENT_BYTES)
                        .unwrap(),
                ),
            });
            let text = serde_json::to_string_pretty(&payload).unwrap() + "\n";
            std::fs::write(&path, text).unwrap();
            continue;
        }
        let disk: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(disk["account"].as_str().unwrap(), hex::encode(&qr));
        assert_eq!(disk["hybridAddr"].as_str().unwrap(), hybrid_address);

        // The request is deterministic, so the frames on disk are this build's.
        let mut receiver = SigningRoundRequestReassembler::new_untimed();
        let mut received = None;
        for frame in list(&disk["req"]) {
            if let SigningRoundRequestReceiveStatus::Complete(value) =
                receiver.receive(&frame, std::time::Duration::ZERO).unwrap()
            {
                received = Some(*value);
            }
        }
        let received = received.expect("fixture request frames must reassemble");
        assert_eq!(
            received.encode().unwrap(),
            request.encode().unwrap(),
            "{name} request changed; regenerate with UPDATE_DEMO_FIXTURES=1"
        );

        let mut receiver = SigningRoundResponseReassembler::for_request_untimed(&request, false);
        let mut response = None;
        for frame in list(&disk["resp"]) {
            if let SigningRoundResponseReceiveStatus::Complete(value) =
                receiver.receive(&frame, std::time::Duration::ZERO).unwrap()
            {
                response = Some(*value);
            }
        }
        let response = response.expect("fixture response frames must reassemble");
        let prepared = identity.prepare_hwks_request(request).unwrap();
        assert_eq!(
            response.aggregate_review_hash().as_bytes(),
            prepared.binding().as_bytes(),
            "{name} review changed; regenerate with UPDATE_DEMO_FIXTURES=1"
        );
        let checked = verify(&qr, &built, &response);
        assert!(
            checked.ok && checked.crypto_verified,
            "{:?}",
            checked.reason
        );
    }
}
