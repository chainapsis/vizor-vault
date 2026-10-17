//! Verification helpers for the immutable native-vault producer captures.
//!
//! These fixtures contain no proven PCZT. This module verifies protected
//! account identity, review semantics, spend-authorization signatures,
//! transaction effects, and exact compact signer-view continuity. It does not
//! generate proofs, extract a final transaction, or claim chain acceptance.

use std::{
    collections::{BTreeMap, BTreeSet},
    path::Path,
};

use anyhow::{Context, Result, ensure};
use pczt::{
    Pczt,
    roles::{
        redactor::Redactor,
        signer::{Signer, SpendAuthSignature, extract_orchard_spend_auth_signatures},
    },
};
use seal_core::{
    AccountContext,
    native_vault::{VaultDraft, VaultMaterial},
    spend_v2::{
        OutputRoleV2, ReviewPoolV2, SpendPolicyV2, SpendReviewV2, ValidatedSpendV2,
        preflight_context_spend_v2, preflight_spend_v2,
    },
};
use seal_protocol::{
    AccountCapabilities, ActionSignature, ContextSigningRequest, Message, NetworkId, PoolId,
    SigningRequest,
};

use crate::fixture::txid_from_io_finalized_pczt;

const VIZOR_OWNER_KEY: &str = "vizor:send-lock-owner-v1";
type SignatureLocation = (u8, usize);
type SignatureMap = BTreeMap<SignatureLocation, [u8; 64]>;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NativeProducerProfile {
    MaximumNoChange,
    V5ExternalSapling,
    V5OwnedInternalSapling,
}

impl NativeProducerProfile {
    pub const ALL: [Self; 3] = [
        Self::MaximumNoChange,
        Self::V5ExternalSapling,
        Self::V5OwnedInternalSapling,
    ];

    pub const fn label(self) -> &'static str {
        match self {
            Self::MaximumNoChange => "maximum-no-change",
            Self::V5ExternalSapling => "v5-external-sapling",
            Self::V5OwnedInternalSapling => "v5-owned-internal-sapling",
        }
    }

    pub fn parse(value: &str) -> Result<Self> {
        match value {
            "maximum-no-change" => Ok(Self::MaximumNoChange),
            "v5-external-sapling" => Ok(Self::V5ExternalSapling),
            "v5-owned-internal-sapling" => Ok(Self::V5OwnedInternalSapling),
            _ => anyhow::bail!("unknown native producer profile"),
        }
    }

    pub const fn pairing_bytes(self) -> &'static [u8] {
        match self {
            Self::MaximumNoChange => include_bytes!(
                "../../../fixtures/native-vault-producer/maximum-no-change/account-pairing.cbor"
            ),
            Self::V5ExternalSapling => include_bytes!(
                "../../../fixtures/native-vault-producer/v5-external-sapling/account-pairing.cbor"
            ),
            Self::V5OwnedInternalSapling => include_bytes!(
                "../../../fixtures/native-vault-producer/v5-owned-internal-sapling/account-pairing.cbor"
            ),
        }
    }

    pub const fn compact_pczt(self) -> &'static [u8] {
        match self {
            Self::MaximumNoChange => include_bytes!(
                "../../../fixtures/native-vault-producer/maximum-no-change/compact.pczt"
            ),
            Self::V5ExternalSapling => include_bytes!(
                "../../../fixtures/native-vault-producer/v5-external-sapling/compact.pczt"
            ),
            Self::V5OwnedInternalSapling => include_bytes!(
                "../../../fixtures/native-vault-producer/v5-owned-internal-sapling/compact.pczt"
            ),
        }
    }

    pub const fn original_pczt(self) -> &'static [u8] {
        match self {
            Self::MaximumNoChange => include_bytes!(
                "../../../fixtures/native-vault-producer/maximum-no-change/original.pczt"
            ),
            Self::V5ExternalSapling => include_bytes!(
                "../../../fixtures/native-vault-producer/v5-external-sapling/original.pczt"
            ),
            Self::V5OwnedInternalSapling => include_bytes!(
                "../../../fixtures/native-vault-producer/v5-owned-internal-sapling/original.pczt"
            ),
        }
    }

    pub const fn request_bytes(self) -> &'static [u8] {
        match self {
            Self::MaximumNoChange => include_bytes!(
                "../../../fixtures/native-vault-producer/maximum-no-change/request.cbor"
            ),
            Self::V5ExternalSapling => include_bytes!(
                "../../../fixtures/native-vault-producer/v5-external-sapling/request.cbor"
            ),
            Self::V5OwnedInternalSapling => include_bytes!(
                "../../../fixtures/native-vault-producer/v5-owned-internal-sapling/request.cbor"
            ),
        }
    }
}

pub enum NativeProducerRequest {
    Legacy(SigningRequest),
    Context(ContextSigningRequest),
}

pub struct ValidatedNativeProducerFixture {
    pub profile: NativeProducerProfile,
    pub request: NativeProducerRequest,
    pub validated: ValidatedSpendV2,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedNativeProducerAuthorization {
    pub profile: NativeProducerProfile,
    pub effect_hash: [u8; 32],
    pub signature_count: usize,
    /// No proven PCZT or Sapling proving-key provenance exists in this capture.
    pub proof_and_final_transaction_pending: bool,
}

pub fn public_vault_material() -> Result<VaultMaterial> {
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .map_err(|_| anyhow::anyhow!("restore public native vault failed"))?;
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect::<Vec<_>>();
    draft
        .confirm(&answers)
        .map_err(|_| anyhow::anyhow!("confirm public native vault failed"))
}

pub fn validate_fixture(profile: NativeProducerProfile) -> Result<ValidatedNativeProducerFixture> {
    let material = public_vault_material()?;
    let mut account = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public native account failed"))?;
    account.capabilities = AccountCapabilities::new(
        account.capabilities.0 | AccountCapabilities::SIGN_SHARED_SPEND_V2,
    )?;
    let expected_pairing = material
        .account_pairing_envelope(account, true)
        .map_err(|_| anyhow::anyhow!("derive authenticated public pairing failed"))?;
    // Preserve the frozen schema-2 corpus while the single Connect QR gains
    // policy-enabled viewing data for the same account.
    seal_core::transparent_operation::TransparentOperationContext::from_pairing(&expected_pairing)?;
    let expected_pairing = expected_pairing.with_transparent_context(None)?;
    let pairing_message = Message::AccountPairingEnvelopeV1(Box::new(expected_pairing.clone()));
    ensure!(
        pairing_message.encode()? == profile.pairing_bytes(),
        "{} pairing differs from the authenticated native vault",
        profile.label()
    );
    let Message::AccountPairingEnvelopeV1(captured_pairing) =
        Message::decode(profile.pairing_bytes())?
    else {
        anyhow::bail!("{} pairing has the wrong message kind", profile.label())
    };
    ensure!(
        Message::AccountPairingEnvelopeV1(captured_pairing.clone()).encode()?
            == profile.pairing_bytes(),
        "{} pairing is non-canonical",
        profile.label()
    );
    ensure!(
        captured_pairing.as_ref() == &expected_pairing,
        "{} pairing identity or review context differs",
        profile.label()
    );
    let context = AccountContext::from_pairing_envelope(&captured_pairing)?;
    let message = Message::decode(profile.request_bytes())?;
    ensure!(
        message.encode()? == profile.request_bytes(),
        "non-canonical request"
    );
    let (request, validated) = match message {
        Message::SigningRequest(request) => {
            ensure!(profile == NativeProducerProfile::MaximumNoChange);
            ensure_compact_capture(profile, request.pczt())?;
            let validated = preflight_spend_v2(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                request.clone(),
            )?
            .validate(&context)?;
            (NativeProducerRequest::Legacy(request), validated)
        }
        Message::ContextSigningRequest(request) => {
            ensure!(profile != NativeProducerProfile::MaximumNoChange);
            ensure_compact_capture(profile, request.pczt())?;
            let validated = preflight_context_spend_v2(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                request.clone(),
            )?
            .validate(&context)?;
            (NativeProducerRequest::Context(request), validated)
        }
        _ => anyhow::bail!("{} request has the wrong message kind", profile.label()),
    };
    validate_expected_review(profile, validated.review())?;
    Ok(ValidatedNativeProducerFixture {
        profile,
        request,
        validated,
    })
}

pub fn verify_response(
    profile: NativeProducerProfile,
    response_bytes: &[u8],
) -> Result<VerifiedNativeProducerAuthorization> {
    let fixture = validate_fixture(profile)?;
    let response_message = Message::decode(response_bytes)?;
    ensure!(
        response_message.encode()? == response_bytes,
        "non-canonical response"
    );
    let (request_pczt, signatures) = match (&fixture.request, response_message) {
        (NativeProducerRequest::Legacy(request), Message::SigningResponse(response)) => {
            response.verify_binding(request, *fixture.validated.review_hash())?;
            (request.pczt(), response.signatures)
        }
        (NativeProducerRequest::Context(request), Message::ContextSigningResponse(response)) => {
            response.verify_binding(request, *fixture.validated.review_hash())?;
            (request.pczt(), response.signatures)
        }
        _ => anyhow::bail!("{} response has the wrong message kind", profile.label()),
    };
    verify_original_authorization(profile, request_pczt, &fixture.validated, &signatures)
}

pub fn verify_response_file(
    profile: NativeProducerProfile,
    response_path: &Path,
) -> Result<VerifiedNativeProducerAuthorization> {
    verify_response(profile, &crate::read_captured_response(response_path)?)
}

fn verify_original_authorization(
    profile: NativeProducerProfile,
    request_pczt: &[u8],
    validated: &ValidatedSpendV2,
    signatures: &[ActionSignature],
) -> Result<VerifiedNativeProducerAuthorization> {
    let original = Pczt::parse(profile.original_pczt())
        .map_err(|error| anyhow::anyhow!("parse retained original PCZT: {error:?}"))?;
    let original_effect = *txid_from_io_finalized_pczt(original.clone())?.as_ref();
    ensure!(
        original_effect == *validated.effect_hash(),
        "original effects differ"
    );

    let baseline = pczt_signature_map(&original);
    let missing = missing_signature_locations(&original);
    let required = validated
        .required_signatures()
        .iter()
        .map(|location| {
            let pool = match location.pool {
                ReviewPoolV2::Orchard => PoolId::Orchard,
                ReviewPoolV2::Ironwood => PoolId::Ironwood,
                ReviewPoolV2::Transparent | ReviewPoolV2::Sapling => {
                    anyhow::bail!("unsupported required signature pool")
                }
            };
            protocol_location(pool, location.action_index)
        })
        .collect::<Result<BTreeSet<_>>>()?;
    ensure!(
        missing == required,
        "validated signature set differs from original"
    );
    let response = response_signature_map(signatures)?;
    ensure!(
        response.keys().copied().collect::<BTreeSet<_>>() == missing,
        "response does not exactly authorize every missing spend"
    );
    ensure!(
        response
            .keys()
            .all(|location| !baseline.contains_key(location)),
        "response replaces an original preauthorization"
    );

    let mut signer = Signer::new(original.clone())
        .map_err(|error| anyhow::anyhow!("open retained original signer: {error:?}"))?;
    for signature in signatures {
        let value_pool = match signature.pool {
            PoolId::Orchard => orchard::ValuePool::Orchard,
            PoolId::Ironwood => orchard::ValuePool::Ironwood,
            PoolId::Transparent | PoolId::Sapling => {
                anyhow::bail!("unsupported response signature pool")
            }
        };
        signer
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                value_pool,
                usize::try_from(signature.action_index).context("signature action index")?,
                signature.signature,
            ))
            .map_err(|error| anyhow::anyhow!("invalid spend authorization: {error:?}"))?;
    }
    let signed = signer.finish();
    let mut expected = baseline;
    for (location, signature) in response {
        ensure!(expected.insert(location, signature).is_none());
    }
    ensure!(
        pczt_signature_map(&signed) == expected,
        "signed PCZT signature set differs"
    );
    ensure!(
        *txid_from_io_finalized_pczt(signed.clone())?.as_ref() == original_effect,
        "signing changed transaction effects"
    );
    ensure!(
        recreate_compact_request(
            signed,
            &missing,
            profile == NativeProducerProfile::MaximumNoChange,
        )? == request_pczt,
        "signed original does not reproduce the captured compact request"
    );

    Ok(VerifiedNativeProducerAuthorization {
        profile,
        effect_hash: original_effect,
        signature_count: signatures.len(),
        proof_and_final_transaction_pending: true,
    })
}

fn ensure_compact_capture(profile: NativeProducerProfile, request_pczt: &[u8]) -> Result<()> {
    let captured = Pczt::parse(profile.compact_pczt())
        .map_err(|error| anyhow::anyhow!("parse captured compact PCZT: {error:?}"))?;
    let original = Pczt::parse(profile.original_pczt())
        .map_err(|error| anyhow::anyhow!("parse retained original PCZT: {error:?}"))?;
    validate_owner_marker_binding(&captured, &original)?;
    let normalized =
        compact_signer_view(captured, profile == NativeProducerProfile::MaximumNoChange)?;
    ensure!(
        normalized == request_pczt,
        "{} compact.pczt does not reproduce the request signer view ({} != {})",
        profile.label(),
        normalized.len(),
        request_pczt.len()
    );
    Ok(())
}

fn validate_expected_review(profile: NativeProducerProfile, review: &SpendReviewV2) -> Result<()> {
    let (version, payment, fee, debit, internal_outputs, signatures) = match profile {
        NativeProducerProfile::MaximumNoChange => (6, 105_000, 15_000, 120_000, 0, 3),
        NativeProducerProfile::V5ExternalSapling => (5, 10_000, 20_000, 30_000, 1, 2),
        NativeProducerProfile::V5OwnedInternalSapling => (5, 0, 20_000, 20_000, 2, 2),
    };
    ensure!(
        review.transaction_version == version
            && review.external_payment_zat == payment
            && review.fee_zat == fee
            && review.external_debit_zat == debit
            && review
                .outputs
                .iter()
                .filter(|output| {
                    output.role == seal_core::spend_v2::OutputRoleV2::OwnedInternal
                        && output.amount_zat > 0
                })
                .count()
                == internal_outputs
            && review.required_signatures.len() == signatures,
        "{} protected review differs from producer facts",
        profile.label()
    );
    let expected_outputs = match profile {
        NativeProducerProfile::MaximumNoChange => vec![(
            ReviewPoolV2::Ironwood,
            OutputRoleV2::ExternalPayment,
            105_000,
        )],
        NativeProducerProfile::V5ExternalSapling => vec![
            (ReviewPoolV2::Orchard, OutputRoleV2::OwnedInternal, 70_000),
            (ReviewPoolV2::Sapling, OutputRoleV2::ExternalPayment, 10_000),
        ],
        NativeProducerProfile::V5OwnedInternalSapling => vec![
            (ReviewPoolV2::Orchard, OutputRoleV2::OwnedInternal, 70_000),
            (ReviewPoolV2::Sapling, OutputRoleV2::OwnedInternal, 10_000),
        ],
    };
    ensure!(
        review
            .outputs
            .iter()
            .map(|output| (output.pool, output.role, output.amount_zat))
            .collect::<Vec<_>>()
            == expected_outputs,
        "{} protected output disclosure differs",
        profile.label()
    );
    Ok(())
}

fn response_signature_map(signatures: &[ActionSignature]) -> Result<SignatureMap> {
    let mut result = SignatureMap::new();
    for signature in signatures {
        let location = protocol_location(signature.pool, signature.action_index)?;
        ensure!(
            result.insert(location, signature.signature).is_none(),
            "duplicate response signature location"
        );
    }
    Ok(result)
}

fn protocol_location(pool: PoolId, action_index: u32) -> Result<SignatureLocation> {
    let pool = match pool {
        PoolId::Orchard => PoolId::Orchard as u8,
        PoolId::Ironwood => PoolId::Ironwood as u8,
        PoolId::Transparent | PoolId::Sapling => anyhow::bail!("unsupported signature pool"),
    };
    Ok((pool, usize::try_from(action_index)?))
}

fn pczt_signature_map(pczt: &Pczt) -> SignatureMap {
    extract_orchard_spend_auth_signatures(pczt)
        .into_iter()
        .map(|signature| {
            let pool = match signature.value_pool() {
                orchard::ValuePool::Orchard => PoolId::Orchard as u8,
                orchard::ValuePool::Ironwood => PoolId::Ironwood as u8,
            };
            ((pool, signature.action_index()), *signature.signature())
        })
        .collect()
}

fn missing_signature_locations(pczt: &Pczt) -> BTreeSet<SignatureLocation> {
    let orchard = pczt
        .orchard()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(index, _)| (PoolId::Orchard as u8, index));
    let ironwood = pczt
        .ironwood()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(index, _)| (PoolId::Ironwood as u8, index));
    orchard.chain(ironwood).collect()
}

fn recreate_compact_request(
    pczt: Pczt,
    response_locations: &BTreeSet<SignatureLocation>,
    strip_owner: bool,
) -> Result<Vec<u8>> {
    let orchard = response_locations
        .iter()
        .filter(|(pool, _)| *pool == PoolId::Orchard as u8)
        .map(|(_, index)| *index)
        .collect::<Vec<_>>();
    let ironwood = response_locations
        .iter()
        .filter(|(pool, _)| *pool == PoolId::Ironwood as u8)
        .map(|(_, index)| *index)
        .collect::<Vec<_>>();
    let unsigned = Redactor::new(pczt)
        .redact_orchard_with(|mut bundle| {
            for index in orchard {
                bundle.redact_action(index, |mut action| action.clear_spend_auth_sig());
            }
        })
        .redact_ironwood_with(|mut bundle| {
            for index in ironwood {
                bundle.redact_action(index, |mut action| action.clear_spend_auth_sig());
            }
        })
        .finish();
    compact_signer_view(unsigned, strip_owner)
}

fn compact_signer_view(original: Pczt, strip_owner: bool) -> Result<Vec<u8>> {
    use zcash_client_backend::data_api::wallet::{SignerView, redact_pczt_for_signer};

    let view = redact_pczt_for_signer(&original, SignerView::Compact);
    exact_owner_marker(&view)?;
    let view = if strip_owner {
        Redactor::new(view)
            .redact_global_with(|mut global| global.redact_proprietary(VIZOR_OWNER_KEY))
            .finish()
    } else {
        view
    };
    ensure!(
        (if strip_owner {
            view.global().proprietary().is_empty()
        } else {
            view.global().proprietary().len() == 1
                && view.global().proprietary().contains_key(VIZOR_OWNER_KEY)
        }) && view
            .transparent()
            .inputs()
            .iter()
            .all(|input| input.proprietary().is_empty())
            && view
                .transparent()
                .outputs()
                .iter()
                .all(|output| output.proprietary().is_empty())
            && view
                .sapling()
                .spends()
                .iter()
                .all(|spend| spend.proprietary().is_empty())
            && view
                .sapling()
                .outputs()
                .iter()
                .all(|output| output.proprietary().is_empty())
            && view
                .orchard()
                .actions()
                .iter()
                .chain(view.ironwood().actions())
                .all(|action| {
                    action.spend().proprietary().is_empty()
                        && action.output().proprietary().is_empty()
                }),
        "compact signer view retained proprietary fields"
    );
    view.serialize()
        .map_err(|error| anyhow::anyhow!("serialize compact signer view: {error:?}"))
}

fn validate_owner_marker_binding(compact: &Pczt, original: &Pczt) -> Result<()> {
    use zcash_client_backend::data_api::wallet::{SignerView, redact_pczt_for_signer};

    let compact = redact_pczt_for_signer(compact, SignerView::Compact);
    let original = redact_pczt_for_signer(original, SignerView::Compact);
    ensure!(
        exact_owner_marker(&compact)? == exact_owner_marker(&original)?,
        "compact and original owner markers differ"
    );
    Ok(())
}

fn exact_owner_marker(pczt: &Pczt) -> Result<&[u8]> {
    let proprietary = pczt.global().proprietary();
    ensure!(
        proprietary.len() == 1,
        "PCZT must contain exactly one owner marker, found {:?}",
        proprietary.keys().collect::<Vec<_>>()
    );
    let value = proprietary
        .get(VIZOR_OWNER_KEY)
        .context("PCZT owner marker is missing")?;
    ensure!(!value.is_empty(), "PCZT owner marker is empty");
    Ok(value)
}

#[cfg(test)]
mod tests {
    use super::*;
    use pczt::roles::updater::Updater;
    use seal_core::spend_v2::{sign_context_spend_v2, sign_spend_v2};

    fn signed(profile: NativeProducerProfile) -> Vec<u8> {
        let fixture = validate_fixture(profile).unwrap();
        match fixture.request {
            NativeProducerRequest::Legacy(_) => Message::SigningResponse(
                sign_spend_v2(
                    fixture.validated.authorize_for_test(),
                    &crate::fixture::SYNTHETIC_VAULT_SEED,
                )
                .unwrap(),
            )
            .encode()
            .unwrap(),
            NativeProducerRequest::Context(_) => Message::ContextSigningResponse(
                sign_context_spend_v2(
                    fixture.validated.authorize_for_test(),
                    &crate::fixture::SYNTHETIC_VAULT_SEED,
                )
                .unwrap(),
            )
            .encode()
            .unwrap(),
        }
    }

    #[test]
    fn actual_producer_fixtures_bind_review_signature_effect_and_compact_view() {
        for profile in NativeProducerProfile::ALL {
            let result = verify_response(profile, &signed(profile)).unwrap();
            assert_eq!(result.profile, profile);
            assert!(result.proof_and_final_transaction_pending);
        }
    }

    #[test]
    fn response_mutations_and_cross_profile_substitution_fail_closed() {
        for profile in NativeProducerProfile::ALL {
            let bytes = signed(profile);
            let message = Message::decode(&bytes).unwrap();
            let encoded_mutations = match message {
                Message::SigningResponse(mut response) => {
                    let mut cases = Vec::new();
                    response.review_hash = seal_protocol::ReviewHash::new([0; 32]);
                    cases.push(Message::SigningResponse(response.clone()).encode().unwrap());
                    response.review_hash = validate_fixture(profile)
                        .unwrap()
                        .validated
                        .review_hash()
                        .to_owned();
                    response.request_digest = seal_protocol::RequestDigest::new([0; 32]);
                    cases.push(Message::SigningResponse(response.clone()).encode().unwrap());
                    response.request_digest = match validate_fixture(profile).unwrap().request {
                        NativeProducerRequest::Legacy(request) => request.request_digest,
                        NativeProducerRequest::Context(_) => unreachable!(),
                    };
                    response.signatures[0].signature[0] ^= 1;
                    cases.push(Message::SigningResponse(response.clone()).encode().unwrap());
                    response.signatures[0].signature[0] ^= 1;
                    response.signatures[0].action_index += 1;
                    if let Ok(encoded) = Message::SigningResponse(response.clone()).encode() {
                        cases.push(encoded);
                    }
                    response.signatures.clear();
                    assert!(Message::SigningResponse(response).encode().is_err());
                    cases
                }
                Message::ContextSigningResponse(mut response) => {
                    let mut cases = Vec::new();
                    response.review_context_commitment =
                        seal_protocol::ReviewContextCommitment::new([0; 32]);
                    cases.push(
                        Message::ContextSigningResponse(response.clone())
                            .encode()
                            .unwrap(),
                    );
                    response.review_context_commitment =
                        match validate_fixture(profile).unwrap().request {
                            NativeProducerRequest::Context(request) => {
                                request.review_context_commitment
                            }
                            NativeProducerRequest::Legacy(_) => unreachable!(),
                        };
                    response.review_hash = seal_protocol::ReviewHash::new([0; 32]);
                    cases.push(
                        Message::ContextSigningResponse(response.clone())
                            .encode()
                            .unwrap(),
                    );
                    response.review_hash = validate_fixture(profile)
                        .unwrap()
                        .validated
                        .review_hash()
                        .to_owned();
                    response.signatures[0].signature[0] ^= 1;
                    cases.push(
                        Message::ContextSigningResponse(response.clone())
                            .encode()
                            .unwrap(),
                    );
                    response.signatures[0].signature[0] ^= 1;
                    response.signatures[0].action_index += 1;
                    if let Ok(encoded) = Message::ContextSigningResponse(response.clone()).encode()
                    {
                        cases.push(encoded);
                    }
                    response.signatures.clear();
                    assert!(Message::ContextSigningResponse(response).encode().is_err());
                    cases
                }
                _ => unreachable!(),
            };
            for mutation in encoded_mutations {
                assert!(verify_response(profile, &mutation).is_err());
            }
        }
        assert!(
            verify_response(
                NativeProducerProfile::V5ExternalSapling,
                &signed(NativeProducerProfile::V5OwnedInternalSapling),
            )
            .is_err()
        );
        assert!(
            verify_response(
                NativeProducerProfile::MaximumNoChange,
                &signed(NativeProducerProfile::V5ExternalSapling),
            )
            .is_err()
        );
    }

    #[test]
    fn owner_marker_is_exactly_bound_before_legacy_redaction() {
        for profile in NativeProducerProfile::ALL {
            let compact = Pczt::parse(profile.compact_pczt()).unwrap();
            let original = Pczt::parse(profile.original_pczt()).unwrap();
            validate_owner_marker_binding(&compact, &original).unwrap();

            let compact_without = Redactor::new(compact.clone())
                .redact_global_with(|mut global| global.redact_proprietary(VIZOR_OWNER_KEY))
                .finish();
            assert!(validate_owner_marker_binding(&compact_without, &original).is_err());

            let original_without = Redactor::new(original.clone())
                .redact_global_with(|mut global| global.redact_proprietary(VIZOR_OWNER_KEY))
                .finish();
            assert!(validate_owner_marker_binding(&compact, &original_without).is_err());

            let original_marker = original
                .global()
                .proprietary()
                .get(VIZOR_OWNER_KEY)
                .unwrap()
                .clone();
            let mut changed_value = original_marker.clone();
            changed_value[0] ^= 1;
            let original_changed = Updater::new(original.clone())
                .update_global_with(|mut global| {
                    global.set_proprietary(VIZOR_OWNER_KEY.to_owned(), changed_value);
                })
                .finish();
            assert!(validate_owner_marker_binding(&compact, &original_changed).is_err());

            let compact_extra = Updater::new(compact.clone())
                .update_global_with(|mut global| {
                    global.set_proprietary("vizor:other-owner".to_owned(), vec![0x42]);
                })
                .finish();
            assert!(validate_owner_marker_binding(&compact_extra, &original).is_err());

            let compact_other_key = Redactor::new(compact.clone())
                .redact_global_with(|mut global| global.redact_proprietary(VIZOR_OWNER_KEY))
                .finish();
            let compact_other_key = Updater::new(compact_other_key)
                .update_global_with(|mut global| {
                    global.set_proprietary("vizor:send-lock-owner-v2".to_owned(), original_marker);
                })
                .finish();
            assert!(validate_owner_marker_binding(&compact_other_key, &original).is_err());
        }
    }
}
