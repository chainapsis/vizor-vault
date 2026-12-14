use orchard::primitives::redpallas::{Signature, SpendAuth, VerificationKey};
use pczt::{Pczt, roles::updater::Updater};
use serde_json::Value;
use vault_core::{
    RequestId, SigningRequest, SupportedConsensusBranch,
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

fn synthetic_branch_snapshot_pczt(
    fixture: &fixture_support::Fixture,
    raw_branch: u32,
    snapshot_height: u32,
) -> Vec<u8> {
    let manifest: Value = serde_json::from_str(fixture.manifest).unwrap();
    let mut witness = context(&manifest, &manifest["bundles"][0]);
    witness.snapshot_height = snapshot_height;
    let decorated = Updater::new(Pczt::parse(fixture.pczts[0]).unwrap())
        .update_global_with(|mut global| {
            global.set_proprietary(context_key().into(), witness.encode().unwrap());
        })
        .finish()
        .serialize()
        .unwrap();
    let mut value = json_pczt(&decorated);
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

fn delegation_with_payment(fixture: &fixture_support::Fixture, dummy: bool) -> Vec<u8> {
    use orchard::{
        Note,
        keys::{FullViewingKey, SpendAuthorizingKey, SpendingKey},
        note::{NoteVersion, RandomSeed, Rho},
        value::NoteValue,
    };
    use pczt::roles::signer::Signer;
    use zcash_address::unified::{Address, Encoding, Receiver};
    use zcash_protocol::consensus::NetworkType;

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
    let address = Address::try_from_items(vec![Receiver::Orchard(output)])
        .unwrap()
        .encode(&match network {
            vault_core::NetworkId::Mainnet => NetworkType::Main,
            vault_core::NetworkId::Testnet => NetworkType::Test,
        });
    action["cv_net"] = Value::Null;
    action["output"]["cmx"] = Value::Null;
    action["output"]["value"] = serde_json::json!(if dummy { 0 } else { 1 });
    action["output"]["user_address"] = serde_json::json!(address);
    action["output"]["enc_ciphertext"] = serde_json::json!({"MemoPlaintext": []});
    if dummy {
        // A valid zero-valued note, preauthorized for this exact transaction.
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
            NoteValue::from_raw(0),
            rho,
            rseed,
            NoteVersion::V3,
        )
        .unwrap();
        action["spend"]["value"] = serde_json::json!(0);
        action["spend"]["nullifier"] = serde_json::json!(note.nullifier(&fvk).to_bytes());
        let output_rho = Rho::from_bytes(&note.nullifier(&fvk).to_bytes()).unwrap();
        let output_seed =
            RandomSeed::from_bytes(array(&action["output"]["rseed"]), &output_rho).unwrap();
        let output_note = Note::from_parts(
            orchard::Address::from_raw_address_bytes(&output).unwrap(),
            NoteValue::from_raw(0),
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
    let raw = raw_pczt(wire);
    if !dummy {
        return raw;
    }
    let manifest: Value = serde_json::from_str(fixture.manifest).unwrap();
    let seed = bytes::<64>(&manifest["public_synthetic_seed_hex"]);
    let coin_type = if network == vault_core::NetworkId::Mainnet {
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
    use vault_core::spend::SpendError;

    let mut accepted = Vec::new();
    for fixture in FIXTURES.iter().filter(|fixture| fixture.pczts.len() == 2) {
        let context = account(fixture);
        let policy = SpendPolicy::provisional(context.account_export().network);
        for (name, raw) in [
            ("payment", delegation_with_payment(fixture, false)),
            ("dummy", delegation_with_payment(fixture, true)),
            ("expiry", {
                let mut wire = json_pczt(fixture.pczts[0]);
                wire["global"]["expiry_height"] = serde_json::json!(4_000_000);
                raw_pczt(wire)
            }),
        ] {
            let request = request(&context, raw);
            use vault_core::signing_round_verification::{
                SigningRoundLimits, SigningRoundPrepareError, prepare_round_zero,
            };
            use vault_protocol::{
                logical_manifest::{
                    LogicalManifestChild, LogicalManifestRound, LogicalOperationId,
                    LogicalSigningManifest,
                },
                signing_round::{SigningRoundRequest, SigningRoundRequestChild},
            };
            let manifest = LogicalSigningManifest::new(
                LogicalOperationId::new([0x57; 32]),
                request.network,
                request.account_commitment,
                vec![LogicalManifestChild::new(
                    0,
                    request.request_id,
                    request.request_digest,
                )],
                vec![LogicalManifestRound::new(0, 0, 1)],
                vec![],
            )
            .unwrap();
            let round = SigningRoundRequest::round_zero(
                manifest,
                vec![SigningRoundRequestChild::new(0, request.clone())],
            )
            .unwrap();
            let limits = SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 256 * 1024, 64).unwrap();
            match prepare_round_zero(&context, policy, round, limits) {
                Ok(_) => accepted.push((context.account_export().network, "round")),
                Err(error) => assert_eq!(error, SigningRoundPrepareError::Validation),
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
        let mut wire = json_pczt(&delegation_with_payment(fixture, false));
        wire["ironwood"]["actions"]
            .as_array_mut()
            .unwrap()
            .remove(0);
        wire["ironwood"]["value_sum"] = serde_json::json!([0, false]);
        let payment = request(&context, raw_pczt(wire));
        let validated = context
            .validate_member(
                SpendPolicy::provisional(context.account_export().network),
                &payment,
                SpendScope::Single,
            )
            .unwrap();
        assert_eq!(validated.review().fee_zat, 0);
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
            let branch =
                SupportedConsensusBranch::try_from(*pczt.global().consensus_branch_id()).unwrap();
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
fn plaintext_and_reencoded_delegations_are_not_payments() {
    use vault_core::spend::SpendError;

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
                Err(vault_core::spend::SpendError::UnsupportedShape(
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
    let other = RawAddress::try_from_items(vec![Receiver::Orchard(receiver)])
        .unwrap()
        .encode(&NetworkType::Main);
    let mut changed = json_pczt(&decorate(f, 0));
    changed["ironwood"]["actions"][0]["output"]["user_address"] = Value::String(other);
    let result = validate_delegation(&paired, policy, &request(&paired, raw_pczt(changed)));
    assert!(matches!(
        result,
        Err(vault_core::governance::GovernanceValidationError::Witness)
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
    let renamed = validate_delegation(&paired, policy, &request(&paired, raw)).unwrap();
    assert_eq!(renamed.shielded_sighash(), original.shielded_sighash());
    assert_eq!(renamed.effect_hash(), original.effect_hash());
    assert_ne!(renamed.request_digest(), original.request_digest());
    assert_ne!(renamed.review_hash(), original.review_hash());
}

#[test]
fn governance_predicate_checks_review_and_input_bounds_before_buffer_allocation() {
    use vault_core::governance::GovernanceValidationError;
    let f = &FIXTURES[0];
    let paired = account(f);
    let mut policy = SpendPolicy::provisional(paired.account_export().network);
    let request = request(&paired, decorate(f, 0));
    let valid = validate_delegation(&paired, policy, &request).unwrap();
    let length = valid.canonical_review_bytes().unwrap().len();
    policy.max_review_cbor_bytes = length;
    assert!(validate_delegation(&paired, policy, &request).is_ok());
    policy.max_review_cbor_bytes = length - 1;
    assert!(matches!(
        validate_delegation(&paired, policy, &request),
        Err(GovernanceValidationError::Resource)
    ));
    policy.max_review_cbor_bytes = 64 * 1024;
    policy.max_signer_pczt_bytes = request.pczt().len() - 1;
    assert!(matches!(
        validate_delegation(&paired, policy, &request),
        Err(GovernanceValidationError::Resource)
    ));
}

#[test]
fn governance_predicate_rejects_stale_digest_wrong_account_network_and_snapshot_branch() {
    use vault_core::governance::GovernanceValidationError as Error;
    use vault_protocol::{AccountCommitment, NetworkId as Network};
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
    use vault_core::governance::GovernanceValidationError as Error;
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
        assert!(matches!(
            validate_delegation(&paired, policy, &request(&paired, raw_pczt(different))),
            Err(Error::Witness)
        ));
    }
}

#[test]
fn governance_predicate_rejects_duplicate_local_note_facts_before_action_verification() {
    use vault_core::governance::GovernanceValidationError as Error;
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
fn governance_exact_policy_tracks_snapshot_branch_at_common4_activation_boundaries() {
    use vault_core::governance::GovernanceValidationError;
    use vault_protocol::NetworkId;
    use zcash_protocol::consensus::BranchId;

    for (fixture, network, activation) in [
        (&FIXTURES[0], NetworkId::Mainnet, 3_543_405u32),
        (&FIXTURES[4], NetworkId::Testnet, 4_465_026u32),
    ] {
        let account = account(fixture);
        for height in [activation - 1, activation, activation + 1] {
            let raw = synthetic_branch_snapshot_pczt(fixture, u32::from(BranchId::Nu6_3), height);
            let nu6_3_result = validate_delegation(
                &account,
                SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu6_3),
                &request(&account, raw.clone()),
            );
            let nu7_result = validate_delegation(
                &account,
                SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu7),
                &request(&account, raw),
            );
            if height < activation {
                assert!(nu6_3_result.is_ok());
                assert!(matches!(
                    nu7_result,
                    Err(GovernanceValidationError::Snapshot)
                ));
            } else {
                assert!(matches!(
                    nu6_3_result,
                    Err(GovernanceValidationError::Snapshot)
                ));
                assert!(matches!(
                    nu7_result,
                    Err(GovernanceValidationError::Snapshot)
                ));
            }
        }
    }
}

#[test]
fn synthetic_not_production_voting_nu7_dispatch_requires_snapshot_pczt_policy_triple_match() {
    use vault_core::governance::GovernanceValidationError;
    use vault_protocol::NetworkId;
    use zcash_protocol::consensus::BranchId;

    for (fixture, network, activation) in [
        (&FIXTURES[0], NetworkId::Mainnet, 3_543_405u32),
        (&FIXTURES[4], NetworkId::Testnet, 4_465_026u32),
    ] {
        let account = account(fixture);
        for height in [activation - 1, activation, activation + 1] {
            let snapshot_branch = if height < activation {
                SupportedConsensusBranch::Nu6_3
            } else {
                SupportedConsensusBranch::Nu7
            };
            for pczt_branch in [
                SupportedConsensusBranch::Nu6_3,
                SupportedConsensusBranch::Nu7,
            ] {
                for policy_branch in [
                    SupportedConsensusBranch::Nu6_3,
                    SupportedConsensusBranch::Nu7,
                ] {
                    let raw =
                        synthetic_branch_snapshot_pczt(fixture, u32::from(pczt_branch), height);
                    let result = validate_delegation(
                        &account,
                        SpendPolicy::provisional_exact(network, policy_branch),
                        &request(&account, raw),
                    );
                    if pczt_branch == snapshot_branch && policy_branch == snapshot_branch {
                        assert!(result.is_ok(), "{network:?} height={height}");
                    } else {
                        assert!(
                            matches!(result, Err(GovernanceValidationError::Snapshot)),
                            "{network:?} height={height} pczt={pczt_branch:?} policy={policy_branch:?}"
                        );
                    }
                }
            }
        }

        let unknown = synthetic_branch_snapshot_pczt(fixture, 0xdead_beef, activation);
        assert!(matches!(
            validate_delegation(
                &account,
                SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu7),
                &request(&account, unknown),
            ),
            Err(GovernanceValidationError::Snapshot)
        ));

        let synthetic_nu7 =
            synthetic_branch_snapshot_pczt(fixture, u32::from(BranchId::Nu7), activation);
        let validated = validate_delegation(
            &account,
            SpendPolicy::provisional_exact(network, SupportedConsensusBranch::Nu7),
            &request(&account, synthetic_nu7),
        )
        .unwrap();
        let rk = *Pczt::parse(fixture.pczts[0]).unwrap().ironwood().actions()[0]
            .spend()
            .rk();
        let old_signature =
            Signature::<SpendAuth>::from(<[u8; 64]>::try_from(fixture.signatures[0]).unwrap());
        assert!(
            VerificationKey::<SpendAuth>::try_from(rk)
                .unwrap()
                .verify(validated.shielded_sighash(), &old_signature)
                .is_err(),
            "a frozen NU6.3 reference signature must not verify for synthetic NU7"
        );
    }
}

#[test]
fn synthetic_nu8_governance_matches_the_sdk_snapshot_branch_rule() {
    use vault_core::governance::GovernanceValidationError;
    use vault_protocol::NetworkId;
    use zcash_protocol::consensus::{
        NU8_MAINNET_ACTIVATION_HEIGHT, Network, NetworkUpgrade, Parameters as _,
    };

    const ERAS: [SupportedConsensusBranch; 2] =
        [SupportedConsensusBranch::Nu8, SupportedConsensusBranch::Nu7];
    // Branch-edited SDK fixtures exercise the snapshot rule, not the Wallet TX1 producer.
    for (fixture, network, nu8) in [
        (
            &FIXTURES[0],
            NetworkId::Mainnet,
            u32::from(NU8_MAINNET_ACTIVATION_HEIGHT),
        ),
        (
            &FIXTURES[4],
            NetworkId::Testnet,
            u32::from(
                Network::TestNetwork
                    .activation_height(NetworkUpgrade::Nu8)
                    .unwrap(),
            ),
        ),
    ] {
        let account = account(fixture);
        for height in [nu8 - 1, nu8, nu8 + 1] {
            let snapshot_branch = if height >= nu8 {
                SupportedConsensusBranch::Nu8
            } else {
                SupportedConsensusBranch::Nu7
            };
            for pczt_branch in ERAS {
                for policy_branch in ERAS {
                    let raw =
                        synthetic_branch_snapshot_pczt(fixture, u32::from(pczt_branch), height);
                    let result = validate_delegation(
                        &account,
                        SpendPolicy::provisional_exact(network, policy_branch),
                        &request(&account, raw),
                    );
                    let case = format!(
                        "{network:?} {height} pczt={pczt_branch:?} policy={policy_branch:?}"
                    );
                    eprintln!("GOVERNANCE {case}: {:?}", result.as_ref().err());
                    if pczt_branch == snapshot_branch && policy_branch == snapshot_branch {
                        assert!(result.is_ok(), "{case}: {:?}", result.as_ref().err());
                    } else {
                        assert!(
                            matches!(result, Err(GovernanceValidationError::Snapshot)),
                            "{case}"
                        );
                    }
                }
            }
        }
    }
}
