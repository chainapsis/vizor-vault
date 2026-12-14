//! Host verification for the immutable native-vault producer round-trip corpus.
//!
//! Each case is admitted through the real shared-spend validator before this
//! module applies the captured response or invokes online proof verification.
//! The corpus is public test evidence; it is not a transaction producer.

use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    io::Cursor,
    path::Path,
    sync::OnceLock,
};

use anyhow::{Context, Result, ensure};
use pczt::{
    Pczt,
    roles::{
        redactor::Redactor,
        signer::{Signer, SpendAuthSignature, extract_orchard_spend_auth_signatures},
    },
};
use vault_core::{
    spend::OutputRole, spend::ReviewPool, spend::SpendPolicy, spend::SpendReview,
    spend::ValidatedSpend,
};
use vault_protocol::{AccountExport, ActionSignature, Message, NetworkId, PoolId, SigningRequest};
use vault_store::{native_vault::VaultDraft, native_vault::VaultMaterial};

use crate::{
    fixture::txid_from_io_finalized_pczt,
    native_producer_finalization::{
        FinalizedProvenTransaction, verify_and_finalize_bound_proven_original,
        verify_bound_signed_proven,
    },
};

const VIZOR_OWNER_KEY: &str = "vizor:send-lock-owner-v1";
type SignatureLocation = (u8, usize);
type SignatureMap = BTreeMap<SignatureLocation, [u8; 64]>;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NativeCorpusCase {
    TestnetMaximumNoChange,
    TestnetOrdinary,
    TestnetSelfPayment,
    MainnetMaximumNoChange,
    MainnetOrdinary,
    MainnetSelfPayment,
}

#[derive(Clone, Copy)]
struct CorpusBytes {
    source_manifest: &'static [u8],
    account_export: &'static [u8],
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
            account_export: include_bytes!(concat!(
                "../../../fixtures/native-producer-roundtrip/",
                $case,
                "/account-export.cbor"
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
    pub const ALL: [Self; 6] = [
        Self::TestnetMaximumNoChange,
        Self::TestnetOrdinary,
        Self::TestnetSelfPayment,
        Self::MainnetMaximumNoChange,
        Self::MainnetOrdinary,
        Self::MainnetSelfPayment,
    ];

    pub const fn label(self) -> &'static str {
        match self {
            Self::TestnetMaximumNoChange => "testnet-maximum-no-change",
            Self::TestnetOrdinary => "testnet-ordinary",
            Self::TestnetSelfPayment => "testnet-self-payment",
            Self::MainnetMaximumNoChange => "mainnet-maximum-no-change",
            Self::MainnetOrdinary => "mainnet-ordinary",
            Self::MainnetSelfPayment => "mainnet-self-payment",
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
            Self::TestnetMaximumNoChange | Self::TestnetOrdinary | Self::TestnetSelfPayment => {
                NetworkId::Testnet
            }
            _ => NetworkId::Mainnet,
        }
    }

    fn bytes(self) -> CorpusBytes {
        if let Some(root) = std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT") {
            return load_staged_corpus(Path::new(&root), self);
        }
        static CURRENT: [OnceLock<CorpusBytes>; 6] = [const { OnceLock::new() }; 6];
        *CURRENT[self as usize].get_or_init(|| {
            self.current_public_corpus()
                .expect("verified public producer inputs")
        })
    }

    fn current_public_corpus(self) -> Result<CorpusBytes> {
        use sha2::{Digest, Sha256};
        use vault_protocol::{ReviewHash, signing_round::SigningRoundResponse};
        let source = self.retained_bytes();
        let manifest: serde_json::Value = serde_json::from_slice(source.source_manifest)?;
        ensure!(manifest["fixture"] == self.label() && manifest["synthetic_only"] == true);
        for (name, bytes) in [("request", source.request), ("response", source.response)] {
            let file = &manifest["files"][name];
            ensure!(
                file["bytes"] == bytes.len()
                    && file["sha256"] == hex::encode(Sha256::digest(bytes)),
                "producer source mismatch"
            );
        }
        let request = crate::round_fixture::retained_public_request(source.request);
        let account = public_vault_material(self.network())?
            .account_export()
            .map_err(|_| anyhow::anyhow!("derive public producer account"))?;
        let context =
            vault_core::signing_account::SigningAccountContext::from_account_export(&account)?;
        let prepared = vault_core::signing_round_verification::prepare_request(
            &context,
            SpendPolicy::provisional(self.network()),
            request.clone(),
            crate::round_fixture::limits(),
        )
        .map_err(|_| anyhow::anyhow!("prepare producer request"))?;
        let facts = crate::retained_response_facts::structural_response(source.response, &request);
        ensure!(
            facts.sapling_proof_keys().is_empty(),
            "unexpected producer proof keys"
        );
        let response = SigningRoundResponse::new(
            &request,
            ReviewHash::new(*prepared.review().binding().as_bytes()),
            facts.children().to_vec(),
        )?
        .encode()?;
        prepared
            .verify_response(&response)
            .map_err(|_| anyhow::anyhow!("producer response binding"))?;
        Ok(CorpusBytes {
            request: Box::leak(request.encode()?.into_boxed_slice()),
            response: Box::leak(response.into_boxed_slice()),
            ..source
        })
    }

    fn retained_bytes(self) -> CorpusBytes {
        match self {
            Self::TestnetMaximumNoChange => corpus!("testnet-maximum-no-change"),
            Self::TestnetOrdinary => corpus!("testnet-ordinary"),
            Self::TestnetSelfPayment => corpus!("testnet-self-payment"),
            Self::MainnetMaximumNoChange => corpus!("mainnet-maximum-no-change"),
            Self::MainnetOrdinary => corpus!("mainnet-ordinary"),
            Self::MainnetSelfPayment => corpus!("mainnet-self-payment"),
        }
    }

    pub fn account_export_bytes(self) -> &'static [u8] {
        self.bytes().account_export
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

fn load_staged_corpus(root: &Path, case: NativeCorpusCase) -> CorpusBytes {
    static STAGED: OnceLock<[CorpusBytes; 6]> = OnceLock::new();
    let all = STAGED.get_or_init(|| NativeCorpusCase::ALL.map(|case| load_staged_case(root, case)));
    all[NativeCorpusCase::ALL
        .iter()
        .position(|candidate| *candidate == case)
        .expect("native corpus case index")]
}

fn load_staged_case(root: &Path, case: NativeCorpusCase) -> CorpusBytes {
    let directory = root
        .join("fixtures/native-producer-roundtrip")
        .join(case.label());
    let read = |name: &str| -> &'static [u8] {
        Box::leak(
            fs::read(directory.join(name))
                .unwrap_or_else(|error| panic!("read staged native corpus {name}: {error}"))
                .into_boxed_slice(),
        )
    };
    CorpusBytes {
        source_manifest: read("manifest.json"),
        account_export: read("account-export.cbor"),
        compact: read("compact.pczt"),
        original: read("original.pczt"),
        proven_original: read("proven-original.pczt"),
        request: read("request.cbor"),
        response: read("response.cbor"),
        signed: read("signed.pczt"),
        signed_proven: read("signed-proven.pczt"),
        final_transaction: read("final.tx"),
    }
}

pub struct ValidatedNativeCorpusCase {
    pub case: NativeCorpusCase,
    pub request: SigningRequest,
    pub round: vault_protocol::signing_round::SigningRoundRequest,
    pub validated: ValidatedSpend,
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
    use vault_core::signing_account::SigningAccountContext;
    use vault_core::signing_round_verification::prepare_request;
    use vault_protocol::signing_round::SigningRoundResponse;
    let account = public_vault_material(case.network())?
        .account_export()
        .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    let context = SigningAccountContext::from_account_export(&account)?;
    let response = SigningRoundResponse::decode(response_bytes)?;
    ensure!(
        response.encode()? == response_bytes,
        "non-canonical mobile response"
    );
    let prepared = prepare_request(
        &context,
        SpendPolicy::provisional(case.network()),
        fixture.round.clone(),
        crate::round_fixture::limits(),
    )
    .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    prepared
        .verify_response(response_bytes)
        .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    let signatures = response.children()[0].signatures().to_vec();
    verify_original_authorization(case, &fixture.validated, &signatures, None)?;
    Ok(signatures)
}

fn validate_case_with_policy(
    case: NativeCorpusCase,
    policy_network: NetworkId,
) -> Result<ValidatedNativeCorpusCase> {
    let material = public_vault_material(case.network())?;
    let account = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public native account failed"))?;
    let expected_account = account;
    vault_core::signing_account::SigningAccountContext::from_account_export(&expected_account)?;
    let Message::AccountExport(captured_account) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        case.account_export_bytes(),
    )?
    else {
        anyhow::bail!(
            "{} account export has the wrong message family",
            case.label()
        )
    };
    ensure!(
        Message::AccountExport(captured_account.clone()).encode()? == case.account_export_bytes(),
        "non-canonical account export"
    );
    validate_captured_account_identity(case.label(), &captured_account, &expected_account)?;
    let context =
        vault_core::signing_account::SigningAccountContext::from_account_export(&expected_account)?;
    ensure_compact_continuity(case)?;
    let round = vault_protocol::signing_round::SigningRoundRequest::decode(case.request_bytes())?;
    ensure!(
        round.encode()? == case.request_bytes(),
        "non-canonical request"
    );
    ensure!(round.children().len() == 1, "single-member corpus request");
    let request = round.children()[0].request().clone();
    ensure!(
        request.account_commitment == expected_account.account_commitment,
        "current request account differs"
    );
    let validated = context.validate_member(
        SpendPolicy::provisional(policy_network),
        &request,
        vault_core::spend::SpendScope::Single,
    )?;
    validate_expected_review(case, validated.review())?;
    let mut result = ValidatedNativeCorpusCase {
        case,
        request,
        round,
        validated,
        signatures: Vec::new(),
    };
    result.signatures = verify_response_signatures(case, &result, case.response_bytes())?;
    verify_original_authorization(
        case,
        &result.validated,
        &result.signatures,
        Some(case.signed_pczt()),
    )?;
    Ok(result)
}

pub(crate) fn validate_captured_account_identity(
    label: &str,
    captured: &AccountExport,
    authenticated: &AccountExport,
) -> Result<()> {
    ensure!(
        captured == authenticated,
        "{label} account identity differs"
    );
    Ok(())
}

pub fn verify_and_finalize_case(case: NativeCorpusCase) -> Result<FinalizedProvenTransaction> {
    let fixture = validate_case(case)?;
    let finalized = finalize_case_response(case, &fixture, &fixture.signatures)?;
    let captured_proven = verify_bound_signed_proven(
        case.signed_pczt(),
        case.signed_proven_pczt(),
        *fixture.validated.effect_hash(),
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
/// proven-original PCZT using the pinned proof verifier.
pub fn verify_and_finalize_case_response(
    case: NativeCorpusCase,
    captured_response: &[u8],
) -> Result<FinalizedProvenTransaction> {
    let fixture = validate_case(case)?;
    let signatures = verify_response_signatures(case, &fixture, captured_response)?;
    finalize_case_response(case, &fixture, &signatures)
}

fn finalize_case_response(
    case: NativeCorpusCase,
    fixture: &ValidatedNativeCorpusCase,
    signatures: &[ActionSignature],
) -> Result<FinalizedProvenTransaction> {
    let finalized = verify_and_finalize_bound_proven_original(
        case.original_pczt(),
        case.proven_original_pczt(),
        signatures,
        *fixture.validated.effect_hash(),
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

    draft
        .complete_restore()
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
    let round = vault_protocol::signing_round::SigningRoundRequest::decode(case.request_bytes())?;
    ensure!(round.children().len() == 1, "single member request");
    Ok(round.children()[0].request().pczt().to_vec())
}

fn verify_original_authorization(
    case: NativeCorpusCase,
    validated: &ValidatedSpend,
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
                ReviewPool::Orchard => PoolId::Orchard,
                ReviewPool::Ironwood => PoolId::Ironwood,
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

fn validate_expected_review(case: NativeCorpusCase, review: &SpendReview) -> Result<()> {
    let (version, payment, fee, debit, outputs, signatures) = match case {
        NativeCorpusCase::TestnetMaximumNoChange | NativeCorpusCase::MainnetMaximumNoChange => (
            6,
            105_000,
            15_000,
            120_000,
            vec![(ReviewPool::Ironwood, OutputRole::ExternalPayment, 105_000)],
            3,
        ),
        NativeCorpusCase::TestnetOrdinary | NativeCorpusCase::MainnetOrdinary => (
            6,
            10_000,
            20_000,
            30_000,
            vec![
                (ReviewPool::Orchard, OutputRole::OwnedInternal, 70_000),
                (ReviewPool::Ironwood, OutputRole::ExternalPayment, 10_000),
            ],
            2,
        ),
        NativeCorpusCase::TestnetSelfPayment | NativeCorpusCase::MainnetSelfPayment => (
            6,
            10_000,
            20_000,
            20_000,
            vec![
                (ReviewPool::Orchard, OutputRole::OwnedInternal, 70_000),
                (
                    ReviewPool::Ironwood,
                    OutputRole::OwnedExternalPayment,
                    10_000,
                ),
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

    use super::*;

    #[test]
    fn all_current_native_corpus_cases_bind_pairing_review_response_and_signed_pczt() {
        for case in NativeCorpusCase::ALL {
            validate_case(case).unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        }
    }

    #[test]
    fn corpus_pairing_rejects_substituted_identity() {
        let case = NativeCorpusCase::MainnetOrdinary;
        let material = public_vault_material(case.network()).unwrap();
        let authenticated = material.account_export().unwrap();
        let Message::AccountExport(captured) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            case.account_export_bytes(),
        )
        .unwrap() else {
            panic!("account export")
        };

        validate_captured_account_identity(case.label(), &captured, &authenticated).unwrap();
        let mut substituted = captured.clone();
        substituted.seed_fingerprint = vault_protocol::SeedFingerprint::new([0; 32]);
        assert!(
            validate_captured_account_identity(case.label(), &substituted, &authenticated,)
                .is_err()
        );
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
        assert!(
            verify_case_response(
                NativeCorpusCase::MainnetOrdinary,
                NativeCorpusCase::MainnetSelfPayment.response_bytes()
            )
            .is_err()
        );
    }

    #[test]
    fn mobile_response_verifier_rejects_invalid_spend_authorization() {
        let case = NativeCorpusCase::MainnetOrdinary;
        assert_eq!(
            verify_case_response(case, case.response_bytes()).unwrap(),
            2
        );
        use vault_protocol::signing_round::{SigningRoundResponse, SigningRoundResponseItem};
        let fixture = validate_case(case).unwrap();
        let response = SigningRoundResponse::decode(case.response_bytes()).unwrap();
        let mut signatures = response.children()[0].signatures().to_vec();
        signatures[0].signature[0] ^= 1;
        let changed = SigningRoundResponse::new(
            &fixture.round,
            response.aggregate_review_hash(),
            vec![SigningRoundResponseItem::new(signatures)],
        )
        .unwrap()
        .encode()
        .unwrap();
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
    fn proven_originals_cannot_be_substituted_between_cases() {
        let left = validate_case(NativeCorpusCase::MainnetOrdinary).unwrap();
        let error = verify_and_finalize_bound_proven_original(
            NativeCorpusCase::MainnetOrdinary.original_pczt(),
            NativeCorpusCase::MainnetSelfPayment.proven_original_pczt(),
            &left.signatures,
            *left.validated.effect_hash(),
        )
        .unwrap_err();
        assert!(
            error.to_string().contains("outside proofs") || error.to_string().contains("effects")
        );
    }

    #[test]
    fn signed_proven_rejects_nonproof_and_invalid_proof_mutations() {
        let case = NativeCorpusCase::TestnetMaximumNoChange;
        let fixture = validate_case(case).unwrap();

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
        )
        .unwrap_err();
        assert!(
            error
                .to_string()
                .contains("proof or transaction verification failed")
        );
    }

    #[test]
    fn finalizes_all_current_cases_without_sapling_parameters() {
        for case in NativeCorpusCase::ALL {
            verify_and_finalize_case(case)
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        }
    }

    #[test]
    fn finalizes_each_current_response_against_the_immutable_case() {
        for case in NativeCorpusCase::ALL {
            verify_and_finalize_case_response(case, case.response_bytes())
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        }
        assert!(
            verify_and_finalize_case_response(
                NativeCorpusCase::MainnetOrdinary,
                NativeCorpusCase::MainnetSelfPayment.response_bytes(),
            )
            .is_err()
        );
    }
}
