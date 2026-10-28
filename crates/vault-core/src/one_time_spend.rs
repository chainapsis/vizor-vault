//! Closed per-spend metadata for the selected account's Ironwood receiving keys.

use one_time_ivk::{KeyId, Purpose};
use orchard::keys::FullViewingKey;

use crate::{
    AccountContext,
    spend_v2::{AddressSourceV2, SpendError},
};

pub(crate) const KEY: &str = "vizor:one_time_ivk";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct InputHint {
    key: KeyId,
    source: AddressSourceV2,
}

impl InputHint {
    pub(crate) fn decode(bytes: &[u8]) -> Result<Self, SpendError> {
        if bytes.len() != 10 || bytes[0] != 1 {
            return Err(SpendError::UnsupportedShape("one-time input metadata"));
        }
        let (purpose, source) = match bytes[1] {
            0 => (Purpose::Refund, AddressSourceV2::Refund),
            1 => (Purpose::Receive, AddressSourceV2::OneTime),
            _ => return Err(SpendError::UnsupportedShape("one-time input purpose")),
        };
        let index = u64::from_le_bytes(bytes[2..].try_into().expect("exact descriptor length"));
        Ok(Self {
            key: KeyId::new(purpose, index),
            source,
        })
    }

    pub(crate) fn source(self) -> AddressSourceV2 {
        self.source
    }

    pub(crate) fn derive(self, base: &FullViewingKey) -> Result<FullViewingKey, SpendError> {
        self.key
            .derive(base)
            .map_err(|_| SpendError::UnsupportedShape("one-time input derivation"))
    }
}

fn reserved(map: &std::collections::BTreeMap<String, Vec<u8>>) -> bool {
    map.keys().any(|key| key.starts_with(KEY))
}

/// Capture only the exact permitted key/location before field resolution.
pub(crate) fn input_hints(
    pczt: &pczt::Pczt,
    account: &AccountContext,
) -> Result<Vec<Option<InputHint>>, SpendError> {
    if reserved(pczt.global().proprietary())
        || pczt
            .transparent()
            .inputs()
            .iter()
            .any(|v| reserved(v.proprietary()))
        || pczt
            .transparent()
            .outputs()
            .iter()
            .any(|v| reserved(v.proprietary()))
        || pczt
            .orchard()
            .actions()
            .iter()
            .any(|v| reserved(v.spend().proprietary()) || reserved(v.output().proprietary()))
        || pczt
            .ironwood()
            .actions()
            .iter()
            .any(|v| reserved(v.output().proprietary()))
    {
        return Err(SpendError::UnsupportedShape(
            "one-time input metadata location",
        ));
    }
    pczt.ironwood()
        .actions()
        .iter()
        .map(|action| {
            let fields = action.spend().proprietary();
            if !reserved(fields) {
                return Ok(None);
            }
            if fields.len() != 1 || !account.canonical_o_t {
                return Err(SpendError::UnsupportedShape("one-time input context"));
            }
            let bytes = fields
                .get(KEY)
                .ok_or(SpendError::UnsupportedShape("one-time input key"))?;
            InputHint::decode(bytes).map(Some)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn descriptor_is_exact_and_keeps_the_full_index() {
        for purpose in [0, 1] {
            for index in [0, 1, u64::MAX - 1, u64::MAX] {
                let mut bytes = [1, purpose, 0, 0, 0, 0, 0, 0, 0, 0];
                bytes[2..].copy_from_slice(&index.to_le_bytes());
                let hint = InputHint::decode(&bytes).unwrap();
                assert_eq!(hint.key.index(), index);
                assert_eq!(
                    hint.source(),
                    if purpose == 0 {
                        AddressSourceV2::Refund
                    } else {
                        AddressSourceV2::OneTime
                    }
                );
                assert!(InputHint::decode(&bytes[..9]).is_err());
                assert!(InputHint::decode(&[bytes.as_slice(), &[0]].concat()).is_err());
            }
        }
        for (version, purpose) in [(0, 0), (2, 1), (1, 2), (1, 255)] {
            assert!(InputHint::decode(&[version, purpose, 0, 0, 0, 0, 0, 0, 0, 0]).is_err());
        }
    }
    fn paired_account() -> AccountContext {
        use zcash_address::unified::{Encoding, Fvk, Ufvk};
        let params = crate::network_params(vault_protocol::NetworkId::Testnet);
        let keys = zcash_keys::keys::UnifiedSpendingKey::from_seed(
            &params,
            &[0; 32],
            zip32::AccountId::ZERO,
        )
        .unwrap()
        .to_unified_full_viewing_key();
        let encoded = Ufvk::try_from_items(vec![
            Fvk::Orchard(keys.orchard().unwrap().to_bytes()),
            Fvk::P2pkh(keys.transparent().unwrap().serialize().try_into().unwrap()),
        ])
        .unwrap()
        .encode(&zcash_protocol::consensus::NetworkType::Test);
        let commitment = vault_protocol::compute_account_commitment(
            vault_protocol::NetworkId::Testnet,
            0,
            &encoded,
        )
        .unwrap();
        AccountContext::from_ufvk(vault_protocol::NetworkId::Testnet, &encoded, commitment).unwrap()
    }

    fn fixed<const N: usize>(value: &serde_json::Value) -> [u8; N] {
        serde_json::from_value::<Vec<u8>>(value.clone())
            .unwrap()
            .try_into()
            .unwrap()
    }

    fn request_from_json(
        value: serde_json::Value,
        account: &AccountContext,
    ) -> vault_protocol::SigningRequest {
        let wire: pczt::v2::Pczt = serde_json::from_value(value).unwrap();
        vault_protocol::SigningRequest::new(
            vault_protocol::RequestId::new([0x61; 32]),
            account.network,
            account.account_commitment,
            wire.serialize(),
        )
        .unwrap()
    }

    fn mixed_request() -> (
        vault_protocol::SigningRequest,
        AccountContext,
        serde_json::Value,
    ) {
        use orchard::note::{NoteVersion, RandomSeed, Rho};
        let account = paired_account();
        let bytes =
            include_bytes!("../../../fixtures/producer-contract/ordinary-multi-input/signer.pczt");
        let wire: pczt::v2::Pczt = postcard::from_bytes(&bytes[8..]).unwrap();
        let mut value = serde_json::to_value(wire).unwrap();
        let actions = value["ironwood"]["actions"].as_array_mut().unwrap();
        assert_eq!(actions.len(), 3);
        for (action, purpose, index) in [(0, 0, 5u64), (1, 1, u64::MAX)] {
            let fvk = KeyId::new(
                if purpose == 0 {
                    Purpose::Refund
                } else {
                    Purpose::Receive
                },
                index,
            )
            .derive(&account.orchard_fvk)
            .unwrap();
            let recipient = fvk.address_at(0u64, orchard::keys::Scope::External);
            let spend = &mut actions[action]["spend"];
            assert!(spend["spend_auth_sig"].is_null());
            let rho = Rho::from_bytes(&fixed(&spend["rho"])).unwrap();
            let seed = RandomSeed::from_bytes(fixed(&spend["rseed"]), &rho).unwrap();
            let note = orchard::Note::from_parts(
                recipient,
                orchard::value::NoteValue::from_raw(spend["value"].as_u64().unwrap()),
                rho,
                seed,
                NoteVersion::V3,
            )
            .unwrap();
            spend["recipient"] = serde_json::json!(recipient.to_raw_address_bytes().to_vec());
            spend["fvk"] = serde_json::json!(fvk.to_bytes().to_vec());
            spend["nullifier"] = serde_json::json!(note.nullifier(&fvk).to_bytes());
            let mut tag = vec![1, purpose];
            tag.extend_from_slice(&index.to_le_bytes());
            spend["proprietary"][KEY] = serde_json::json!(tag);
        }
        refresh_outputs(&mut value);
        (request_from_json(value.clone(), &account), account, value)
    }

    #[test]
    fn mixed_inputs_are_verified_and_sign_the_exact_original_with_the_base_ask() {
        use crate::spend_v2::{
            SpendPolicyV2, SpendScopeV2, sign_operation_member, validate_spend_v2,
        };
        let (request, account, _) = mixed_request();
        let validated = validate_spend_v2(
            SpendPolicyV2::provisional(account.network),
            &request,
            &account,
            SpendScopeV2::Single,
        )
        .unwrap();
        let sources: Vec<_> = validated
            .review()
            .inputs
            .iter()
            .map(|input| input.address_source)
            .collect();
        assert_eq!(
            sources,
            [
                AddressSourceV2::Refund,
                AddressSourceV2::OneTime,
                AddressSourceV2::Standard
            ]
        );
        let wrong_seed = validate_spend_v2(
            SpendPolicyV2::provisional(account.network),
            &request,
            &account,
            SpendScopeV2::Single,
        )
        .unwrap();
        assert!(sign_operation_member(wrong_seed, &[1; 32]).is_err());
        let expected_sighash = validated.review().shielded_sighash;
        let response = sign_operation_member(validated, &[0; 32]).unwrap();
        assert_eq!(response.signatures.len(), 3);
        let mut original = pczt::Pczt::parse(request.pczt()).unwrap();
        original.resolve_fields().unwrap();
        let original_sighash = pczt::roles::signer::Signer::new(original.clone())
            .unwrap()
            .shielded_sighash();
        assert_eq!(original_sighash, expected_sighash);
        pczt::roles::verifier::Verifier::new(original)
            .with_ironwood::<String, _>(|bundle| {
                for signature in &response.signatures {
                    bundle.actions()[signature.action_index as usize]
                        .spend()
                        .rk()
                        .verify(
                            &original_sighash,
                            &orchard::primitives::redpallas::Signature::from(signature.signature),
                        )
                        .unwrap();
                }
                Ok(())
            })
            .unwrap();
    }
    fn refresh_outputs(value: &mut serde_json::Value) {
        use orchard::note::{NoteVersion, RandomSeed, Rho};
        use zcash_note_encryption::Domain;
        for action in value["ironwood"]["actions"].as_array_mut().unwrap() {
            let rho = Rho::from_bytes(&fixed(&action["spend"]["nullifier"])).unwrap();
            let output = &mut action["output"];
            let seed = RandomSeed::from_bytes(fixed(&output["rseed"]), &rho).unwrap();
            let note = orchard::Note::from_parts(
                orchard::Address::from_raw_address_bytes(&fixed(&output["recipient"])).unwrap(),
                orchard::value::NoteValue::from_raw(output["value"].as_u64().unwrap()),
                rho,
                seed,
                NoteVersion::V3,
            )
            .unwrap();
            let ciphertext: pczt::orchard::EncCiphertext =
                serde_json::from_value(output["enc_ciphertext"].clone()).unwrap();
            let pczt::orchard::EncCiphertext::MemoPlaintext(memo) = ciphertext else {
                panic!("compact memo fixture");
            };
            let encryption =
                orchard::note_encryption::OrchardNoteEncryption::new(None, note, memo.to_memo());
            output["ephemeral_key"] = serde_json::json!(
                orchard::note_encryption::OrchardDomain::epk_bytes(encryption.epk()).0
            );
            output["cmx"] = serde_json::Value::Null;
            action["cv_net"] = serde_json::Value::Null;
        }
    }

    fn validate(
        value: serde_json::Value,
        account: &AccountContext,
    ) -> Result<crate::spend_v2::ValidatedSpendV2, SpendError> {
        crate::spend_v2::validate_spend_v2(
            crate::spend_v2::SpendPolicyV2::provisional(account.network),
            &request_from_json(value, account),
            account,
            crate::spend_v2::SpendScopeV2::Single,
        )
    }

    #[test]
    fn malformed_or_substituted_descriptors_never_reach_a_signable_review() {
        use serde_json::{Value, json};
        let (_, account, original) = mixed_request();
        for (path, replacement) in [
            (
                "/ironwood/actions/0/spend/proprietary/vizor:one_time_ivk/0",
                json!(2),
            ),
            (
                "/ironwood/actions/0/spend/proprietary/vizor:one_time_ivk/1",
                json!(2),
            ),
            (
                "/ironwood/actions/0/spend/proprietary/vizor:one_time_ivk/1",
                json!(1),
            ),
            (
                "/ironwood/actions/0/spend/proprietary/vizor:one_time_ivk/2",
                json!(6),
            ),
            (
                "/ironwood/actions/0/spend/fvk",
                json!(account.orchard_fvk.to_bytes().to_vec()),
            ),
            ("/ironwood/actions/0/spend/fvk", Value::Null),
            (
                "/ironwood/actions/0/spend/rk",
                original["ironwood"]["actions"][2]["spend"]["rk"].clone(),
            ),
            ("/ironwood/actions/0/output/cmx", json!(vec![0; 32])),
        ] {
            let mut value = original.clone();
            *value.pointer_mut(path).unwrap() = replacement;
            assert!(
                validate(value, &account).is_err(),
                "accepted mutation {path}"
            );
        }
        for length in [9, 11] {
            let mut value = original.clone();
            let tag = value["ironwood"]["actions"][0]["spend"]["proprietary"][KEY]
                .as_array_mut()
                .unwrap();
            tag.resize(length, json!(0));
            assert!(validate(value, &account).is_err());
        }
        let mut missing = original.clone();
        missing["ironwood"]["actions"][0]["spend"]["proprietary"]
            .as_object_mut()
            .unwrap()
            .clear();
        assert!(validate(missing, &account).is_err());
        for location in [
            "/ironwood/actions/0/output/proprietary",
            "/global/proprietary",
        ] {
            let mut value = original.clone();
            value.pointer_mut(location).unwrap()[KEY] =
                original["ironwood"]["actions"][0]["spend"]["proprietary"][KEY].clone();
            assert!(validate(value, &account).is_err());
        }
        let mut extra = original.clone();
        extra["ironwood"]["actions"][0]["spend"]["proprietary"]["vendor:extra"] = json!([0]);
        assert!(validate(extra, &account).is_err());
        let derived = KeyId::new(Purpose::Refund, 5)
            .derive(&account.orchard_fvk)
            .unwrap();
        let mut recipient = original.clone();
        recipient["ironwood"]["actions"][0]["spend"]["recipient"] = json!(
            derived
                .address_at(1u64, orchard::keys::Scope::External)
                .to_raw_address_bytes()
                .to_vec()
        );
        assert!(validate(recipient, &account).is_err());
        let mut nullifier = original.clone();
        let first = nullifier["ironwood"]["actions"][0]["spend"]["nullifier"][0]
            .as_u64()
            .unwrap();
        nullifier["ironwood"]["actions"][0]["spend"]["nullifier"][0] = json!(first ^ 1);
        refresh_outputs(&mut nullifier);
        assert!(validate(nullifier, &account).is_err());
        let legacy = AccountContext::from_synthetic_seed(account.network, &[0; 32]).unwrap();
        assert!(validate(original.clone(), &legacy).is_err());
        let request = request_from_json(original.clone(), &account);
        let mut foreign = account.clone();
        foreign.account_commitment.0[0] ^= 1;
        let policy = crate::spend_v2::SpendPolicyV2::provisional(account.network);
        assert!(
            crate::spend_v2::validate_spend_v2(
                policy,
                &request,
                &foreign,
                crate::spend_v2::SpendScopeV2::Single
            )
            .is_err()
        );
        let wrong_network =
            crate::spend_v2::SpendPolicyV2::provisional(vault_protocol::NetworkId::Mainnet);
        assert!(
            crate::spend_v2::validate_spend_v2(
                wrong_network,
                &request,
                &account,
                crate::spend_v2::SpendScopeV2::Single
            )
            .is_err()
        );
        let mut bounded = policy;
        bounded.max_signer_pczt_bytes = 1;
        assert!(
            crate::spend_v2::validate_spend_v2(
                bounded,
                &request,
                &account,
                crate::spend_v2::SpendScopeV2::Single
            )
            .is_err()
        );
    }

    #[test]
    fn raw_duplicate_tags_and_legacy_admission_fail_before_map_collapse() {
        let (request, _, value) = mixed_request();
        assert!(crate::bounded::preflight(request.pczt(), vault_protocol::MAX_PCZT_BYTES).is_err());
        assert!(
            crate::bounded::preflight_spend(request.pczt(), vault_protocol::MAX_PCZT_BYTES).is_ok()
        );
        let tag: Vec<u8> = serde_json::from_value(
            value["ironwood"]["actions"][0]["spend"]["proprietary"][KEY].clone(),
        )
        .unwrap();
        let one = postcard::to_allocvec(&vec![(KEY, tag.clone())]).unwrap();
        let two = postcard::to_allocvec(&vec![(KEY, tag.clone()), (KEY, tag)]).unwrap();
        let mut bytes = request.pczt().to_vec();
        let positions: Vec<_> = bytes
            .windows(one.len())
            .enumerate()
            .filter_map(|(i, v)| (v == one).then_some(i))
            .collect();
        assert_eq!(positions.len(), 1);
        bytes.splice(positions[0]..positions[0] + one.len(), two);
        assert!(pczt::Pczt::parse(&bytes).is_ok());
        assert!(crate::bounded::preflight_spend(&bytes, vault_protocol::MAX_PCZT_BYTES).is_err());
    }

    #[test]
    fn exact_max_keeps_a_base_internal_zero_marker_and_never_promotes_derived_change() {
        use serde_json::json;
        let (_, account, mut value) = mixed_request();
        let actions = value["ironwood"]["actions"].as_array().unwrap();
        let internal = actions
            .iter()
            .position(|a| {
                account.orchard_fvk.scope_for_address(
                    &orchard::Address::from_raw_address_bytes(&fixed(&a["output"]["recipient"]))
                        .unwrap(),
                ) == Some(orchard::keys::Scope::Internal)
            })
            .unwrap();
        let external = actions
            .iter()
            .position(|a| {
                a["output"]["value"].as_u64().unwrap() > 0
                    && account
                        .orchard_fvk
                        .scope_for_address(
                            &orchard::Address::from_raw_address_bytes(&fixed(
                                &a["output"]["recipient"],
                            ))
                            .unwrap(),
                        )
                        .is_none()
            })
            .unwrap();
        let change = value["ironwood"]["actions"][internal]["output"]["value"]
            .as_u64()
            .unwrap();
        let payment = value["ironwood"]["actions"][external]["output"]["value"]
            .as_u64()
            .unwrap();
        value["ironwood"]["actions"][internal]["output"]["value"] = json!(0);
        value["ironwood"]["actions"][external]["output"]["value"] = json!(payment + change);
        refresh_outputs(&mut value);
        let validated = validate(value.clone(), &account).unwrap();
        assert_eq!(
            validated.review().external_debit_zat,
            validated.review().external_payment_zat + validated.review().fee_zat
        );
        assert_eq!(
            crate::spend_v2::sign_operation_member(validated, &[0; 32])
                .unwrap()
                .signatures
                .len(),
            3
        );
        let derived = KeyId::new(Purpose::Receive, u64::MAX)
            .derive(&account.orchard_fvk)
            .unwrap();
        value["ironwood"]["actions"][internal]["output"]["recipient"] = json!(
            derived
                .address_at(0u64, orchard::keys::Scope::External)
                .to_raw_address_bytes()
                .to_vec()
        );
        refresh_outputs(&mut value);
        assert!(
            matches!(validate(value, &account), Err(SpendError::InvalidCommitment(message)) if message.contains("marker"))
        );
    }
    #[test]
    fn dummy_orchard_and_governance_inputs_cannot_use_the_descriptor() {
        use serde_json::json;
        let account = paired_account();
        let tag = json!([1, 1, 9, 0, 0, 0, 0, 0, 0, 0]);
        for (name, pool, dummy) in [
            ("ordinary-positive-change", "ironwood", true),
            ("v5-orchard-to-transparent", "orchard", false),
        ] {
            let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/producer-contract")
                .join(name)
                .join("signer.pczt");
            let bytes = std::fs::read(path).unwrap();
            let wire: pczt::v2::Pczt = postcard::from_bytes(&bytes[8..]).unwrap();
            let mut value = serde_json::to_value(wire).unwrap();
            let action = value[pool]["actions"]
                .as_array()
                .unwrap()
                .iter()
                .position(|a| {
                    !dummy
                        || (a["spend"]["value"] == json!(0)
                            && !a["spend"]["spend_auth_sig"].is_null())
                })
                .unwrap();
            value[pool]["actions"][action]["spend"]["proprietary"][KEY] = tag.clone();
            assert!(validate(value, &account).is_err());
        }
        use crate::governance::{GovernanceContext, PaddingOpening, RealNoteOpening};
        let context = GovernanceContext {
            round_id: [1; 32],
            round_name: "Public metadata exclusion".into(),
            snapshot_height: 1,
            real_notes: vec![RealNoteOpening {
                scope: 0,
                diversifier: [0; 11],
                value_zat: 13_000_000,
                rho: [0; 32],
                rseed: [0; 32],
            }],
            padding: vec![
                PaddingOpening {
                    rho: [0; 32],
                    rseed: [0; 32]
                };
                4
            ],
            van_blinding: [2; 32],
        }
        .encode()
        .unwrap();
        let (_, _, mut value) = mixed_request();
        value["global"]["proprietary"][crate::governance::CONTEXT_KEY] = json!(context);
        let request = request_from_json(value, &account);
        assert!(
            matches!(crate::bounded::inspect_purpose(request.pczt(), vault_protocol::MAX_PCZT_BYTES), Err(crate::Error::Preflight(reason)) if reason.contains("one-time governance"))
        );
    }

    #[test]
    fn zero_valued_real_derived_inputs_still_require_the_exact_descriptor() {
        use orchard::note::{NoteVersion, RandomSeed, Rho};
        use serde_json::json;
        let (_, account, mut value) = mixed_request();
        let fvk = KeyId::new(Purpose::Refund, 5)
            .derive(&account.orchard_fvk)
            .unwrap();
        let spend = &mut value["ironwood"]["actions"][0]["spend"];
        let removed = spend["value"].as_u64().unwrap();
        let rho = Rho::from_bytes(&fixed(&spend["rho"])).unwrap();
        let seed = RandomSeed::from_bytes(fixed(&spend["rseed"]), &rho).unwrap();
        let note = orchard::Note::from_parts(
            fvk.address_at(0u64, orchard::keys::Scope::External),
            orchard::value::NoteValue::from_raw(0),
            rho,
            seed,
            NoteVersion::V3,
        )
        .unwrap();
        spend["value"] = json!(0);
        spend["nullifier"] = json!(note.nullifier(&fvk).to_bytes());
        let mut remainder = removed;
        for action in value["ironwood"]["actions"].as_array_mut().unwrap() {
            let amount = action["output"]["value"].as_u64().unwrap();
            let reduction = amount.min(remainder);
            action["output"]["value"] = json!(amount - reduction);
            remainder -= reduction;
        }
        assert_eq!(remainder, 0);
        refresh_outputs(&mut value);
        let validated = validate(value.clone(), &account).unwrap();
        assert_eq!(
            validated.review().inputs[0].authorization,
            crate::spend_v2::InputAuthorizationV2::Required
        );
        assert_eq!(
            validated.review().inputs[0].address_source,
            AddressSourceV2::Refund
        );
        assert_eq!(
            crate::spend_v2::sign_operation_member(validated, &[0; 32])
                .unwrap()
                .signatures
                .len(),
            3
        );
        value["ironwood"]["actions"][0]["spend"]["proprietary"]
            .as_object_mut()
            .unwrap()
            .clear();
        assert!(validate(value, &account).is_err());
    }

    #[cfg(feature = "native-vault")]
    fn public_material() -> crate::native_vault::VaultMaterial {
        let mut words = [0; 24];
        words[23] = 102;
        let draft = crate::native_vault::VaultDraft::restore_for_network(
            &words,
            vault_protocol::NetworkId::Testnet,
        )
        .unwrap();
        let answers = draft
            .confirmation_positions()
            .iter()
            .map(|p| words[*p as usize])
            .collect::<Vec<_>>();
        draft.confirm(&answers).unwrap()
    }

    // Retarget the existing public pre-proof fixture with SDK note/key primitives.
    // This exercises signing and original-PCZT verification, not proving or consensus.
    #[cfg(feature = "native-vault")]
    fn selected_request(
        identity: &crate::native_vault::VaultProcessViewingIdentity,
        purposes: [Option<u8>; 3],
    ) -> vault_protocol::SigningRequest {
        use orchard::note::{NoteVersion, RandomSeed, Rho};
        use orchard::primitives::redpallas::{SpendAuth, VerificationKey};
        let (_, old_account, mut value) = mixed_request();
        let account = identity.paired_account();
        for (i, action) in value["ironwood"]["actions"]
            .as_array_mut()
            .unwrap()
            .iter_mut()
            .enumerate()
        {
            let (fvk, recipient) = match purposes[i] {
                Some(purpose) => {
                    let mut tag = vec![1, purpose];
                    tag.extend_from_slice(&(i as u64).to_le_bytes());
                    let hint = InputHint::decode(&tag).unwrap();
                    let derived = hint.derive(&account.orchard_fvk).unwrap();
                    let recipient = derived.address_at(0u64, orchard::keys::Scope::External);
                    action["spend"]["proprietary"][KEY] = serde_json::json!(tag);
                    (derived, recipient)
                }
                None => {
                    action["spend"]["proprietary"]
                        .as_object_mut()
                        .unwrap()
                        .clear();
                    (
                        account.orchard_fvk.clone(),
                        account
                            .orchard_fvk
                            .address_at(i as u64, orchard::keys::Scope::External),
                    )
                }
            };
            let spend = &mut action["spend"];
            let rho = Rho::from_bytes(&fixed(&spend["rho"])).unwrap();
            let rseed = RandomSeed::from_bytes(fixed(&spend["rseed"]), &rho).unwrap();
            let note = orchard::Note::from_parts(
                recipient,
                orchard::value::NoteValue::from_raw(spend["value"].as_u64().unwrap()),
                rho,
                rseed,
                NoteVersion::V3,
            )
            .unwrap();
            let ak: [u8; 32] = fvk.to_bytes()[..32].try_into().unwrap();
            let alpha = orchard::primitives::redpallas::SpendAuthRandomizer::from_bytes(fixed(
                &spend["alpha"],
            ))
            .unwrap();
            let rk: [u8; 32] = VerificationKey::<SpendAuth>::try_from(ak)
                .unwrap()
                .randomize(&alpha)
                .into();
            spend["rk"] = serde_json::json!(rk);
            spend["recipient"] = serde_json::json!(recipient.to_raw_address_bytes().to_vec());
            spend["fvk"] = serde_json::json!(fvk.to_bytes().to_vec());
            spend["nullifier"] = serde_json::json!(note.nullifier(&fvk).to_bytes());
            let output = &mut action["output"];
            let address =
                orchard::Address::from_raw_address_bytes(&fixed(&output["recipient"])).unwrap();
            if old_account.orchard_fvk.scope_for_address(&address)
                == Some(orchard::keys::Scope::Internal)
            {
                output["recipient"] = serde_json::json!(
                    account
                        .orchard_fvk
                        .address_at(0u64, orchard::keys::Scope::Internal)
                        .to_raw_address_bytes()
                        .to_vec()
                );
                output["fvk"] = serde_json::json!(account.orchard_fvk.to_bytes().to_vec());
            }
        }
        refresh_outputs(&mut value);
        request_from_json(value, account)
    }

    #[cfg(feature = "native-vault")]
    fn selected_round(
        requests: Vec<vault_protocol::SigningRequest>,
    ) -> vault_protocol::signing_round::SigningRoundRequest {
        use vault_protocol::logical_manifest::{
            LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
        };
        use vault_protocol::signing_round::{SigningRoundRequest, SigningRoundRequestChild};
        let first = &requests[0];
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([0x63; 32]),
            first.network,
            first.account_commitment,
            requests
                .iter()
                .enumerate()
                .map(|(i, r)| LogicalManifestChild::new(i as u32, r.request_id, r.request_digest))
                .collect(),
            vec![LogicalManifestRound::new(0, 0, requests.len() as u32)],
            vec![],
        )
        .unwrap();
        SigningRoundRequest::round_zero(
            manifest,
            requests
                .into_iter()
                .enumerate()
                .map(|(i, r)| SigningRoundRequestChild::new(i as u32, r))
                .collect(),
        )
        .unwrap()
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn native_one_time_direct_requests_keep_real_transparent_input() {
        for (purposes, suffix) in [
            ([Some(1); 3], "receive"),
            ([Some(0); 3], "refund"),
            ([Some(0), Some(1), None], "mixed"),
        ] {
            let material = public_material();
            let identity = material.process_viewing_identity().unwrap();
            let child = selected_request(&identity, purposes);
            let original = pczt::Pczt::parse(child.pczt()).unwrap();
            let template = pczt::Pczt::parse(include_bytes!(
                "../../vault-mobile/test-fixtures/linked-tex-native-vault/payment-base.pczt"
            ))
            .unwrap();
            // An additional public owned input pays the extra ZIP-317 action.
            let pczt = crate::transparent_inputs::with_public_fixture_transparent_input(
                &original, &template, 5_000,
            );
            let context = identity.transparent_operation();
            let request = vault_protocol::TransparentOperationRequest::new(
                child.request_id,
                child.network,
                child.account_commitment,
                context
                    .paired_account()
                    .operation_context_commitment()
                    .unwrap(),
                vec![vault_protocol::OperationTransaction::new(child.request_id, pczt).unwrap()],
                None,
                None,
            )
            .unwrap();
            crate::transparent_operation::validate_transparent_operation(
                crate::spend_v2::SpendPolicyV2::provisional(child.network),
                &request,
                context,
            )
            .unwrap();
            let original_bytes = std::fs::read(
                std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                    .join("../vault-mobile/test-fixtures")
                    .join(format!("one-time-mixed-request.direct-{suffix}.cbor")),
            )
            .unwrap();
            let vault_protocol::Message::TransparentOperationRequest(original) =
                vault_protocol::Message::decode(&original_bytes).unwrap()
            else {
                panic!("direct public source request")
            };
            assert_eq!(request.operation_id, original.operation_id);
            assert_eq!(request.network, original.network);
            assert_eq!(request.account_commitment, original.account_commitment);
            assert_eq!(request.transactions, original.transactions);
            assert_eq!(request.edge, original.edge);
            assert_eq!(request.tex_recipient, original.tex_recipient);
            if let Some(path) = std::env::var_os("VAULT_OTIVK_REQUEST_EXPORT_PATH") {
                let path =
                    std::path::PathBuf::from(path).with_extension(format!("direct-{suffix}.cbor"));
                std::fs::write(
                    path,
                    vault_protocol::Message::TransparentOperationRequest(Box::new(request))
                        .encode()
                        .unwrap(),
                )
                .unwrap();
            }
        }
    }

    #[test]
    #[cfg(feature = "native-vault")]
    fn native_one_time_round_signs_selected_base_and_hidden_accounts() {
        use crate::signing_round_verification::{SigningRoundLimits, prepare_round_zero};
        use crate::spend_v2::{AddressSourceV2, SpendPolicyV2};
        for (purposes, hidden) in [
            ([Some(1); 3], false),
            ([Some(0); 3], false),
            ([Some(0), Some(1), None], false),
            ([Some(0), Some(1), None], true),
        ] {
            let material = public_material();
            let passphrase = crate::passphrase::NativePassphrase::from_utf8(
                zeroize::Zeroizing::new(b"OTIVK public fixture".to_vec()),
            )
            .unwrap();
            let identity = if hidden {
                material.process_viewing_identity_with_passphrase(&passphrase)
            } else {
                material.process_viewing_identity()
            }
            .unwrap();
            let request = selected_request(&identity, purposes);
            let round = selected_round(vec![request.clone()]);
            let policy = SpendPolicyV2::provisional(request.network);
            let limits = SigningRoundLimits::new(40, 5120, 96, 70 * 1024, 2_787_347, 40).unwrap();
            let peer = prepare_round_zero(
                identity.transparent_operation(),
                policy,
                round.clone(),
                limits,
            )
            .unwrap();
            let prepared = identity
                .prepare_signing_round_zero(policy, round, limits)
                .unwrap();
            let (_, review, _) = prepared.member_reviews_with_hashes().next().unwrap();
            let review = review.payment().unwrap();
            assert_eq!(review.schema_version, 3);
            assert_eq!(
                review
                    .inputs
                    .iter()
                    .map(|i| i.address_source)
                    .collect::<Vec<_>>(),
                purposes
                    .iter()
                    .map(|p| match p {
                        Some(0) => AddressSourceV2::Refund,
                        Some(1) => AddressSourceV2::OneTime,
                        None => AddressSourceV2::Standard,
                        _ => unreachable!(),
                    })
                    .collect::<Vec<_>>()
            );
            let binding = prepared.review().binding();
            let operation = prepared.approve(binding).unwrap();
            let lease = *operation.lease_bytes();
            let completed = if hidden {
                material.finish_signing_round_with_passphrase_authorized(
                    operation,
                    &lease,
                    &passphrase,
                    &identity,
                )
            } else {
                material.finish_signing_round_authorized(operation, &lease, &identity)
            }
            .unwrap();
            assert_eq!(
                completed.response().children()[0]
                    .response()
                    .signatures
                    .len(),
                3
            );
            peer.verify_response(completed.canonical_response())
                .unwrap();
            if !hidden && let Some(path) = std::env::var_os("VAULT_OTIVK_REQUEST_EXPORT_PATH") {
                let path = std::path::PathBuf::from(path);
                let path = match purposes {
                    [Some(1), Some(1), Some(1)] => path.with_extension("receive.cbor"),
                    [Some(0), Some(0), Some(0)] => path.with_extension("refund.cbor"),
                    _ => path,
                };
                std::fs::write(
                    path,
                    vault_protocol::Message::SigningRequest(request)
                        .encode()
                        .unwrap(),
                )
                .unwrap();
            }
        }
    }

    #[test]
    #[cfg(feature = "native-vault")]
    fn native_one_time_round_rejects_changed_identity_and_invalid_later_member() {
        use crate::signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError};
        use crate::spend_v2::{SpendPolicyV2, bundle_sign_observer, reset_bundle_sign_observer};
        let material = public_material();
        let identity = material.process_viewing_identity().unwrap();
        let request = selected_request(&identity, [Some(0), Some(1), None]);
        let policy = SpendPolicyV2::provisional(request.network);
        let limits = SigningRoundLimits::new(40, 5120, 96, 70 * 1024, 2_787_347, 40).unwrap();
        let prepared = identity
            .prepare_signing_round_zero(policy, selected_round(vec![request.clone()]), limits)
            .unwrap();
        let binding = prepared.review().binding();
        let operation = prepared.approve(binding).unwrap();
        let lease = *operation.lease_bytes();
        let passphrase = crate::passphrase::NativePassphrase::from_utf8(zeroize::Zeroizing::new(
            b"OTIVK public fixture".to_vec(),
        ))
        .unwrap();
        reset_bundle_sign_observer();
        assert!(
            material
                .finish_signing_round_with_passphrase_authorized(
                    operation,
                    &lease,
                    &passphrase,
                    &identity
                )
                .is_err()
        );
        assert_eq!(bundle_sign_observer(), 0);
        let wire: pczt::v2::Pczt = postcard::from_bytes(&request.pczt()[8..]).unwrap();
        let mut bad = serde_json::to_value(wire).unwrap();
        bad["ironwood"]["actions"][0]["spend"]["proprietary"][KEY][1] = serde_json::json!(2);
        let invalid = request_from_json(bad, identity.paired_account());
        let invalid = vault_protocol::SigningRequest::new(
            vault_protocol::RequestId::new([0x64; 32]),
            invalid.network,
            invalid.account_commitment,
            invalid.pczt().to_vec(),
        )
        .unwrap();
        assert!(matches!(
            identity.prepare_signing_round_zero(
                policy,
                selected_round(vec![request, invalid]),
                limits
            ),
            Err(SigningRoundPrepareError::Validation)
        ));
        assert_eq!(bundle_sign_observer(), 0);
    }
}
