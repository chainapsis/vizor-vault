#[path = "../../test-support/current_account.rs"]
mod current_account;
use orchard::primitives::redpallas::{Signature, SpendAuth, VerificationKey};
use pczt::{Pczt, roles::updater::Updater};
use serde_json::Value;
use vizor_vault_core::{
    RequestId, SigningRequest, SupportedConsensusBranch, TransactionBranch,
    governance::{
        GovernanceContext, PaddingOpening, RealNoteOpening, context_key, validate_delegation,
    },
    signing_account::SigningAccountContext,
    spend::{SpendPolicy, SpendScope},
};

#[path = "../../test-support/governance/governance.rs"]
mod support;
use support::{bytes, context};

fn json_pczt(raw: &[u8]) -> Value {
    serde_json::to_value(pczt::v2::Pczt::try_from(Pczt::parse(raw).unwrap()).unwrap()).unwrap()
}
fn raw_pczt(value: Value) -> Vec<u8> {
    serde_json::from_value::<pczt::v2::Pczt>(value)
        .unwrap()
        .serialize()
}

#[path = "../../test-support/governance/governance_fixture.rs"]
mod fixture_support;
use fixture_support::{FIXTURES, account, decorate};

#[path = "../../test-support/governance/tx1_profile_fixture.rs"]
mod tx1_fixtures;

fn changed_branch_pczt(original: &[u8], raw_branch: u32) -> Vec<u8> {
    let mut value = json_pczt(original);
    value["global"]["consensus_branch_id"] = serde_json::json!(raw_branch);
    raw_pczt(value)
}

fn request(context: &SigningAccountContext, pczt: Vec<u8>) -> SigningRequest {
    let account = context.account_export();
    SigningRequest::new(
        RequestId::new([0x51; 32]),
        account.network,
        account.account_commitment,
        pczt,
    )
    .unwrap()
}

#[test]
fn governance_predicate_matches_all_sdk_pczts_and_original_reference_signatures() {
    let mut count = 0;
    for fixture in &FIXTURES {
        let context = account(fixture);
        let policy = SpendPolicy::provisional(context.account_export().network);
        let manifest: Value = serde_json::from_str(fixture.manifest).unwrap();
        for i in 0..fixture.pczts.len() {
            let decorated = decorate(fixture, i);
            let validated =
                validate_delegation(&context, policy, &request(&context, decorated.clone()))
                    .unwrap();
            let review = validated.review();
            assert_eq!(
                review.raw_amount_zat,
                manifest["bundles"][i]["raw_bundle_weight_zatoshi"]
                    .as_u64()
                    .unwrap()
            );
            assert_eq!(
                review.delegated_amount_zat,
                manifest["bundles"][i]["delegated_weight_zatoshi"]
                    .as_u64()
                    .unwrap()
            );
            assert_eq!(
                review.shielded_sighash,
                bytes(&manifest["bundles"][i]["pczt_sighash_hex"])
            );
            assert_eq!(validated.required_signatures().len(), 1);
            assert_eq!(validated.required_signatures()[0].action_index, 0);
            let pczt = Pczt::parse(&decorated).unwrap();
            let rk = *pczt.ironwood().actions()[0].spend().rk();
            assert_eq!(rk, bytes(&manifest["bundles"][i]["rk_hex"]));
            let signature =
                Signature::<SpendAuth>::from(<[u8; 64]>::try_from(fixture.signatures[i]).unwrap());
            VerificationKey::<SpendAuth>::try_from(rk)
                .unwrap()
                .verify(&review.shielded_sighash, &signature)
                .unwrap();
            count += 1;
        }
    }
    assert_eq!(count, 12);
}

#[test]
fn governance_context_free_pczts_are_rejected_as_payments_without_a_fee_floor() {
    let mut accepted = Vec::new();
    let mut count = 0;
    for fixture in &FIXTURES {
        let context = account(fixture);
        let _account = context.account_context();
        let policy = SpendPolicy::provisional(context.account_export().network);
        for (ordinal, pczt) in fixture.pczts.iter().enumerate() {
            let original = request(&context, pczt.to_vec());
            assert!(validate_delegation(&context, policy, &original).is_err());
            if context
                .validate_member(policy, &original, SpendScope::Single)
                .is_ok()
            {
                accepted.push((context.account_export().network, ordinal));
            }
            count += 1;
        }
    }
    assert_eq!(count, 12);
    assert!(
        accepted.is_empty(),
        "delegation-shaped payments accepted: {accepted:?}"
    );
}

fn delegation_with_payment(fixture: &fixture_support::Fixture, input: u64) -> Vec<u8> {
    use orchard::{
        Note,
        keys::{FullViewingKey, SpendAuthorizingKey, SpendingKey},
        note::{NoteVersion, RandomSeed, Rho},
        value::NoteValue,
    };
    use pczt::roles::signer::Signer;
    use zcash_address::unified::{Address, Encoding, Receiver};
    use zcash_protocol::consensus::NetworkType;

    let dummy = input == 0;
    let mut wire = json_pczt(fixture.pczts[0]);
    let donor = json_pczt(fixture.pczts[1]);
    assert_eq!(wire["ironwood"]["anchor"], donor["ironwood"]["anchor"]);
    let mut action = donor["ironwood"]["actions"][0].clone();
    assert_ne!(
        wire["ironwood"]["actions"][0]["spend"]["nullifier"],
        action["spend"]["nullifier"]
    );
    let parsed = Pczt::parse(fixture.pczts[1]).unwrap();
    let output = parsed.ironwood().actions()[0].output().recipient().unwrap();
    let network = account(fixture).account_export().network;
    let address = Address::try_from_items(
        zcash_address::unified::Revision::R0,
        vec![Receiver::Orchard(output)]
            .into_iter()
            .map(zcash_address::unified::Uitem::Data)
            .collect(),
    )
    .unwrap()
    .encode(&match network {
        vizor_vault_core::NetworkId::Mainnet => NetworkType::Main,
        vizor_vault_core::NetworkId::Testnet => NetworkType::Test,
    });
    action["cv_net"] = Value::Null;
    action["output"]["cmx"] = Value::Null;
    action["output"]["value"] = serde_json::json!(if dummy { 0 } else { 1 });
    action["output"]["user_address"] = serde_json::json!(address);
    action["output"]["enc_ciphertext"] = serde_json::json!({"MemoPlaintext": []});
    if input != 1 {
        // Rebuild both notes when the input changes, including the output rho.
        // The seed and all note material come only from the public SDK fixture.
        fn array<const N: usize>(value: &Value) -> [u8; N] {
            value
                .as_array()
                .unwrap()
                .iter()
                .map(|v| u8::try_from(v.as_u64().unwrap()).unwrap())
                .collect::<Vec<_>>()
                .try_into()
                .unwrap()
        }
        let spend = &action["spend"];
        let fvk = FullViewingKey::from_bytes(&array(&spend["fvk"])).unwrap();
        let rho = Rho::from_bytes(&array(&spend["rho"])).unwrap();
        let rseed = RandomSeed::from_bytes(array(&spend["rseed"]), &rho).unwrap();
        let recipient =
            orchard::Address::from_raw_address_bytes(&array(&spend["recipient"])).unwrap();
        let note = Note::from_parts(
            recipient,
            NoteValue::from_raw(input),
            rho,
            rseed,
            NoteVersion::V3,
        )
        .unwrap();
        action["spend"]["value"] = serde_json::json!(input);
        action["spend"]["nullifier"] = serde_json::json!(note.nullifier(&fvk).to_bytes());
        let output_rho = Rho::from_bytes(&note.nullifier(&fvk).to_bytes()).unwrap();
        let output_seed =
            RandomSeed::from_bytes(array(&action["output"]["rseed"]), &output_rho).unwrap();
        let output_note = Note::from_parts(
            orchard::Address::from_raw_address_bytes(&output).unwrap(),
            NoteValue::from_raw(u64::from(!dummy)),
            output_rho,
            output_seed,
            NoteVersion::V3,
        )
        .unwrap();
        use zcash_note_encryption::Domain;
        let encryptor =
            orchard::note_encryption::OrchardNoteEncryption::new(None, output_note, [0; 512]);
        action["output"]["ephemeral_key"] = serde_json::json!(
            orchard::note_encryption::OrchardDomain::epk_bytes(encryptor.epk()).0
        );
    }
    wire["ironwood"]["actions"]
        .as_array_mut()
        .unwrap()
        .push(action);
    wire["ironwood"]["value_sum"] = serde_json::json!([1 + input.saturating_sub(1), false]);
    let raw = raw_pczt(wire);
    if !dummy {
        return raw;
    }
    let manifest: Value = serde_json::from_str(fixture.manifest).unwrap();
    let seed = bytes::<64>(&manifest["public_synthetic_seed_hex"]);
    let coin_type = if network == vizor_vault_core::NetworkId::Mainnet {
        133
    } else {
        1
    };
    let sk = SpendingKey::from_zip32_seed(&seed, coin_type, zip32::AccountId::ZERO).unwrap();
    let mut pczt = Pczt::parse(&raw).unwrap();
    pczt.resolve_fields().unwrap();
    let mut signer = Signer::new(pczt).unwrap();
    signer
        .sign_ironwood(1, &SpendAuthorizingKey::from(&sk))
        .unwrap();
    signer.finish().serialize().unwrap()
}

#[test]
fn mixed_delegation_action_is_rejected_independently_of_payment_padding_and_expiry() {
    use vizor_vault_core::spend::SpendError;

    let mut accepted = Vec::new();
    for fixture in FIXTURES.iter().filter(|fixture| fixture.pczts.len() == 2) {
        let context = account(fixture);
        let policy = SpendPolicy::provisional(context.account_export().network);
        for (name, raw) in [
            ("payment", delegation_with_payment(fixture, 2)),
            ("v2 with payment", {
                // Only the first action is reserved. The second pays one
                // zatoshi from two, so the bundle balance is nonzero.
                let mut wire = json_pczt(&delegation_with_payment(fixture, 2));
                let first = &mut wire["ironwood"]["actions"][0];
                first["cv_net"] = Value::Null;
                first["output"]["cmx"] = Value::Null;
                first["output"]["value"] = serde_json::json!(1);
                first["output"]["enc_ciphertext"] = serde_json::json!({"MemoPlaintext": []});
                wire["ironwood"]["value_sum"] = serde_json::json!([1, false]);
                raw_pczt(wire)
            }),
            ("dummy", delegation_with_payment(fixture, 0)),
            ("expiry", {
                let mut wire = json_pczt(fixture.pczts[0]);
                wire["global"]["expiry_height"] = serde_json::json!(4_000_000);
                raw_pczt(wire)
            }),
        ] {
            let request = request(&context, raw);
            use vizor_vault_core::signing_round_verification::{
                SigningRoundLimits, SigningRoundPrepareError, prepare_request,
            };
            use vizor_vault_protocol::{
                logical_manifest::LogicalOperationId,
                signing_round::{SigningRoundRequest, SigningRoundRequestChild},
            };
            let round = SigningRoundRequest::new(
                LogicalOperationId::new([0x57; 32]),
                request.network,
                request.account_commitment,
                vec![SigningRoundRequestChild::new(0, request.clone())],
            )
            .unwrap();
            let limits = SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 64).unwrap();
            match prepare_request(&context, policy, round, limits) {
                Ok(_) => accepted.push((context.account_export().network, "round")),
                Err(error) => assert_eq!(
                    error,
                    SigningRoundPrepareError::InvalidTransaction(SpendError::UnsupportedShape(
                        "delegation-shaped payment"
                    ))
                ),
            }
            match context.validate_member(policy, &request, SpendScope::Single) {
                Ok(_) => accepted.push((context.account_export().network, name)),
                Err(error) => assert_eq!(
                    error,
                    SpendError::UnsupportedShape("delegation-shaped payment")
                ),
            }
        }
    }
    assert!(
        accepted.is_empty(),
        "mixed delegation variants accepted: {accepted:?}"
    );
}

#[test]
fn ordinary_payment_action_remains_admitted_when_delegation_action_is_removed() {
    for fixture in FIXTURES.iter().filter(|fixture| fixture.pczts.len() == 2) {
        let context = account(fixture);
        let mut wire = json_pczt(&delegation_with_payment(fixture, 2));
        wire["ironwood"]["actions"]
            .as_array_mut()
            .unwrap()
            .remove(0);
        wire["ironwood"]["value_sum"] = serde_json::json!([1, false]);
        let payment = request(&context, raw_pczt(wire));
        let validated = context
            .validate_member(
                SpendPolicy::provisional(context.account_export().network),
                &payment,
                SpendScope::Single,
            )
            .unwrap();
        assert_eq!(validated.review().fee_zat, 1);
        assert_eq!(validated.required_signatures().len(), 1);
        assert_eq!(validated.review().external_payment_zat, 1);
    }
}

#[test]
fn current_member_policy_rejects_context_free_delegations_at_the_exact_branch() {
    let mut count = 0;
    for fixture in &FIXTURES {
        let context = account(fixture);
        for raw in fixture.pczts {
            let pczt = Pczt::parse(raw).unwrap();
            assert!(!pczt.global().proprietary().contains_key(context_key()));
            // Use the actual supported branch, so rejection cannot be an
            // accidental mismatch between the test policy and its fixture.
            let branch = TransactionBranch::try_from(*pczt.global().consensus_branch_id()).unwrap();
            let policy = SpendPolicy::provisional_exact(context.account_export().network, branch);
            let payment = request(&context, raw.to_vec());
            assert!(
                context
                    .validate_member(policy, &payment, SpendScope::Single)
                    .is_err()
            );
            count += 1;
        }
    }
    assert_eq!(count, 12);
}

#[test]
fn owned_hotkey_does_not_turn_a_delegation_into_a_payment() {
    let f = &FIXTURES[0];
    let context = account(f);
    let policy = SpendPolicy::provisional(context.account_export().network);
    let mut wire = json_pczt(f.pczts[0]);
    let action = &mut wire["ironwood"]["actions"][0];
    action["output"]["recipient"] = action["spend"]["recipient"].clone();
    action["output"]["cmx"] = Value::Null;
    action["output"]["user_address"] =
        Value::String(context.account_context().orchard_receive_address([0; 11]));
    action["output"]["enc_ciphertext"] = serde_json::json!({"MemoPlaintext": []});
    use orchard::{
        Note, NoteVersion,
        note::{RandomSeed, Rho},
        value::NoteValue,
    };
    use zcash_note_encryption::Domain;
    let rho =
        Rho::from_bytes(&serde_json::from_value(action["spend"]["nullifier"].clone()).unwrap())
            .unwrap();
    let seed = RandomSeed::from_bytes(
        serde_json::from_value(action["output"]["rseed"].clone()).unwrap(),
        &rho,
    )
    .unwrap();
    let fvk =
        orchard::keys::FullViewingKey::from_bytes(&context.account_context().orchard_fvk_bytes())
            .unwrap();
    let note = Note::from_parts(
        fvk.address_at(0u32, orchard::keys::Scope::External),
        NoteValue::from_raw(0),
        rho,
        seed,
        NoteVersion::V3,
    )
    .unwrap();
    let encryptor = orchard::note_encryption::OrchardNoteEncryption::new(None, note, [0; 512]);
    action["output"]["ephemeral_key"] =
        serde_json::json!(orchard::note_encryption::OrchardDomain::epk_bytes(encryptor.epk()).0);
    let member = request(&context, raw_pczt(wire));
    assert!(matches!(
        context.validate_member(policy, &member, SpendScope::Single),
        Err(vizor_vault_core::spend::SpendError::UnsupportedShape(
            "delegation-shaped payment"
        ))
    ));
}

#[test]
fn plaintext_and_reencoded_delegations_are_not_payments() {
    use vizor_vault_core::spend::SpendError;

    for fixture in &FIXTURES {
        let context = account(fixture);
        let policy = SpendPolicy::provisional(context.account_export().network);
        for raw in fixture.pczts {
            let mut wire = json_pczt(raw);
            // Revealing a known memo and retaining the canonical recipient
            // cannot turn the reserved effect shape into a payment.
            wire["ironwood"]["actions"][0]["output"]["enc_ciphertext"] =
                serde_json::json!({"MemoPlaintext": b"Public test delegation memo".as_slice()});
            let payment = request(&context, raw_pczt(wire));
            assert!(matches!(
                context.validate_member(policy, &payment, SpendScope::Single),
                Err(SpendError::UnsupportedShape("delegation-shaped payment"))
            ));
        }
    }
}

#[test]
fn governance_context_free_payment_is_refused_before_it_can_authorize_a_signature() {
    let mut checked = 0;
    for fixture in &FIXTURES {
        let context = account(fixture);
        let policy = SpendPolicy::provisional(context.account_export().network);
        for (ordinal, raw) in fixture.pczts.iter().enumerate() {
            let delegation = request(&context, decorate(fixture, ordinal));
            let governance = validate_delegation(&context, policy, &delegation).unwrap();
            let signer = pczt::roles::signer::Signer::new(Pczt::parse(raw).unwrap()).unwrap();
            assert_eq!(
                signer.shielded_sighash(),
                governance.review().shielded_sighash
            );
            let payment = request(&context, raw.to_vec());
            assert!(matches!(
                context.validate_member(policy, &payment, SpendScope::Single),
                Err(vizor_vault_core::spend::SpendError::UnsupportedShape(
                    "delegation-shaped payment"
                ))
            ));
            checked += 1;
        }
    }
    assert_eq!(checked, 12);
}

#[test]
fn governance_predicate_rejects_nominal_action_derivation_and_verification_mutations() {
    let f = &FIXTURES[0];
    let paired = account(f);
    let policy = SpendPolicy::provisional(paired.account_export().network);
    let original = json_pczt(&decorate(f, 0));
    let mut cases: Vec<(&str, Value)> = Vec::new();
    for (label, pointer, value) in [
        ("expiry", "/global/expiry_height", serde_json::json!(1)),
        ("modifiable", "/global/tx_modifiable", serde_json::json!(1)),
        (
            "input value",
            "/ironwood/actions/0/spend/value",
            serde_json::json!(2),
        ),
        (
            "output value",
            "/ironwood/actions/0/output/value",
            serde_json::json!(1),
        ),
        ("missing rho", "/ironwood/actions/0/spend/rho", Value::Null),
        (
            "missing seed",
            "/ironwood/actions/0/spend/rseed",
            Value::Null,
        ),
        (
            "missing alpha",
            "/ironwood/actions/0/spend/alpha",
            Value::Null,
        ),
        (
            "missing output seed",
            "/ironwood/actions/0/output/rseed",
            Value::Null,
        ),
        (
            "missing path",
            "/ironwood/actions/0/spend/zip32_derivation",
            Value::Null,
        ),
        (
            "preauthorized",
            "/ironwood/actions/0/spend/spend_auth_sig",
            serde_json::json!(f.signatures[0]),
        ),
        (
            "dummy key",
            "/ironwood/actions/0/spend/dummy_sk",
            serde_json::to_value([1u8; 32]).unwrap(),
        ),
    ] {
        let mut changed = original.clone();
        *changed
            .pointer_mut(pointer)
            .expect("pinned serde field exists") = value;
        cases.push((label, changed));
    }
    let mut changed = original.clone();
    let fingerprint = changed
        .pointer_mut("/ironwood/actions/0/spend/zip32_derivation/seed_fingerprint/0")
        .unwrap();
    *fingerprint = serde_json::json!(fingerprint.as_u64().unwrap() ^ 1);
    cases.push(("fingerprint", changed));
    let mut changed = original.clone();
    *changed
        .pointer_mut("/ironwood/actions/0/spend/zip32_derivation/derivation_path/2")
        .unwrap() = serde_json::json!((1u32 << 31) | 1);
    cases.push(("account path", changed));
    let mut changed = original.clone();
    let actions = changed["ironwood"]["actions"].as_array_mut().unwrap();
    actions.push(actions[0].clone());
    cases.push(("extra action", changed));
    for (label, value) in cases {
        assert!(
            validate_delegation(&paired, policy, &request(&paired, raw_pczt(value))).is_err(),
            "{label}"
        );
    }
}

#[test]
fn governance_predicate_binds_full_hotkey_receiver_not_only_its_x_coordinate() {
    use orchard::Address;
    use zcash_address::unified::{Address as RawAddress, Encoding, Receiver};
    use zcash_protocol::consensus::NetworkType;
    let f = &FIXTURES[0];
    let paired = account(f);
    let policy = SpendPolicy::provisional(paired.account_export().network);
    let m: Value = serde_json::from_str(f.manifest).unwrap();
    let mut receiver: [u8; 43] = bytes(&m["hotkey_raw_address_hex"]);
    receiver[42] ^= 0x80;
    assert!(bool::from(
        Address::from_raw_address_bytes(&receiver).is_some()
    ));
    let other = RawAddress::try_from_items(
        zcash_address::unified::Revision::R0,
        vec![Receiver::Orchard(receiver)]
            .into_iter()
            .map(zcash_address::unified::Uitem::Data)
            .collect(),
    )
    .unwrap()
    .encode(&NetworkType::Main);
    let mut changed = json_pczt(&decorate(f, 0));
    changed["ironwood"]["actions"][0]["output"]["user_address"] = Value::String(other);
    let result = validate_delegation(&paired, policy, &request(&paired, raw_pczt(changed)));
    assert!(matches!(
        result,
        Err(vizor_vault_core::governance::GovernanceValidationError::Witness)
    ));
}

#[test]
fn governance_predicate_rejects_witness_mutations_and_keeps_snapshot_request_binding_separate() {
    let f = &FIXTURES[0];
    let paired = account(f);
    let policy = SpendPolicy::provisional(paired.account_export().network);
    let m: Value = serde_json::from_str(f.manifest).unwrap();
    let original = validate_delegation(&paired, policy, &request(&paired, decorate(f, 0))).unwrap();
    for changed_field in 0..4 {
        let mut witness = context(&m, &m["bundles"][0]);
        match changed_field {
            0 => witness.round_id[0] ^= 1,
            1 => witness.real_notes[0].value_zat += 1,
            2 => witness.real_notes[0].scope = 1,
            3 => witness.van_blinding[0] ^= 1,
            _ => unreachable!(),
        }
        let raw = Updater::new(Pczt::parse(f.pczts[0]).unwrap())
            .update_global_with(|mut g| {
                g.set_proprietary(context_key().into(), witness.encode().unwrap());
            })
            .finish()
            .serialize()
            .unwrap();
        assert!(
            validate_delegation(&paired, policy, &request(&paired, raw)).is_err(),
            "field {changed_field}"
        );
    }
    let mut witness = context(&m, &m["bundles"][0]);
    witness.snapshot_height += 1;
    let raw = Updater::new(Pczt::parse(f.pczts[0]).unwrap())
        .update_global_with(|mut g| {
            g.set_proprietary(context_key().into(), witness.encode().unwrap());
        })
        .finish()
        .serialize()
        .unwrap();
    let later = validate_delegation(&paired, policy, &request(&paired, raw)).unwrap();
    assert_eq!(later.shielded_sighash(), original.shielded_sighash());
    assert_eq!(later.effect_hash(), original.effect_hash());
    assert_ne!(later.request_digest(), original.request_digest());
    assert_ne!(later.review_hash(), original.review_hash());
    let mut witness = context(&m, &m["bundles"][0]);
    witness.round_name.push('!');
    let raw = Updater::new(Pczt::parse(f.pczts[0]).unwrap())
        .update_global_with(|mut g| {
            g.set_proprietary(context_key().into(), witness.encode().unwrap());
        })
        .finish()
        .serialize()
        .unwrap();
    assert!(validate_delegation(&paired, policy, &request(&paired, raw)).is_err());
}

#[test]
fn governance_predicate_checks_review_and_input_bounds_before_buffer_allocation() {
    use vizor_vault_core::governance::GovernanceValidationError;
    let f = &FIXTURES[0];
    let paired = account(f);
    let mut policy = SpendPolicy::provisional(paired.account_export().network);
    let request = request(&paired, decorate(f, 0));
    let valid = validate_delegation(&paired, policy, &request).unwrap();
    let length = valid.canonical_review_bytes().unwrap().len();
    policy.max_review_protobuf_bytes = length;
    assert!(validate_delegation(&paired, policy, &request).is_ok());
    policy.max_review_protobuf_bytes = length - 1;
    assert!(matches!(
        validate_delegation(&paired, policy, &request),
        Err(GovernanceValidationError::Resource)
    ));
    policy.max_review_protobuf_bytes = 64 * 1024;
    policy.max_signer_pczt_bytes = request.pczt().len() - 1;
    assert!(matches!(
        validate_delegation(&paired, policy, &request),
        Err(GovernanceValidationError::Resource)
    ));
}

#[test]
fn governance_predicate_rejects_stale_digest_wrong_account_network_and_pre_activation_snapshot() {
    use vizor_vault_core::governance::GovernanceValidationError as Error;
    use vizor_vault_protocol::{AccountCommitment, NetworkId as Network};
    let f = &FIXTURES[0];
    let paired = account(f);
    let policy = SpendPolicy::provisional(Network::Mainnet);
    let mut stale = request(&paired, decorate(f, 0));
    stale.request_id = RequestId::new([0x52; 32]);
    assert!(matches!(
        validate_delegation(&paired, policy, &stale),
        Err(Error::Request)
    ));
    for foreign in [
        SigningRequest::new(
            RequestId::new([0x51; 32]),
            Network::Testnet,
            paired.account_export().account_commitment,
            decorate(f, 0),
        )
        .unwrap(),
        SigningRequest::new(
            RequestId::new([0x51; 32]),
            Network::Mainnet,
            AccountCommitment::new([0x55; 32]),
            decorate(f, 0),
        )
        .unwrap(),
    ] {
        assert!(matches!(
            validate_delegation(&paired, policy, &foreign),
            Err(Error::Account)
        ));
    }
    let m: Value = serde_json::from_str(f.manifest).unwrap();
    let mut witness = context(&m, &m["bundles"][0]);
    witness.snapshot_height = 1;
    let raw = Updater::new(Pczt::parse(f.pczts[0]).unwrap())
        .update_global_with(|mut global| {
            global.set_proprietary(context_key().into(), witness.encode().unwrap());
        })
        .finish()
        .serialize()
        .unwrap();
    assert!(matches!(
        validate_delegation(&paired, policy, &request(&paired, raw)),
        Err(Error::Snapshot)
    ));
}

#[test]
fn governance_predicate_binds_exposed_memo_to_exact_round_and_raw_amount() {
    use vizor_vault_core::governance::GovernanceValidationError as Error;
    let f = &FIXTURES[0];
    let paired = account(f);
    let policy = SpendPolicy::provisional(paired.account_export().network);
    let m: Value = serde_json::from_str(f.manifest).unwrap();
    let witness = context(&m, &m["bundles"][0]);
    let raw_value = m["bundles"][0]["raw_bundle_weight_zatoshi"]
        .as_u64()
        .unwrap();
    let memo = format!(
        "I am authorizing this hotkey managed by my wallet to vote on {}.\nAmount: {}.{:08} ZEC.",
        witness.round_name,
        raw_value / 100_000_000,
        raw_value % 100_000_000,
    );
    let mut matching = json_pczt(&decorate(f, 0));
    matching["ironwood"]["actions"][0]["output"]["enc_ciphertext"] =
        serde_json::json!({"MemoPlaintext": memo.as_bytes()});
    assert!(
        validate_delegation(
            &paired,
            policy,
            &request(&paired, raw_pczt(matching.clone()))
        )
        .is_ok()
    );
    for changed in [
        memo.replace(&witness.round_name, "Another round"),
        memo.replace("Amount:", "Value:"),
    ] {
        let mut different = matching.clone();
        different["ironwood"]["actions"][0]["output"]["enc_ciphertext"] =
            serde_json::json!({"MemoPlaintext": changed.as_bytes()});
        let mut encrypted = Pczt::parse(&raw_pczt(different.clone())).unwrap();
        encrypted.resolve_fields().unwrap();
        assert!(
            validate_delegation(
                &paired,
                policy,
                &request(&paired, encrypted.serialize().unwrap())
            )
            .is_err()
        );
        assert!(matches!(
            validate_delegation(&paired, policy, &request(&paired, raw_pczt(different))),
            Err(Error::Witness)
        ));
    }
}

#[test]
fn governance_predicate_rejects_duplicate_local_note_facts_before_action_verification() {
    use vizor_vault_core::governance::GovernanceValidationError as Error;
    let f = &FIXTURES[1];
    let paired = account(f);
    let policy = SpendPolicy::provisional(paired.account_export().network);
    let m: Value = serde_json::from_str(f.manifest).unwrap();
    let mut witness = context(&m, &m["bundles"][0]);
    witness.real_notes[1] = witness.real_notes[0].clone();
    let raw = Updater::new(Pczt::parse(f.pczts[0]).unwrap())
        .update_global_with(|mut global| {
            global.set_proprietary(context_key().into(), witness.encode().unwrap());
        })
        .finish()
        .serialize()
        .unwrap();
    assert!(matches!(
        validate_delegation(&paired, policy, &request(&paired, raw)),
        Err(Error::Witness)
    ));
}

#[test]
fn governance_exact_policy_keeps_the_fixed_tx1_profile_at_nu7_boundaries() {
    use vizor_vault_core::governance::GovernanceValidationError;
    use vizor_vault_core::signing_round_verification::{self as rounds, SigningRoundLimits};
    use vizor_vault_protocol::NetworkId;

    for (network, heights) in [
        (NetworkId::Mainnet, &tx1_fixtures::HEIGHTS[..3]),
        (NetworkId::Testnet, &[4_465_025, 4_465_026, 4_465_027][..]),
    ] {
        let account = tx1_fixtures::account(network);
        for &height in heights {
            let fixture = tx1_fixtures::load(height);
            let request = tx1_fixtures::request(&fixture);
            let policy = SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu6_3);
            let validated = validate_delegation(&account, policy, &request).unwrap();
            assert_eq!(validated.review().snapshot_height, height);
            assert_eq!(validated.review().consensus_branch_id, 0x37a5_165b);
            rounds::prepare_request(
                &account,
                policy,
                tx1_fixtures::round(&fixture),
                SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 64).unwrap(),
            )
            .unwrap();
            for wrong in [SupportedConsensusBranch::Nu7, SupportedConsensusBranch::Nu8] {
                assert!(matches!(
                    validate_delegation(
                        &account,
                        SpendPolicy::provisional_exact(network, wrong),
                        &request
                    ),
                    Err(GovernanceValidationError::Snapshot)
                ));
            }
        }
    }
}

#[test]
fn synthetic_branch_edits_cannot_replace_the_sdk_tx1_signature_profile() {
    use vizor_vault_core::governance::GovernanceValidationError;
    use vizor_vault_protocol::NetworkId;
    use zcash_protocol::consensus::BranchId;

    for (network, height) in [
        (NetworkId::Mainnet, 3_543_405),
        (NetworkId::Testnet, 4_465_026),
    ] {
        let account = tx1_fixtures::account(network);
        let original = tx1_fixtures::request(&tx1_fixtures::load(height));
        for raw_branch in [
            u32::from(BranchId::Nu7),
            u32::from(BranchId::Nu8),
            0xdead_beef,
        ] {
            let raw = changed_branch_pczt(original.pczt(), raw_branch);
            let edited = request(&account, raw);
            assert!(
                matches!(
                    validate_delegation(
                        &account,
                        SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu6_3),
                        &edited
                    ),
                    Err(GovernanceValidationError::Snapshot)
                ),
                "{network:?} header {raw_branch:#x} must be refused with the fixed TX1 policy"
            );
            if raw_branch == 0xdead_beef {
                assert!(matches!(
                    TransactionBranch::try_from(raw_branch),
                    Err(vizor_vault_core::Error::UnsupportedConsensusBranch)
                ));
                continue;
            }
            let branch = TransactionBranch::try_from(raw_branch).unwrap();
            assert!(matches!(
                validate_delegation(
                    &account,
                    SpendPolicy::provisional_exact(network, branch),
                    &edited
                ),
                Err(GovernanceValidationError::Snapshot)
            ));
            if raw_branch == u32::from(BranchId::Nu7) {
                let original_hash =
                    pczt::roles::signer::Signer::new(Pczt::parse(original.pczt()).unwrap())
                        .unwrap()
                        .shielded_sighash();
                let edited_hash =
                    pczt::roles::signer::Signer::new(Pczt::parse(edited.pczt()).unwrap())
                        .unwrap()
                        .shielded_sighash();
                assert_ne!(
                    original_hash, edited_hash,
                    "NU7 header changes the original signature domain"
                );
            }
        }
    }
}

#[test]
fn governance_fixed_tx1_profile_is_independent_of_nu8_snapshot_schedules() {
    use vizor_vault_core::governance::GovernanceValidationError;
    use vizor_vault_protocol::NetworkId;
    use zcash_protocol::consensus::{BranchId, Network, NetworkUpgrade, Parameters as _};

    for (network, activation) in [
        (NetworkId::Mainnet, 3_685_000),
        (
            NetworkId::Testnet,
            u32::from(
                Network::TestNetwork
                    .activation_height(NetworkUpgrade::Nu8)
                    .unwrap(),
            ),
        ),
    ] {
        let account = tx1_fixtures::account(network);
        for height in [activation - 1, activation, activation + 1] {
            let original = tx1_fixtures::request(&tx1_fixtures::load(height));
            let valid = validate_delegation(
                &account,
                SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu6_3),
                &original,
            )
            .unwrap();
            assert_eq!(valid.review().snapshot_height, height);
            assert_eq!(
                valid.review().consensus_branch_id,
                u32::from(BranchId::Nu6_3)
            );
            let edited = request(
                &account,
                changed_branch_pczt(original.pczt(), u32::from(BranchId::Nu8)),
            );
            assert!(
                matches!(
                    validate_delegation(
                        &account,
                        SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu6_3),
                        &edited
                    ),
                    Err(GovernanceValidationError::Snapshot)
                ),
                "{network:?} snapshot {height} NU8 header must be refused with the fixed TX1 policy"
            );
            assert!(matches!(
                validate_delegation(
                    &account,
                    SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu8),
                    &edited
                ),
                Err(GovernanceValidationError::Snapshot)
            ));
        }
    }
}

#[test]
fn one_to_one_ironwood_action_is_reserved_even_with_an_empty_memo() {
    for fixture in FIXTURES.iter().filter(|fixture| fixture.pczts.len() == 2) {
        let context = account(fixture);
        let mut wire = json_pczt(&delegation_with_payment(fixture, 1));
        wire["ironwood"]["actions"]
            .as_array_mut()
            .unwrap()
            .remove(0);
        wire["ironwood"]["value_sum"] = serde_json::json!([0, false]);
        let payment = request(&context, raw_pczt(wire));
        assert!(matches!(
            context.validate_member(
                SpendPolicy::provisional(payment.network),
                &payment,
                SpendScope::Single
            ),
            Err(vizor_vault_core::spend::SpendError::UnsupportedShape(
                "delegation-shaped payment"
            ))
        ));
    }
}

#[test]
fn tx1_profiles_bind_balance_hotkey_and_memo_and_cannot_become_payments() {
    use serde_json::json;
    use vizor_vault_core::{
        NetworkId,
        governance::GovernanceValidationError,
        spend::{MissingData, SpendError},
    };
    for (network, height) in [
        (NetworkId::Mainnet, 3_685_001),
        (NetworkId::Testnet, 4_726_001),
    ] {
        let account = tx1_fixtures::account(network);
        let policy = SpendPolicy::provisional(network);
        for (fixture, output, balance) in [
            (tx1_fixtures::load(height), 0, 1),
            (tx1_fixtures::load_v2(network), 1, 0),
        ] {
            let original = tx1_fixtures::request(&fixture);
            let validated = validate_delegation(&account, policy, &original).unwrap();
            let review = validated.review();
            assert_eq!(review.snapshot_height, height);
            assert_eq!(
                fixture.manifest["raw_bundle_weight_zatoshi"],
                review.raw_amount_zat
            );
            assert_eq!(
                fixture.manifest["delegated_weight_zatoshi"],
                review.delegated_amount_zat
            );
            let wire = json_pczt(original.pczt());
            let action = &wire["ironwood"]["actions"][0];
            assert_eq!(action["spend"]["value"], 1);
            assert_eq!(action["output"]["value"], output);
            assert_eq!(wire["ironwood"]["value_sum"], json!([balance, false]));
            for sum in [json!([output, false]), json!([1, true]), json!([2, false])] {
                let mut changed = wire.clone();
                changed["ironwood"]["value_sum"] = sum;
                assert!(
                    validate_delegation(&account, policy, &request(&account, raw_pczt(changed)))
                        .is_err()
                );
            }
            let mut owned = wire.clone();
            let destination = &mut owned["ironwood"]["actions"][0]["output"];
            destination["recipient"] = action["spend"]["recipient"].clone();
            destination["user_address"] =
                json!(account.account_context().orchard_receive_address([0; 11]));
            assert!(matches!(
                validate_delegation(&account, policy, &request(&account, raw_pczt(owned))),
                Err(GovernanceValidationError::Witness)
            ));
            let mut exposed = wire.clone();
            let amount = review.raw_amount_zat;
            let memo = format!(
                "I am authorizing this hotkey managed by my wallet to vote on {}.\nAmount: {}.{:08} ZEC.",
                review.round_name,
                amount / 100_000_000,
                amount % 100_000_000
            );
            for text in [
                &memo,
                &memo.replace(&review.round_name, "Different title"),
                &memo.replace("Amount:", "Value:"),
            ] {
                exposed["ironwood"]["actions"][0]["output"]["enc_ciphertext"] =
                    json!({"MemoPlaintext": text.as_bytes()});
                let result = validate_delegation(
                    &account,
                    policy,
                    &request(&account, raw_pczt(exposed.clone())),
                );
                if text == &memo {
                    result.unwrap();
                } else {
                    assert!(matches!(result, Err(GovernanceValidationError::Witness)));
                }
            }
            validated.revalidate_exact(&account).unwrap();
            // The SDK emits encrypted memos. Payment verification can stop
            // early on nonzero outputs until the sender supplies the memo.
            let stripped = request(&account, fixture.original.clone());
            let rejection = account
                .validate_member(policy, &stripped, SpendScope::Single)
                .err()
                .unwrap();
            if output == 1 {
                assert_eq!(rejection, SpendError::MissingData(MissingData::Memo));
            } else {
                assert_eq!(
                    rejection,
                    SpendError::UnsupportedShape("delegation-shaped payment")
                );
            }
            let mut revealed = json_pczt(&fixture.original);
            revealed["ironwood"]["actions"][0]["output"]["enc_ciphertext"] =
                json!({"MemoPlaintext": memo.as_bytes()});
            let stripped = request(&account, raw_pczt(revealed));
            assert!(matches!(
                account.validate_member(policy, &stripped, SpendScope::Single),
                Err(SpendError::UnsupportedShape("delegation-shaped payment"))
            ));
        }
    }
}

#[test]
fn sdk_encrypted_memo_rejects_renamed_context_on_both_profiles() {
    use pczt::{orchard::EncCiphertext, roles::signer::Signer};
    use vizor_vault_core::{NetworkId, governance::GovernanceValidationError};
    for (network, height) in [
        (NetworkId::Mainnet, 3_685_001),
        (NetworkId::Testnet, 4_726_001),
    ] {
        let account = tx1_fixtures::account(network);
        let policy = SpendPolicy::provisional(network);
        for fixture in [tx1_fixtures::load_v2(network), tx1_fixtures::load(height)] {
            let original = Pczt::parse(&fixture.original).unwrap();
            assert!(matches!(
                original.ironwood().actions()[0].output().enc_ciphertext(),
                EncCiphertext::Encrypted(_)
            ));
            let valid = validate_delegation(&account, policy, &tx1_fixtures::request(&fixture))
                .unwrap()
                .revalidate_exact(&account)
                .unwrap();
            let mut witness = context(&fixture.manifest, &fixture.manifest);
            witness.round_name.push('!');
            let raw = Updater::new(original)
                .update_global_with(|mut g| {
                    g.set_proprietary(context_key().into(), witness.encode().unwrap());
                })
                .finish()
                .serialize()
                .unwrap();
            // Changing only review metadata leaves the transaction signature domain intact.
            let renamed = Signer::new(Pczt::parse(&raw).unwrap()).unwrap();
            assert_eq!(&renamed.shielded_sighash(), valid.shielded_sighash());
            assert!(matches!(
                validate_delegation(&account, policy, &request(&account, raw)),
                Err(GovernanceValidationError::Verification)
            ));
        }
    }
}
