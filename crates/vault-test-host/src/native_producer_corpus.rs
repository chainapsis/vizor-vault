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
use sha2::{Digest, Sha256};
use vault_core::{
    AccountContext,
    native_vault::{VaultDraft, VaultMaterial},
    spend_v2::{
        OutputRoleV2, ReviewPoolV2, SpendPolicyV2, SpendReviewV2, ValidatedSpendV2,
        preflight_spend_v2, review_hash_for_account_projection_for_test,
    },
};
use vault_protocol::{AccountExport, ActionSignature, Message, NetworkId, PoolId, SigningRequest};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_keys::keys::{UnifiedFullViewingKey, UnifiedSpendingKey};
use zcash_protocol::consensus::{Network, Parameters};
use zip32::AccountId;

use crate::{
    fixture::{SYNTHETIC_VAULT_SEED, txid_from_io_finalized_pczt},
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

pub(crate) fn index_sha256() -> Option<String> {
    let root = std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT")?;
    let bytes =
        fs::read(Path::new(&root).join("fixtures/native-producer-roundtrip/INDEX.json")).ok()?;
    Some(hex::encode(Sha256::digest(bytes)))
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

pub enum NativeCorpusRequest {
    Legacy(SigningRequest),
}

pub struct ValidatedNativeCorpusCase {
    pub case: NativeCorpusCase,
    pub request: NativeCorpusRequest,
    pub current_request: SigningRequest,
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
    let response = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        response_bytes,
    )?;
    ensure!(
        response.encode()? == response_bytes,
        "non-canonical mobile response"
    );
    let signatures = match (&fixture.request, response) {
        (NativeCorpusRequest::Legacy(request), Message::SigningResponse(response)) => {
            let historical_review_hash = review_hash_for_account_projection_for_test(
                fixture.validated.review(),
                request.account_commitment,
                request.request_digest,
            )?;
            if response
                .verify_binding(request, historical_review_hash)
                .is_err()
            {
                response
                    .verify_binding(&fixture.current_request, *fixture.validated.review_hash())?;
            }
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
    let historical_account = historical_orchard_transparent_account(case.network())?;
    validate_historical_captured_account_identity(
        case.label(),
        &captured_account,
        &historical_account,
        &expected_account,
    )?;
    let context = AccountContext::from_account_export(&expected_account)?;

    ensure_compact_continuity(case)?;
    let message = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        case.request_bytes(),
    )?;
    ensure!(
        message.encode()? == case.request_bytes(),
        "non-canonical request"
    );
    let (request, current_request, validated) = match message {
        Message::SigningRequest(request) => {
            ensure!(
                request.account_commitment == historical_account.account_commitment,
                "{} historical request account differs",
                case.label()
            );
            let current_request = SigningRequest::new(
                request.request_id,
                request.network,
                expected_account.account_commitment,
                request.pczt().to_vec(),
            )?;
            let validated = preflight_spend_v2(
                SpendPolicyV2::provisional(policy_network),
                current_request.clone(),
            )?
            .validate(&context)?;
            (
                NativeCorpusRequest::Legacy(request),
                current_request,
                validated,
            )
        }
        _ => anyhow::bail!("{} request has the wrong message kind", case.label()),
    };
    validate_expected_review(case, validated.review())?;
    let response = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        case.response_bytes(),
    )?;
    ensure!(
        response.encode()? == case.response_bytes(),
        "non-canonical response"
    );
    let signatures = match (&request, response) {
        (NativeCorpusRequest::Legacy(request), Message::SigningResponse(response)) => {
            let historical_review_hash = review_hash_for_account_projection_for_test(
                validated.review(),
                request.account_commitment,
                request.request_digest,
            )?;
            response.verify_binding(request, historical_review_hash)?;
            response.signatures
        }
        _ => anyhow::bail!("{} response has the wrong message kind", case.label()),
    };
    verify_original_authorization(case, &validated, &signatures, Some(case.signed_pczt()))?;
    Ok(ValidatedNativeCorpusCase {
        case,
        request,
        current_request,
        validated,
        signatures,
    })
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

pub(crate) fn validate_historical_captured_account_identity(
    label: &str,
    captured: &AccountExport,
    historical: &AccountExport,
    authenticated: &AccountExport,
) -> Result<()> {
    ensure!(
        captured == historical,
        "{label} historical account identity differs"
    );
    ensure!(
        captured.network == authenticated.network
            && captured.account_index == authenticated.account_index
            && captured.seed_fingerprint == authenticated.seed_fingerprint,
        "{label} current account metadata differs"
    );
    let params = match captured.network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let historical = UnifiedFullViewingKey::decode(&params, &captured.canonical_ufvk)
        .map_err(|error| anyhow::anyhow!("{label} decode historical account: {error}"))?;
    let current = UnifiedFullViewingKey::decode(&params, &authenticated.canonical_ufvk)
        .map_err(|error| anyhow::anyhow!("{label} decode current account: {error}"))?;
    ensure!(
        historical.orchard().map(|key| key.to_bytes())
            == current.orchard().map(|key| key.to_bytes())
            && historical.transparent().map(|key| key.serialize())
                == current.transparent().map(|key| key.serialize()),
        "{label} historical account is not the O/T projection of the current account"
    );
    Ok(())
}

pub(crate) fn historical_orchard_transparent_projection(
    authenticated: &AccountExport,
) -> Result<AccountExport> {
    let params = match authenticated.network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let current = UnifiedFullViewingKey::decode(&params, &authenticated.canonical_ufvk)
        .map_err(|error| anyhow::anyhow!("decode current account projection: {error}"))?;
    let orchard = current
        .orchard()
        .context("current account projection has no Orchard key")?;
    let transparent: [u8; 65] = current
        .transparent()
        .context("current account projection has no transparent key")?
        .serialize()
        .try_into()
        .map_err(|_| anyhow::anyhow!("current transparent account key length"))?;
    let canonical_ufvk = Ufvk::try_from_items(vec![
        Fvk::Orchard(orchard.to_bytes()),
        Fvk::P2pkh(transparent),
    ])?
    .encode(&params.network_type());
    Ok(AccountExport::new(
        authenticated.network,
        authenticated.account_index,
        authenticated.seed_fingerprint,
        canonical_ufvk,
    )?)
}

pub(crate) fn historical_orchard_transparent_account(network: NetworkId) -> Result<AccountExport> {
    let params = match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let full = UnifiedSpendingKey::from_seed(&params, &SYNTHETIC_VAULT_SEED, AccountId::ZERO)
        .map_err(|error| anyhow::anyhow!("derive historical public account: {error:?}"))?
        .to_unified_full_viewing_key();
    let orchard = full
        .orchard()
        .context("historical account has no Orchard key")?;
    let transparent: [u8; 65] = full
        .transparent()
        .context("historical account has no transparent key")?
        .serialize()
        .try_into()
        .map_err(|_| anyhow::anyhow!("historical transparent account key length"))?;
    let canonical_ufvk = Ufvk::try_from_items(vec![
        Fvk::Orchard(orchard.to_bytes()),
        Fvk::P2pkh(transparent),
    ])?
    .encode(&params.network_type());
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED)
        .context("historical public seed fingerprint")?;
    Ok(AccountExport::new(
        network,
        0,
        vault_protocol::SeedFingerprint::new(fingerprint.to_bytes()),
        canonical_ufvk,
    )?)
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
    match Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        case.request_bytes(),
    )? {
        Message::SigningRequest(request) => Ok(request.into_pczt()),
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
        NativeCorpusCase::TestnetOrdinary | NativeCorpusCase::MainnetOrdinary => (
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
        NativeCorpusCase::TestnetSelfPayment | NativeCorpusCase::MainnetSelfPayment => (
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
        let historical = historical_orchard_transparent_account(case.network()).unwrap();
        let Message::AccountExport(captured) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            case.account_export_bytes(),
        )
        .unwrap() else {
            panic!("account export")
        };

        validate_historical_captured_account_identity(
            case.label(),
            &captured,
            &historical,
            &authenticated,
        )
        .unwrap();
        let mut substituted = captured.clone();
        substituted.seed_fingerprint = vault_protocol::SeedFingerprint::new([0; 32]);
        assert!(
            validate_historical_captured_account_identity(
                case.label(),
                &substituted,
                &historical,
                &authenticated,
            )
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
        let left = validate_case(NativeCorpusCase::MainnetOrdinary).unwrap();
        let wrong_response = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignResponse.as_str(),
            NativeCorpusCase::MainnetSelfPayment.response_bytes(),
        )
        .unwrap();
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
        let Message::SigningResponse(mut response) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignResponse.as_str(),
            case.response_bytes(),
        )
        .unwrap() else {
            panic!("sign-response family")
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
