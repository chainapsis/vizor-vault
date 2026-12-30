//! Custody-free, host-only signing-round verification fixtures.
//!
//! The frozen corpus is intentionally small and explicit. Generation performs
//! real proving and fresh native signing. It never exposes seed material in the
//! output tree and never treats a randomized artifact as byte-deterministic.

use std::{
    collections::{BTreeMap, BTreeSet},
    env, fs,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, bail, ensure};
use pczt::{
    Pczt,
    roles::signer::{Signer, SpendAuthSignature, extract_orchard_spend_auth_signatures},
};
use secp256k1::{Message as SecpMessage, PublicKey, ecdsa::Signature};
use serde::Serialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vizor_vault_core::{
    signing_account::SigningAccountContext, signing_round_verification as custody_rounds,
    signing_round_verification::SigningRoundLimits, signing_round_verification::SigningRoundReview,
    spend::ReviewPool, spend::SpendPolicy, spend::SpendReview,
    transparent_inputs::validate_transparent_inputs,
};
use vizor_vault_protocol::{
    Message, NetworkId, PoolId, QrFrameEncoder, ReviewHash, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse},
};
use vizor_vault_store::{
    native_operation::CompletedSigningRound, native_operation::PreparedSigningRound,
    native_vault::VaultDraft, native_vault::VaultMaterial,
    native_vault::VaultProcessViewingIdentity, passphrase::NativePassphrase,
};

use crate::{
    fixture::{SYNTHETIC_VAULT_SEED, signer_view_bytes, txid_from_io_finalized_pczt},
    native_producer_corpus::validate_captured_account_identity,
};

mod generation;
mod replay;

pub const FIXTURE_RELATIVE_DESTINATION: &str = "fixtures/signing-round-v1";
pub const CASE_FILE_COUNT: usize = 100;
pub const SHA_ENTRY_COUNT: usize = 100;
pub const TOTAL_FILE_COUNT: usize = 101;
const FRAGMENT_DATA_BYTES: usize = 400;
const MAX_PRIMARY_FRAGMENTS: usize = 12;

/// The comparison class is fixed before generation. No runtime mismatch can
/// downgrade an exact artifact to semantic comparison.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ComparisonClass {
    ExactBytes,
    RandomizedBoundAndVerified,
}

#[derive(Clone, Copy, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ComparisonRule {
    pub artifact: &'static str,
    pub field: &'static str,
    pub class: ComparisonClass,
    pub verifier: &'static str,
}

/// Static artifact/field contract used by generation and replay.
pub const COMPARISON_RULES: &[ComparisonRule] = &[
    ComparisonRule {
        artifact: "account-export.pb",
        field: "complete canonical bytes",
        class: ComparisonClass::ExactBytes,
        verifier: "canonical decode and account/network binding",
    },
    ComparisonRule {
        artifact: "members/*-original.pczt",
        field: "complete producer bytes",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "canonical PCZT, effect and original-to-signer continuity",
    },
    ComparisonRule {
        artifact: "members/*-signer.pczt",
        field: "complete compact bytes",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "exact Compact transform of this capture's original",
    },
    ComparisonRule {
        artifact: "rounds/*-request.pb",
        field: "complete canonical bytes and dependent digests",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "independent identity, local member order and exact current capture bindings",
    },
    ComparisonRule {
        artifact: "rounds/*-response.pb",
        field: "signing-RNG signatures and dependent bytes",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "typed binding plus cryptographic signatures",
    },
    ComparisonRule {
        artifact: "rounds/*-review.json",
        field: "capture review and dependent hashes",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "pre-response SRVW review hashes and native aggregate",
    },
    ComparisonRule {
        artifact: "rounds/*-projection.json",
        field: "projected and actual response geometry",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "independent 400-byte fragment counts at most 12",
    },
    ComparisonRule {
        artifact: "case.json",
        field: "schema, labels and inventory",
        class: ComparisonClass::ExactBytes,
        verifier: "fixed schema and path contract; capture hashes remain capture-local",
    },
    ComparisonRule {
        artifact: "case.json",
        field: "independent operation, account and request capture facts",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "exact bindings to this capture's canonical artifacts",
    },
    ComparisonRule {
        artifact: "SHA256SUMS",
        field: "complete checksum index",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "sorted exact 100 case paths; excludes itself",
    },
];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum IdentityProfile {
    Base,
    NfkdHidden,
}

impl IdentityProfile {
    fn label(self) -> &'static str {
        match self {
            Self::Base => "base",
            Self::NfkdHidden => "nfkd-hidden",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum CaseShape {
    Ordinary,
    Independent,
    OwnedTransparent,
}

#[derive(Clone, Copy, Debug)]
struct CaseSpec {
    network: NetworkId,
    directory: &'static str,
    identity: IdentityProfile,
    shape: CaseShape,
}

const CASES: [CaseSpec; 8] = [
    CaseSpec {
        network: NetworkId::Testnet,
        directory: "base-ordinary-ironwood",
        identity: IdentityProfile::Base,
        shape: CaseShape::Ordinary,
    },
    CaseSpec {
        network: NetworkId::Mainnet,
        directory: "base-ordinary-ironwood",
        identity: IdentityProfile::Base,
        shape: CaseShape::Ordinary,
    },
    CaseSpec {
        network: NetworkId::Testnet,
        directory: "base-independent-two-round",
        identity: IdentityProfile::Base,
        shape: CaseShape::Independent,
    },
    CaseSpec {
        network: NetworkId::Mainnet,
        directory: "base-independent-two-round",
        identity: IdentityProfile::Base,
        shape: CaseShape::Independent,
    },
    CaseSpec {
        network: NetworkId::Testnet,
        directory: "base-owned-transparent-two-round",
        identity: IdentityProfile::Base,
        shape: CaseShape::OwnedTransparent,
    },
    CaseSpec {
        network: NetworkId::Mainnet,
        directory: "base-owned-transparent-two-round",
        identity: IdentityProfile::Base,
        shape: CaseShape::OwnedTransparent,
    },
    CaseSpec {
        network: NetworkId::Testnet,
        directory: "nfkd-hidden-owned-transparent-two-round",
        identity: IdentityProfile::NfkdHidden,
        shape: CaseShape::OwnedTransparent,
    },
    CaseSpec {
        network: NetworkId::Mainnet,
        directory: "nfkd-hidden-owned-transparent-two-round",
        identity: IdentityProfile::NfkdHidden,
        shape: CaseShape::OwnedTransparent,
    },
];

#[derive(Clone)]
struct MemberCapture {
    original: Vec<u8>,
    signer: Vec<u8>,
    request: SigningRequest,
}

struct ResponseExpectations<'a> {
    review_hashes: &'a [(u32, ReviewHash)],
    member_reviews: &'a [(u32, SpendReview)],
    pairing: &'a vizor_vault_protocol::AccountExport,
    aggregate: ReviewHash,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CapturedSigningRoundVerification {
    pub case: String,
    pub round_index: u32,
    pub response_sha256: String,
    pub child_count: usize,
    pub signature_count: usize,
}

pub struct CapturedRound {
    pub request: Vec<u8>,
    pub response: Vec<u8>,
    pub review: Vec<u8>,
    pub projection: Vec<u8>,
}

pub struct CapturedCase {
    pub account_export: Vec<u8>,
    pub case_json: Vec<u8>,
    pub rounds: Vec<CapturedRound>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InjectedFailure {
    None,
    BeforePublication,
}

pub fn expected_relative_paths() -> Vec<String> {
    let mut paths = Vec::with_capacity(TOTAL_FILE_COUNT);
    for case in CASES {
        let base = format!("{}/{}", network_label(case.network), case.directory);
        for leaf in [
            "case.json",
            "account-export.pb",
            "members/000-original.pczt",
            "members/000-signer.pczt",
            "rounds/000-request.pb",
            "rounds/000-response.pb",
            "rounds/000-review.json",
            "rounds/000-projection.json",
        ] {
            paths.push(format!("{base}/{leaf}"));
        }
        if case.shape != CaseShape::Ordinary {
            for leaf in [
                "members/001-original.pczt",
                "members/001-signer.pczt",
                "rounds/001-request.pb",
                "rounds/001-response.pb",
                "rounds/001-review.json",
                "rounds/001-projection.json",
            ] {
                paths.push(format!("{base}/{leaf}"));
            }
        }
    }
    paths.push("SHA256SUMS".into());
    paths.sort();
    paths
}

pub fn generate_to_absent_destination(destination: &Path, failure: InjectedFailure) -> Result<()> {
    ensure!(
        !path_exists(destination),
        "fixture destination already exists"
    );
    let parent = destination.parent().context("fixture destination parent")?;
    fs::create_dir_all(parent)?;
    let staging = parent.join(format!(".signing-round-v1-stage-{}", std::process::id()));
    ensure!(
        !path_exists(&staging),
        "fixture staging path already exists"
    );
    fs::create_dir(&staging)?;
    let result = (|| {
        generation::generate_tree(&staging)?;
        verify_tree_integrity(&staging)?;
        if failure == InjectedFailure::BeforePublication {
            bail!("injected late fixture failure");
        }
        publish_owned_tree_without_replacement(&staging, destination)?;
        Ok(())
    })();
    if result.is_err() && path_exists(&staging) {
        fs::remove_dir_all(&staging)?;
    }
    result
}

fn publish_owned_tree_without_replacement(staging: &Path, destination: &Path) -> Result<()> {
    // create_dir is the no-replace reservation. The destination is ours only
    // after this succeeds; every later failure removes that owned partial tree.
    fs::create_dir(destination).context("reserve absent fixture destination")?;
    let result = (|| {
        let mut children = fs::read_dir(staging)?.collect::<std::io::Result<Vec<_>>>()?;
        children.sort_by_key(|entry| entry.file_name());
        for child in children {
            fs::rename(child.path(), destination.join(child.file_name()))?;
        }
        fs::remove_dir(staging)?;
        Ok(())
    })();
    if result.is_err() {
        fs::remove_dir_all(destination).context("remove incomplete fixture destination")?;
    }
    result
}

pub fn verify_tree(root: &Path) -> Result<()> {
    verify_tree_integrity(root)?;
    replay::replay_cases(root)
}

pub fn verify_generated_tree_integrity(root: &Path) -> Result<()> {
    verify_tree_integrity(root)
}

pub fn compare_trees_by_static_contract(left: &Path, right: &Path) -> Result<()> {
    verify_tree(left)?;
    verify_tree(right)?;
    for case in CASES {
        let relative = PathBuf::from(network_label(case.network)).join(case.directory);
        let left_case = left.join(&relative);
        let right_case = right.join(&relative);
        let left_pairing_bytes = fs::read(left_case.join("account-export.pb"))?;
        let right_pairing_bytes = fs::read(right_case.join("account-export.pb"))?;
        let Message::AccountExport(left_pairing) = Message::decode_for_kind(
            vizor_vault_protocol::MessageKind::Account,
            &left_pairing_bytes,
        )?
        else {
            bail!("left fixture pairing kind")
        };
        let Message::AccountExport(right_pairing) = Message::decode_for_kind(
            vizor_vault_protocol::MessageKind::Account,
            &right_pairing_bytes,
        )?
        else {
            bail!("right fixture pairing kind")
        };
        ensure!(
            Message::AccountExport(left_pairing.clone())
                .encode_zeroizing()?
                .as_slice()
                == left_pairing_bytes
                && Message::AccountExport(right_pairing.clone())
                    .encode_zeroizing()?
                    .as_slice()
                    == right_pairing_bytes,
            "non-canonical account pairing"
        );
        validate_static_account_transition(case.directory, &left_pairing, &right_pairing)?;
        let left_json: Value = serde_json::from_slice(&fs::read(left_case.join("case.json"))?)?;
        let right_json: Value = serde_json::from_slice(&fs::read(right_case.join("case.json"))?)?;
        for field in [
            "schema",
            "case",
            "network",
            "identityProfile",
            "producer",
            "memberCount",
            "roundCount",
            "limits",
            "typedTransparentApplication",
            "originalAndSignerLabelsPreserved",
        ] {
            ensure!(
                left_json[field] == right_json[field],
                "exact case field differs: {field}"
            );
        }
        ensure!(
            left_json["accountCommitment"]
                == json!(hex32(left_pairing.account_commitment.as_bytes()))
                && right_json["accountCommitment"]
                    == json!(hex32(right_pairing.account_commitment.as_bytes())),
            "case account commitment does not match its pairing"
        );
    }
    Ok(())
}

fn validate_static_account_transition(
    label: &str,
    left: &vizor_vault_protocol::AccountExport,
    right: &vizor_vault_protocol::AccountExport,
) -> Result<()> {
    validate_captured_account_identity(label, left, right)
}

fn verify_tree_integrity(root: &Path) -> Result<()> {
    ensure!(root.is_dir(), "fixture root is absent");
    let expected = expected_relative_paths();
    ensure!(
        expected.len() == TOTAL_FILE_COUNT,
        "fixture expected inventory count"
    );
    let mut actual = Vec::new();
    collect_files(root, root, &mut actual)?;
    actual.sort();
    ensure!(actual == expected, "fixture inventory mismatch");
    let sums = fs::read_to_string(root.join("SHA256SUMS"))?;
    let lines = sums.lines().collect::<Vec<_>>();
    ensure!(lines.len() == SHA_ENTRY_COUNT, "SHA256SUMS entry count");
    let mut listed = Vec::new();
    for line in lines {
        let (digest, path) = line.split_once("  ").context("SHA256SUMS line")?;
        ensure!(path != "SHA256SUMS", "SHA256SUMS self entry");
        ensure!(
            digest == sha256_hex(&fs::read(root.join(path))?),
            "SHA256SUMS digest mismatch for {path}"
        );
        listed.push(path.to_owned());
    }
    let mut sorted = listed.clone();
    sorted.sort();
    ensure!(
        listed == sorted && listed.windows(2).all(|w| w[0] != w[1]),
        "SHA256SUMS order/uniqueness"
    );
    let expected_sums = expected_relative_paths()
        .into_iter()
        .filter(|path| path != "SHA256SUMS")
        .collect::<Vec<_>>();
    ensure!(listed == expected_sums, "SHA256SUMS exact path set");
    Ok(())
}

fn public_material(network: NetworkId) -> Result<VaultMaterial> {
    let mut words = [0u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network).map_err(debug_error)?;

    draft.complete_restore().map_err(debug_error)
}

fn hidden_seed() -> Vec<u8> {
    hex::decode(concat!(
        "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
        "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
    ))
    .expect("public vector")
}

fn selected_identity(
    material: &VaultMaterial,
    hidden: Option<&NativePassphrase>,
) -> Result<(
    VaultProcessViewingIdentity,
    vizor_vault_protocol::AccountExport,
    Vec<u8>,
)> {
    match hidden {
        None => {
            let identity = material.process_viewing_identity().map_err(debug_error)?;
            let pairing = material.account_export().map_err(debug_error)?;
            Ok((identity, pairing, SYNTHETIC_VAULT_SEED.to_vec()))
        }
        Some(passphrase) => {
            let identity = material
                .process_viewing_identity_with_passphrase(passphrase)
                .map_err(debug_error)?;
            let pairing = material
                .account_export_with_passphrase(passphrase)
                .map_err(debug_error)?;
            Ok((identity, pairing, hidden_seed()))
        }
    }
}

fn round_request(
    case: CaseSpec,
    members: &[MemberCapture],
    index: usize,
) -> Result<SigningRoundRequest> {
    Ok(SigningRoundRequest::new(
        LogicalOperationId::new(id_bytes(case, index, b"operation")),
        case.network,
        members[index].request.account_commitment,
        vec![SigningRoundRequestChild::new(
            0,
            members[index].request.clone(),
        )],
    )?)
}

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 64).expect("nonzero limits")
}

fn parse_member_review_hashes(
    payload: &[u8],
    prepared: &PreparedSigningRound,
) -> Result<Vec<(u32, ReviewHash)>> {
    ensure!(
        payload.starts_with(b"SRVW\x02") && payload.len() >= 9,
        "member review payload domain"
    );
    let count = u32::from_be_bytes(payload[5..9].try_into()?) as usize;
    let schemas = prepared
        .member_reviews()
        .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
        .map(|(_, r)| r.schema_version)
        .collect::<Vec<_>>();
    ensure!(count == schemas.len(), "member review payload count");
    let mut offset = 9;
    let mut result = Vec::with_capacity(count);
    for schema in schemas {
        let ordinal = u32::from_be_bytes(payload[offset..offset + 4].try_into()?);
        offset += 4;
        ensure!(
            payload.get(offset) == Some(&0),
            "payment member review kind"
        );
        offset += 1;
        let len = u32::from_be_bytes(payload[offset..offset + 4].try_into()?) as usize;
        offset += 4;
        let bytes = payload
            .get(offset..offset + len)
            .context("member review bytes")?;
        offset += len;
        ensure!(
            schema == vizor_vault_core::spend::SPEND_REVIEW_SCHEMA_VERSION,
            "unsupported review schema"
        );
        let mut h = Sha256::new();
        h.update(vizor_vault_protocol::hash_domains::SPEND_REVIEW);
        h.update(bytes);
        result.push((ordinal, ReviewHash::new(h.finalize().into())));
    }
    ensure!(
        offset == payload.len(),
        "member review payload trailing bytes"
    );
    Ok(result)
}

fn verify_completed(
    members: &[MemberCapture],
    request: &SigningRoundRequest,
    completed: &CompletedSigningRound,
    expectations: &ResponseExpectations<'_>,
) -> Result<()> {
    let has_bonsai = expectations
        .member_reviews
        .iter()
        .any(|(_, review)| !review.quantum_safe_inputs.is_empty());
    let decoded =
        SigningRoundResponse::decode_for_pending(completed.canonical_response(), has_bonsai)?;
    ensure!(
        &decoded == completed.response(),
        "response canonical roundtrip"
    );
    verify_response(members, request, &decoded, expectations)?;
    Ok(())
}

fn verify_response(
    members: &[MemberCapture],
    request: &SigningRoundRequest,
    decoded: &SigningRoundResponse,
    expectations: &ResponseExpectations<'_>,
) -> Result<()> {
    decoded.verify_binding(request, expectations.aggregate)?;
    // Version 7 uses the original PCZT, including its spent coins. The legacy
    // shielded capture verifier only handles ZIP 374 encodings 1 and 2.
    if expectations
        .member_reviews
        .iter()
        .any(|(_, r)| r.transaction_version == 7)
    {
        let context = SigningAccountContext::from_account_export(expectations.pairing)?;
        let pending = custody_rounds::prepare_request(
            &context,
            SpendPolicy::provisional_exact(
                request.network(),
                vizor_vault_core::SupportedConsensusBranch::Nu8,
            ),
            request.clone(),
            limits(),
        )
        .map_err(debug_error)?;
        ensure!(
            pending
                .member_review_hashes()
                .eq(expectations.review_hashes.iter().copied()),
            "member review binding"
        );
        pending
            .verify_response(&decoded.encode_sensitive()?)
            .map_err(debug_error)?;
        return Ok(());
    }
    for (((member, child), (expected_ordinal, _review_hash)), (review_ordinal, live_review)) in
        members
            .iter()
            .zip(decoded.children())
            .zip(expectations.review_hashes)
            .zip(expectations.member_reviews)
    {
        ensure!(*review_ordinal == *expected_ordinal, "live review ordinal");
        if child
            .signatures()
            .iter()
            .any(|s| s.pool == PoolId::Transparent)
        {
            verify_transparent_signatures(
                member,
                request,
                *expected_ordinal,
                child,
                live_review,
                expectations.pairing,
            )?;
        } else {
            verify_shielded_signatures(member, request, *expected_ordinal, child, live_review)?;
        }
    }
    Ok(())
}

/// Loads an integrity-checked current application fixture without rewriting
/// its account, request, review or response bindings. This is host packaging
/// evidence, not native approval or publication authority.
pub fn load_captured_case(root: &Path, case_name: &str) -> Result<CapturedCase> {
    verify_tree(root)?;
    let case = CASES
        .iter()
        .find(|case| case.network == NetworkId::Testnet && case.directory == case_name)
        .context("capture case")?;
    ensure!(
        matches!(
            case_name,
            "base-ordinary-ironwood"
                | "base-owned-transparent-two-round"
                | "nfkd-hidden-owned-transparent-two-round"
        ),
        "case is not approved for application E2E"
    );
    let base = root.join("testnet").join(case.directory);
    let count = if case.shape == CaseShape::Ordinary {
        1
    } else {
        2
    };
    let rounds = (0..count)
        .map(|index| {
            Ok(CapturedRound {
                request: fs::read(base.join(format!("rounds/{index:03}-request.pb")))?,
                response: fs::read(base.join(format!("rounds/{index:03}-response.pb")))?,
                review: fs::read(base.join(format!("rounds/{index:03}-review.json")))?,
                projection: fs::read(base.join(format!("rounds/{index:03}-projection.json")))?,
            })
        })
        .collect::<Result<Vec<_>>>()?;
    Ok(CapturedCase {
        account_export: fs::read(base.join("account-export.pb"))?,
        case_json: fs::read(base.join("case.json"))?,
        rounds,
    })
}

pub fn verify_captured_signing_round_response(
    case_name: &str,
    round_index: u32,
    response_bytes: &[u8],
) -> Result<CapturedSigningRoundVerification> {
    let root = app_capture_root(false)?;
    verify_captured_signing_round_response_at(&root, case_name, round_index, response_bytes)
}

/// The packager alone can initialize the shared capture. Both host binaries
/// run from the same Cargo profile directory. Explicit stages are read-only.
pub fn app_capture_for_packaging() -> Result<PathBuf> {
    app_capture_root(true)
}

fn staged_app_capture(stage: std::ffi::OsString) -> Result<PathBuf> {
    ensure!(!stage.is_empty(), "empty staged root");
    Ok(PathBuf::from(stage).join(FIXTURE_RELATIVE_DESTINATION))
}

fn app_capture_root(packaging: bool) -> Result<PathBuf> {
    if let Some(stage) = env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT") {
        let root = staged_app_capture(stage)?;
        verify_tree_integrity(&root)?;
        return Ok(root);
    }
    let binary = env::current_exe()?;
    let directory = binary.parent().context("host binary directory")?;
    pinned_app_capture(directory, packaging)
}

fn pinned_app_capture(directory: &Path, packaging: bool) -> Result<PathBuf> {
    let capture = directory.join("signing-round-app-authority-protobuf-v1");
    let root = capture.join("originals");
    let pin = capture.join("inventory.sha256");
    if packaging && !path_exists(&capture) {
        // Reserve once. Never repair or replace an existing authority.
        fs::create_dir(&capture).context("reserve app capture")?;
        let result = (|| -> Result<()> {
            generate_to_absent_destination(&root, InjectedFailure::None)?;
            fs::write(&pin, sha256_hex(&fs::read(root.join("SHA256SUMS"))?))?;
            Ok(())
        })();
        if let Err(error) = result {
            fs::remove_dir_all(&capture)?;
            return Err(error);
        }
    }
    let expected = fs::read_to_string(pin).context("missing app capture pin")?;
    ensure!(
        expected == sha256_hex(&fs::read(root.join("SHA256SUMS"))?),
        "app capture inventory changed"
    );
    verify_tree_integrity(&root)?;
    Ok(root)
}

/// Verifies a captured response against one explicit, integrity-checked fixture authority.
pub fn verify_captured_signing_round_response_at(
    root: &Path,
    case_name: &str,
    round_index: u32,
    response_bytes: &[u8],
) -> Result<CapturedSigningRoundVerification> {
    use crate::signing_round_verification_fixture::custody_rounds;
    verify_generated_tree_integrity(root)?;
    let case = CASES
        .iter()
        .find(|case| case.network == NetworkId::Testnet && case.directory == case_name)
        .context("capture case")?;
    ensure!(
        matches!(
            case_name,
            "base-ordinary-ironwood"
                | "base-owned-transparent-two-round"
                | "nfkd-hidden-owned-transparent-two-round"
        ),
        "case is not approved for application E2E"
    );
    let count = if case.shape == CaseShape::Ordinary {
        1
    } else {
        2
    };
    ensure!(
        (round_index as usize) < count,
        "captured response round is outside the case"
    );
    let base = root.join("testnet").join(case.directory);
    let pairing_bytes = fs::read(base.join("account-export.pb"))?;
    let Message::AccountExport(pairing) =
        Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, &pairing_bytes)?
    else {
        bail!("pairing kind")
    };
    ensure!(
        Message::AccountExport(pairing.clone())
            .encode_zeroizing()?
            .as_slice()
            == pairing_bytes,
        "pairing canonical replay"
    );
    let material = public_material(case.network)?;
    let hidden = match case.identity {
        IdentityProfile::Base => None,
        IdentityProfile::NfkdHidden => Some(
            NativePassphrase::from_utf8("Café".as_bytes().to_vec().into()).map_err(debug_error)?,
        ),
    };
    let (_, expected_pairing, _) = selected_identity(&material, hidden.as_ref())?;
    validate_captured_account_identity(case.directory, &pairing, &expected_pairing)?;
    let context = SigningAccountContext::from_account_export(&pairing)?;
    let request = SigningRoundRequest::decode(&fs::read(
        base.join(format!("rounds/{round_index:03}-request.pb")),
    )?)?;
    let prepared = custody_rounds::prepare_request(
        &context,
        SpendPolicy::provisional(case.network),
        request,
        limits(),
    )
    .map_err(debug_error)?;
    let verified = prepared
        .verify_response(response_bytes)
        .map_err(debug_error)?;
    let response = verified.response();
    Ok(CapturedSigningRoundVerification {
        case: case_name.to_owned(),
        round_index,
        response_sha256: sha256_hex(response_bytes),
        child_count: response.children().len(),
        signature_count: response
            .children()
            .iter()
            .map(|child| child.signatures().len())
            .sum(),
    })
}

fn verify_transparent_signatures(
    member: &MemberCapture,
    request: &SigningRoundRequest,
    ordinal: u32,
    child: &vizor_vault_protocol::signing_round::SigningRoundResponseItem,
    live_review: &SpendReview,
    pairing: &vizor_vault_protocol::AccountExport,
) -> Result<()> {
    let req = child_request(request, ordinal)?;
    ensure!(
        signer_view_bytes(&member.original)? == member.signer,
        "original signer view"
    );
    ensure!(member.signer == req.pczt(), "request signer bytes");
    let pczt =
        Pczt::parse(req.pczt()).map_err(|e| anyhow::anyhow!("transparent signer PCZT: {e:?}"))?;
    let original = Pczt::parse(&member.original)
        .map_err(|e| anyhow::anyhow!("transparent original PCZT: {e:?}"))?;
    ensure!(
        *txid_from_io_finalized_pczt(original.clone())?.as_ref() == live_review.effect_hash,
        "transparent original effect binding"
    );
    let context = signing_context(pairing)?;
    let reviewed =
        validate_transparent_inputs(request.network(), &pczt, context.transparent_context(), 64)?;
    ensure!(
        reviewed == live_review.transparent_inputs,
        "selected pairing transparent facts"
    );
    let expected = live_review
        .required_signatures
        .iter()
        .map(|location| {
            let pool = match location.pool {
                ReviewPool::Transparent => PoolId::Transparent,
                ReviewPool::Orchard => PoolId::Orchard,
                ReviewPool::Ironwood => PoolId::Ironwood,
                ReviewPool::Sapling => PoolId::Sapling,
                ReviewPool::QuantumSafe => PoolId::QuantumSafe,
            };
            (pool, location.action_index)
        })
        .collect::<Vec<_>>();
    let actual = child
        .signatures()
        .iter()
        .map(|signature| (signature.pool, signature.action_index))
        .collect::<Vec<_>>();
    ensure!(actual == expected, "transparent signature coordinates");
    for actual in child.signatures() {
        ensure!(
            actual.pool == PoolId::Transparent,
            "transparent response pool"
        );
        let fact = reviewed
            .iter()
            .find(|f| f.action_index == actual.action_index)
            .context("transparent reviewed input")?;
        let source = original
            .transparent()
            .inputs()
            .get(usize::try_from(fact.action_index)?)
            .context("transparent original input")?;
        ensure!(
            source.prevout_txid() == &fact.prevout_txid,
            "transparent original prevout txid"
        );
        ensure!(
            *source.prevout_index() == fact.prevout_index,
            "transparent original prevout index"
        );
        ensure!(
            *source.value() == fact.value_zat,
            "transparent original value"
        );
        let compact_input = pczt
            .transparent()
            .inputs()
            .get(usize::try_from(fact.action_index)?)
            .context("transparent compact input")?;
        ensure!(
            source.script_pubkey() == compact_input.script_pubkey(),
            "transparent original-to-compact script"
        );
        let signer = Signer::new(original.clone())
            .map_err(|e| anyhow::anyhow!("transparent original signer: {e:?}"))?;
        ensure!(
            signer
                .transparent_sighash(usize::try_from(fact.action_index)?)
                .map_err(|e| anyhow::anyhow!("transparent original sighash: {e:?}"))?
                == fact.sighash,
            "transparent original sighash"
        );
        let pubkey = PublicKey::from_slice(&fact.pubkey)?;
        let message = SecpMessage::from_digest(fact.sighash);
        let signature = Signature::from_compact(&actual.signature)?;
        secp256k1::ecdsa::verify(&signature, message, &pubkey)?;
    }
    Ok(())
}

fn verify_shielded_signatures(
    member: &MemberCapture,
    request: &SigningRoundRequest,
    ordinal: u32,
    child: &vizor_vault_protocol::signing_round::SigningRoundResponseItem,
    live_review: &SpendReview,
) -> Result<()> {
    let req = child_request(request, ordinal)?;
    ensure!(
        signer_view_bytes(&member.original)? == member.signer,
        "original signer view"
    );
    ensure!(member.signer == req.pczt(), "request signer bytes");
    let original = Pczt::parse(&member.original)
        .map_err(|e| anyhow::anyhow!("shielded original PCZT: {e:?}"))?;
    ensure!(
        *txid_from_io_finalized_pczt(original.clone())?.as_ref() == live_review.effect_hash,
        "shielded original effect binding"
    );
    let expected = live_review
        .required_signatures
        .iter()
        .map(|location| {
            let pool = match location.pool {
                ReviewPool::Orchard => PoolId::Orchard,
                ReviewPool::Ironwood => PoolId::Ironwood,
                _ => bail!("unsupported shielded review pool"),
            };
            Ok((pool as u8, location.action_index))
        })
        .collect::<Result<BTreeSet<_>>>()?;
    let actual = child
        .signatures()
        .iter()
        .map(|signature| (signature.pool as u8, signature.action_index))
        .collect::<BTreeSet<_>>();
    ensure!(
        actual.len() == child.signatures().len() && actual == expected,
        "shielded signature coordinates"
    );
    let baseline = extract_orchard_spend_auth_signatures(&original);
    let baseline_map = baseline
        .iter()
        .map(|signature| {
            (
                (
                    match signature.value_pool() {
                        orchard::ValuePool::Orchard => PoolId::Orchard as u8,
                        orchard::ValuePool::Ironwood => PoolId::Ironwood as u8,
                    },
                    signature.action_index() as u32,
                ),
                *signature.signature(),
            )
        })
        .collect::<BTreeMap<_, _>>();
    let response_map = child
        .signatures()
        .iter()
        .map(|signature| {
            (
                (signature.pool as u8, signature.action_index),
                signature.signature.as_ref(),
            )
        })
        .collect::<BTreeMap<_, _>>();
    ensure!(
        baseline_map.len() == baseline.len()
            && response_map.len() == child.signatures().len()
            && baseline_map
                .keys()
                .all(|location| !actual.contains(location)),
        "shielded baseline signature set"
    );
    let mut signer =
        Signer::new(original).map_err(|e| anyhow::anyhow!("shielded signer: {e:?}"))?;
    ensure!(
        signer.shielded_sighash() == live_review.shielded_sighash,
        "shielded Compact sighash"
    );
    for signature in child.signatures() {
        let pool = match signature.pool {
            PoolId::Orchard => orchard::ValuePool::Orchard,
            PoolId::Ironwood => orchard::ValuePool::Ironwood,
            _ => bail!("unsupported shielded response pool"),
        };
        signer
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                pool,
                usize::try_from(signature.action_index)?,
                signature.compact()?,
            ))
            .map_err(|e| anyhow::anyhow!("shielded signature: {e:?}"))?;
    }
    let extracted = extract_orchard_spend_auth_signatures(&signer.finish());
    let extracted_map = extracted
        .iter()
        .map(|signature| {
            (
                (
                    match signature.value_pool() {
                        orchard::ValuePool::Orchard => PoolId::Orchard as u8,
                        orchard::ValuePool::Ironwood => PoolId::Ironwood as u8,
                    },
                    signature.action_index() as u32,
                ),
                *signature.signature(),
            )
        })
        .collect::<BTreeMap<_, _>>();
    let mut expected_map = baseline_map;
    for (location, signature) in response_map {
        ensure!(
            expected_map
                .insert(location, signature.try_into()?)
                .is_none(),
            "shielded signature replacement"
        );
    }
    ensure!(
        extracted_map == expected_map,
        "shielded signature byte union"
    );
    Ok(())
}

fn signing_context(pairing: &vizor_vault_protocol::AccountExport) -> Result<SigningAccountContext> {
    Ok(SigningAccountContext::from_account_export(pairing)?)
}

fn child_request(request: &SigningRoundRequest, ordinal: u32) -> Result<&SigningRequest> {
    request
        .children()
        .iter()
        .find(|c| c.ordinal() == ordinal)
        .map(|c| c.request())
        .context("round child")
}

fn review_json(
    prepared: &PreparedSigningRound,
    request: &SigningRoundRequest,
    hashes: &[(u32, ReviewHash)],
    members: &[MemberCapture],
) -> Value {
    let member_reviews = prepared
        .member_reviews()
        .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture").clone()))
        .collect::<Vec<_>>();
    review_json_from_parts(prepared.review(), request, hashes, members, &member_reviews)
}

fn review_json_from_parts(
    review: &SigningRoundReview,
    request: &SigningRoundRequest,
    hashes: &[(u32, ReviewHash)],
    members: &[MemberCapture],
    member_reviews: &[(u32, SpendReview)],
) -> Value {
    json!({
        "requestDigest": hex32(request.round_digest().as_bytes()),
        "aggregateReviewBinding": hex32(review.binding().as_bytes()),
        "feeZat": review.fee_zat(), "totalLeavingZat": review.total_leaving_zat(),
        "pools": review.pools().iter().map(|p| json!({"pool":format!("{:?}",p.pool()).to_lowercase(),"inputZat":p.input_zat(),"ownedOutputZat":p.owned_output_zat(),"externalOutputZat":p.external_output_zat(),"netZat":p.net_zat().to_string()})).collect::<Vec<_>>(),
        "verifiedIntermediates": review.verified_intermediates().iter().map(|v| json!({"parentOrdinal":v.parent_ordinal(),"pool":format!("{:?}",v.pool()).to_lowercase(),"actionIndex":v.action_index(),"valueZat":v.value_zat()})).collect::<Vec<_>>(),
        "memberReviewHashes": hashes.iter().map(|(o,h)|json!({"ordinal":o,"reviewHash":hex32(h.as_bytes())})).collect::<Vec<_>>(),
        "members": members.iter().zip(member_reviews).map(|(member,(ordinal,review))| member_audit_json(*ordinal, member, review)).collect::<Vec<_>>(),
    })
}

fn member_audit_json(ordinal: u32, member: &MemberCapture, review: &SpendReview) -> Value {
    json!({
        "ordinal": ordinal,
        "originalBytes": member.original.len(),
        "originalSha256": sha256_hex(&member.original),
        "signerBytes": member.signer.len(),
        "signerSha256": sha256_hex(&member.signer),
        "effectHash": hex32(&review.effect_hash),
        "shieldedSighash": hex32(&review.shielded_sighash),
        "requiredSignatures": review.required_signatures.iter().map(|location| json!({
            "pool": format!("{:?}", location.pool).to_lowercase(),
            "actionIndex": location.action_index,
        })).collect::<Vec<_>>(),
    })
}

fn limits_json() -> Value {
    json!({"members":64,"facts":4096,"signatures":64,"reviewBytes":8388608,"responseItems":64})
}

fn collect_files(root: &Path, current: &Path, out: &mut Vec<String>) -> Result<()> {
    for entry in fs::read_dir(current)? {
        let entry = entry?;
        let path = entry.path();
        if path.is_dir() {
            collect_files(root, &path, out)?;
        } else {
            out.push(path.strip_prefix(root)?.to_string_lossy().into_owned());
        }
    }
    Ok(())
}
fn sha256_hex(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}
fn comparison_class_for_path(path: &str) -> Result<ComparisonClass> {
    let leaf = path.rsplit('/').next().context("artifact leaf")?;
    Ok(match leaf {
        "account-export.pb" => ComparisonClass::ExactBytes,
        "case.json" | "SHA256SUMS" => ComparisonClass::RandomizedBoundAndVerified,
        value
            if value.ends_with("-original.pczt")
                || value.ends_with("-signer.pczt")
                || value.ends_with("-request.pb")
                || value.ends_with("-response.pb")
                || value.ends_with("-review.json")
                || value.ends_with("-projection.json") =>
        {
            ComparisonClass::RandomizedBoundAndVerified
        }
        _ => bail!("artifact has no static comparison class: {path}"),
    })
}
fn path_exists(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok()
}
fn hex32(bytes: &[u8; 32]) -> String {
    hex::encode(bytes)
}

fn network_label(network: NetworkId) -> &'static str {
    match network {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    }
}
fn id_bytes(case: CaseSpec, index: usize, domain: &[u8]) -> [u8; 32] {
    let mut h = Sha256::new();
    h.update(b"vizor-signing-round-fixture-v1\0");
    h.update(network_label(case.network));
    h.update(case.directory);
    h.update(index.to_be_bytes());
    h.update(domain);
    h.finalize().into()
}
fn debug_error(error: impl std::fmt::Debug) -> anyhow::Error {
    anyhow::anyhow!("{error:?}")
}

#[cfg(test)]
mod tests;

#[test]
fn captured_coin_round_checks_original_signatures_and_input_rows() {
    let (request, response, _) = crate::pq_wallet::pq16_fixture().unwrap();
    let wallet = crate::pq_wallet::PqWallet::public("").unwrap();
    let pairing =
        crate::round_fixture::account_from_seed(request.network(), wallet.seed()).unwrap();
    let context = SigningAccountContext::from_account_export(&pairing).unwrap();
    let checked = custody_rounds::prepare_request(
        &context,
        SpendPolicy::provisional_exact(
            request.network(),
            vizor_vault_core::SupportedConsensusBranch::Nu8,
        ),
        request.clone(),
        limits(),
    )
    .unwrap();
    let reviews = checked
        .member_reviews()
        .map(|(i, m)| (i, m.payment().unwrap().clone()))
        .collect::<Vec<_>>();
    let hashes = checked.member_review_hashes().collect::<Vec<_>>();
    let bytes = crate::spend_review::encode(&reviews[0].1, hashes[0].1.as_bytes()).unwrap();
    let data: Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(data["quantum_safe_inputs"].as_array().unwrap().len(), 16);
    assert_eq!(
        data["quantum_safe_inputs"][0]["digest"],
        hex::encode(reviews[0].1.quantum_safe_inputs[0].digest)
    );
    let expectations = ResponseExpectations {
        review_hashes: &hashes,
        member_reviews: &reviews,
        pairing: &pairing,
        aggregate: ReviewHash::new(*checked.review().binding().as_bytes()),
    };
    let child = request.children()[0].request();
    let captures = [MemberCapture {
        original: child.pczt().to_vec(),
        signer: child.pczt().to_vec(),
        request: child.clone(),
    }];
    verify_response(&captures, &request, &response, &expectations).unwrap();
    let mut changed = response.encode().unwrap();
    *changed.last_mut().unwrap() ^= 1;
    let invalid = SigningRoundResponse::decode_for_pending(&changed, true).unwrap();
    assert!(verify_response(&captures, &request, &invalid, &expectations).is_err());
}
