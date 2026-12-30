use std::{fs, os::unix::fs::PermissionsExt};

use vizor_vault_protocol::{
    Message, QrFrameEncoder,
    signing_round::{SigningRoundResponse, SigningRoundResponseItem},
};

use super::*;
use crate::fixture::SYNTHETIC_VAULT_SEED;

fn public_mainnet_pairing() -> AccountExport {
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Mainnet).unwrap();

    draft.complete_restore().unwrap().account_export().unwrap()
}

fn response_frames(response: &SigningRoundResponse) -> Vec<zeroize::Zeroizing<Vec<u8>>> {
    let mut encoder =
        QrFrameEncoder::for_signing_round_response(response, RESPONSE_FRAGMENT_BYTES).unwrap();
    (0..encoder.fragment_count())
        .map(|_| encoder.next_frame().unwrap())
        .collect()
}

#[test]
fn source_part_round_uses_the_public_testnet_reference_pairing_and_payment_oracle() {
    let source = public_testnet_source_part_round().unwrap();
    assert_eq!(source.pairing.network, NetworkId::Testnet);
    assert_eq!(source.pairing.account_index, 0);
    assert_eq!(
        Message::AccountExport(source.pairing.clone())
            .encode_zeroizing()
            .unwrap()
            .as_slice(),
        include_bytes!("../../../../fixtures/sapling-viewing-account/testnet-shielded-pq.pb")
            .as_slice()
    );
    assert_eq!(
        &include_bytes!("../../../../fixtures/sapling-viewing-account/testnet-shielded-pq.pb")
            [..587],
        include_bytes!("../../../../fixtures/hash-domains-v1/native-vault/account-export.pb")
            .as_slice()
    );
    let commitment = hex::encode(source.pairing.account_commitment.as_bytes());
    assert_eq!(source.member_count, 39);
    assert_eq!(source.required_signatures, 94);
    let oracle = source.review_oracle.as_object().unwrap();
    assert_eq!(oracle["schema"], "seal.signing-round-review-oracle.v1");
    assert_eq!(oracle["profile"], "signing_request");
    assert_eq!(oracle["purpose"], "payment");
    assert_eq!(
        oracle["operationId"],
        hex::encode(source.request.operation_id().as_bytes())
    );
    assert_eq!(
        oracle["requestDigest"],
        hex::encode(source.request.round_digest().as_bytes())
    );
    assert_eq!(oracle["network"], 2);
    assert_eq!(
        oracle["accountCommitment"],
        hex::encode(source.pairing.account_commitment.as_bytes())
    );
    assert_eq!(oracle["memberCount"], 39);
    for retired in [
        "manifestDigest",
        "roundIndex",
        "roundCount",
        "firstOrdinal",
        "endOrdinal",
        "expectedPrefixDigest",
        "projectedPrefixDigest",
        "finalRound",
    ] {
        assert!(!oracle.contains_key(retired), "retired authority {retired}");
    }
    let context = SigningAccountContext::from_account_export(&source.pairing).unwrap();
    let prepared = rounds::prepare_request(
        &context,
        SpendPolicy::provisional(NetworkId::Testnet),
        source.request.clone(),
        limits(),
    )
    .unwrap();
    assert_eq!(
        oracle["reviewBinding"],
        hex::encode(prepared.review().binding().as_bytes())
    );
    let projection = prepared
        .response_projection(RESPONSE_FRAGMENT_BYTES)
        .unwrap();
    assert_eq!(
        oracle["projectedResponse"]["canonicalBytes"],
        projection.canonical_bytes()
    );
    assert_eq!(
        oracle["projectedResponse"]["fragmentCount"],
        projection.fragment_count()
    );
    assert_eq!(oracle["feeZat"], prepared.review().fee_zat());
    assert_eq!(
        oracle["totalLeavingZat"],
        prepared.review().total_leaving_zat()
    );
    let expected_pools = prepared.review().pools().iter().map(|pool| serde_json::json!({
        "pool": pool_name(pool.pool()), "inputZat": pool.input_zat(),
        "ownedOutputZat": pool.owned_output_zat(), "externalOutputZat": pool.external_output_zat(),
        "netZat": pool.net_zat().to_string(),
    })).collect::<Vec<_>>();
    assert_eq!(oracle["pools"], serde_json::json!(expected_pools));
    let expected_intermediates = prepared
        .review()
        .verified_intermediates()
        .iter()
        .map(|value| {
            serde_json::json!({
                "parentOrdinal": value.parent_ordinal(), "pool": pool_name(value.pool()),
                "actionIndex": value.action_index(), "valueZat": value.value_zat(),
            })
        })
        .collect::<Vec<_>>();
    assert_eq!(
        oracle["verifiedIntermediates"],
        serde_json::json!(expected_intermediates)
    );
    assert_eq!(source.request.encode().unwrap().len(), 65_963);
    let members = oracle["members"].as_array().unwrap();
    assert_eq!(members.len(), 39);
    for (index, ((ordinal, review), (hash_ordinal, hash))) in prepared
        .member_reviews()
        .zip(prepared.member_review_hashes())
        .enumerate()
    {
        assert_eq!(ordinal, index as u32);
        assert_eq!(hash_ordinal, ordinal);
        let vizor_vault_core::signing_round_verification::SigningMemberReview::Payment(review) =
            review
        else {
            panic!("source-part payment member");
        };
        let member = &members[index];
        assert_eq!(member["ordinal"], ordinal);
        assert_eq!(member["requestId"], hex::encode(review.request_id));
        assert_eq!(member["requestDigest"], hex::encode(review.request_digest));
        assert_eq!(member["reviewHash"], hex::encode(hash.as_bytes()));
        assert_eq!(member["effectHash"], hex::encode(review.effect_hash));
        assert_eq!(
            member["shieldedSighash"],
            hex::encode(review.shielded_sighash)
        );
        let coordinates = review
            .required_signatures
            .iter()
            .map(|signature| {
                assert_eq!(
                    signature.pool,
                    vizor_vault_core::spend::ReviewPool::Ironwood
                );
                serde_json::json!({"pool": "ironwood", "actionIndex": signature.action_index})
            })
            .collect::<Vec<_>>();
        assert_eq!(member["requiredSignatures"], serde_json::json!(coordinates));
    }
    assert_eq!(
        members
            .iter()
            .map(|member| member["requiredSignatures"].as_array().unwrap().len())
            .sum::<usize>(),
        94
    );
    assert!(members.iter().all(|member| {
        member["network"] == "testnet"
            && member["accountCommitment"] == commitment
            && member["requiredSignatures"]
                .as_array()
                .unwrap()
                .iter()
                .all(|signature| signature["pool"] == "ironwood")
    }));

    let counts = (0..TARGET_MEMBERS)
        .map(|index| if index < 16 { 3 } else { 2 })
        .collect::<Vec<_>>();
    let exact = build_shape(
        &source.pairing,
        "source-part-exact",
        TARGET_MEMBERS,
        counts,
        TARGET_MEMBERS,
        TARGET_SIGNATURES,
        None,
    );
    let exact = exact.unwrap();
    assert_eq!(exact.metadata.actual_members, 40);
    assert_eq!(exact.metadata.actual_signatures, 96);
    assert_eq!(exact.metadata.request_bytes, 67_404);
    assert_eq!(exact.metadata.combined_pczt_bytes, 64_296);
    assert!(exact.metadata.combined_pczt_bytes <= MAX_SIGNING_TOTAL_PCZT_BYTES);
    assert!(exact.metadata.request_bytes <= MAX_SIGNING_ENVELOPE_BYTES);
    let larger = build_shape(
        &source.pairing,
        "source-part-larger",
        TARGET_MEMBERS + 1,
        (0..TARGET_MEMBERS + 1)
            .map(|index| if index < 16 { 3 } else { 2 })
            .collect(),
        TARGET_MEMBERS + 1,
        TARGET_SIGNATURES + 2,
        None,
    )
    .unwrap();
    assert_eq!(larger.metadata.actual_members, 41);
    assert_eq!(larger.metadata.actual_signatures, 98);
    assert!(larger.metadata.combined_pczt_bytes > MAX_PCZT_BYTES);
    assert!(larger.metadata.combined_pczt_bytes <= MAX_SIGNING_TOTAL_PCZT_BYTES);
}

#[test]
fn exact_shapes_use_ufvk_only_and_verify_actual_signatures() {
    let pairing = public_mainnet_pairing();
    let generated = generate(pairing.clone()).unwrap();
    assert_eq!(generated.target.metadata.actual_members, 40);
    assert_eq!(generated.target.metadata.actual_signatures, 96);
    assert!(generated.target.metadata.exact_requested_shape);
    assert!(generated.target.metadata.combined_pczt_bytes <= MAX_SIGNING_TOTAL_PCZT_BYTES);
    assert!(generated.target.metadata.request_bytes <= MAX_SIGNING_ENVELOPE_BYTES);
    assert_eq!(
        generated.target.metadata.response_projected_primary_frames,
        8
    );
    assert_eq!(generated.comparative.metadata.actual_members, 8);
    assert_eq!(generated.comparative.metadata.actual_signatures, 24);

    let temp = tempfile::tempdir().unwrap();
    let measurement = temp.path().join("measurement");
    write_measurement(&generated, &measurement).unwrap();
    let frames_path = temp.path().join("response-frames.json");
    for (name, shape, signatures) in [
        ("target", &generated.target, 96),
        ("comparative", &generated.comparative, 24),
    ] {
        let response = build_signed_test_response(shape, &pairing, &SYNTHETIC_VAULT_SEED).unwrap();
        fs::write(
            &frames_path,
            serde_json::to_vec(&response_frames(&response)).unwrap(),
        )
        .unwrap();
        let receipt = verify_response_capture(&measurement, name, &frames_path).unwrap();
        assert_eq!(receipt.actual_signatures, signatures);
    }

    let response =
        build_signed_test_response(&generated.comparative, &pairing, &SYNTHETIC_VAULT_SEED)
            .unwrap();

    let wrong_children = response
        .children()
        .iter()
        .enumerate()
        .map(|(index, child)| {
            let mut signatures = child.signatures().to_vec();
            if index == 0 {
                signatures[0].signature[0] ^= 1;
            }
            SigningRoundResponseItem::new(signatures)
        })
        .collect::<Vec<_>>();
    let wrong = SigningRoundResponse::new(
        &generated.comparative.request,
        response.aggregate_review_hash(),
        wrong_children,
    )
    .unwrap();
    fs::write(
        &frames_path,
        serde_json::to_vec(&response_frames(&wrong)).unwrap(),
    )
    .unwrap();
    assert!(verify_response_capture(&measurement, "comparative", &frames_path).is_err());

    let mut reordered = response
        .children()
        .iter()
        .map(|child| SigningRoundResponseItem::new(child.signatures().to_vec()))
        .collect::<Vec<_>>();
    reordered.swap(0, 1);
    let reordered = SigningRoundResponse::new(
        &generated.comparative.request,
        response.aggregate_review_hash(),
        reordered,
    )
    .unwrap();
    fs::write(
        &frames_path,
        serde_json::to_vec(&response_frames(&reordered)).unwrap(),
    )
    .unwrap();
    assert!(verify_response_capture(&measurement, "comparative", &frames_path).is_err());
    let missing = response
        .children()
        .iter()
        .take(response.children().len() - 1)
        .map(|child| SigningRoundResponseItem::new(child.signatures().to_vec()))
        .collect();
    assert!(
        SigningRoundResponse::new(
            &generated.comparative.request,
            response.aggregate_review_hash(),
            missing,
        )
        .is_err()
    );
}

#[test]
fn private_account_input_rejects_network_permissions_and_corruption() {
    let pairing = public_mainnet_pairing();
    let bytes = Message::AccountExport(pairing).encode_zeroizing().unwrap();
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("pairing.pb");
    fs::write(&path, &bytes).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
    assert!(read_private_account_export(&path, NetworkId::Mainnet).is_ok());
    assert!(read_private_account_export(&path, NetworkId::Testnet).is_err());

    let raw_path = temp.path().join("account.ufvk");
    fs::write(
        &raw_path,
        public_mainnet_pairing().canonical_ufvk.as_bytes(),
    )
    .unwrap();
    fs::set_permissions(&raw_path, fs::Permissions::from_mode(0o600)).unwrap();
    let raw = read_private_account_export(&raw_path, NetworkId::Mainnet).unwrap();
    assert_eq!(
        raw.account_commitment,
        public_mainnet_pairing().account_commitment
    );
    assert_eq!(raw.account_index, 0);

    fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
    assert!(read_private_account_export(&path, NetworkId::Mainnet).is_err());
    fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
    let mut corrupted = bytes;
    let last = corrupted.len() - 1;
    corrupted[last] ^= 1;
    fs::write(&path, corrupted).unwrap();
    assert!(read_private_account_export(&path, NetworkId::Mainnet).is_err());
}
