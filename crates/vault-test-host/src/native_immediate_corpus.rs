//! Host verification for the immutable native Immediate migration corpus.
//!
//! These fixtures came from the real Companion producer with public synthetic
//! funding. This module is a verifier, not a second transaction planner. The
//! wire message remains the ordinary sign-request/sign-response contract.

use std::{collections::BTreeSet, fs, io::Cursor, path::Path, sync::OnceLock};

use anyhow::{Context, Result, ensure};
use pczt::{
    Pczt,
    roles::{
        prover::Prover,
        redactor::Redactor,
        signer::{Signer, SpendAuthSignature},
        spend_finalizer::SpendFinalizer,
        tx_extractor::TransactionExtractor,
    },
};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use vault_core::{
    native_vault::VaultDraft,
    spend_v2::{
        InputAuthorizationV2, OutputRoleV2, ReviewPoolV2, SpendPolicyV2, SpendReviewV2,
        preflight_spend_v2, review_hash_for_account_projection_for_test,
    },
};
use vault_protocol::{ActionSignature, Message, NetworkId, PoolId, ReviewHash, SigningRequest};

use crate::{
    fixture::txid_from_io_finalized_pczt,
    native_producer_corpus::{
        historical_orchard_transparent_account, validate_historical_captured_account_identity,
    },
};

const VIZOR_OWNER_KEY: &str = "vizor:send-lock-owner-v1";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NativeImmediateCase {
    MainnetThree,
    MainnetSeventeen,
    TestnetThree,
    TestnetSeventeen,
}

#[derive(Clone, Copy)]
struct CorpusBytes {
    original: &'static [u8],
    request: &'static [u8],
    response: &'static [u8],
    review: &'static [u8],
    transaction: &'static [u8],
}

#[cfg(test)]
pub(crate) const INDEX_SHA256: &str =
    "5c0a3fe3d2af14f9b071b495b3032b5b5ae94cf51dfc5e6c624a163e046a9b26";
pub(crate) const PRODUCER_COMMIT: &str = "cee14604d3e6ef7855f44a277ce63f9303a1183e";
pub(crate) const INDEX_BYTES: &[u8] =
    include_bytes!("../../../fixtures/native-immediate-producer/INDEX.json");
pub(crate) const CASES_BYTES: &[u8] =
    include_bytes!("../../../fixtures/native-immediate-producer/cases.json");

macro_rules! corpus {
    ($case:literal) => {{
        CorpusBytes {
            original: include_bytes!(concat!(
                "../../../fixtures/native-immediate-producer/",
                $case,
                "/original.pczt"
            )),
            request: include_bytes!(concat!(
                "../../../fixtures/native-immediate-producer/",
                $case,
                "/request.cbor"
            )),
            response: include_bytes!(concat!(
                "../../../fixtures/native-immediate-producer/",
                $case,
                "/response.cbor"
            )),
            review: include_bytes!(concat!(
                "../../../fixtures/native-immediate-producer/",
                $case,
                "/review.json"
            )),
            transaction: include_bytes!(concat!(
                "../../../fixtures/native-immediate-producer/",
                $case,
                "/transaction.bin"
            )),
        }
    }};
}

impl NativeImmediateCase {
    pub const ALL: [Self; 4] = [
        Self::MainnetThree,
        Self::MainnetSeventeen,
        Self::TestnetThree,
        Self::TestnetSeventeen,
    ];

    pub const fn label(self) -> &'static str {
        match self {
            Self::MainnetThree => "main-immediate-3",
            Self::MainnetSeventeen => "main-immediate-17",
            Self::TestnetThree => "test-immediate-3",
            Self::TestnetSeventeen => "test-immediate-17",
        }
    }

    pub fn parse(value: &str) -> Result<Self> {
        Self::ALL
            .into_iter()
            .find(|case| case.label() == value)
            .with_context(|| format!("unknown native Immediate corpus case: {value}"))
    }

    pub const fn network(self) -> NetworkId {
        match self {
            Self::MainnetThree | Self::MainnetSeventeen => NetworkId::Mainnet,
            Self::TestnetThree | Self::TestnetSeventeen => NetworkId::Testnet,
        }
    }

    pub const fn input_count(self) -> usize {
        match self {
            Self::MainnetThree | Self::TestnetThree => 3,
            Self::MainnetSeventeen | Self::TestnetSeventeen => 17,
        }
    }

    pub const fn fee_zat(self) -> u64 {
        match self.input_count() {
            3 => 20_000,
            17 => 90_000,
            _ => unreachable!(),
        }
    }

    pub const fn migrated_zat(self) -> u64 {
        match self.input_count() {
            3 => 280_000,
            17 => 1_610_000,
            _ => unreachable!(),
        }
    }

    fn bytes(self) -> CorpusBytes {
        if let Some(root) = std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT") {
            return load_staged_corpus(Path::new(&root), self);
        }
        match self {
            Self::MainnetThree => corpus!("main-immediate-3"),
            Self::MainnetSeventeen => corpus!("main-immediate-17"),
            Self::TestnetThree => corpus!("test-immediate-3"),
            Self::TestnetSeventeen => corpus!("test-immediate-17"),
        }
    }

    pub fn request_bytes(self) -> &'static [u8] {
        self.bytes().request
    }

    pub fn response_bytes(self) -> &'static [u8] {
        self.bytes().response
    }

    pub fn account_export_bytes(self) -> Result<Vec<u8>> {
        let material = public_vault(self.network())?;
        let account = material
            .account_export()
            .map_err(|_| anyhow::anyhow!("derive public native account"))?;
        Ok(Message::AccountExport(account).encode()?)
    }

    #[cfg(test)]
    fn indexed_files(self) -> [(&'static str, &'static [u8]); 5] {
        let bytes = self.bytes();
        match self {
            Self::MainnetThree => [
                ("main-immediate-3/original.pczt", bytes.original),
                ("main-immediate-3/request.cbor", bytes.request),
                ("main-immediate-3/response.cbor", bytes.response),
                ("main-immediate-3/review.json", bytes.review),
                ("main-immediate-3/transaction.bin", bytes.transaction),
            ],
            Self::MainnetSeventeen => [
                ("main-immediate-17/original.pczt", bytes.original),
                ("main-immediate-17/request.cbor", bytes.request),
                ("main-immediate-17/response.cbor", bytes.response),
                ("main-immediate-17/review.json", bytes.review),
                ("main-immediate-17/transaction.bin", bytes.transaction),
            ],
            Self::TestnetThree => [
                ("test-immediate-3/original.pczt", bytes.original),
                ("test-immediate-3/request.cbor", bytes.request),
                ("test-immediate-3/response.cbor", bytes.response),
                ("test-immediate-3/review.json", bytes.review),
                ("test-immediate-3/transaction.bin", bytes.transaction),
            ],
            Self::TestnetSeventeen => [
                ("test-immediate-17/original.pczt", bytes.original),
                ("test-immediate-17/request.cbor", bytes.request),
                ("test-immediate-17/response.cbor", bytes.response),
                ("test-immediate-17/review.json", bytes.review),
                ("test-immediate-17/transaction.bin", bytes.transaction),
            ],
        }
    }
}

pub(crate) fn index_bytes() -> &'static [u8] {
    staged_file("INDEX.json").unwrap_or(INDEX_BYTES)
}

pub(crate) fn cases_bytes() -> &'static [u8] {
    staged_file("cases.json").unwrap_or(CASES_BYTES)
}

pub(crate) fn index_sha256() -> String {
    hex::encode(Sha256::digest(index_bytes()))
}

fn staged_file(name: &str) -> Option<&'static [u8]> {
    let root = std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT")?;
    Some(Box::leak(
        fs::read(
            Path::new(&root)
                .join("fixtures/native-immediate-producer")
                .join(name),
        )
        .unwrap_or_else(|error| panic!("read staged native Immediate {name}: {error}"))
        .into_boxed_slice(),
    ))
}

fn load_staged_corpus(root: &Path, case: NativeImmediateCase) -> CorpusBytes {
    static STAGED: OnceLock<[CorpusBytes; 4]> = OnceLock::new();
    let all =
        STAGED.get_or_init(|| NativeImmediateCase::ALL.map(|case| load_staged_case(root, case)));
    all[NativeImmediateCase::ALL
        .iter()
        .position(|candidate| *candidate == case)
        .expect("native Immediate case index")]
}

fn load_staged_case(root: &Path, case: NativeImmediateCase) -> CorpusBytes {
    let directory = root
        .join("fixtures/native-immediate-producer")
        .join(case.label());
    let read = |name: &str| -> &'static [u8] {
        Box::leak(
            fs::read(directory.join(name))
                .unwrap_or_else(|error| panic!("read staged native Immediate {name}: {error}"))
                .into_boxed_slice(),
        )
    };
    CorpusBytes {
        original: read("original.pczt"),
        request: read("request.cbor"),
        response: read("response.cbor"),
        review: read("review.json"),
        transaction: read("transaction.bin"),
    }
}

pub(crate) struct ValidatedNativeImmediateCase {
    pub(crate) request: SigningRequest,
    pub(crate) review_hash: ReviewHash,
    pub(crate) effect_hash: [u8; 32],
    pub(crate) review: SpendReviewV2,
    pub(crate) signatures: Vec<ActionSignature>,
}

#[derive(Debug, Deserialize)]
struct CapturedReview {
    effect_hash: String,
    shielded_sighash: String,
    transaction_version: u32,
    external_payment_zat: u64,
    external_debit_zat: u64,
    fee_zat: u64,
    outputs: Vec<CapturedOutput>,
    required_signatures: Vec<CapturedSignature>,
}

#[derive(Debug, Deserialize)]
struct CapturedOutput {
    pool: String,
    role: String,
    address: String,
    amount_zat: u64,
}

#[derive(Debug, Deserialize)]
struct CapturedSignature {
    pool: String,
    action_index: u32,
}

#[cfg(test)]
#[derive(Debug, Deserialize)]
struct ProducerIndex {
    source_commit: String,
    working_tree_clean: bool,
    sdk_provenance_sha256: String,
    files: Vec<IndexedFile>,
}

#[cfg(test)]
#[derive(Debug, Deserialize)]
struct IndexedFile {
    path: String,
    bytes: usize,
    sha256: String,
}

/// Admits a captured request through the genuine shared single-spend
/// validator and binds its captured response to the exact review and original.
pub(crate) fn validate_case(case: NativeImmediateCase) -> Result<ValidatedNativeImmediateCase> {
    validate_case_with_network(case, case.network())
}

fn validate_case_with_network(
    case: NativeImmediateCase,
    policy_network: NetworkId,
) -> Result<ValidatedNativeImmediateCase> {
    let bytes = case.bytes();
    let validated = validate_case_bytes(
        case,
        policy_network,
        bytes.original,
        bytes.request,
        bytes.response,
    )?;
    ensure_immediate_shape(case, &validated.review, bytes.review)?;
    Ok(validated)
}

/// Runs caller-supplied bytes through the same bounded decode, shared-spend
/// admission, retained-original continuity, response binding, and signature
/// application used for the immutable positive cases. The producer's
/// `review.json` is intentionally absent: it is a diagnostic copy, not an
/// input to signer admission.
fn validate_case_bytes(
    case: NativeImmediateCase,
    policy_network: NetworkId,
    original_bytes: &[u8],
    request_bytes: &[u8],
    response_bytes: &[u8],
) -> Result<ValidatedNativeImmediateCase> {
    let material = public_vault(case.network())?;
    let account_export = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public native account export"))?;
    let account =
        vault_core::signing_account::SigningAccountContext::from_account_export(&account_export)?;
    let historical_account = historical_orchard_transparent_account(case.network())?;
    validate_historical_captured_account_identity(
        case.label(),
        &historical_account,
        &historical_account,
        &account_export,
    )?;
    let message = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        request_bytes,
    )?;
    ensure!(message.encode()? == request_bytes, "non-canonical request");
    let Message::SigningRequest(request) = message else {
        anyhow::bail!("Immediate request is not a sign-request")
    };
    ensure!(
        request.account_commitment == historical_account.account_commitment,
        "historical Immediate request account differs"
    );
    let current_request = SigningRequest::new(
        request.request_id,
        request.network,
        account_export.account_commitment,
        request.pczt().to_vec(),
    )?;
    let validated = preflight_spend_v2(
        SpendPolicyV2::provisional(policy_network),
        current_request.clone(),
    )?
    .validate(account.account_context())?;

    ensure_original_continuity(original_bytes, request.pczt())?;

    let response = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        response_bytes,
    )?;
    ensure!(
        response.encode()? == response_bytes,
        "non-canonical response"
    );
    let Message::SigningResponse(response) = response else {
        anyhow::bail!("Immediate response is not a sign-response")
    };
    let historical_review_hash = review_hash_for_account_projection_for_test(
        validated.review(),
        request.account_commitment,
        request.request_digest,
    )?;
    response.verify_binding(&request, historical_review_hash)?;
    let signatures = response.signatures;
    verify_original_signatures(original_bytes, &signatures, &validated)?;

    Ok(ValidatedNativeImmediateCase {
        request: current_request,
        review_hash: *validated.review_hash(),
        effect_hash: *validated.effect_hash(),
        review: validated.review().clone(),
        signatures,
    })
}

fn public_vault(network: NetworkId) -> Result<vault_core::native_vault::VaultMaterial> {
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network)
        .map_err(|_| anyhow::anyhow!("restore public native vault"))?;
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect::<Vec<_>>();
    draft
        .confirm(&answers)
        .map_err(|_| anyhow::anyhow!("confirm public native vault"))
}

fn ensure_original_continuity(original_bytes: &[u8], compact_bytes: &[u8]) -> Result<()> {
    let original = Pczt::parse(original_bytes)
        .map_err(|error| anyhow::anyhow!("parse retained original: {error:?}"))?;
    let owner = original
        .global()
        .proprietary()
        .get(VIZOR_OWNER_KEY)
        .context("retained original owner marker is missing")?;
    ensure!(!owner.is_empty(), "retained original owner marker is empty");
    ensure!(
        original.global().proprietary().len() == 1,
        "retained original has unexpected proprietary metadata"
    );
    use zcash_client_backend::data_api::wallet::{SignerView, redact_pczt_for_signer};
    let redacted = redact_pczt_for_signer(&original, SignerView::Compact);
    ensure!(
        redacted.global().proprietary().get(VIZOR_OWNER_KEY) == Some(owner),
        "signer redaction changes the owner marker"
    );
    let redacted = Redactor::new(redacted)
        .redact_global_with(|mut global| global.redact_proprietary(VIZOR_OWNER_KEY))
        .finish();
    ensure!(
        redacted.global().proprietary().is_empty(),
        "compact signer view retains proprietary metadata"
    );
    ensure!(
        redacted
            .serialize()
            .map_err(|error| anyhow::anyhow!("serialize compact signer view: {error:?}"))?
            == compact_bytes,
        "request does not contain the exact retained-original signer view"
    );
    Ok(())
}

fn ensure_immediate_shape(
    case: NativeImmediateCase,
    review: &vault_core::spend_v2::SpendReviewV2,
    captured_json: &[u8],
) -> Result<()> {
    let captured: CapturedReview = serde_json::from_slice(captured_json)?;
    let expected_hash = hex::encode(review.effect_hash);
    ensure!(
        captured.effect_hash == expected_hash
            && captured.shielded_sighash == hex::encode(review.shielded_sighash),
        "captured review hashes differ"
    );
    ensure!(
        review.transaction_version == 6
            && captured.transaction_version == 6
            && review.external_payment_zat == 0
            && captured.external_payment_zat == 0
            && review.external_debit_zat == case.fee_zat()
            && captured.external_debit_zat == case.fee_zat()
            && review.fee_zat == case.fee_zat()
            && captured.fee_zat == case.fee_zat(),
        "Immediate review totals differ"
    );
    ensure!(
        review.inputs.iter().all(|input| match input.authorization {
            InputAuthorizationV2::Required => {
                input.pool == ReviewPoolV2::Orchard && input.value_zat == 100_000
            }
            InputAuthorizationV2::PreauthorizedDummy => {
                matches!(input.pool, ReviewPoolV2::Orchard | ReviewPoolV2::Ironwood)
                    && input.value_zat == 0
            }
        }) && review
            .inputs
            .iter()
            .filter(|input| input.authorization == InputAuthorizationV2::Required)
            .count()
            == case.input_count(),
        "Immediate input set differs"
    );
    ensure!(
        review
            .inputs
            .iter()
            .filter(|input| input.authorization == InputAuthorizationV2::PreauthorizedDummy)
            .map(|input| (input.pool, input.value_zat))
            .collect::<Vec<_>>()
            == vec![(ReviewPoolV2::Ironwood, 0)],
        "Immediate dummy input differs"
    );
    ensure!(
        review.outputs.len() == 1
            && review.outputs[0].pool == ReviewPoolV2::Ironwood
            && review.outputs[0].role == OutputRoleV2::OwnedInternal
            && review.outputs[0].amount_zat == case.migrated_zat(),
        "Immediate output shape differs"
    );
    let orchard_balance = review
        .pool_balances
        .iter()
        .find(|balance| balance.pool == ReviewPoolV2::Orchard)
        .context("Immediate Orchard balance is missing")?;
    let ironwood_balance = review
        .pool_balances
        .iter()
        .find(|balance| balance.pool == ReviewPoolV2::Ironwood)
        .context("Immediate Ironwood balance is missing")?;
    let zero_balances = review.pool_balances.iter().filter(|balance| {
        balance.pool == ReviewPoolV2::Transparent
            && balance.input_zat == 0
            && balance.output_zat == 0
            && balance.net_zat == 0
    });
    ensure!(
        review.pool_balances.len() == 3
            && zero_balances.count() == 1
            && orchard_balance.input_zat == case.input_count() as u64 * 100_000
            && orchard_balance.output_zat == 0
            && orchard_balance.net_zat == case.input_count() as i128 * 100_000
            && ironwood_balance.input_zat == 0
            && ironwood_balance.output_zat == case.migrated_zat()
            && ironwood_balance.net_zat == -(case.migrated_zat() as i128),
        "Immediate pool movement differs"
    );
    ensure!(
        captured.outputs.len() == 1
            && captured.outputs[0].pool == "Ironwood"
            && captured.outputs[0].role == "OwnedInternal"
            && captured.outputs[0].address == review.outputs[0].address
            && captured.outputs[0].amount_zat == case.migrated_zat(),
        "captured Immediate output differs"
    );
    let expected_signatures = (0..case.input_count() as u32)
        .map(|action_index| (ReviewPoolV2::Orchard, action_index))
        .collect::<Vec<_>>();
    ensure!(
        review
            .required_signatures
            .iter()
            .map(|location| (location.pool, location.action_index))
            .collect::<Vec<_>>()
            == expected_signatures,
        "Immediate required signature set differs"
    );
    ensure!(
        captured
            .required_signatures
            .iter()
            .map(|location| (location.pool.as_str(), location.action_index))
            .collect::<Vec<_>>()
            == (0..case.input_count() as u32)
                .map(|action_index| ("Orchard", action_index))
                .collect::<Vec<_>>(),
        "captured required signature set differs"
    );
    Ok(())
}

fn verify_original_signatures(
    original_bytes: &[u8],
    signatures: &[ActionSignature],
    validated: &vault_core::spend_v2::ValidatedSpendV2,
) -> Result<Pczt> {
    let original = Pczt::parse(original_bytes)
        .map_err(|error| anyhow::anyhow!("parse retained original: {error:?}"))?;
    ensure!(
        *txid_from_io_finalized_pczt(original.clone())?.as_ref() == *validated.effect_hash(),
        "retained original effects differ"
    );
    let required = validated
        .required_signatures()
        .iter()
        .map(|location| (location.pool as u8, location.action_index))
        .collect::<BTreeSet<_>>();
    let missing = original
        .orchard()
        .actions()
        .iter()
        .enumerate()
        .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
        .map(|(index, _)| (ReviewPoolV2::Orchard as u8, index as u32))
        .chain(
            original
                .ironwood()
                .actions()
                .iter()
                .enumerate()
                .filter(|(_, action)| action.spend().spend_auth_sig().is_none())
                .map(|(index, _)| (ReviewPoolV2::Ironwood as u8, index as u32)),
        )
        .collect::<BTreeSet<_>>();
    ensure!(
        required == missing,
        "original unsigned set differs from review"
    );
    let supplied = signatures
        .iter()
        .map(|signature| {
            let pool = match signature.pool {
                PoolId::Orchard => ReviewPoolV2::Orchard,
                PoolId::Ironwood => ReviewPoolV2::Ironwood,
                _ => anyhow::bail!("unsupported response signature pool"),
            };
            Ok((pool as u8, signature.action_index))
        })
        .collect::<Result<BTreeSet<_>>>()?;
    ensure!(
        signatures.len() == supplied.len() && supplied == required,
        "response does not exactly fill the required signature set"
    );
    let mut signer = Signer::new(original)
        .map_err(|error| anyhow::anyhow!("open retained original signer: {error:?}"))?;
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
    Ok(signer.finish())
}

pub fn verify_case_response(case: NativeImmediateCase, response_bytes: &[u8]) -> Result<usize> {
    let bytes = case.bytes();
    Ok(validate_case_bytes(
        case,
        case.network(),
        bytes.original,
        bytes.request,
        response_bytes,
    )?
    .signatures
    .len())
}

/// Recreates fresh Orchard and Ironwood proofs from a previously admitted
/// capture, extracts a valid final transaction, and compares its stable effects
/// with the producer's randomized final-transaction diagnostic.
pub fn verify_and_finalize_case_response(
    case: NativeImmediateCase,
    response_bytes: &[u8],
) -> Result<[u8; 32]> {
    let bytes = case.bytes();
    let validated = validate_case_bytes(
        case,
        case.network(),
        bytes.original,
        bytes.request,
        response_bytes,
    )?;
    let fresh_validated = {
        let material = public_vault(case.network())?;
        let export = material
            .account_export()
            .map_err(|_| anyhow::anyhow!("derive fresh public native account export"))?;
        let context =
            vault_core::signing_account::SigningAccountContext::from_account_export(&export)?;
        preflight_spend_v2(
            SpendPolicyV2::provisional(case.network()),
            validated.request.clone(),
        )?
        .validate(context.account_context())?
    };
    let signed = verify_original_signatures(
        case.bytes().original,
        &validated.signatures,
        &fresh_validated,
    )?;
    let key = post_nu6_3_proving_key();
    let proven = Prover::new(signed)
        .create_orchard_proof(key)
        .map_err(|error| anyhow::anyhow!("create Orchard proof: {error:?}"))?
        .create_ironwood_proof(key)
        .map_err(|error| anyhow::anyhow!("create Ironwood proof: {error:?}"))?
        .finish();
    let finalized = SpendFinalizer::new(proven)
        .finalize_spends()
        .map_err(|error| anyhow::anyhow!("finalize proven Immediate spend: {error:?}"))?;
    let transaction = TransactionExtractor::new(finalized)
        .extract()
        .map_err(|error| anyhow::anyhow!("extract proven Immediate transaction: {error:?}"))?;
    let txid = *transaction.txid().as_ref();
    ensure!(
        txid == validated.effect_hash,
        "fresh extracted txid differs"
    );
    let mut fresh_bytes = Vec::new();
    transaction.write(&mut fresh_bytes)?;

    let captured_bytes = bytes.transaction;
    let mut cursor = Cursor::new(captured_bytes);
    let captured = zcash_primitives::transaction::Transaction::read(
        &mut cursor,
        zcash_protocol::consensus::BranchId::Nu6_3,
    )?;
    ensure!(
        cursor.position() == captured_bytes.len() as u64,
        "captured final transaction has trailing bytes"
    );
    ensure!(
        *captured.txid().as_ref() == txid,
        "captured final transaction effects differ"
    );
    ensure!(
        fresh_bytes.len() == captured_bytes.len(),
        "fresh final transaction length differs"
    );
    Ok(txid)
}

#[cfg(test)]
fn prove_and_extract_case(case: NativeImmediateCase) -> Result<[u8; 32]> {
    verify_and_finalize_case_response(case, case.response_bytes())
}

pub(crate) fn post_nu6_3_proving_key() -> &'static orchard::circuit::ProvingKey {
    static KEY: OnceLock<orchard::circuit::ProvingKey> = OnceLock::new();
    KEY.get_or_init(|| {
        orchard::circuit::ProvingKey::build(orchard::circuit::OrchardCircuitVersion::PostNu6_3)
            .expect("PostNu6_3 is the supported proving circuit")
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn producer_index_binds_every_imported_data_file() {
        assert_eq!(
            hex::encode(Sha256::digest(INDEX_BYTES)),
            "5c0a3fe3d2af14f9b071b495b3032b5b5ae94cf51dfc5e6c624a163e046a9b26"
        );
        let index: ProducerIndex = serde_json::from_slice(INDEX_BYTES).unwrap();
        assert_eq!(
            index.source_commit,
            "cee14604d3e6ef7855f44a277ce63f9303a1183e"
        );
        assert!(index.working_tree_clean);
        assert_eq!(
            index.sdk_provenance_sha256,
            "25429d24d3848580a0f7185fe71cecb750d7835239919a831011f35724be606c"
        );

        let mut embedded = vec![("cases.json", CASES_BYTES)];
        for case in NativeImmediateCase::ALL {
            embedded.extend(case.indexed_files());
        }
        embedded.sort_unstable_by_key(|(path, _)| *path);
        let mut indexed = index.files.iter().collect::<Vec<_>>();
        indexed.sort_unstable_by_key(|entry| entry.path.as_str());
        assert_eq!(embedded.len(), 21);
        assert_eq!(indexed.len(), embedded.len());
        for ((path, bytes), entry) in embedded.into_iter().zip(indexed) {
            assert_eq!(entry.path, path);
            assert_eq!(entry.bytes, bytes.len());
            assert_eq!(entry.sha256, hex::encode(Sha256::digest(bytes)));
        }
    }

    #[test]
    fn all_four_immediate_cases_pass_shared_single_admission_and_original_signatures() {
        for case in NativeImmediateCase::ALL {
            let validated =
                validate_case(case).unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
            assert_eq!(validated.signatures.len(), case.input_count());
        }
    }

    #[test]
    fn immediate_cases_reject_opposite_network_and_substituted_response() {
        for case in NativeImmediateCase::ALL {
            let other = match case.network() {
                NetworkId::Mainnet => NetworkId::Testnet,
                NetworkId::Testnet => NetworkId::Mainnet,
            };
            assert!(validate_case_with_network(case, other).is_err());
        }

        let left = validate_case(NativeImmediateCase::MainnetThree).unwrap();
        let Message::SigningResponse(wrong) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignResponse.as_str(),
            NativeImmediateCase::TestnetThree.bytes().response,
        )
        .unwrap() else {
            panic!("expected response")
        };
        assert!(
            wrong
                .verify_binding(&left.request, left.review_hash)
                .is_err()
        );
    }

    #[test]
    fn actual_admission_rejects_request_original_and_signature_mutations() {
        let case = NativeImmediateCase::MainnetThree;
        let bytes = case.bytes();

        let Message::SigningRequest(request) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignRequest.as_str(),
            bytes.request,
        )
        .unwrap() else {
            panic!("expected request")
        };
        let wrong_network = match case.network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        let wrong_network_request = Message::SigningRequest(
            SigningRequest::new(
                request.request_id,
                wrong_network,
                request.account_commitment,
                request.pczt().to_vec(),
            )
            .unwrap(),
        )
        .encode()
        .unwrap();
        assert!(
            validate_case_bytes(
                case,
                case.network(),
                bytes.original,
                &wrong_network_request,
                bytes.response,
            )
            .is_err()
        );

        let original = Pczt::parse(bytes.original).unwrap();
        let missing_owner = Redactor::new(original)
            .redact_global_with(|mut global| global.redact_proprietary(VIZOR_OWNER_KEY))
            .finish()
            .serialize()
            .unwrap();
        assert!(
            validate_case_bytes(
                case,
                case.network(),
                &missing_owner,
                bytes.request,
                bytes.response,
            )
            .is_err()
        );

        let changed_compact =
            pczt::roles::updater::Updater::new(Pczt::parse(request.pczt()).unwrap())
                .update_global_with(|mut global| {
                    global.set_proprietary("vizor:foreign".to_owned(), vec![1]);
                })
                .finish()
                .serialize()
                .unwrap();
        let changed_compact_request = Message::SigningRequest(
            SigningRequest::new(
                request.request_id,
                request.network,
                request.account_commitment,
                changed_compact,
            )
            .unwrap(),
        )
        .encode()
        .unwrap();
        assert!(
            validate_case_bytes(
                case,
                case.network(),
                bytes.original,
                &changed_compact_request,
                bytes.response,
            )
            .is_err()
        );

        for mutation in [
            |signatures: &mut Vec<ActionSignature>| {
                signatures.pop();
            },
            |signatures: &mut Vec<ActionSignature>| {
                signatures.last_mut().unwrap().action_index = 99;
            },
        ] {
            let Message::SigningResponse(mut response) = Message::decode_for_ur_type(
                vault_protocol::UrMessageType::SignResponse.as_str(),
                bytes.response,
            )
            .unwrap() else {
                panic!("expected response")
            };
            mutation(&mut response.signatures);
            let mutated = Message::SigningResponse(response).encode().unwrap();
            assert!(
                validate_case_bytes(
                    case,
                    case.network(),
                    bytes.original,
                    bytes.request,
                    &mutated,
                )
                .is_err()
            );
        }

        let Message::SigningResponse(mut duplicate) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignResponse.as_str(),
            bytes.response,
        )
        .unwrap() else {
            panic!("expected response")
        };
        duplicate.signatures.push(duplicate.signatures[0].clone());
        assert!(
            Message::SigningResponse(duplicate).encode().is_err(),
            "duplicate signature location must be rejected before admission"
        );
    }

    #[test]
    fn diagnostic_review_mutation_does_not_change_production_admission() {
        let case = NativeImmediateCase::MainnetThree;
        let bytes = case.bytes();
        let admitted = validate_case_bytes(
            case,
            case.network(),
            bytes.original,
            bytes.request,
            bytes.response,
        )
        .unwrap();

        let mut review: serde_json::Value = serde_json::from_slice(bytes.review).unwrap();
        review["fee_zat"] = serde_json::json!(1);
        assert!(
            ensure_immediate_shape(
                case,
                &admitted.review,
                &serde_json::to_vec(&review).unwrap(),
            )
            .is_err()
        );
    }

    #[test]
    #[ignore = "builds real post-NU6.3 Orchard proofs"]
    fn all_four_immediate_cases_reprove_and_extract() {
        for case in NativeImmediateCase::ALL {
            prove_and_extract_case(case)
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        }
    }
}
