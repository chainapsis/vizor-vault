fn transparent_output_with_classification(
    classification: TransparentOutputClassification,
) -> ReviewedTransparentOutput {
    ReviewedTransparentOutput {
        action_index: 0,
        value_zat: 1,
        script_pubkey: vec![0x51],
        classification,
    }
}

#[test]
fn transparent_change_warning_covers_all_own_scopes_strictly_above_threshold() {
    use crate::transparent_inputs::TransparentInputScope;

    for (child_index, expected) in [(999, false), (1_000, false), (1_001, true)] {
        let output = transparent_output_with_classification(
            TransparentOutputClassification::VerifiedChange {
                pubkey: [0x02; 33],
                scope: TransparentInputScope::Internal,
                child_index,
            },
        );
        assert_eq!(transparent_change_index_unusual(&output), expected);
    }

    let maximum =
        transparent_output_with_classification(TransparentOutputClassification::VerifiedChange {
            pubkey: [0x02; 33],
            scope: TransparentInputScope::Internal,
            child_index: 0x7fff_ffff,
        });
    assert!(transparent_change_index_unusual(&maximum));

    for classification in [
        TransparentOutputClassification::OwnedExternal {
            pubkey: [0x02; 33],
            child_index: 1_001,
        },
        TransparentOutputClassification::VerifiedChange {
            pubkey: [0x02; 33],
            scope: TransparentInputScope::Ephemeral,
            child_index: 1_001,
        },
    ] {
        let output = transparent_output_with_classification(classification);
        assert!(transparent_change_index_unusual(&output));
    }
    let external =
        transparent_output_with_classification(TransparentOutputClassification::External);
    assert!(!transparent_change_index_unusual(&external));
}

#[test]
fn validated_spend_pczt_uses_movable_zeroizing_ownership() {
    let validated = fixture("ordinary-zero-change");
    let cloned: Zeroizing<Vec<u8>> = validated.exact_pczt.clone();
    assert_eq!(&cloned[..], &validated.exact_pczt[..]);
    let moved: Zeroizing<Vec<u8>> = validated.exact_pczt;
    assert!(!moved.is_empty());
}

use super::*;
use crate::MAX_REVIEW_ADDRESS_BYTES;
use zcash_protocol::consensus::Parameters as _;

#[test]
fn nu8_checks_each_real_source_only_when_sapling_outputs_exist() {
    use crate::SupportedConsensusBranch::{Nu6_3, Nu7, Nu8};
    let sapling = SignatureLocation {
        pool: ReviewPool::Sapling,
        action_index: 0,
    };
    assert!(validate_sapling_sources(Nu8, true, std::slice::from_ref(&sapling), &[]).is_ok());
    for pool in [
        ReviewPool::Transparent,
        ReviewPool::Orchard,
        ReviewPool::Ironwood,
    ] {
        let required = [
            sapling.clone(),
            SignatureLocation {
                pool,
                action_index: 0,
            },
        ];
        assert!(matches!(
            validate_sapling_sources(Nu8, true, &required, &[]),
            Err(SpendError::UnsupportedSapling)
        ));
        assert!(validate_sapling_sources(Nu8, false, &required, &[]).is_ok());
        for branch in [Nu6_3, Nu7] {
            assert!(validate_sapling_sources(branch, true, &required, &[]).is_ok());
        }
    }
}

#[test]
fn nu8_only_exempts_verified_zero_ironwood_inputs_outside_sapling() {
    use crate::SupportedConsensusBranch::{Nu7, Nu8};
    let required = [SignatureLocation {
        pool: ReviewPool::Sapling,
        action_index: 0,
    }];
    for (pool, authorization, value_zat, allowed) in [
        (
            ReviewPool::Ironwood,
            InputAuthorization::PreauthorizedDummy,
            0,
            true,
        ),
        (
            ReviewPool::Ironwood,
            InputAuthorization::PreauthorizedDummy,
            1,
            false,
        ),
        (ReviewPool::Ironwood, InputAuthorization::Required, 0, false),
        (ReviewPool::Orchard, InputAuthorization::Required, 0, false),
        (
            ReviewPool::Orchard,
            InputAuthorization::PreauthorizedDummy,
            0,
            false,
        ),
        (ReviewPool::Sapling, InputAuthorization::Required, 1, true),
        (
            ReviewPool::Sapling,
            InputAuthorization::PreauthorizedDummy,
            0,
            true,
        ),
    ] {
        let inputs = [SpendInput {
            pool,
            action_index: 0,
            value_zat,
            nullifier: [0; 32],
            randomized_key: [0; 32],
            authorization,
            address_source: AddressSource::Standard,
        }];
        let result = validate_sapling_sources(Nu8, true, &required, &inputs);
        if allowed {
            result.unwrap();
        } else {
            assert!(matches!(result, Err(SpendError::UnsupportedSapling)));
        }
        validate_sapling_sources(Nu8, false, &required, &inputs).unwrap();
        validate_sapling_sources(Nu7, true, &required, &inputs).unwrap();
    }
}

#[test]
fn bounded_preflight_distinguishes_malformed_pczt_from_resource_limits() {
    let policy = SpendPolicy::provisional(NetworkId::Testnet);
    for bytes in [b"not a PCZT".as_slice(), b"PCZT\xff\xff\xff\xff".as_slice()] {
        assert!(matches!(
            preflight_spend_bytes(policy, bytes),
            Err(SpendError::Parse(_))
        ));
    }
    let oversized = vec![0; policy.max_signer_pczt_bytes + 1];
    assert!(matches!(
        preflight_spend_bytes(policy, &oversized),
        Err(SpendError::ResourceBytes(_))
    ));
    assert_eq!(
        spend_preflight_error(crate::Error::CollectionTooLarge),
        SpendError::ResourceCollections
    );
}

#[test]
fn external_transparent_output_requires_its_declaration() {
    let network = NetworkId::Testnet;
    let export = crate::public_test_contexts::export(network, "native-payment");
    let signing =
        crate::signing_account::SigningAccountContext::from_account_export(&export).unwrap();
    let pczt = Pczt::parse(include_bytes!(
        "../../../../fixtures/pczt-validation/tex-payment.pczt"
    ))
    .unwrap();
    let context = Some(signing.transparent_context());
    let (pczt, declared) = analyze_transparent_outputs(network, pczt, context).unwrap();
    assert_eq!(declared.review[0].role, OutputRole::ExternalPayment);
    let stripped = pczt::roles::redactor::Redactor::new(pczt)
        .redact_transparent_with(|mut bundle| {
            bundle.redact_outputs(|mut output| output.clear_user_address())
        })
        .finish();
    assert!(matches!(
        analyze_transparent_outputs(network, stripped, context),
        Err(SpendError::MissingData(MissingData::RecipientAddress))
    ));
}

fn fixture_request(name: &str) -> (SigningRequest, AccountContext) {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/producer-contract")
        .join(name)
        .join("signer.pczt");
    let bytes = std::fs::read(path).unwrap();
    let account = crate::public_test_contexts::account(NetworkId::Testnet, "payment");
    let request = SigningRequest::new(
        RequestId::new([0x42; 32]),
        NetworkId::Testnet,
        account.account_commitment,
        bytes,
    )
    .unwrap();
    (request, account)
}

fn fixture(name: &str) -> ValidatedSpend {
    let (request, account) = fixture_request(name);
    validate_fixture_member(
        SpendPolicy::provisional(NetworkId::Testnet),
        &request,
        &account,
        SpendScope::Single,
    )
    .unwrap()
}

fn canonical_addresses_around_review_limit(
    network: NetworkId,
    receiver: &[u8],
) -> (String, String) {
    use zcash_address::unified::{Address, Encoding, Receiver};

    let orchard: [u8; 43] = receiver.try_into().unwrap();
    let mut within = None;
    for unknown_bytes in 0..MAX_REVIEW_ADDRESS_BYTES {
        let address = Address::try_from_items(
            zcash_address::unified::Revision::R0,
            vec![
                Receiver::Orchard(orchard),
                Receiver::Unknown {
                    typecode: 16,
                    data: vec![0x42; unknown_bytes],
                },
            ]
            .into_iter()
            .map(zcash_address::unified::Uitem::Data)
            .collect(),
        )
        .unwrap()
        .encode(&network_params(network).network_type());
        if address.len() <= MAX_REVIEW_ADDRESS_BYTES {
            within = Some(address);
        } else {
            return (within.unwrap(), address);
        }
    }
    panic!("canonical UA family did not cross the review-address limit")
}

fn replace_external_address(
    source: &ValidatedSpend,
    external: &SpendOutput,
    address: String,
) -> SigningRequest {
    let wire: pczt::v2::Pczt = postcard::from_bytes(&source.exact_pczt[8..]).unwrap();
    let mut json = serde_json::to_value(wire).unwrap();
    let pool = match external.pool {
        ReviewPool::Orchard => "orchard",
        ReviewPool::Ironwood => "ironwood",
        ReviewPool::QuantumSafe => "quantum_safe",
        _ => unreachable!(),
    };
    json[pool]["actions"][external.action_index as usize]["output"]["user_address"] =
        serde_json::json!(address);
    let wire: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
    SigningRequest::new(
        source.request_id,
        source.policy.network,
        source.account_commitment,
        wire.serialize(),
    )
    .unwrap()
}

#[test]
fn validates_fixed_anchor_producer_shapes() {
    for name in [
        "maximum-no-change",
        "ordinary-zero-change",
        "ordinary-positive-change",
        "ordinary-four-change",
        "ordinary-self-payment",
        "ordinary-multi-input",
        "v5-orchard-to-transparent",
        "v6-ironwood-to-transparent",
        "v6-both-input-pools",
        "immediate-migration-1-inputs",
        "immediate-migration-16-inputs",
        "immediate-migration-17-inputs",
        "preparation-consolidation-0",
        "preparation-consolidation-1",
        "preparation-fanout-0",
        "preparation-multi-stage-0",
    ] {
        let validated = fixture(name);
        assert_eq!(validated.review.schema_version, 1, "{name}");
    }
}

#[test]
fn revalidated_digests_match_the_pinned_signer_and_effects() {
    for name in [
        "v5-orchard-to-transparent",
        "v6-ironwood-to-transparent",
        "v6-both-input-pools",
        "immediate-migration-1-inputs",
        "preparation-fanout-0",
        "ordinary-positive-change",
    ] {
        let reviewed = fixture(name);
        let retained = reviewed.pczt().as_ptr();
        let mut pczt = Pczt::parse(reviewed.pczt()).unwrap();
        pczt.resolve_fields().unwrap();
        let expected = Signer::new(pczt.clone()).unwrap().shielded_sighash();
        let txid = crate::transaction_effect_hash(pczt).unwrap();
        let fresh = reviewed.revalidate_exact().unwrap();
        assert_eq!(retained, fresh.pczt().as_ptr());
        assert_eq!(fresh.shielded_sighash(), &expected, "{name}");
        assert_eq!(fresh.effect_hash(), &txid, "{name}");
    }
}

#[test]
fn precomputed_scopes_match_full_viewing_key_for_both_scopes_and_rotation() {
    let (_, account) = fixture_request("ordinary-positive-change");
    for scope in [Scope::External, Scope::Internal] {
        for index in [0u64, 1, 97, u64::MAX] {
            let receiver = account.orchard_fvk.address_at(index, scope);
            assert_eq!(
                account.orchard_scope(&receiver),
                account.orchard_fvk.scope_for_address(&receiver)
            );
            assert!(
                account.owned_address(&receiver)
                    == orchard_only_address(account.network(), &receiver)
            );
        }
    }
}

#[test]
fn changed_orchard_padding_signature_fails_after_both_pools_are_collected() {
    let (request, account) = fixture_request("immediate-migration-1-inputs");
    let pczt = Pczt::parse(request.pczt()).unwrap();
    let signature = pczt
        .orchard()
        .actions()
        .iter()
        .find_map(|a| a.spend().spend_auth_sig().as_ref())
        .expect("Orchard padding");
    let mut bytes = Zeroizing::new(request.pczt().to_vec());
    let at = bytes
        .windows(signature.len())
        .position(|w| w == signature)
        .unwrap();
    bytes[at] ^= 1;
    let changed = SigningRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        std::mem::take(&mut *bytes),
    )
    .unwrap();
    assert!(matches!(
        validate_fixture_member(SpendPolicy::provisional(request.network), &changed, &account, SpendScope::Single),
        Err(SpendError::InvalidCommitment(reason)) if reason.contains("invalid dummy signature")
    ));
}

#[test]
fn rejects_unknown_review_schemas() {
    let validated = fixture("ordinary-positive-change");
    for schema in [0, 2, 3, 4, u8::MAX] {
        let mut review = validated.review().clone();
        review.schema_version = schema;
        assert_eq!(
            encode_review_protobuf(&review),
            Err(SpendError::ReviewBinding)
        );
        assert_eq!(hash_review(&review), Err(SpendError::ReviewBinding));
    }
}

#[test]
fn spend_review_hash_has_a_golden_value() {
    let review = fixture("ordinary-positive-change");
    let encoded = encode_review_protobuf(review.review()).unwrap();
    assert_eq!(&encoded[..2], &[0x0a, 32]); // required request_id
    crate::wire_binding_vectors::assert_vector("spend-review-protobuf", &encoded);
    crate::wire_binding_vectors::assert_vector(
        "spend-review-protobuf-sha256",
        &Sha256::digest(&encoded),
    );
    crate::wire_binding_vectors::assert_vector(
        "spend-review-hash",
        review.review_hash().as_bytes(),
    );
    let domain = vizor_vault_protocol::hash_domains::SPEND_REVIEW;
    assert_eq!(domain.last(), Some(&0));
    assert_eq!(domain.iter().filter(|&&b| b == 0).count(), 1);
    assert_eq!(
        Sha256::new()
            .chain_update(domain)
            .chain_update(&encoded)
            .finalize()
            .as_slice(),
        review.review_hash().as_bytes()
    );
    let mut enriched = review.review().clone();
    let input = enriched
        .inputs
        .iter()
        .position(|input| input.authorization == InputAuthorization::Required)
        .unwrap();
    enriched.inputs[input].address_source = AddressSource::OneTime;
    let one_time = encode_review_protobuf(&enriched).unwrap();
    let one_time_hash = hash_review(&enriched).unwrap();
    assert_ne!(one_time_hash, *review.review_hash().as_bytes());
    assert_ne!(one_time, encoded);
    enriched.inputs[input].address_source = AddressSource::Refund;
    let refund = encode_review_protobuf(&enriched).unwrap();
    let refund_hash = hash_review(&enriched).unwrap();
    assert_ne!(refund_hash, one_time_hash);
    assert_ne!(refund_hash, *review.review_hash().as_bytes());
    assert_ne!(refund, encoded);
    assert_ne!(refund, one_time);
    enriched.inputs[input].address_source = AddressSource::Standard;
    assert_eq!(encode_review_protobuf(&enriched).unwrap(), encoded);

    let mut flag_only = review.review().clone();
    flag_only.change_index_unusual = !flag_only.change_index_unusual;
    assert_eq!(encode_review_protobuf(&flag_only).unwrap(), encoded);
    assert_eq!(
        hash_review(&flag_only).unwrap(),
        *review.review_hash().as_bytes()
    );

    let mut display_only = review.review().clone();
    let mut zero_output = display_only.outputs[0].clone();
    zero_output.amount_zat = 0;
    display_only.outputs.push(zero_output);
    display_only
        .opaque_zero_outputs
        .push(OpaqueZeroOutputCount {
            pool: ReviewPool::Orchard,
            count: 1,
        });
    display_only.change_index_unusual = true;
    assert_eq!(encode_review_protobuf(&display_only).unwrap(), encoded);
    assert_eq!(
        hash_review(&display_only).unwrap(),
        *review.review_hash().as_bytes()
    );

    let mut transparent_zero = display_only.outputs[0].clone();
    transparent_zero.pool = ReviewPool::Transparent;
    transparent_zero.amount_zat = 0;
    display_only.outputs.push(transparent_zero);
    assert_ne!(encode_review_protobuf(&display_only).unwrap(), encoded);
    assert_ne!(
        hash_review(&display_only).unwrap(),
        *review.review_hash().as_bytes(),
        "transparent zero-value outputs were already part of the frozen v1 preimage",
    );

    display_only.schema_version = 1;
    assert_eq!(
        &encode_review_protobuf(&display_only).unwrap()[..2],
        &[0x0a, 32]
    );
}

#[test]
fn zip317_revision_zero_is_a_fixed_comparison_without_fee_admission() {
    use crate::SupportedConsensusBranch::*;
    for (branch, unit) in [(Nu6_3, 5_000), (Nu7, 1_000), (Nu8, 1_000), (Nu9, 1_000)] {
        assert_eq!(conventional_fee(branch, 0).unwrap(), 2 * unit);
        assert_eq!(conventional_fee(branch, 18).unwrap(), 18 * unit);
        assert_eq!(
            conventional_fee(branch, usize::MAX),
            Err(SpendError::Overflow)
        );
    }
    assert_eq!(zip317_rev0_fee(0), 10_000);
    assert_eq!(zip317_rev0_fee(18), 90_000);
    for (actual, standard, surplus, warning) in [
        (0u64, 10_000u64, 0u64, false),
        (2_000, 10_000, 0, false),
        (10_000, 10_000, 0, false),
        (15_001, 10_000, 5_001, true),
    ] {
        assert_eq!(actual.saturating_sub(standard), surplus);
        assert_eq!(fee_above_zip317_rev0(actual, 2), warning);
    }
}

#[test]
fn refuses_sapling_outputs_without_a_positive_owned_sapling_source() {
    let (request, account) = fixture_request("v5-orchard-to-sapling");
    assert!(matches!(
        validate_fixture_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &request,
            &account,
            SpendScope::Single,
        ),
        Err(SpendError::SaplingNewFunds)
    ));

    let mut pczt = Pczt::parse(request.pczt()).unwrap();
    pczt = pczt::roles::redactor::Redactor::new(pczt)
        .redact_sapling_with(|mut bundle| {
            bundle.redact_outputs(|mut output| output.clear_value());
        })
        .finish();
    let incomplete = SigningRequest::new(
        RequestId::new([0x43; 32]),
        NetworkId::Testnet,
        account.account_commitment(),
        pczt.serialize().unwrap(),
    )
    .unwrap();
    assert!(matches!(
        validate_fixture_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &incomplete,
            &account,
            SpendScope::Single,
        ),
        Err(SpendError::SaplingNewFunds)
    ));
}

#[test]
fn review_items_and_canonical_bytes_have_independent_bounds() {
    let (request, account) = fixture_request("ordinary-positive-change");
    let mut item_policy = SpendPolicy::provisional(NetworkId::Testnet);
    item_policy.max_review_items = 1;
    assert_eq!(
        validate_fixture_member(item_policy, &request, &account, SpendScope::Single,)
            .err()
            .expect("review item bound must fail"),
        SpendError::ResourceReviewItems
    );

    let mut byte_policy = SpendPolicy::provisional(NetworkId::Testnet);
    byte_policy.max_review_protobuf_bytes = 1;
    assert_eq!(
        validate_fixture_member(byte_policy, &request, &account, SpendScope::Single,)
            .err()
            .expect("review byte bound must fail"),
        SpendError::ResourceReviewBytes
    );
}

#[test]
fn distinguishes_owned_zero_spends_from_preauthorized_dummies() {
    let owned_zero = fixture("preparation-consolidation-0");
    assert!(owned_zero.review.inputs.iter().any(|input| {
        input.value_zat == 0 && input.authorization == InputAuthorization::Required
    }));
    let padded = fixture("v6-both-input-pools");
    assert!(padded.review.inputs.iter().any(|input| {
        input.value_zat == 0 && input.authorization == InputAuthorization::PreauthorizedDummy
    }));
}

#[test]
fn captures_verified_shielded_fact_associations_without_padding_edges() {
    let ordinary = fixture("ordinary-positive-change");
    let facts = ordinary.verified_facts();
    assert_eq!(facts.effect_hash, *ordinary.effect_hash());
    assert_eq!(facts.shielded_sighash, *ordinary.shielded_sighash());

    for fact in &facts.shielded_inputs {
        let reviewed = ordinary
            .review()
            .inputs
            .iter()
            .find(|input| {
                input.pool == fact.pool
                    && input.action_index == fact.action_index
                    && input.authorization == InputAuthorization::Required
            })
            .expect("every input fact is tied to one required reviewed input");
        assert_eq!(fact.value_zat, reviewed.value_zat);
        assert_eq!(fact.nullifier, reviewed.nullifier);
        assert_ne!(fact.recipient, [0; 43]);
        assert_ne!(fact.note_commitment, [0; 32]);
    }

    for output in ordinary
        .review()
        .outputs
        .iter()
        .filter(|output| output.pool != ReviewPool::Transparent)
    {
        let fact = facts
            .shielded_outputs
            .iter()
            .find(|fact| fact.pool == output.pool && fact.action_index == output.action_index)
            .expect("every positive reviewed output retains its verified commitment");
        assert_eq!(fact.value_zat, output.amount_zat);
        assert_eq!(fact.receiver.as_ref().unwrap().as_slice(), output.receiver);
        assert_eq!(fact.role, Some(output.role));
        assert_ne!(fact.note_commitment, [0; 32]);
    }

    let padded = fixture("v6-both-input-pools");
    let padding_outputs = padded
        .verified_facts()
        .shielded_outputs
        .iter()
        .filter(|output| output.value_zat == 0)
        .collect::<Vec<_>>();
    assert!(!padding_outputs.is_empty());
    assert!(
        padding_outputs
            .iter()
            .all(|output| output.receiver.is_none() && output.role.is_none())
    );
    assert!(padded.review().inputs.iter().any(|input| {
        input.authorization == InputAuthorization::PreauthorizedDummy
            && !padded
                .verified_facts()
                .shielded_inputs
                .iter()
                .any(|fact| fact.pool == input.pool && fact.action_index == input.action_index)
    }));

    let owned_zero = fixture("preparation-consolidation-0");
    assert!(
        owned_zero
            .verified_facts()
            .shielded_inputs
            .iter()
            .any(|fact| {
                fact.value_zat == 0
                    && owned_zero.review().inputs.iter().any(|input| {
                        input.pool == fact.pool
                            && input.action_index == fact.action_index
                            && input.authorization == InputAuthorization::Required
                    })
            })
    );
}

#[test]
fn reports_no_change_and_all_change_outputs_without_relabeling_self_payment() {
    let no_change = fixture("maximum-no-change");
    assert!(
        !no_change
            .review
            .outputs
            .iter()
            .any(|output| output.role == OutputRole::OwnedInternal)
    );
    let multiple = fixture("ordinary-four-change");
    assert_eq!(
        multiple
            .review
            .outputs
            .iter()
            .filter(|output| output.role == OutputRole::OwnedInternal)
            .count(),
        4
    );
    let self_payment = fixture("ordinary-self-payment");
    assert!(
        self_payment
            .review
            .outputs
            .iter()
            .any(|output| output.role == OutputRole::OwnedExternalPayment)
    );
}

#[test]
fn rejects_foreign_spends_and_duplicate_actions() {
    let (original, _) = fixture_request("v6-both-input-pools");
    let foreign = crate::public_test_contexts::account(NetworkId::Testnet, "foreign-payment");
    let foreign_request = SigningRequest::new(
        original.request_id,
        NetworkId::Testnet,
        foreign.account_commitment,
        original.pczt().to_vec(),
    )
    .unwrap();
    assert!(matches!(
        validate_fixture_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &foreign_request,
            &foreign,
            SpendScope::Single,
        ),
        Err(SpendError::AccountMismatch)
    ));

    let (request, account) = fixture_request("v6-both-input-pools");
    let wire: pczt::v2::Pczt = postcard::from_bytes(&request.pczt()[8..]).unwrap();
    let mut json = serde_json::to_value(wire).unwrap();
    let actions = json["orchard"]["actions"].as_array_mut().unwrap();
    actions.push(actions[0].clone());
    let duplicated: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
    let duplicated_request = SigningRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        duplicated.serialize(),
    )
    .unwrap();
    assert!(
        validate_fixture_member(
            SpendPolicy::provisional(NetworkId::Testnet),
            &duplicated_request,
            &account,
            SpendScope::Single,
        )
        .is_err()
    );
}

#[test]
fn rejects_output_address_substitution() {
    let source = fixture("ordinary-positive-change");
    let wrong_address = fixture("ordinary-self-payment")
        .review
        .outputs
        .iter()
        .find(|output| output.role == OutputRole::OwnedExternalPayment)
        .unwrap()
        .address
        .clone();
    let external = source
        .review
        .outputs
        .iter()
        .find(|output| output.role == OutputRole::ExternalPayment)
        .unwrap();
    let pczt = Pczt::parse(&source.exact_pczt).unwrap();
    let updater = pczt::roles::updater::Updater::new(pczt);
    let updater = match external.pool {
        ReviewPool::Orchard => updater.update_orchard_with(|mut bundle| {
            bundle.update_action_with(external.action_index as usize, |mut action| {
                action.set_output_user_address(wrong_address.clone());
                Ok(())
            })
        }),
        ReviewPool::Ironwood => updater.update_ironwood_with(|mut bundle| {
            bundle.update_action_with(external.action_index as usize, |mut action| {
                action.set_output_user_address(wrong_address);
                Ok(())
            })
        }),
        _ => unreachable!(),
    }
    .unwrap();
    let mutated = updater.finish().serialize().unwrap();
    let request = SigningRequest::new(
        source.request_id,
        source.policy.network,
        source.account_commitment,
        mutated,
    )
    .unwrap();
    assert!(matches!(
        validate_fixture_member(source.policy, &request, &source.account, SpendScope::Single,),
        Err(SpendError::InvalidCommitment(_))
    ));
}

#[test]
fn canonical_external_address_limit_is_typed_and_preserves_version_ordering() {
    let source = fixture("ordinary-positive-change");
    let external = source
        .review
        .outputs
        .iter()
        .find(|output| output.role == OutputRole::ExternalPayment)
        .unwrap();
    let (within, over) = canonical_addresses_around_review_limit(
        source.policy.network,
        external.receiver.as_slice(),
    );
    assert!(within.len() <= MAX_REVIEW_ADDRESS_BYTES);
    assert!(over.len() > MAX_REVIEW_ADDRESS_BYTES);

    let accepted = replace_external_address(&source, external, within);
    validate_fixture_member(
        source.policy,
        &accepted,
        &source.account,
        SpendScope::Single,
    )
    .unwrap();

    let rejected = replace_external_address(&source, external, over);
    assert!(matches!(
        validate_fixture_member(
            source.policy,
            &rejected,
            &source.account,
            SpendScope::Single,
        ),
        Err(SpendError::ResourceAddress)
    ));

    let wire: pczt::v2::Pczt = postcard::from_bytes(&rejected.pczt()[8..]).unwrap();
    let mut json = serde_json::to_value(wire).unwrap();
    json["global"]["tx_version"] = serde_json::json!(4);
    let wire: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
    let unsupported = SigningRequest::new(
        rejected.request_id,
        rejected.network,
        rejected.account_commitment,
        wire.serialize(),
    )
    .unwrap();
    assert!(matches!(
        validate_fixture_member(
            source.policy,
            &unsupported,
            &source.account,
            SpendScope::Single,
        ),
        Err(SpendError::UnsupportedTransactionVersion)
    ));
}

#[test]
fn payment_response_checks_the_reviewed_sighash_before_applying_signatures() {
    let mut validated = fixture("v6-both-input-pools");
    let signatures = validated
        .required_signatures()
        .iter()
        .map(|location| vizor_vault_protocol::ActionSignature {
            pool: location.pool.into(),
            action_index: location.action_index,
            signature: [0; 64].into(),
        })
        .collect();
    let response = SigningResponse::new(
        validated.request_id,
        validated.account_commitment,
        validated.request_digest,
        validated.review_hash,
        signatures,
    )
    .unwrap();
    // The coordinates match. With intact facts the placeholder signatures
    // reach signature verification, but a changed review must fail sooner.
    assert!(matches!(
        verify_spend_response(&validated, &response),
        Err(SpendError::Signing(_))
    ));
    validated.review.shielded_sighash[0] ^= 1;
    assert_eq!(
        verify_spend_response(&validated, &response),
        Err(SpendError::ReviewBinding)
    );
}

#[test]
fn revalidation_checks_keyless_notes_against_the_selected_account() {
    let (request, account) = fixture_request("ordinary-multi-input");
    let mut wire = serde_json::to_value(
        pczt::v2::Pczt::try_from(Pczt::parse(request.pczt()).unwrap()).unwrap(),
    )
    .unwrap();
    for action in wire["ironwood"]["actions"].as_array_mut().unwrap() {
        action["spend"]["fvk"] = serde_json::Value::Null;
    }
    let encode = |value| {
        serde_json::from_value::<pczt::v2::Pczt>(value)
            .unwrap()
            .serialize()
    };
    let clean = SigningRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        encode(wire.clone()),
    )
    .unwrap();
    let validate = || {
        validate_fixture_member(
            SpendPolicy::provisional(request.network),
            &clean,
            &account,
            SpendScope::Single,
        )
        .unwrap()
    };
    validate().revalidate_exact().unwrap();
    for field in ["nullifier", "rk", "recipient", "rho", "rseed", "alpha"] {
        let mut bad = wire.clone();
        let actions = &mut bad["ironwood"]["actions"];
        actions[0]["spend"][field] = if field == "recipient" {
            serde_json::json!(
                crate::public_test_contexts::account(request.network, "foreign-payment")
                    .orchard_fvk
                    .address_at(0u32, Scope::External)
                    .to_raw_address_bytes()
                    .to_vec()
            )
        } else {
            actions[1]["spend"][field].clone()
        };
        let mut retained = validate();
        *retained.exact_pczt = encode(bad);
        // A mismatched digest alone would fail later as ReviewBinding.
        assert!(
            matches!(
                retained.revalidate_exact(),
                Err(SpendError::AccountMismatch
                    | SpendError::InvalidCommitment(_)
                    | SpendError::Parse(_))
            ),
            "{field}"
        );
    }
}

#[test]
fn revalidation_rejects_request_review_and_exact_set_substitution() {
    let mut request_substitution = fixture("ordinary-positive-change");
    request_substitution.exact_pczt = fixture("ordinary-zero-change").exact_pczt;
    assert_eq!(
        revalidate_validated_spend(request_substitution).err(),
        Some(SpendError::ReviewBinding)
    );

    let mut omitted_zero_spend = fixture("preparation-consolidation-0");
    let zero_position = omitted_zero_spend
        .review
        .inputs
        .iter()
        .position(|input| {
            input.value_zat == 0 && input.authorization == InputAuthorization::Required
        })
        .unwrap();
    let location = omitted_zero_spend
        .review
        .required_signatures
        .remove(zero_position);
    assert_eq!(location.action_index, zero_position as u32);
    assert_eq!(
        revalidate_validated_spend(omitted_zero_spend).err(),
        Some(SpendError::ReviewBinding)
    );

    let mut changed_review = fixture("ordinary-positive-change");
    changed_review.review.outputs[0].amount_zat += 1;
    changed_review.review.fee_zat += 1;
    changed_review.review.required_signatures[0].pool = ReviewPool::Ironwood;
    assert_eq!(
        revalidate_validated_spend(changed_review).err(),
        Some(SpendError::ReviewBinding)
    );
}

#[test]
fn deferred_anchor_updates_preserve_effects_sighash_and_required_set() {
    for name in [
        "scheduled-child-consolidation-0",
        "scheduled-child-direct-canonical-0",
        "scheduled-child-fanout-0",
        "scheduled-child-multi-stage-0",
    ] {
        let before = fixture(name);
        let after = fixture(&format!("{name}-after-anchor-update"));
        assert_eq!(before.effect_hash(), after.effect_hash(), "{name}");
        assert_eq!(
            before.shielded_sighash(),
            after.shielded_sighash(),
            "{name}"
        );
        assert_eq!(
            before.required_signatures(),
            after.required_signatures(),
            "{name}"
        );
    }
}
