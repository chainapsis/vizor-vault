//! Host verification for the immutable native-vault producer round-trip corpus.
//!
//! Each case is admitted through the real shared-spend validator before this
//! module applies the captured response or invokes online proof verification.
//! The corpus is public test evidence; it is not a transaction producer.

use std::collections::{BTreeMap, BTreeSet};
use std::io::Cursor;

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

use crate::{
    fixture::txid_from_io_finalized_pczt,
    native_producer_finalization::{
        FinalizedProvenTransaction, VerifiedSaplingParameters,
        verify_and_finalize_bound_proven_original, verify_bound_signed_proven,
    },
};

const VIZOR_OWNER_KEY: &str = "vizor:send-lock-owner-v1";
type SignatureLocation = (u8, usize);
type SignatureMap = BTreeMap<SignatureLocation, [u8; 64]>;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NativeCorpusCase {
    TestnetMaximumNoChange,
    TestnetExternalSapling,
    TestnetInternalSaplingSelf,
    MainnetMaximumNoChange,
    MainnetOrdinary,
    MainnetSelfPayment,
    MainnetExternalSapling,
    MainnetInternalSaplingSelf,
}

#[derive(Clone, Copy)]
struct CorpusBytes {
    source_manifest: &'static [u8],
    pairing: &'static [u8],
    compact: &'static [u8],
    original: &'static [u8],
    proven_original: &'static [u8],
    request: &'static [u8],
    response: &'static [u8],
    signed: &'static [u8],
    signed_proven: &'static [u8],
    final_transaction: &'static [u8],
}

macro_rules! corpus {
    ($case:literal) => {{
        CorpusBytes {
            source_manifest: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/manifest.json"
            )),
            pairing: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/account-pairing.cbor"
            )),
            compact: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/compact.pczt"
            )),
            original: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/original.pczt"
            )),
            proven_original: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/proven-original.pczt"
            )),
            request: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/request.cbor"
            )),
            response: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/response.cbor"
            )),
            signed: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/signed.pczt"
            )),
            signed_proven: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/signed-proven.pczt"
            )),
            final_transaction: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/final.tx"
            )),
        }
    }};
}

impl NativeCorpusCase {
    pub const ALL: [Self; 8] = [
        Self::TestnetMaximumNoChange,
        Self::TestnetExternalSapling,
        Self::TestnetInternalSaplingSelf,
        Self::MainnetMaximumNoChange,
        Self::MainnetOrdinary,
        Self::MainnetSelfPayment,
        Self::MainnetExternalSapling,
        Self::MainnetInternalSaplingSelf,
    ];

    pub const fn label(self) -> &'static str {
        match self {
            Self::TestnetMaximumNoChange => "testnet-maximum-no-change",
            Self::TestnetExternalSapling => "testnet-external-sapling",
            Self::TestnetInternalSaplingSelf => "testnet-internal-sapling-self",
            Self::MainnetMaximumNoChange => "mainnet-maximum-no-change",
            Self::MainnetOrdinary => "mainnet-ordinary",
            Self::MainnetSelfPayment => "mainnet-self-payment",
            Self::MainnetExternalSapling => "mainnet-external-sapling",
            Self::MainnetInternalSaplingSelf => "mainnet-internal-sapling-self",
        }
    }

    pub fn parse(value: &str) -> Result<Self> {
        Self::ALL
            .into_iter()
            .find(|case| case.label() == value)
            .context("unknown native producer corpus case")
    }

    pub const fn network(self) -> NetworkId {
        match self {
            Self::TestnetMaximumNoChange
            | Self::TestnetExternalSapling
            | Self::TestnetInternalSaplingSelf => NetworkId::Testnet,
            _ => NetworkId::Mainnet,
        }
    }

    fn bytes(self) -> CorpusBytes {
        match self {
            Self::TestnetMaximumNoChange => corpus!("testnet-maximum-no-change"),
            Self::TestnetExternalSapling => corpus!("testnet-external-sapling"),
            Self::TestnetInternalSaplingSelf => corpus!("testnet-internal-sapling-self"),
            Self::MainnetMaximumNoChange => corpus!("mainnet-maximum-no-change"),
            Self::MainnetOrdinary => corpus!("mainnet-ordinary"),
            Self::MainnetSelfPayment => corpus!("mainnet-self-payment"),
            Self::MainnetExternalSapling => corpus!("mainnet-external-sapling"),
            Self::MainnetInternalSaplingSelf => corpus!("mainnet-internal-sapling-self"),
        }
    }

    pub fn pairing_bytes(self) -> &'static [u8] {
        self.bytes().pairing
    }
    pub fn source_manifest(self) -> &'static [u8] {
        self.bytes().source_manifest
    }
    pub fn compact_pczt(self) -> &'static [u8] {
        self.bytes().compact
    }
    pub fn original_pczt(self) -> &'static [u8] {
        self.bytes().original
    }
    pub fn proven_original_pczt(self) -> &'static [u8] {
        self.bytes().proven_original
    }
    pub fn request_bytes(self) -> &'static [u8] {
        self.bytes().request
    }
    pub fn response_bytes(self) -> &'static [u8] {
        self.bytes().response
    }
    pub fn signed_pczt(self) -> &'static [u8] {
        self.bytes().signed
    }
    pub fn signed_proven_pczt(self) -> &'static [u8] {
        self.bytes().signed_proven
    }
    pub fn final_transaction(self) -> &'static [u8] {
        self.bytes().final_transaction
    }
}

pub enum NativeCorpusRequest {
    Legacy(SigningRequest),
    Context(ContextSigningRequest),
}

pub struct ValidatedNativeCorpusCase {
    pub case: NativeCorpusCase,
    pub request: NativeCorpusRequest,
    pub validated: ValidatedSpendV2,
    pub signatures: Vec<ActionSignature>,
}

pub fn validate_case(case: NativeCorpusCase) -> Result<ValidatedNativeCorpusCase> {
    validate_case_with_policy(case, case.network())
}

/// Verifies an independently produced mobile response against the immutable
/// request, retained original PCZT, and Core-derived review for `case`.
pub fn verify_case_response(case: NativeCorpusCase, response_bytes: &[u8]) -> Result<usize> {
    let fixture = validate_case(case)?;
    Ok(verify_response_signatures(case, &fixture, response_bytes)?.len())
}

fn verify_response_signatures(
    case: NativeCorpusCase,
    fixture: &ValidatedNativeCorpusCase,
    response_bytes: &[u8],
) -> Result<Vec<ActionSignature>> {
    let response = Message::decode(response_bytes)?;
    ensure!(
        response.encode()? == response_bytes,
        "non-canonical mobile response"
    );
    let signatures = match (&fixture.request, response) {
        (NativeCorpusRequest::Legacy(request), Message::SigningResponse(response)) => {
            response.verify_binding(request, *fixture.validated.review_hash())?;
            response.signatures
        }
        (NativeCorpusRequest::Context(request), Message::ContextSigningResponse(response)) => {
            response.verify_binding(request, *fixture.validated.review_hash())?;
            response.signatures
        }
        _ => anyhow::bail!("{} response has the wrong message kind", case.label()),
    };
    verify_original_authorization(case, &fixture.validated, &signatures, None)?;
    Ok(signatures)
}

fn validate_case_with_policy(
    case: NativeCorpusCase,
    policy_network: NetworkId,
) -> Result<ValidatedNativeCorpusCase> {
    let material = public_vault_material(case.network())?;
    let mut account = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public native account failed"))?;
    account.capabilities = AccountCapabilities::new(
        account.capabilities.0 | AccountCapabilities::SIGN_SHARED_SPEND_V2,
    )?;
    let expected_pairing = material
        .account_pairing_envelope(account, true)
        .map_err(|_| anyhow::anyhow!("derive authenticated public pairing failed"))?;
    // The captured schema-2 pairing stays frozen. Its base and Sapling
    // components must still exactly match the extended single Connect QR.
    seal_core::transparent_operation::TransparentOperationContext::from_pairing(&expected_pairing)?;
    let expected_pairing = expected_pairing.with_transparent_context(None)?;
    let expected_pairing_bytes =
        Message::AccountPairingEnvelopeV1(Box::new(expected_pairing.clone())).encode()?;
    ensure!(
        expected_pairing_bytes == case.pairing_bytes(),
        "{} pairing differs from authenticated native vault",
        case.label()
    );
    let Message::AccountPairingEnvelopeV1(pairing) = Message::decode(case.pairing_bytes())? else {
        anyhow::bail!("{} pairing has the wrong message kind", case.label())
    };
    ensure!(
        Message::AccountPairingEnvelopeV1(pairing.clone()).encode()? == case.pairing_bytes(),
        "non-canonical pairing"
    );
    ensure!(
        pairing.as_ref() == &expected_pairing,
        "{} pairing identity differs",
        case.label()
    );
    let context = AccountContext::from_pairing_envelope(&pairing)?;

    ensure_compact_continuity(case)?;
    let message = Message::decode(case.request_bytes())?;
    ensure!(
        message.encode()? == case.request_bytes(),
        "non-canonical request"
    );
    let (request, validated) = match message {
        Message::SigningRequest(request) => {
            let validated =
                preflight_spend_v2(SpendPolicyV2::provisional(policy_network), request.clone())?
                    .validate(&context)?;
            (NativeCorpusRequest::Legacy(request), validated)
        }
        Message::ContextSigningRequest(request) => {
            let validated = preflight_context_spend_v2(
                SpendPolicyV2::provisional(policy_network),
                request.clone(),
            )?
            .validate(&context)?;
            (NativeCorpusRequest::Context(request), validated)
        }
        _ => anyhow::bail!("{} request has the wrong message kind", case.label()),
    };
    validate_expected_review(case, validated.review())?;
    let response = Message::decode(case.response_bytes())?;
    ensure!(
        response.encode()? == case.response_bytes(),
        "non-canonical response"
    );
    let signatures = match (&request, response) {
        (NativeCorpusRequest::Legacy(request), Message::SigningResponse(response)) => {
            response.verify_binding(request, *validated.review_hash())?;
            response.signatures
        }
        (NativeCorpusRequest::Context(request), Message::ContextSigningResponse(response)) => {
            response.verify_binding(request, *validated.review_hash())?;
            response.signatures
        }
        _ => anyhow::bail!("{} response has the wrong message kind", case.label()),
    };
    verify_original_authorization(case, &validated, &signatures, Some(case.signed_pczt()))?;
    Ok(ValidatedNativeCorpusCase {
        case,
        request,
        validated,
        signatures,
    })
}

pub fn verify_and_finalize_case(
    case: NativeCorpusCase,
    parameters: &VerifiedSaplingParameters,
) -> Result<FinalizedProvenTransaction> {
    let fixture = validate_case(case)?;
    let finalized = finalize_case_response(case, &fixture, &fixture.signatures, parameters)?;
    let captured_proven = verify_bound_signed_proven(
        case.signed_pczt(),
        case.signed_proven_pczt(),
        *fixture.validated.effect_hash(),
        parameters,
    )?;
    ensure!(
        captured_proven.txid == finalized.txid,
        "{} captured signed-proven transaction ID differs",
        case.label()
    );
    Ok(finalized)
}

/// Verifies a newly captured native response against the immutable corpus
/// request and retained original, then combines it with the corpus's exact
/// proven-original PCZT using independently verified public parameters.
pub fn verify_and_finalize_case_response(
    case: NativeCorpusCase,
    captured_response: &[u8],
    parameters: &VerifiedSaplingParameters,
) -> Result<FinalizedProvenTransaction> {
    let fixture = validate_case(case)?;
    let signatures = verify_response_signatures(case, &fixture, captured_response)?;
    finalize_case_response(case, &fixture, &signatures, parameters)
}

fn finalize_case_response(
    case: NativeCorpusCase,
    fixture: &ValidatedNativeCorpusCase,
    signatures: &[ActionSignature],
    parameters: &VerifiedSaplingParameters,
) -> Result<FinalizedProvenTransaction> {
    let finalized = verify_and_finalize_bound_proven_original(
        case.original_pczt(),
        case.proven_original_pczt(),
        signatures,
        *fixture.validated.effect_hash(),
        parameters,
    )?;
    ensure!(
        finalized.txid == *fixture.validated.effect_hash(),
        "{} final transaction ID differs",
        case.label()
    );
    // TransactionExtractor creates randomized binding signatures. A second
    // valid extraction is therefore not byte-identical to the producer's
    // final transaction. Treat final.tx as a diagnostic: require canonical
    // parsing, exact effecting txid and the same encoded length, while proof
    // and spend-authorization validity comes from the fresh extraction above.
    let mut captured = Cursor::new(case.final_transaction());
    let captured_transaction = zcash_primitives::transaction::Transaction::read(
        &mut captured,
        zcash_protocol::consensus::BranchId::Nu6_3,
    )?;
    ensure!(
        captured.position() == case.final_transaction().len() as u64,
        "{} final transaction has trailing bytes",
        case.label()
    );
    ensure!(
        *captured_transaction.txid().as_ref() == finalized.txid,
        "{} captured final transaction ID differs",
        case.label()
    );
    ensure!(
        finalized.bytes.len() == case.final_transaction().len(),
        "{} extracted final transaction length differs",
        case.label()
    );
    Ok(finalized)
}

fn public_vault_material(network: NetworkId) -> Result<VaultMaterial> {
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network)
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

fn ensure_compact_continuity(case: NativeCorpusCase) -> Result<()> {
    let compact = Pczt::parse(case.compact_pczt())
        .map_err(|error| anyhow::anyhow!("parse compact PCZT: {error:?}"))?;
    ensure!(
        compact.global().proprietary().is_empty(),
        "captured compact retains owner metadata"
    );
    ensure!(
        compact
            .serialize()
            .map_err(|error| anyhow::anyhow!("serialize compact: {error:?}"))?
            == request_pczt(case)?,
        "request does not contain exact compact PCZT"
    );
    let original = Pczt::parse(case.original_pczt())
        .map_err(|error| anyhow::anyhow!("parse retained original PCZT: {error:?}"))?;
    exact_owner_marker(&original)?;
    use zcash_client_backend::data_api::wallet::{SignerView, redact_pczt_for_signer};
    let redacted = redact_pczt_for_signer(&original, SignerView::Compact);
    exact_owner_marker(&redacted)?;
    let redacted = Redactor::new(redacted)
        .redact_global_with(|mut global| global.redact_proprietary(VIZOR_OWNER_KEY))
        .finish();
    ensure!(
        redacted.global().proprietary().is_empty(),
        "owner marker was not removed from signer view"
    );
    ensure!(
        redacted
            .serialize()
            .map_err(|error| anyhow::anyhow!("serialize signer view: {error:?}"))?
            == case.compact_pczt(),
        "retained original does not reproduce exact compact PCZT"
    );
    Ok(())
}

fn request_pczt(case: NativeCorpusCase) -> Result<Vec<u8>> {
    match Message::decode(case.request_bytes())? {
        Message::SigningRequest(request) => Ok(request.into_pczt()),
        Message::ContextSigningRequest(request) => Ok(request.into_pczt()),
        _ => anyhow::bail!("wrong request kind"),
    }
}

fn verify_original_authorization(
    case: NativeCorpusCase,
    validated: &ValidatedSpendV2,
    signatures: &[ActionSignature],
    expected_signed: Option<&[u8]>,
) -> Result<()> {
    let original = Pczt::parse(case.original_pczt())
        .map_err(|error| anyhow::anyhow!("parse retained original PCZT: {error:?}"))?;
    ensure!(
        *txid_from_io_finalized_pczt(original.clone())?.as_ref() == *validated.effect_hash(),
        "original effects differ"
    );
    let required = validated
        .required_signatures()
        .iter()
        .map(|location| {
            let pool = match location.pool {
                ReviewPoolV2::Orchard => PoolId::Orchard,
                ReviewPoolV2::Ironwood => PoolId::Ironwood,
                _ => anyhow::bail!("unsupported required signature pool"),
            };
            Ok((pool as u8, usize::try_from(location.action_index)?))
        })
        .collect::<Result<BTreeSet<_>>>()?;
    let missing = missing_signature_locations(&original);
    ensure!(
        required == missing,
        "validated signature set differs from original"
    );
    let supplied = response_signature_map(signatures)?;
    ensure!(
        supplied.keys().copied().collect::<BTreeSet<_>>() == missing,
        "response signature set differs"
    );
    let signed = apply_signatures(original, signatures)?;
    if let Some(expected_signed) = expected_signed {
        ensure!(
            signed
                .serialize()
                .map_err(|error| anyhow::anyhow!("serialize signed PCZT: {error:?}"))?
                == expected_signed,
            "{} signed PCZT bytes differ",
            case.label()
        );
    }
    Ok(())
}

fn apply_signatures(pczt: Pczt, signatures: &[ActionSignature]) -> Result<Pczt> {
    let baseline = pczt_signature_map(&pczt);
    let supplied = response_signature_map(signatures)?;
    ensure!(
        supplied
            .keys()
            .all(|location| !baseline.contains_key(location)),
        "response replaces baseline signature"
    );
    let mut signer =
        Signer::new(pczt).map_err(|error| anyhow::anyhow!("open signer: {error:?}"))?;
    for signature in signatures {
        let pool = match signature.pool {
            PoolId::Orchard => orchard::ValuePool::Orchard,
            PoolId::Ironwood => orchard::ValuePool::Ironwood,
            _ => anyhow::bail!("unsupported response signature pool"),
        };
        signer
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                pool,
                usize::try_from(signature.action_index)?,
                signature.signature,
            ))
            .map_err(|error| anyhow::anyhow!("invalid spend authorization: {error:?}"))?;
    }
    let signed = signer.finish();
    let mut expected = baseline;
    for (location, signature) in supplied {
        ensure!(expected.insert(location, signature).is_none());
    }
    ensure!(
        pczt_signature_map(&signed) == expected,
        "signed PCZT signature set differs"
    );
    Ok(signed)
}

fn exact_owner_marker(pczt: &Pczt) -> Result<&[u8]> {
    let proprietary = pczt.global().proprietary();
    let value = proprietary
        .get(VIZOR_OWNER_KEY)
        .context("PCZT owner marker is missing")?;
    ensure!(!value.is_empty(), "PCZT owner marker is empty");
    Ok(value)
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
    pczt.orchard()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(index, _)| (PoolId::Orchard as u8, index))
        .chain(
            pczt.ironwood()
                .actions()
                .iter()
                .enumerate()
                .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
                .map(|(index, _)| (PoolId::Ironwood as u8, index)),
        )
        .collect()
}

fn response_signature_map(signatures: &[ActionSignature]) -> Result<SignatureMap> {
    let mut result = SignatureMap::new();
    for signature in signatures {
        let pool = match signature.pool {
            PoolId::Orchard | PoolId::Ironwood => signature.pool as u8,
            _ => anyhow::bail!("unsupported signature pool"),
        };
        ensure!(
            result
                .insert(
                    (pool, usize::try_from(signature.action_index)?),
                    signature.signature
                )
                .is_none(),
            "duplicate response signature"
        );
    }
    Ok(result)
}

fn validate_expected_review(case: NativeCorpusCase, review: &SpendReviewV2) -> Result<()> {
    let (version, payment, fee, debit, outputs, signatures) = match case {
        NativeCorpusCase::TestnetMaximumNoChange | NativeCorpusCase::MainnetMaximumNoChange => (
            6,
            105_000,
            15_000,
            120_000,
            vec![(
                ReviewPoolV2::Ironwood,
                OutputRoleV2::ExternalPayment,
                105_000,
            )],
            3,
        ),
        NativeCorpusCase::MainnetOrdinary => (
            6,
            10_000,
            20_000,
            30_000,
            vec![
                (ReviewPoolV2::Orchard, OutputRoleV2::OwnedInternal, 70_000),
                (
                    ReviewPoolV2::Ironwood,
                    OutputRoleV2::ExternalPayment,
                    10_000,
                ),
            ],
            2,
        ),
        NativeCorpusCase::MainnetSelfPayment => (
            6,
            10_000,
            20_000,
            20_000,
            vec![
                (ReviewPoolV2::Orchard, OutputRoleV2::OwnedInternal, 70_000),
                (
                    ReviewPoolV2::Ironwood,
                    OutputRoleV2::OwnedExternalPayment,
                    10_000,
                ),
            ],
            2,
        ),
        NativeCorpusCase::TestnetExternalSapling | NativeCorpusCase::MainnetExternalSapling => (
            5,
            10_000,
            20_000,
            30_000,
            vec![
                (ReviewPoolV2::Orchard, OutputRoleV2::OwnedInternal, 70_000),
                (ReviewPoolV2::Sapling, OutputRoleV2::ExternalPayment, 10_000),
            ],
            2,
        ),
        NativeCorpusCase::TestnetInternalSaplingSelf
        | NativeCorpusCase::MainnetInternalSaplingSelf => (
            5,
            0,
            20_000,
            20_000,
            vec![
                (ReviewPoolV2::Orchard, OutputRoleV2::OwnedInternal, 70_000),
                (ReviewPoolV2::Sapling, OutputRoleV2::OwnedInternal, 10_000),
            ],
            2,
        ),
    };
    ensure!(
        review.transaction_version == version
            && review.external_payment_zat == payment
            && review.fee_zat == fee
            && review.external_debit_zat == debit
            && review.required_signatures.len() == signatures,
        "{} review totals differ",
        case.label()
    );
    ensure!(
        review
            .outputs
            .iter()
            .map(|output| (output.pool, output.role, output.amount_zat))
            .collect::<Vec<_>>()
            == outputs,
        "{} review outputs differ",
        case.label()
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use super::*;
    use crate::native_producer_finalization::load_verified_sapling_parameters;

    #[test]
    fn all_eight_native_corpus_cases_bind_pairing_review_response_and_signed_pczt() {
        for case in NativeCorpusCase::ALL {
            validate_case(case).unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        }
    }

    #[test]
    fn every_case_rejects_the_opposite_network_policy() {
        for case in NativeCorpusCase::ALL {
            let other = match case.network() {
                NetworkId::Mainnet => NetworkId::Testnet,
                NetworkId::Testnet => NetworkId::Mainnet,
            };
            assert!(
                validate_case_with_policy(case, other).is_err(),
                "{} accepted opposite network",
                case.label()
            );
        }
    }

    #[test]
    fn responses_cannot_be_substituted_between_cases() {
        let left = validate_case(NativeCorpusCase::MainnetOrdinary).unwrap();
        let wrong_response =
            Message::decode(NativeCorpusCase::MainnetSelfPayment.response_bytes()).unwrap();
        let binding = match (&left.request, wrong_response) {
            (NativeCorpusRequest::Legacy(request), Message::SigningResponse(response)) => {
                response.verify_binding(request, *left.validated.review_hash())
            }
            _ => panic!("unexpected request or response kind"),
        };
        assert!(binding.is_err());
    }

    #[test]
    fn mobile_response_verifier_rejects_invalid_spend_authorization() {
        let case = NativeCorpusCase::MainnetOrdinary;
        assert_eq!(
            verify_case_response(case, case.response_bytes()).unwrap(),
            2
        );
        let Message::SigningResponse(mut response) =
            Message::decode(case.response_bytes()).unwrap()
        else {
            panic!("kind-3 response")
        };
        response.signatures[0].signature[0] ^= 1;
        let changed = Message::SigningResponse(response).encode().unwrap();
        assert!(verify_case_response(case, &changed).is_err());
    }

    #[test]
    fn captured_response_verifier_accepts_each_exact_case_and_rejects_malformed_bytes() {
        for case in NativeCorpusCase::ALL {
            let expected = validate_case(case).unwrap().signatures.len();
            assert_eq!(
                verify_case_response(case, case.response_bytes()).unwrap(),
                expected,
                "{}",
                case.label()
            );
        }
        assert!(verify_case_response(NativeCorpusCase::MainnetOrdinary, &[0xa1, 0x01]).is_err());
    }

    #[test]
    #[ignore = "requires canonical public Sapling parameters via SEAL_SAPLING_PARAMS_DIR"]
    fn proven_originals_cannot_be_substituted_between_cases() {
        let left = validate_case(NativeCorpusCase::MainnetOrdinary).unwrap();
        let parameters = parameters();
        let error = verify_and_finalize_bound_proven_original(
            NativeCorpusCase::MainnetOrdinary.original_pczt(),
            NativeCorpusCase::MainnetSelfPayment.proven_original_pczt(),
            &left.signatures,
            *left.validated.effect_hash(),
            &parameters,
        )
        .unwrap_err();
        assert!(
            error.to_string().contains("outside proofs") || error.to_string().contains("effects")
        );
    }

    #[test]
    #[ignore = "requires canonical public Sapling parameters via SEAL_SAPLING_PARAMS_DIR"]
    fn signed_proven_rejects_nonproof_and_invalid_proof_mutations() {
        let case = NativeCorpusCase::TestnetMaximumNoChange;
        let fixture = validate_case(case).unwrap();
        let parameters = parameters();

        let captured = Pczt::parse(case.signed_proven_pczt()).unwrap();
        let changed_metadata = pczt::roles::updater::Updater::new(captured.clone())
            .update_global_with(|mut global| {
                global.set_proprietary("vizor:foreign".to_owned(), vec![1]);
            })
            .finish()
            .serialize()
            .unwrap();
        let error = verify_bound_signed_proven(
            case.signed_pczt(),
            &changed_metadata,
            *fixture.validated.effect_hash(),
            &parameters,
        )
        .unwrap_err();
        assert!(error.to_string().contains("outside proofs"));

        let proof = captured.ironwood().zkproof().as_ref().unwrap();
        let locations = case
            .signed_proven_pczt()
            .windows(proof.len())
            .enumerate()
            .filter_map(|(index, window)| (window == proof.as_slice()).then_some(index))
            .collect::<Vec<_>>();
        assert_eq!(locations.len(), 1, "proof must have one wire location");
        let mut changed_proof = case.signed_proven_pczt().to_vec();
        changed_proof[locations[0] + proof.len() / 2] ^= 1;
        let error = verify_bound_signed_proven(
            case.signed_pczt(),
            &changed_proof,
            *fixture.validated.effect_hash(),
            &parameters,
        )
        .unwrap_err();
        assert!(
            error
                .to_string()
                .contains("proof or transaction verification failed")
        );
    }

    #[test]
    #[ignore = "requires canonical public Sapling parameters via SEAL_SAPLING_PARAMS_DIR"]
    fn finalizes_all_eight_with_canonical_public_parameters() {
        let parameters = parameters();
        for case in NativeCorpusCase::ALL {
            verify_and_finalize_case(case, &parameters)
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        }
    }

    #[test]
    #[ignore = "requires canonical public Sapling parameters via SEAL_SAPLING_PARAMS_DIR"]
    fn finalizes_each_current_response_against_the_immutable_case() {
        let parameters = parameters();
        for case in NativeCorpusCase::ALL {
            verify_and_finalize_case_response(case, case.response_bytes(), &parameters)
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        }
        assert!(
            verify_and_finalize_case_response(
                NativeCorpusCase::MainnetOrdinary,
                NativeCorpusCase::MainnetSelfPayment.response_bytes(),
                &parameters,
            )
            .is_err()
        );
    }

    fn parameters() -> VerifiedSaplingParameters {
        let root = std::env::var_os("SEAL_SAPLING_PARAMS_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                PathBuf::from(std::env::var_os("HOME").unwrap()).join(".zcash-params")
            });
        load_verified_sapling_parameters(
            &root.join("sapling-spend.params"),
            &root.join("sapling-output.params"),
        )
        .unwrap()
    }
}
