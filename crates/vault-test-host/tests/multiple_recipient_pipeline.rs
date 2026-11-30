use std::{fs, path::PathBuf};

use pczt::{Pczt, roles::updater::Updater};
use vault_core::{
    AccountContext, Error, MemoKind,
    multiple_recipient::{
        MAX_RECIPIENTS, MultipleRecipientPolicy, MultipleRecipientReview,
        validate_multiple_recipient_signing_request,
    },
};
use vault_protocol::{Message, NetworkId, RequestId, SigningRequest};
use vault_test_host::{
    finalization::{HostVerificationError, verify_and_finalize},
    fixture::{
        INPUT_VALUE, MULTIPLE_RECIPIENT_FEE_VALUE, MULTIPLE_RECIPIENT_VALUES,
        SYNTHETIC_SENDER_SEED, build_fixture, build_multiple_recipient_fixture, sha256,
    },
    multiple_recipient_fixture::{
        SignedMultipleRecipientFixture, sign_multiple_recipient_fixture,
        sign_multiple_recipient_fixture_for_count, sign_multiple_recipient_fixture_for_network,
    },
    signed_fixture::sign_fixture,
};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_keys::keys::{UnifiedFullViewingKey, UnifiedSpendingKey};
use zcash_primitives::transaction::Transaction;
use zcash_protocol::{
    consensus::{BranchId, Network, Parameters},
    memo::MemoBytes,
};
use zip32::AccountId;

fn public_fixture_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/multiple-recipient")
}

fn assert_current_projection_preserves_historical_profile(
    historical: &vault_protocol::AccountExport,
    current: &vault_protocol::AccountExport,
) {
    let params = match historical.network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    assert_eq!(historical.account_index, 0);
    assert_eq!(current.account_index, 0);
    assert_eq!(historical.network, current.network);
    assert_eq!(historical.seed_fingerprint, current.seed_fingerprint);
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_SENDER_SEED)
        .expect("public seed fingerprint");
    assert_eq!(
        historical.seed_fingerprint.as_bytes(),
        &fingerprint.to_bytes()
    );

    let historical_ufvk = UnifiedFullViewingKey::decode(&params, &historical.canonical_ufvk)
        .expect("historical public UFVK");
    let derived = UnifiedSpendingKey::from_seed(&params, &SYNTHETIC_SENDER_SEED, AccountId::ZERO)
        .expect("current public spending key")
        .to_unified_full_viewing_key();
    assert!(historical_ufvk.sapling().is_none());
    assert!(derived.sapling().is_some());
    assert_eq!(
        historical_ufvk.orchard().map(|key| key.to_bytes()),
        derived.orchard().map(|key| key.to_bytes())
    );
    assert_eq!(
        historical_ufvk.transparent().map(|key| key.serialize()),
        derived.transparent().map(|key| key.serialize())
    );
    let transparent: [u8; 65] = derived
        .transparent()
        .expect("current public transparent key")
        .serialize()
        .try_into()
        .expect("transparent key length");
    let historical_profile = Ufvk::try_from_items(vec![
        Fvk::Orchard(
            derived
                .orchard()
                .expect("current public Orchard key")
                .to_bytes(),
        ),
        Fvk::P2pkh(transparent),
    ])
    .expect("historical Orchard and transparent profile")
    .encode(&params.network_type());
    assert_eq!(historical_profile, historical.canonical_ufvk);
}

#[test]
fn maximum_cap_vector_reviews_signs_and_finalizes_the_original_pczt() {
    let signed = sign_multiple_recipient_fixture().unwrap();
    assert_eq!(signed.review.recipients.len(), MAX_RECIPIENTS);
    let mut reviewed_values = signed
        .review
        .recipients
        .iter()
        .map(|output| output.amount_zat)
        .collect::<Vec<_>>();
    reviewed_values.sort_unstable();
    assert_eq!(reviewed_values, MULTIPLE_RECIPIENT_VALUES);
    assert!(
        signed
            .review
            .recipients
            .windows(2)
            .all(|outputs| { outputs[0].action_index < outputs[1].action_index })
    );
    assert!(signed.review.recipients.iter().all(|output| {
        signed.fixture.recipient_addresses.contains(&output.address)
            && output.receiver.len() == 43
            && output.memo.len() == 512
    }));
    let expected_memos = [
        (
            MemoBytes::from_bytes(b"Multiple recipient one")
                .unwrap()
                .into_bytes(),
            MemoKind::Text,
        ),
        (MemoBytes::empty().into_bytes(), MemoKind::Empty),
        (
            MemoBytes::from_bytes(b"Multiple recipient three")
                .unwrap()
                .into_bytes(),
            MemoKind::Text,
        ),
        (
            MemoBytes::from_bytes(&[0xff, 0x01, 0x02, 0x03])
                .unwrap()
                .into_bytes(),
            MemoKind::Arbitrary,
        ),
    ];
    for output in &signed.review.recipients {
        let expected_index = signed
            .fixture
            .recipient_addresses
            .iter()
            .position(|address| address == &output.address)
            .unwrap();
        assert_eq!(output.amount_zat, MULTIPLE_RECIPIENT_VALUES[expected_index]);
        assert_eq!(output.memo, expected_memos[expected_index].0);
        assert_eq!(output.memo_kind, expected_memos[expected_index].1);
    }
    assert_eq!(signed.review.change.address, signed.fixture.change_address);
    assert_eq!(signed.review.change.amount_zat, 515_000);
    assert_eq!(signed.review.change.memo, MemoBytes::empty().into_bytes());
    assert_eq!(signed.review.change.memo_kind, MemoKind::Empty);
    assert_eq!(signed.review.recipient_total_zat, 460_000);
    assert_eq!(signed.review.fee_zat, MULTIPLE_RECIPIENT_FEE_VALUE);
    assert_eq!(signed.review.total_debit_zat, 485_000);
    assert_eq!(signed.review.action_count, 5);
    assert_eq!(signed.review.inputs.len(), 1);
    assert_eq!(signed.response.signatures.len(), 1);
    assert_eq!(signed.finalized.effect_hash, signed.fixture.effect_hash);
    assert_eq!(signed.finalized.txid, signed.fixture.effect_hash);
    assert!(!signed.finalized.bytes.is_empty());
    assert!(signed.fixture.signer_pczt.len() < vault_core::MAX_PCZT_BYTES);
}

fn assert_supported_recipient_pipeline(
    signed: &SignedMultipleRecipientFixture,
    recipient_count: usize,
) {
    let expected_values = &MULTIPLE_RECIPIENT_VALUES[..recipient_count];
    let expected_recipient_total = expected_values
        .iter()
        .try_fold(0u64, |total, value| total.checked_add(*value))
        .unwrap();
    let expected_fee = u64::try_from(recipient_count + 1).unwrap() * 5_000;
    let expected_change = INPUT_VALUE
        .checked_sub(expected_recipient_total)
        .and_then(|remainder| remainder.checked_sub(expected_fee))
        .unwrap();
    let expected_memos = [
        MemoBytes::from_bytes(b"Multiple recipient one")
            .unwrap()
            .into_bytes(),
        MemoBytes::empty().into_bytes(),
        MemoBytes::from_bytes(b"Multiple recipient three")
            .unwrap()
            .into_bytes(),
        MemoBytes::from_bytes(&[0xff, 0x01, 0x02, 0x03])
            .unwrap()
            .into_bytes(),
    ];

    assert_eq!(signed.review.recipients.len(), recipient_count);
    for recipient in &signed.review.recipients {
        let expected_index = signed
            .fixture
            .recipient_addresses
            .iter()
            .position(|address| address == &recipient.address)
            .unwrap();
        assert!(expected_index < recipient_count);
        assert_eq!(recipient.receiver.len(), 43);
        assert_eq!(recipient.amount_zat, expected_values[expected_index]);
        assert_eq!(recipient.memo, expected_memos[expected_index]);
    }
    assert_eq!(signed.review.recipient_total_zat, expected_recipient_total);
    assert_eq!(signed.review.fee_zat, expected_fee);
    assert_eq!(signed.review.change.amount_zat, expected_change);
    assert_eq!(
        signed
            .review
            .recipient_total_zat
            .checked_add(signed.review.fee_zat)
            .and_then(|debit| debit.checked_add(signed.review.change.amount_zat)),
        Some(INPUT_VALUE)
    );
    assert_eq!(
        signed.review.total_debit_zat,
        expected_recipient_total + expected_fee
    );
    assert_eq!(
        signed.review.action_count,
        u32::try_from(recipient_count + 1).unwrap()
    );
    assert_eq!(signed.review.inputs.len(), 1);
    assert_eq!(signed.response.signatures.len(), 1);
    assert_eq!(signed.fixture.expected_signing_actions.len(), 1);

    let finalized = verify_and_finalize(
        &signed.fixture.proven_pczt,
        &signed.request,
        signed.response.review_hash,
        &signed.response,
    )
    .unwrap();
    assert_eq!(finalized.effect_hash, signed.fixture.effect_hash);
    assert_eq!(finalized.txid, signed.fixture.effect_hash);
}

#[test]
fn minimum_two_recipient_pczt_runs_through_the_full_pipeline() {
    let signed = sign_multiple_recipient_fixture_for_count(2).unwrap();
    assert_supported_recipient_pipeline(&signed, 2);
}

#[test]
fn middle_three_recipient_pczt_runs_through_the_full_pipeline() {
    let signed = sign_multiple_recipient_fixture_for_count(3).unwrap();
    assert_supported_recipient_pipeline(&signed, 3);
}

#[test]
fn public_maximum_cap_vector_replays_through_core_and_original_pczt_verification() {
    let directory = public_fixture_dir();
    let manifest: serde_json::Value =
        serde_json::from_slice(&fs::read(directory.join("manifest.json")).unwrap()).unwrap();
    assert_eq!(manifest["schema"], "seal-multiple-recipient-host-vector-v1");
    assert_eq!(manifest["synthetic_only"], true);
    assert_eq!(manifest["synthetic_seed_public"], true);
    assert_eq!(manifest["activation"]["signer_mobile"], "closed");
    assert_eq!(manifest["activation"]["companion_mobile"], "closed");
    assert_eq!(manifest["profile"]["physical_qr_measurement"], "pending");
    for (name, entry) in manifest["artifacts"].as_object().unwrap() {
        let bytes = fs::read(directory.join(name)).unwrap();
        assert_eq!(entry["bytes"].as_u64().unwrap(), bytes.len() as u64);
        assert_eq!(entry["sha256"], hex::encode(sha256(&bytes)));
    }

    let Message::AccountExport(account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &fs::read(directory.join("account-export.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("wrong account artifact kind")
    };
    let Message::SigningRequest(request) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        &fs::read(directory.join("request.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("wrong request artifact kind")
    };
    let Message::SigningResponse(response) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        &fs::read(directory.join("response.cbor")).unwrap(),
    )
    .unwrap() else {
        panic!("wrong response artifact kind")
    };
    assert_eq!(
        request.pczt(),
        fs::read(directory.join("signer-view.pczt")).unwrap()
    );
    assert_eq!(request.account_commitment, account.account_commitment);
    let current = sign_multiple_recipient_fixture().unwrap();
    assert_current_projection_preserves_historical_profile(&account, &current.account_export);
    let current_request = SigningRequest::new(
        request.request_id,
        request.network,
        current.account_export.account_commitment,
        request.pczt().to_vec(),
    )
    .unwrap();
    let account_context = AccountContext::from_ufvk(
        current.account_export.network,
        &current.account_export.canonical_ufvk,
        current.account_export.account_commitment,
    )
    .unwrap();
    let validated = validate_multiple_recipient_signing_request(
        MultipleRecipientPolicy::bounded(NetworkId::Testnet),
        &current_request,
        &account_context,
    )
    .unwrap();
    let frozen_review: MultipleRecipientReview =
        serde_json::from_slice(&fs::read(directory.join("review.json")).unwrap()).unwrap();
    let historical_review_hash =
        vault_core::multiple_recipient::review_hash_for_account_projection_for_test(
            validated.review(),
            account.account_commitment,
        )
        .unwrap();
    let mut historical_review = validated.review().clone();
    historical_review.account_commitment = *account.account_commitment.as_bytes();
    assert_eq!(historical_review, frozen_review);
    assert_eq!(response.account_commitment, request.account_commitment);
    assert_eq!(response.request_digest, request.request_digest);
    assert_eq!(response.review_hash, historical_review_hash);
    assert_eq!(
        hex::encode(validated.effect_hash()),
        manifest["bindings"]["effect_hash"]
    );

    let finalized = verify_and_finalize(
        &fs::read(directory.join("proven.pczt")).unwrap(),
        &request,
        historical_review_hash,
        &response,
    )
    .unwrap();
    let frozen_transaction = Transaction::read(
        &fs::read(directory.join("final.tx")).unwrap()[..],
        BranchId::Nu6_3,
    )
    .unwrap();
    assert_eq!(finalized.txid, *frozen_transaction.txid().as_ref());
    assert_eq!(
        hex::encode(finalized.txid),
        manifest["bindings"]["final_txid"]
    );
}

#[test]
fn frozen_single_recipient_contract_does_not_enter_the_new_authority() {
    let fixture = build_fixture().unwrap();
    let signed = sign_fixture(&fixture).unwrap();
    let account = AccountContext::from_ufvk(
        NetworkId::Testnet,
        &fixture.account_ufvk,
        signed.account_export.account_commitment,
    )
    .unwrap();
    assert!(matches!(
        validate_multiple_recipient_signing_request(
            MultipleRecipientPolicy::bounded(NetworkId::Testnet),
            &signed.request,
            &account,
        ),
        Err(Error::UnsupportedShape(_)) | Err(Error::InvalidPczt(_))
    ));
}

#[test]
fn changed_recipient_metadata_is_rejected_before_review() {
    let fixture = build_multiple_recipient_fixture().unwrap();
    let signed = sign_multiple_recipient_fixture().unwrap();
    let account = AccountContext::from_ufvk(
        NetworkId::Testnet,
        &fixture.account_ufvk,
        signed.account_export.account_commitment,
    )
    .unwrap();
    let parsed = Pczt::parse(&fixture.signer_pczt).unwrap();
    let recipient_index = signed.review.recipients[0].action_index as usize;
    let changed = Updater::new(parsed)
        .update_ironwood_with(|mut bundle| {
            bundle.update_action_with(recipient_index, |mut action| {
                action.set_output_user_address(fixture.change_address.clone());
                Ok(())
            })?;
            Ok(())
        })
        .unwrap()
        .finish()
        .serialize()
        .unwrap();
    let request = SigningRequest::new(
        RequestId::new([0x72; 32]),
        NetworkId::Testnet,
        signed.account_export.account_commitment,
        changed,
    )
    .unwrap();
    assert!(
        validate_multiple_recipient_signing_request(
            MultipleRecipientPolicy::bounded(NetworkId::Testnet),
            &request,
            &account,
        )
        .is_err()
    );
}

#[test]
fn response_binding_and_signature_are_checked_against_original_pczt() {
    let signed = sign_multiple_recipient_fixture().unwrap();
    let mut wrong_review = signed.response.clone();
    wrong_review.review_hash = vault_protocol::ReviewHash::new([0x44; 32]);
    assert!(matches!(
        verify_and_finalize(
            &signed.fixture.proven_pczt,
            &signed.request,
            signed.response.review_hash,
            &wrong_review,
        ),
        Err(HostVerificationError::ReviewBinding)
    ));

    let mut corrupt = signed.response.clone();
    corrupt.signatures[0].signature[0] ^= 1;
    assert!(matches!(
        verify_and_finalize(
            &signed.fixture.proven_pczt,
            &signed.request,
            signed.response.review_hash,
            &corrupt,
        ),
        Err(HostVerificationError::InvalidSignature(_))
    ));
}

#[test]
fn original_pczt_substitution_is_rejected() {
    let signed = sign_multiple_recipient_fixture().unwrap();
    let ordinary = build_fixture().unwrap();
    assert!(
        verify_and_finalize(
            &ordinary.proven_pczt,
            &signed.request,
            signed.response.review_hash,
            &signed.response,
        )
        .is_err()
    );
}

#[test]
fn mainnet_and_testnet_requests_sign_and_finalize_under_exact_network_policy() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let signed = sign_multiple_recipient_fixture_for_network(network, 2).unwrap();
        assert_eq!(signed.request.network, network);
        assert_eq!(signed.account_export.network, network);
        assert_eq!(signed.finalized.txid, signed.fixture.effect_hash);

        let account = AccountContext::from_ufvk(
            network,
            &signed.account_export.canonical_ufvk,
            signed.account_export.account_commitment,
        )
        .unwrap();
        let wrong = match network {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        assert!(matches!(
            validate_multiple_recipient_signing_request(
                MultipleRecipientPolicy::bounded(wrong),
                &signed.request,
                &account,
            ),
            Err(Error::NetworkMismatch)
        ));
    }
}
