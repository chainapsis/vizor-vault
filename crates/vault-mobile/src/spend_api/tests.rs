use super::*;
use vault_protocol::{Message, ReviewHash};
use vault_store::native_vault::{VaultDraft, WORD_COUNT};
fn vault_material() -> vault_store::native_vault::VaultMaterial {
    let mut words = [0; WORD_COUNT];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Mainnet).unwrap();

    draft.complete_restore().unwrap()
}

fn request() -> vault_protocol::SigningRequest {
    let bytes = match selected_network() {
        NetworkId::Testnet => {
            include_bytes!("../../../../fixtures/native-vault/request.cbor").as_slice()
        }
        NetworkId::Mainnet => crate::tests::selected_vault_wires().1.as_slice(),
    };
    let Message::SigningRoundRequest(round) =
        Message::decode_for_ur_type(vault_protocol::UrMessageType::RoundRequest.as_str(), bytes)
            .unwrap()
    else {
        panic!("kind-2 request")
    };
    round.children()[0].request().clone()
}

fn payment_review() -> (SpendReview, ReviewHash) {
    // Other ABI tests switch the process network. Keep the fixture,
    // policy and viewing context on the same selection.
    let _serial = crate::global_c_abi_test_guard();
    let material = vault_material();
    let context = vault_core::signing_account::SigningAccountContext::from_account_export(
        &material.account_export().unwrap(),
    )
    .unwrap();
    let request = request();
    let validated = context
        .validate_member(
            SpendPolicy::provisional(selected_network()),
            &request,
            vault_core::spend::SpendScope::Single,
        )
        .unwrap();
    let review = validated.review().clone();
    assert_eq!(review.schema_version, 1);
    (review, *validated.review_hash())
}

fn projection_facts<'a>(
    aggregate: &'a [u8; 32],
    request_digest: &'a [u8; 32],
) -> RoundReviewProjectionFacts<'a> {
    static OPERATION: [u8; 32] = [0x01; 32];
    static ACCOUNT: [u8; 32] = [0x02; 32];
    static MEMBER_CHANGE_INDEX_REVIEWS: [SigningRoundMemberChangeIndexReview; 8] = [
        SigningRoundMemberChangeIndexReview::new(0, false),
        SigningRoundMemberChangeIndexReview::new(1, false),
        SigningRoundMemberChangeIndexReview::new(2, false),
        SigningRoundMemberChangeIndexReview::new(3, false),
        SigningRoundMemberChangeIndexReview::new(4, false),
        SigningRoundMemberChangeIndexReview::new(5, false),
        SigningRoundMemberChangeIndexReview::new(6, false),
        SigningRoundMemberChangeIndexReview::new(7, false),
    ];
    RoundReviewProjectionFacts {
        voting: None,
        operation_id: &OPERATION,
        request_digest,
        network: selected_network(),
        account_commitment: &ACCOUNT,
        member_count: 1,
        review_binding: aggregate,
        fee_zat: 20_000,
        fee_above_standard: false,
        change_index_unusual: false,
        member_change_index_reviews: &MEMBER_CHANGE_INDEX_REVIEWS,
        total_leaving_zat: 30_000,
        projected_response_canonical_bytes: 512,
        projected_response_fragment_count: 2,
        pools: &[],
        verified_intermediates: &[],
    }
}

#[test]
fn round_projection_schema1_matches_test_host_coin_arrays_on_v5_and_v6() {
    let (mut review, hash) = payment_review();
    // Exercise serialization only. A version change does not produce a signable spend.
    for version in [5, 6] {
        review.transaction_version = version;
        let native = serde_json::to_value(RoundMemberJson::new(&review, *hash.as_bytes())).unwrap();
        let encoded =
            vault_test_host::round_fixture::review_json(&review, hash.as_bytes()).unwrap();
        let host: Value = serde_json::from_slice(&encoded).unwrap();
        assert_eq!(host["quantum_safe_inputs"], json!([]));
        assert_eq!(host["transparent_inputs"], json!([]));
        assert_eq!(host, native, "v{version}");
    }
}

#[test]
fn round_projection_schema1_preserves_empty_transparent_inputs() {
    let (review, hash) = payment_review();
    let aggregate = [0x11; 32];
    let request_digest = [0x12; 32];
    let bytes = encode_round_review_json(
        projection_facts(&aggregate, &request_digest),
        std::iter::once((
            0,
            vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
            hash,
        )),
    )
    .unwrap();
    let value: Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(value["schema_version"], 1);
    assert_eq!(value["profile"], "signing_request");
    assert_eq!(
        value["content"]["members"][0]["review"]["schema_version"],
        1
    );
    assert_eq!(
        value["content"]["members"][0]["review"]["transparent_inputs"],
        json!([])
    );
}

#[test]
fn round_terminal_change_fact_is_not_inferred_from_member_candidates() {
    let (mut review, hash) = payment_review();
    review.change_index_unusual = true;
    let aggregate = [0x11; 32];
    let request_digest = [0x12; 32];

    let bytes = encode_round_review_json(
        projection_facts(&aggregate, &request_digest),
        std::iter::once((
            0,
            vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
            hash,
        )),
    )
    .unwrap();
    let value: Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(
        value["content"]["members"][0]["review"]["change_index_unusual"],
        true
    );
    assert_eq!(
        value["content"]["members"][0]["change_index_unusual"],
        false
    );
    assert_eq!(value["content"]["change_index_unusual"], false);

    review.change_index_unusual = false;
    let mut facts = projection_facts(&aggregate, &request_digest);
    facts.change_index_unusual = true;
    let terminal = [SigningRoundMemberChangeIndexReview::new(0, true)];
    facts.member_change_index_reviews = &terminal;
    let bytes = encode_round_review_json(
        facts,
        std::iter::once((
            0,
            vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
            hash,
        )),
    )
    .unwrap();
    let value: Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(
        value["content"]["members"][0]["review"]["change_index_unusual"],
        false
    );
    assert_eq!(value["content"]["members"][0]["change_index_unusual"], true);
    assert_eq!(value["content"]["change_index_unusual"], true);
}

#[test]
fn round_projection_schema1_serializes_every_transparent_input_field() {
    let (mut review, hash) = payment_review();
    review.transparent_inputs.push(ReviewedTransparentInput {
        action_index: 7,
        prevout_txid: [0x21; 32],
        prevout_index: 8,
        value_zat: 9,
        pubkey: [0x02; 33],
        scope: TransparentInputScope::Ephemeral,
        child_index: 10,
        sighash_type: 1,
        sighash: [0x22; 32],
    });
    let aggregate = [0x11; 32];
    let request_digest = [0x12; 32];
    let facts = projection_facts(&aggregate, &request_digest);
    let bytes = encode_round_review_json(
        facts,
        std::iter::once((
            0,
            vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
            hash,
        )),
    )
    .unwrap();
    let value: Value = serde_json::from_slice(&bytes).unwrap();
    let input = &value["content"]["members"][0]["review"]["transparent_inputs"][0];
    assert_eq!(input.as_object().unwrap().len(), 9);
    assert_eq!(input["action_index"], 7);
    assert_eq!(input["prevout_txid"], hex::encode([0x21; 32]));
    assert_eq!(input["prevout_index"], 8);
    assert_eq!(input["value_zat"], 9);
    assert_eq!(input["pubkey"], hex::encode([0x02; 33]));
    assert_eq!(input["scope"], "ephemeral");
    assert_eq!(input["child_index"], 10);
    assert_eq!(input["sighash_type"], 1);
    assert_eq!(input["sighash"], hex::encode([0x22; 32]));
}

#[test]
fn round_projection_schema1_rejects_wrong_schema_and_oversized_member() {
    let (mut review, hash) = payment_review();
    review.schema_version = 2;
    assert_eq!(
        encode_round_review_json(
            projection_facts(&[0x11; 32], &[0x12; 32]),
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash
            )),
        )
        .unwrap_err(),
        VaultNativeStatus::BindingMismatch
    );
    review.schema_version = 1;
    let mut oversized_address = review.clone();
    oversized_address.outputs[0].address = "x".repeat(vault_core::MAX_REVIEW_ADDRESS_BYTES + 1);
    assert_eq!(
        encode_round_review_json(
            projection_facts(&[0x11; 32], &[0x12; 32]),
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(
                    &oversized_address,
                ),
                hash
            )),
        )
        .unwrap_err(),
        VaultNativeStatus::BindingMismatch
    );

    let member_len = |review: &SpendReview, ordinal, hash: ReviewHash| {
        serde_json::to_vec(&RoundMemberEnvelope {
            ordinal,
            change_index_unusual: false,
            coin_funding: presentation::member_coin_funding(review),
            amounts: member_amounts(review).unwrap(),
            review: RoundMemberJson::new(review, *hash.as_bytes()),
        })
        .unwrap()
        .len()
    };
    for output in &mut review.outputs {
        output.address = "x".to_owned();
    }
    let padding_output = review.outputs[0].clone();
    while member_len(&review, 0, hash)
        + review.outputs.len() * (vault_core::MAX_REVIEW_ADDRESS_BYTES - 1)
        < MAX_REVIEW_JSON_BYTES
    {
        review.outputs.push(padding_output.clone());
    }
    let mut member_padding = MAX_REVIEW_JSON_BYTES - member_len(&review, 0, hash);
    for output in &mut review.outputs {
        let added = member_padding.min(vault_core::MAX_REVIEW_ADDRESS_BYTES - 1);
        output.address.push_str(&"x".repeat(added));
        member_padding -= added;
    }
    assert_eq!(member_padding, 0);
    assert_eq!(member_len(&review, 0, hash), MAX_REVIEW_JSON_BYTES);
    encode_round_review_json(
        projection_facts(&[0x11; 32], &[0x12; 32]),
        std::iter::once((
            0,
            vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
            hash,
        )),
    )
    .unwrap();

    let expandable_index = review
        .outputs
        .iter()
        .position(|output| output.address.len() < vault_core::MAX_REVIEW_ADDRESS_BYTES)
        .unwrap();
    review.outputs[expandable_index].address.push('x');
    assert_eq!(member_len(&review, 0, hash), MAX_REVIEW_JSON_BYTES + 1);
    assert_eq!(
        encode_round_review_json(
            projection_facts(&[0x11; 32], &[0x12; 32]),
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash
            )),
        )
        .unwrap_err(),
        VaultNativeStatus::ResponseLimit
    );

    review.outputs[expandable_index].address.pop();
    // Full members before the last one, which is trimmed to land the whole
    // round review exactly on its limit.
    let full = MAX_OUTPUT_BYTES.div_ceil(MAX_REVIEW_JSON_BYTES) - 1;
    let first = review.clone();
    let mut last = review;
    let aggregate = [0x11; 32];
    let request_digest = [0x12; 32];
    let encode_round = |last: &SpendReview, cap| {
        let mut facts = projection_facts(&aggregate, &request_digest);
        facts.member_count = full as u32 + 1;
        encode_round_review_json_with_cap(
            facts,
            std::iter::repeat_n(&first, full)
                .chain(std::iter::once(last))
                .collect::<Vec<_>>()
                .into_iter()
                .enumerate()
                .map(|(ordinal, review)| {
                    (
                        ordinal as u32,
                        vault_core::signing_round_verification::SigningMemberReview::Payment(
                            review,
                        ),
                        hash,
                    )
                }),
            cap,
        )
    };
    let oversized_wrapper = encode_round(&last, MAX_OUTPUT_BYTES + 4096).unwrap();
    let wrapper_overage = oversized_wrapper.len() - MAX_OUTPUT_BYTES;
    assert!(wrapper_overage > 0);
    let mut wrapper_padding = wrapper_overage;
    for output in &mut last.outputs {
        let removed = wrapper_padding.min(output.address.len() - 1);
        output.address.truncate(output.address.len() - removed);
        wrapper_padding -= removed;
    }
    assert_eq!(wrapper_padding, 0);

    assert_eq!(
        encode_round(&last, MAX_OUTPUT_BYTES).unwrap().len(),
        MAX_OUTPUT_BYTES
    );
    last.outputs[0].address.push('x');
    // Measure the complete wrapper through strict readback with exactly
    // one test-only byte of headroom. No member hits its own limit.
    assert!(member_len(&last, full as u32, hash) < MAX_REVIEW_JSON_BYTES);
    assert_eq!(
        encode_round(&last, MAX_OUTPUT_BYTES + 1).unwrap().len(),
        MAX_OUTPUT_BYTES + 1
    );
    assert!(matches!(
        encode_round(&last, MAX_OUTPUT_BYTES),
        Err(VaultNativeStatus::ResponseLimit)
    ));
}

#[test]
fn round_projection_strict_validator_rejects_key_hex_scope_and_ordinal_mutations() {
    let (mut review, hash) = payment_review();
    review.transparent_inputs.push(ReviewedTransparentInput {
        action_index: 0,
        prevout_txid: [0x31; 32],
        prevout_index: 1,
        value_zat: 2,
        pubkey: [0x02; 33],
        scope: TransparentInputScope::External,
        child_index: 3,
        sighash_type: 1,
        sighash: [0x32; 32],
    });
    let aggregate = [0x41; 32];
    let request_digest = [0x42; 32];
    let facts = projection_facts(&aggregate, &request_digest);
    let encode_facts = projection_facts(&aggregate, &request_digest);
    let bytes = encode_round_review_json(
        encode_facts,
        std::iter::once((
            0,
            vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
            hash,
        )),
    )
    .unwrap();
    let expected = [RoundMemberEnvelope {
        ordinal: 0,
        change_index_unusual: false,
        coin_funding: presentation::member_coin_funding(&review),
        amounts: member_amounts(&review).unwrap(),
        review: RoundMemberJson::new(&review, *hash.as_bytes()),
    }];
    for mutate in [
        |value: &mut Value| {
            value["content"]
                .as_object_mut()
                .unwrap()
                .remove("fee_above_standard");
        },
        |value: &mut Value| {
            value["content"]
                .as_object_mut()
                .unwrap()
                .remove("change_index_unusual");
        },
        |value: &mut Value| {
            value["content"]["fee_above_standard"] = json!(true);
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]["fee_above_standard"] = json!(true);
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]
                .as_object_mut()
                .unwrap()
                .remove("fee_above_standard");
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]
                .as_object_mut()
                .unwrap()
                .remove("change_index_unusual");
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]
                .as_object_mut()
                .unwrap()
                .remove("opaque_zero_outputs");
        },
        |value: &mut Value| {
            value["content"]["members"][0]
                .as_object_mut()
                .unwrap()
                .remove("change_index_unusual");
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]["inputs"][0]
                .as_object_mut()
                .unwrap()
                .remove("address_source");
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]["inputs"][0]["address_source"] =
                json!("one_time");
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]["inputs"][0]["address_source"] = json!(21);
        },
        |value: &mut Value| value["content"]["members"][0]["ordinal"] = json!(8),
        |value: &mut Value| value["content"]["members"][0]["review"]["review_hash"] = json!("0"),
        |value: &mut Value| value["operation_id"] = json!(hex::encode([0x99; 32])),
        |value: &mut Value| value["review_binding"] = json!(hex::encode([0x98; 32])),
        |value: &mut Value| value["content"]["fee_zat"] = json!("20000"),
        |value: &mut Value| {
            value["content"]["members"].as_array_mut().unwrap().clear();
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]["transparent_inputs"][0]["scope"] =
                json!("change")
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]["transparent_inputs"][0]
                .as_object_mut()
                .unwrap()
                .insert("unknown".to_owned(), json!(true));
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]["outputs"][0]["address"] =
                json!("x".repeat(vault_core::MAX_REVIEW_ADDRESS_BYTES + 1));
        },
        |value: &mut Value| {
            value["content"]["members"][0]["review"]["outputs"][0]["address"] =
                json!("not printable\n");
        },
    ] {
        let mut value: Value = serde_json::from_slice(&bytes).unwrap();
        mutate(&mut value);
        let mutated = serde_json::to_vec(&value).unwrap();
        assert_eq!(
            strict_round_review_json(&mutated, &expected, &facts),
            Err(VaultNativeStatus::BindingMismatch)
        );
    }
}

#[test]
fn round_projection_strict_validator_binds_each_opaque_count_pool_and_presence() {
    let (mut review, hash) = payment_review();
    // A controlled projection source isolates JSON equality from transaction
    // admission. These constructed facts are not evidence that a PCZT meets
    // the private, same-Action counterpart predicate.
    let input = review
        .inputs
        .iter()
        .find(|input| input.authorization == InputAuthorization::Required && input.value_zat > 0)
        .unwrap()
        .clone();
    for index in 0..2 {
        let mut orchard_input = input.clone();
        orchard_input.pool = ReviewPool::Orchard;
        orchard_input.action_index = index;
        orchard_input.nullifier = [0x71 + index as u8; 32];
        review.inputs.push(orchard_input);
    }
    review.opaque_zero_outputs = vec![OpaqueZeroOutputCount {
        pool: ReviewPool::Orchard,
        count: 2,
    }];
    let positive_required_orchard_inputs = review
        .inputs
        .iter()
        .filter(|input| {
            input.pool == ReviewPool::Orchard
                && input.authorization == InputAuthorization::Required
                && input.value_zat > 0
        })
        .count();
    assert_eq!(positive_required_orchard_inputs, 2);

    let aggregate = [0x71; 32];
    let request_digest = [0x72; 32];
    let bytes = encode_round_review_json(
        projection_facts(&aggregate, &request_digest),
        std::iter::once((
            0,
            vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
            hash,
        )),
    )
    .unwrap();
    let facts = projection_facts(&aggregate, &request_digest);
    let expected = [RoundMemberEnvelope {
        ordinal: 0,
        change_index_unusual: false,
        coin_funding: presentation::member_coin_funding(&review),
        amounts: member_amounts(&review).unwrap(),
        review: RoundMemberJson::new(&review, *hash.as_bytes()),
    }];
    assert_eq!(strict_round_review_json(&bytes, &expected, &facts), Ok(()));

    // Both 2 and 1 fit the positive-input consistency ceiling. The native
    // generation boundary must compare the exact count, including an
    // undercount, rather than treating that ceiling as authority.
    assert!(1 < positive_required_orchard_inputs);
    for (case, mutate) in [
        (
            "in-bound undercount",
            (|value: &mut Value| {
                value["opaque_zero_outputs"][0]["count"] = json!(1);
            }) as fn(&mut Value),
        ),
        ("overcount", |value: &mut Value| {
            value["opaque_zero_outputs"][0]["count"] = json!(3);
        }),
        ("wrong pool", |value: &mut Value| {
            value["opaque_zero_outputs"][0]["pool"] = json!("ironwood");
        }),
        ("missing field", |value: &mut Value| {
            value.as_object_mut().unwrap().remove("opaque_zero_outputs");
        }),
        ("missing entry", |value: &mut Value| {
            value["opaque_zero_outputs"] = json!([]);
        }),
        ("extra entry", |value: &mut Value| {
            value["opaque_zero_outputs"] = json!([
                {"pool": "orchard", "count": 2},
                {"pool": "ironwood", "count": 1}
            ]);
        }),
    ] {
        let mut value: Value = serde_json::from_slice(&bytes).unwrap();
        mutate(&mut value["content"]["members"][0]["review"]);
        let mutated = serde_json::to_vec(&value).unwrap();
        // Exercise generation-time comparison directly. approve() accepts
        // no caller-edited review JSON and is not invoked by this test.
        assert_eq!(
            strict_round_review_json(&mutated, &expected, &facts),
            Err(VaultNativeStatus::BindingMismatch),
            "{case}"
        );
    }
}

#[test]
fn round_projection_capped_writer_rejects_plus_one_without_partial_write() {
    let mut bytes = Vec::new();
    bytes.try_reserve_exact(4).unwrap();
    let mut writer = CappedReviewWriter {
        bytes: &mut bytes,
        cap: 4,
    };
    assert_eq!(writer.write(&[1, 2, 3, 4]).unwrap(), 4);
    assert!(writer.write(&[5]).is_err());
    assert_eq!(writer.bytes.as_slice(), &[1, 2, 3, 4]);

    let mut counter = CountingWriter {
        len: usize::MAX,
        cap: usize::MAX,
    };
    assert!(counter.write(&[1]).is_err());

    let mut reserve = Vec::<u8>::new();
    assert!(reserve.try_reserve_exact(usize::MAX).is_err());

    let (review, hash) = payment_review();
    let aggregate = [0x61; 32];
    let request_digest = [0x62; 32];
    let exact = encode_round_review_json_with_cap(
        projection_facts(&aggregate, &request_digest),
        std::iter::once((
            0,
            vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
            hash,
        )),
        MAX_OUTPUT_BYTES,
    )
    .unwrap();
    assert_eq!(
        encode_round_review_json_with_cap(
            projection_facts(&aggregate, &request_digest),
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash
            )),
            exact.len(),
        )
        .unwrap()
        .as_slice(),
        exact.as_slice()
    );
    assert_eq!(
        encode_round_review_json_with_cap(
            projection_facts(&aggregate, &request_digest),
            std::iter::once((
                0,
                vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
                hash
            )),
            exact.len() - 1,
        )
        .unwrap_err(),
        VaultNativeStatus::ResponseLimit
    );
}

fn amounts_case(roles: &[(OutputRole, ReviewPool, u64)], sapling: bool) -> SpendReview {
    let (mut review, _) = payment_review();
    let template = review.outputs[0].clone();
    review.outputs = roles
        .iter()
        .enumerate()
        .map(
            |(index, &(role, pool, amount_zat))| vault_core::spend::SpendOutput {
                pool,
                action_index: index as u32,
                role,
                amount_zat,
                ..template.clone()
            },
        )
        .collect();
    review
        .required_signatures
        .retain(|s| s.pool != ReviewPool::Sapling);
    review
        .action_counts
        .retain(|c| c.pool != ReviewPool::Sapling);
    if sapling {
        review.required_signatures.push(SignatureLocation {
            pool: ReviewPool::Sapling,
            action_index: 0,
        });
        review.action_counts.push(ActionCount {
            pool: ReviewPool::Sapling,
            actions: 2,
        });
    }
    review
}

#[test]
fn member_amounts_equal_the_member_output_facts() {
    use OutputRole::{ClaimedOwnPayment, ExternalPayment, OwnedExternalPayment, OwnedInternal};
    use ReviewPool::{Ironwood, Sapling, Transparent};
    let amounts = |destination_zat, change_zat, retained_zat, unlisted_change_zat| MemberAmounts {
        destination_zat,
        change_zat,
        retained_zat,
        unlisted_change_zat,
    };
    for (name, outputs, sapling, expected) in [
        // Paying outputs are the destination; owned change is listed separately.
        (
            "send with change",
            vec![
                (ExternalPayment, Ironwood, 200),
                (OwnedExternalPayment, Ironwood, 30),
                (ClaimedOwnPayment, Transparent, 40),
                (OwnedInternal, Ironwood, 700),
                (OwnedInternal, Ironwood, 50),
            ],
            false,
            amounts(240, 750, 750, 750),
        ),
        // A zero-value external payment still makes the member a payment.
        (
            "zero payment",
            vec![(ExternalPayment, Ironwood, 0), (OwnedInternal, Ironwood, 9)],
            false,
            amounts(0, 9, 9, 9),
        ),
        // An owned self-payment is the destination of a move.
        (
            "owned destination",
            vec![
                (OwnedExternalPayment, Transparent, 300),
                (OwnedInternal, Ironwood, 60),
            ],
            false,
            amounts(300, 60, 60, 60),
        ),
        // Without destinations, every owned output is the moved value and no
        // change is listed apart from it.
        (
            "internal move",
            vec![(OwnedInternal, Ironwood, 500), (OwnedInternal, Ironwood, 5)],
            false,
            amounts(505, 505, 505, 0),
        ),
        // A shielded Sapling move lists every valued output as a destination.
        (
            "sapling move",
            vec![
                (OwnedExternalPayment, Sapling, 400),
                (OwnedExternalPayment, Sapling, 0),
                (OwnedInternal, Sapling, 80),
            ],
            true,
            amounts(480, 80, 480, 0),
        ),
        // An owned transparent payment keeps a Sapling member a payment.
        (
            "sapling public owned payment",
            vec![
                (OwnedExternalPayment, Transparent, 120),
                (OwnedExternalPayment, Sapling, 0),
                (OwnedInternal, Sapling, 15),
            ],
            true,
            amounts(120, 15, 15, 15),
        ),
    ] {
        let review = amounts_case(&outputs, sapling);
        assert_eq!(member_amounts(&review).unwrap(), expected, "{name}");
    }
}

/// Prepared rounds with aggregate pools and intermediates are covered by the
/// live review display tests.
#[test]
fn round_amounts_equal_member_facts() {
    let (review, hash) = payment_review();
    let aggregate = [0x51; 32];
    let request_digest = [0x52; 32];
    let bytes = encode_round_review_json(
        projection_facts(&aggregate, &request_digest),
        std::iter::once((
            0,
            vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
            hash,
        )),
    )
    .unwrap();
    let value: Value = serde_json::from_slice(&bytes).unwrap();
    let presentation = &value["content"]["presentation"];
    // These facts carry no aggregate pools.
    assert_eq!(presentation["external_outgoing_zat"], 0);
    let member = member_amounts(&review).unwrap();
    assert_eq!(
        value["content"]["members"][0]["amounts"],
        json!({
            "destination_zat": member.destination_zat,
            "change_zat": member.change_zat,
            "retained_zat": member.retained_zat,
            "unlisted_change_zat": member.unlisted_change_zat,
        })
    );
    // One member without verified intermediates lists its own change.
    assert_eq!(
        presentation["unlisted_change_zat"],
        member.unlisted_change_zat
    );
    let change: u64 = review
        .outputs
        .iter()
        .filter(|output| output.role == OutputRole::OwnedInternal)
        .map(|output| output.amount_zat)
        .sum();
    assert!(change > 0);
    assert_eq!(member.change_zat, change);
}

#[test]
fn round_projection_strict_validator_rejects_tampered_amounts() {
    let (review, hash) = payment_review();
    let aggregate = [0x61; 32];
    let request_digest = [0x62; 32];
    let bytes = encode_round_review_json(
        projection_facts(&aggregate, &request_digest),
        std::iter::once((
            0,
            vault_core::signing_round_verification::SigningMemberReview::Payment(&review),
            hash,
        )),
    )
    .unwrap();
    let facts = projection_facts(&aggregate, &request_digest);
    let expected = [RoundMemberEnvelope {
        ordinal: 0,
        change_index_unusual: false,
        coin_funding: presentation::member_coin_funding(&review),
        amounts: member_amounts(&review).unwrap(),
        review: RoundMemberJson::new(&review, *hash.as_bytes()),
    }];
    assert_eq!(strict_round_review_json(&bytes, &expected, &facts), Ok(()));
    let original: Value = serde_json::from_slice(&bytes).unwrap();
    for pointer in [
        "/content/presentation/external_outgoing_zat",
        "/content/presentation/unlisted_change_zat",
        "/content/members/0/amounts/destination_zat",
        "/content/members/0/amounts/change_zat",
        "/content/members/0/amounts/retained_zat",
        "/content/members/0/amounts/unlisted_change_zat",
    ] {
        let mut changed = original.clone();
        let field = changed.pointer_mut(pointer).unwrap();
        *field = json!(field.as_u64().unwrap() + 1);
        let mut missing = original.clone();
        let (parent, key) = pointer.rsplit_once('/').unwrap();
        missing
            .pointer_mut(parent)
            .unwrap()
            .as_object_mut()
            .unwrap()
            .remove(key)
            .unwrap();
        for tampered in [changed, missing] {
            assert_eq!(
                strict_round_review_json(
                    &serde_json::to_vec(&tampered).unwrap(),
                    &expected,
                    &facts
                ),
                Err(VaultNativeStatus::BindingMismatch),
                "{pointer}"
            );
        }
    }
    let mut extra = original.clone();
    extra["content"]["members"][0]["amounts"]["fee_zat"] = json!(0);
    assert_eq!(
        strict_round_review_json(&serde_json::to_vec(&extra).unwrap(), &expected, &facts),
        Err(VaultNativeStatus::BindingMismatch)
    );
}
