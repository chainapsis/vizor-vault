//! Custody-free, host-only signing-round verification fixtures.
//!
//! The frozen corpus is intentionally small and explicit. Generation performs
//! real proving and fresh native signing. It never exposes seed material in the
//! output tree and never treats a randomized artifact as byte-deterministic.

use std::{
    collections::{BTreeMap, BTreeSet},
    env, fs,
    path::{Path, PathBuf},
    process::Command,
    sync::Arc,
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
use vault_core::{
    native_operation::{
        CompletedSigningRound, ComputedSigningPrefix, NativeSigningRoundLimits,
        PreparedSigningRound, SigningRoundReview,
    },
    native_vault::{VaultDraft, VaultMaterial, VaultProcessViewingIdentity},
    passphrase::NativePassphrase,
    signing_account::SigningAccountContext,
    spend_v2::{ReviewPoolV2, SpendPolicyV2, SpendReviewV2},
    transparent_inputs::validate_transparent_inputs,
};
use vault_protocol::{
    AccountCommitment, Message, NetworkId, PoolId, RequestId, ReviewHash, SigningRequest,
    UrFragmentEncoder,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestEdge, LogicalManifestRound, LogicalOperationId,
        LogicalSigningManifest,
    },
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
    },
};

use crate::{
    fixture::{
        SYNTHETIC_VAULT_SEED, build_independent_batch_item_for_seed_and_network, signer_view_bytes,
        txid_from_io_finalized_pczt,
    },
    native_producer_corpus::validate_captured_account_identity,
    round_tex_fixture::build_owned_round_tex_fixture_for_seed_and_network,
};

pub const FIXTURE_RELATIVE_DESTINATION: &str = "crates/vault-core/tests/fixtures/signing-round-v1";
pub const ACCEPTED_BASE: &str = "956640a41cfa77546016b569ee3a04a9f521c3c0";
pub const CASE_FILE_COUNT: usize = 108;
pub const SHA_ENTRY_COUNT: usize = 109;
pub const TOTAL_FILE_COUNT: usize = 110;
const FRAGMENT_DATA_BYTES: usize = 400;
const MAX_PRIMARY_FRAGMENTS: usize = 12;
const CURRENT_SOURCE_PATHS: [&str; 4] = [
    "crates/vault-test-host/src/lib.rs",
    "crates/vault-test-host/src/signing_round_verification_fixture.rs",
    "crates/vault-test-host/src/bin/generate_signing_round_verification_fixture.rs",
    "crates/vault-test-host/tests/signing_round_verification_fixture.rs",
];
const FROZEN_SOURCE_PATHS: [&str; 4] = [
    "crates/seal-test-host/src/lib.rs",
    "crates/seal-test-host/src/signing_round_verification_fixture.rs",
    "crates/seal-test-host/src/bin/generate_signing_round_verification_fixture.rs",
    "crates/seal-test-host/tests/signing_round_verification_fixture.rs",
];
const CURRENT_INTENDED_RELEASE_COMMAND: &str = "cargo run --locked --offline -p vault-test-host --bin generate_signing_round_verification_fixture";
const FROZEN_INTENDED_RELEASE_COMMAND: &str = "cargo run --locked --offline -p seal-test-host --bin generate_signing_round_verification_fixture";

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
        artifact: "account-export.cbor",
        field: "complete canonical bytes",
        class: ComparisonClass::ExactBytes,
        verifier: "canonical decode and account/network binding",
    },
    ComparisonRule {
        artifact: "manifest.cbor",
        field: "canonical shape, operation/network/account and round partition",
        class: ComparisonClass::ExactBytes,
        verifier: "fixed structural fields",
    },
    ComparisonRule {
        artifact: "manifest.cbor",
        field: "member request commitments and manifest digest",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "exact capture-local child requests and canonical digest",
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
        artifact: "rounds/*-request.cbor",
        field: "complete canonical bytes and dependent digests",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "manifest, member order and exact capture bindings",
    },
    ComparisonRule {
        artifact: "rounds/*-response.cbor",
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
        field: "operation, account, manifest and round capture facts",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "exact bindings to this capture's canonical artifacts",
    },
    ComparisonRule {
        artifact: "provenance.json",
        field: "complete capture provenance",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "exact source closure and 108 descriptors for this capture",
    },
    ComparisonRule {
        artifact: "SHA256SUMS",
        field: "complete checksum index",
        class: ComparisonClass::RandomizedBoundAndVerified,
        verifier: "sorted exact 108 case paths plus provenance; excludes itself",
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

struct BuiltMembers {
    members: Vec<MemberCapture>,
    edge: Option<(u32, u32)>,
}

struct ResponseExpectations<'a> {
    review_hashes: &'a [(u32, ReviewHash)],
    member_reviews: &'a [(u32, SpendReviewV2)],
    pairing: &'a vault_protocol::AccountExport,
    aggregate: ReviewHash,
    prefix: [u8; 32],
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

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct FileDescriptor {
    path: String,
    bytes: usize,
    sha256: String,
    comparison: ComparisonClass,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
struct SourceSnapshot {
    head: String,
    status: String,
    cargo_lock_sha256: String,
    rustc: String,
    cargo: String,
    sources: Vec<Value>,
    source_closure_digest: String,
}

impl SourceSnapshot {
    fn capture() -> Result<Self> {
        let sources = source_manifest()?;
        let source_closure_digest = source_manifest_digest(&sources)?;
        Ok(Self {
            head: git_output(["rev-parse", "HEAD"])?.trim().to_owned(),
            status: git_output(["status", "--short"])?,
            cargo_lock_sha256: sha256_hex(&fs::read(workspace_root().join("Cargo.lock"))?),
            rustc: command_output("rustc", &["--version"])?.trim().to_owned(),
            cargo: command_output("cargo", &["--version"])?.trim().to_owned(),
            sources,
            source_closure_digest,
        })
    }

    fn same_source_as(&self, other: &Self) -> bool {
        self.head == other.head
            && self.cargo_lock_sha256 == other.cargo_lock_sha256
            && self.rustc == other.rustc
            && self.cargo == other.cargo
            && self.sources == other.sources
            && self.source_closure_digest == other.source_closure_digest
    }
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
            "account-export.cbor",
            "manifest.cbor",
            "members/000-original.pczt",
            "members/000-signer.pczt",
            "rounds/000-request.cbor",
            "rounds/000-response.cbor",
            "rounds/000-review.json",
            "rounds/000-projection.json",
        ] {
            paths.push(format!("{base}/{leaf}"));
        }
        if case.shape != CaseShape::Ordinary {
            for leaf in [
                "members/001-original.pczt",
                "members/001-signer.pczt",
                "rounds/001-request.cbor",
                "rounds/001-response.cbor",
                "rounds/001-review.json",
                "rounds/001-projection.json",
            ] {
                paths.push(format!("{base}/{leaf}"));
            }
        }
    }
    paths.push("provenance.json".into());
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
    let before = SourceSnapshot::capture()?;
    fs::create_dir(&staging)?;
    let result = (|| {
        generate_tree(&staging, &before)?;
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
    replay_cases(root)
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
        let left_pairing_bytes = fs::read(left_case.join("account-export.cbor"))?;
        let right_pairing_bytes = fs::read(right_case.join("account-export.cbor"))?;
        let Message::AccountExport(left_pairing) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            &left_pairing_bytes,
        )?
        else {
            bail!("left fixture pairing kind")
        };
        let Message::AccountExport(right_pairing) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            &right_pairing_bytes,
        )?
        else {
            bail!("right fixture pairing kind")
        };
        ensure!(
            Message::AccountExport(left_pairing.clone()).encode()? == left_pairing_bytes
                && Message::AccountExport(right_pairing.clone()).encode()? == right_pairing_bytes,
            "non-canonical account pairing"
        );
        validate_captured_account_identity(case.directory, &left_pairing, &right_pairing)?;
        let left_manifest =
            LogicalSigningManifest::decode(&fs::read(left_case.join("manifest.cbor"))?)?;
        let right_manifest =
            LogicalSigningManifest::decode(&fs::read(right_case.join("manifest.cbor"))?)?;
        ensure!(
            left_manifest.operation_id() == right_manifest.operation_id()
                && left_manifest.network() == right_manifest.network()
                && left_manifest.account_commitment() == right_manifest.account_commitment()
                && left_manifest.rounds() == right_manifest.rounds()
                && left_manifest.edges() == right_manifest.edges()
                && left_manifest
                    .children()
                    .iter()
                    .map(LogicalManifestChild::ordinal)
                    .eq(right_manifest
                        .children()
                        .iter()
                        .map(LogicalManifestChild::ordinal)),
            "exact manifest structural fields differ"
        );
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
            "operationId",
            "accountCommitment",
            "edges",
            "limits",
            "typedTransparentApplication",
            "originalAndSignerLabelsPreserved",
        ] {
            ensure!(
                left_json[field] == right_json[field],
                "exact case field differs: {field}"
            );
        }
    }
    Ok(())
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
    let provenance: Value = serde_json::from_slice(&fs::read(root.join("provenance.json"))?)?;
    verify_provenance(&provenance)?;
    let descriptor_values = provenance["files"].as_array().context("provenance files")?;
    ensure!(
        provenance["comparisonRules"] == serde_json::to_value(COMPARISON_RULES)?,
        "provenance comparison contract"
    );
    ensure!(
        provenance["sourceManifest"]
            .as_array()
            .is_some_and(|value| value.len() == CURRENT_SOURCE_PATHS.len())
            && provenance["sourceClosureDigest"]
                .as_str()
                .is_some_and(|value| value.len() == 64),
        "provenance source closure"
    );
    ensure!(
        descriptor_values.len() == CASE_FILE_COUNT,
        "provenance descriptor count"
    );
    let expected_case_paths = expected_relative_paths()
        .into_iter()
        .filter(|path| path != "provenance.json" && path != "SHA256SUMS")
        .collect::<Vec<_>>();
    let mut descriptor_paths = Vec::new();
    for descriptor in descriptor_values {
        let path = descriptor["path"].as_str().context("descriptor path")?;
        let bytes = fs::read(root.join(path))?;
        ensure!(
            descriptor["bytes"].as_u64() == Some(bytes.len() as u64),
            "descriptor length for {path}"
        );
        ensure!(
            descriptor["sha256"].as_str() == Some(sha256_hex(&bytes).as_str()),
            "descriptor digest for {path}"
        );
        let class = comparison_class_for_path(path)?;
        ensure!(
            descriptor["comparison"] == serde_json::to_value(class)?,
            "descriptor comparison class for {path}"
        );
        descriptor_paths.push(path.to_owned());
    }
    ensure!(
        descriptor_paths == expected_case_paths,
        "provenance descriptor paths/order"
    );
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

fn verify_provenance(provenance: &Value) -> Result<()> {
    ensure!(
        provenance["schema"] == "vizor-signing-round-fixture-provenance-v1",
        "provenance schema"
    );
    ensure!(
        provenance["acceptedBase"] == ACCEPTED_BASE,
        "provenance accepted base"
    );
    let expected_cases = CASES
        .iter()
        .map(|case| format!("{}/{}", network_label(case.network), case.directory))
        .collect::<Vec<_>>();
    ensure!(
        provenance["cases"] == serde_json::to_value(expected_cases)?,
        "provenance cases"
    );
    ensure!(
        provenance["limits"]
            == json!({"members":64,"facts":4096,"signatures":64,"prefixBytes":8388608,"reviewBytes":8388608,"responseItems":64}),
        "provenance limits"
    );
    let intended_release_command = provenance["intendedReleaseCommand"]
        .as_str()
        .context("provenance intended command")?;
    let expected_source_paths = match intended_release_command {
        CURRENT_INTENDED_RELEASE_COMMAND => CURRENT_SOURCE_PATHS,
        FROZEN_INTENDED_RELEASE_COMMAND => FROZEN_SOURCE_PATHS,
        _ => bail!("provenance intended command"),
    };
    ensure!(
        provenance["actualInvocation"]
            .as_array()
            .is_some_and(|value| !value.is_empty())
            && provenance["captureHeadBeforeCases"]
                .as_str()
                .is_some_and(|v| v.len() == 40)
            && provenance["captureHeadAfterCasesBeforeProvenancePublication"]
                .as_str()
                .is_some_and(|v| v.len() == 40)
            && provenance["statusBeforeCases"].is_string()
            && provenance["statusAfterCasesBeforeProvenancePublication"].is_string()
            && provenance["cargoLockSha256"]
                .as_str()
                .is_some_and(|v| v.len() == 64)
            && provenance["rustc"].is_string()
            && provenance["cargo"].is_string(),
        "provenance capture fields"
    );
    ensure!(
        provenance["captureHeadBeforeCases"]
            == provenance["captureHeadAfterCasesBeforeProvenancePublication"],
        "provenance head changed during cases"
    );
    let sources = provenance["sourceManifest"]
        .as_array()
        .context("source manifest")?;
    ensure!(
        sources.len() == expected_source_paths.len(),
        "source manifest count"
    );
    for (source, expected_path) in sources.iter().zip(expected_source_paths) {
        ensure!(source["path"] == expected_path, "source manifest path");
        ensure!(source["mode"].as_u64().is_some(), "source manifest mode");
        ensure!(source["bytes"].as_u64().is_some(), "source manifest bytes");
        ensure!(
            source["sha256"]
                .as_str()
                .is_some_and(|value| hex::decode(value).is_ok_and(|v| v.len() == 32)),
            "source manifest digest"
        );
    }
    let digest = source_manifest_digest(sources)?;
    ensure!(
        provenance["sourceClosureDigest"] == digest,
        "source closure digest"
    );
    ensure!(
        provenance["sourceClosureBinding"]["kind"]
            == "domain-and-length-delimited-four-source-closure-v1"
            && provenance["sourceClosureBinding"]["sha256"] == digest
            && provenance["externalFourPathPatch"]["externalInspectablePatchRequired"] == true
            && provenance["externalFourPathPatch"]["digestRecordedInCaptureReceipt"] == true,
        "source closure binding"
    );
    ensure!(
        provenance["responseEntropy"]
            == "producer proofs, PCZT bytes, signing signatures, responses and dependent bindings are capture-randomized; the runtime lease is not retained and is not signature entropy",
        "provenance response entropy"
    );
    Ok(())
}

fn generate_tree(root: &Path, before: &SourceSnapshot) -> Result<()> {
    let mut descriptors = Vec::with_capacity(CASE_FILE_COUNT);
    for case in CASES {
        generate_case(root, case, &mut descriptors).with_context(|| {
            format!(
                "generate {}/{}",
                network_label(case.network),
                case.directory
            )
        })?;
    }
    descriptors.sort_by(|a, b| a.path.cmp(&b.path));
    ensure!(
        descriptors.len() == CASE_FILE_COUNT,
        "case descriptor count"
    );
    let after = SourceSnapshot::capture()?;
    ensure!(
        before.same_source_as(&after),
        "source closure changed during fixture generation"
    );
    let provenance = json!({
        "schema": "vizor-signing-round-fixture-provenance-v1",
        "acceptedBase": ACCEPTED_BASE,
        "captureHeadBeforeCases": before.head,
        "captureHeadAfterCasesBeforeProvenancePublication": after.head,
        "statusBeforeCases": before.status,
        "statusAfterCasesBeforeProvenancePublication": after.status,
        "cargoLockSha256": before.cargo_lock_sha256,
        "rustc": before.rustc,
        "cargo": before.cargo,
        "sourceManifest": before.sources,
        "sourceClosureDigest": before.source_closure_digest,
        "sourceClosureBinding": {
            "kind": "domain-and-length-delimited-four-source-closure-v1",
            "sha256": before.source_closure_digest,
        },
        "externalFourPathPatch": {
            "externalInspectablePatchRequired": true,
            "digestRecordedInCaptureReceipt": true,
        },
        "actualInvocation": std::env::args_os().map(|value|value.to_string_lossy().into_owned()).collect::<Vec<_>>(),
        "intendedReleaseCommand": CURRENT_INTENDED_RELEASE_COMMAND,
        "cases": CASES.iter().map(|case| format!("{}/{}", network_label(case.network), case.directory)).collect::<Vec<_>>(),
        "limits": { "members":64, "facts":4096, "signatures":64, "prefixBytes":8388608, "reviewBytes":8388608, "responseItems":64 },
        "responseEntropy": "producer proofs, PCZT bytes, signing signatures, responses and dependent bindings are capture-randomized; the runtime lease is not retained and is not signature entropy",
        "comparisonRules": COMPARISON_RULES,
        "files": descriptors,
    });
    write_json(root.join("provenance.json"), &provenance)?;
    let mut sum_paths = expected_relative_paths()
        .into_iter()
        .filter(|path| path != "SHA256SUMS")
        .collect::<Vec<_>>();
    sum_paths.sort();
    ensure!(sum_paths.len() == SHA_ENTRY_COUNT, "checksum path count");
    let mut sums = String::new();
    for path in sum_paths {
        sums.push_str(&format!(
            "{}  {}\n",
            sha256_hex(&fs::read(root.join(&path))?),
            path
        ));
    }
    fs::write(root.join("SHA256SUMS"), sums)?;
    Ok(())
}

fn generate_case(root: &Path, case: CaseSpec, descriptors: &mut Vec<FileDescriptor>) -> Result<()> {
    let material = public_material(case.network)?;
    let hidden = match case.identity {
        IdentityProfile::Base => None,
        IdentityProfile::NfkdHidden => Some(
            NativePassphrase::from_utf8("Café".as_bytes().to_vec().into()).map_err(debug_error)?,
        ),
    };
    let (identity, pairing, seed) = selected_identity(&material, hidden.as_ref())?;
    let built = build_members(
        case,
        &seed,
        identity
            .account_export()
            .map_err(debug_error)?
            .account_commitment,
    )?;
    let members = built.members;
    let manifest = build_manifest(case, &members, built.edge)?;
    let base = PathBuf::from(network_label(case.network)).join(case.directory);
    let case_root = root.join(&base);
    fs::create_dir_all(case_root.join("members"))?;
    fs::create_dir_all(case_root.join("rounds"))?;
    let pairing_bytes = Message::AccountExport(pairing.clone()).encode()?;
    write_case_file(
        root,
        &base.join("account-export.cbor"),
        &pairing_bytes,
        ComparisonClass::ExactBytes,
        descriptors,
    )?;
    write_case_file(
        root,
        &base.join("manifest.cbor"),
        &manifest.encode()?,
        ComparisonClass::RandomizedBoundAndVerified,
        descriptors,
    )?;
    for (index, member) in members.iter().enumerate() {
        write_case_file(
            root,
            &base.join(format!("members/{index:03}-original.pczt")),
            &member.original,
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
        write_case_file(
            root,
            &base.join(format!("members/{index:03}-signer.pczt")),
            &member.signer,
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
    }
    let protected = material.protected_payload().map_err(debug_error)?;
    let mut prior: Option<Arc<ComputedSigningPrefix>> = None;
    let round_count = members.len();
    let mut round_summaries = Vec::new();
    let mut member_audits = Vec::new();
    for round_index in 0..round_count {
        let request = round_request(&manifest, &members, round_index, prior.as_deref())?;
        let prepared = if round_index == 0 {
            identity
                .prepare_signing_round_zero(
                    SpendPolicyV2::provisional(case.network),
                    request.clone(),
                    limits(),
                )
                .map_err(debug_error)?
        } else {
            identity
                .prepare_signing_round_continuation(
                    SpendPolicyV2::provisional(case.network),
                    request.clone(),
                    Arc::clone(prior.as_ref().context("prior prefix")?),
                    limits(),
                )
                .map_err(debug_error)?
        };
        let projection = prepared
            .response_projection(FRAGMENT_DATA_BYTES)
            .map_err(debug_error)?;
        ensure!(
            projection.fragment_count() <= MAX_PRIMARY_FRAGMENTS,
            "projected response fragment count"
        );
        let review_payload = prepared
            .encode_member_review_payload()
            .map_err(debug_error)?;
        let review_hashes = parse_member_review_hashes(&review_payload, &prepared)?;
        let member_reviews = prepared
            .member_reviews()
            .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
            .map(|(ordinal, review)| (ordinal, review.clone()))
            .collect::<Vec<_>>();
        let current_members = &members[round_index..=round_index];
        let review_json = review_json(&prepared, &request, &review_hashes, current_members);
        let expected_aggregate = ReviewHash::new(*prepared.review().binding().as_bytes());
        let expected_prefix = prepared.projected_prefix_digest();
        let observed = prepared.review().binding();
        let operation = prepared.approve(observed).map_err(debug_error)?;
        let lease = *operation.lease_bytes();
        let fresh = VaultMaterial::from_protected_payload_for_network(&protected[..], case.network)
            .map_err(debug_error)?;
        let completed = match hidden.as_ref() {
            None => fresh
                .finish_signing_round(operation, &lease)
                .map_err(debug_error)?,
            Some(_) => {
                let equivalent =
                    NativePassphrase::from_utf8("Cafe\u{301}".as_bytes().to_vec().into())
                        .map_err(debug_error)?;
                fresh
                    .finish_signing_round_with_passphrase(operation, &lease, &equivalent)
                    .map_err(debug_error)?
            }
        };
        let expectations = ResponseExpectations {
            review_hashes: &review_hashes,
            member_reviews: &member_reviews,
            pairing: &pairing,
            aggregate: expected_aggregate,
            prefix: expected_prefix,
        };
        verify_completed(current_members, &request, &completed, &expectations)?;
        member_audits.extend(
            current_members
                .iter()
                .zip(&member_reviews)
                .map(|(member, (ordinal, review))| member_audit_json(*ordinal, member, review)),
        );
        let actual_encoder = UrFragmentEncoder::for_signing_round_response(
            completed.response(),
            FRAGMENT_DATA_BYTES,
        )?;
        ensure!(
            actual_encoder.fragment_count() <= MAX_PRIMARY_FRAGMENTS,
            "actual response fragment count"
        );
        let projection_json = json!({
            "fragmentDataBytes": FRAGMENT_DATA_BYTES,
            "projectedCanonicalBytes": projection.canonical_bytes(),
            "projectedPrimaryFragmentCount": projection.fragment_count(),
            "actualCanonicalBytes": completed.canonical_response().len(),
            "actualPrimaryFragmentCount": actual_encoder.fragment_count(),
            "maximumPrimaryFragments": MAX_PRIMARY_FRAGMENTS,
        });
        write_case_file(
            root,
            &base.join(format!("rounds/{round_index:03}-request.cbor")),
            &request.encode()?,
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
        write_case_file(
            root,
            &base.join(format!("rounds/{round_index:03}-response.cbor")),
            completed.canonical_response(),
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
        write_case_json(
            root,
            &base.join(format!("rounds/{round_index:03}-review.json")),
            &review_json,
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
        write_case_json(
            root,
            &base.join(format!("rounds/{round_index:03}-projection.json")),
            &projection_json,
            ComparisonClass::RandomizedBoundAndVerified,
            descriptors,
        )?;
        let candidate_digest = completed.candidate().digest();
        round_summaries.push(json!({"roundIndex": round_index, "requestDigest": hex32(request.round_digest().as_bytes()), "prefixDigest": hex32(&candidate_digest)}));
        let (_, candidate) = completed.into_publication_parts();
        prior = Some(Arc::new(candidate));
    }
    let case_json = json!({
        "schema": "vizor-signing-round-verification-case-v1",
        "case": case.directory,
        "network": network_label(case.network),
        "identityProfile": case.identity.label(),
        "producer": match case.shape { CaseShape::Ordinary | CaseShape::Independent => "build_independent_batch_item_for_seed_and_network", CaseShape::OwnedTransparent => "build_owned_round_tex_fixture_for_seed_and_network" },
        "memberCount": members.len(), "roundCount": round_count,
        "operationId": hex32(manifest.operation_id().as_bytes()),
        "accountCommitment": hex32(manifest.account_commitment().as_bytes()),
        "manifestDigest": hex32(manifest.digest().as_bytes()),
        "rounds": round_summaries,
        "members": member_audits,
        "edges": manifest.edges().iter().map(edge_json).collect::<Vec<_>>(),
        "limits": limits_json(),
        "typedTransparentApplication": if case.shape == CaseShape::OwnedTransparent { "open_missing_preimage" } else { "not_applicable" },
        "originalAndSignerLabelsPreserved": true,
    });
    write_case_json(
        root,
        &base.join("case.json"),
        &case_json,
        ComparisonClass::RandomizedBoundAndVerified,
        descriptors,
    )?;
    Ok(())
}

fn public_material(network: NetworkId) -> Result<VaultMaterial> {
    let mut words = [0u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network).map_err(debug_error)?;
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|p| words[*p as usize])
        .collect::<Vec<_>>();
    draft.confirm(&answers).map_err(debug_error)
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
    vault_protocol::AccountExport,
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

fn build_members(
    case: CaseSpec,
    seed: &[u8],
    commitment: AccountCommitment,
) -> Result<BuiltMembers> {
    let (originals, edge) = match case.shape {
        CaseShape::Ordinary => (
            vec![
                build_independent_batch_item_for_seed_and_network(seed, 0, true, case.network)?
                    .base_pczt,
            ],
            None,
        ),
        CaseShape::Independent => (
            (0..2)
                .map(|i| {
                    build_independent_batch_item_for_seed_and_network(seed, i, true, case.network)
                        .map(|v| v.base_pczt)
                })
                .collect::<Result<Vec<_>>>()?,
            None,
        ),
        CaseShape::OwnedTransparent => {
            let v = build_owned_round_tex_fixture_for_seed_and_network(seed, case.network)?;
            (
                vec![v.funding_pczt, v.payment_pczt],
                Some((v.ephemeral_output_index, v.payment_input_index)),
            )
        }
    };
    let members = originals
        .into_iter()
        .enumerate()
        .map(|(index, original)| {
            let signer = signer_view_bytes(&original)?;
            let request = SigningRequest::new(
                RequestId::new(id_bytes(case, index, b"request")),
                case.network,
                commitment,
                signer.clone(),
            )?;
            Ok(MemberCapture {
                original,
                signer,
                request,
            })
        })
        .collect::<Result<Vec<_>>>()?;
    Ok(BuiltMembers { members, edge })
}

fn build_manifest(
    case: CaseSpec,
    members: &[MemberCapture],
    edge: Option<(u32, u32)>,
) -> Result<LogicalSigningManifest> {
    let children = members
        .iter()
        .enumerate()
        .map(|(i, m)| {
            LogicalManifestChild::new(i as u32, m.request.request_id, m.request.request_digest)
        })
        .collect();
    let rounds = if members.len() == 1 {
        vec![LogicalManifestRound::new(0, 0, 1)]
    } else {
        vec![
            LogicalManifestRound::new(0, 0, 1),
            LogicalManifestRound::new(1, 1, 2),
        ]
    };
    let edges = if let Some((parent_output_index, child_input_index)) = edge {
        vec![LogicalManifestEdge::new(
            0,
            PoolId::Transparent,
            parent_output_index,
            1,
            PoolId::Transparent,
            child_input_index,
        )]
    } else {
        vec![]
    };
    Ok(LogicalSigningManifest::new(
        LogicalOperationId::new(id_bytes(case, 0, b"operation")),
        case.network,
        members[0].request.account_commitment,
        children,
        rounds,
        edges,
    )?)
}

fn round_request(
    manifest: &LogicalSigningManifest,
    members: &[MemberCapture],
    index: usize,
    prior: Option<&ComputedSigningPrefix>,
) -> Result<SigningRoundRequest> {
    let child = SigningRoundRequestChild::new(index as u32, members[index].request.clone());
    if index == 0 {
        Ok(SigningRoundRequest::round_zero(
            manifest.clone(),
            vec![child],
        )?)
    } else {
        Ok(SigningRoundRequest::later(
            manifest.operation_id(),
            manifest.network(),
            manifest.account_commitment(),
            manifest.digest(),
            index as u32,
            AcceptedPrefixDigest::new(prior.context("prior prefix")?.digest()),
            vec![child],
        )?)
    }
}

fn limits() -> NativeSigningRoundLimits {
    NativeSigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64)
        .expect("nonzero limits")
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
        let domain = match schema {
            2 => b"zcash-offline-signer/spend-review/v2".as_slice(),
            3 => b"zcash-offline-signer/spend-review/v3".as_slice(),
            _ => bail!("unsupported review schema"),
        };
        let mut h = Sha256::new();
        h.update(domain);
        h.update([0]);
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
    let decoded = SigningRoundResponse::decode(completed.canonical_response())?;
    ensure!(
        &decoded == completed.response(),
        "response canonical roundtrip"
    );
    verify_response(members, request, &decoded, expectations)?;
    ensure!(
        completed.candidate().digest() == expectations.prefix,
        "computed candidate differs from pre-approval projection"
    );
    Ok(())
}

fn verify_response(
    members: &[MemberCapture],
    request: &SigningRoundRequest,
    decoded: &SigningRoundResponse,
    expectations: &ResponseExpectations<'_>,
) -> Result<()> {
    decoded.verify_binding(
        request,
        expectations.aggregate,
        AcceptedPrefixDigest::new(expectations.prefix),
        expectations.review_hashes,
    )?;
    for (((member, child), (_, review_hash)), (review_ordinal, live_review)) in members
        .iter()
        .zip(decoded.children())
        .zip(expectations.review_hashes)
        .zip(expectations.member_reviews)
    {
        ensure!(
            *review_ordinal == child.global_ordinal(),
            "live review ordinal"
        );
        if child
            .response()
            .signatures
            .iter()
            .any(|s| s.pool == PoolId::Transparent)
        {
            verify_transparent_signatures(
                member,
                request,
                child,
                live_review,
                expectations.pairing,
            )?;
        } else {
            ensure!(
                child.response().review_hash == *review_hash,
                "shielded review hash"
            );
            verify_shielded_signatures(member, request, child, live_review)?;
        }
    }
    Ok(())
}

/// Verifies an application-captured response against the accepted Testnet
/// fixture's original PCZT, exact Compact request, live review, and projected
/// prefix. A stored or captured response never supplies continuation authority.
pub fn verify_captured_signing_round_response(
    case_name: &str,
    round_index: u32,
    response_bytes: &[u8],
) -> Result<CapturedSigningRoundVerification> {
    let root = captured_signing_round_fixture_root(env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT"));
    verify_captured_signing_round_response_at(&root, case_name, round_index, response_bytes)
}

fn captured_signing_round_fixture_root(staged_root: Option<std::ffi::OsString>) -> PathBuf {
    staged_root.map_or_else(
        || workspace_root().join(FIXTURE_RELATIVE_DESTINATION),
        |root| PathBuf::from(root).join(FIXTURE_RELATIVE_DESTINATION),
    )
}

/// Verifies a captured response against one explicit, integrity-checked fixture authority.
pub fn verify_captured_signing_round_response_at(
    root: &Path,
    case_name: &str,
    round_index: u32,
    response_bytes: &[u8],
) -> Result<CapturedSigningRoundVerification> {
    verify_generated_tree_integrity(root)?;
    let case = CASES
        .iter()
        .copied()
        .find(|case| case.network == NetworkId::Testnet && case.directory == case_name)
        .context("unsupported captured signing-round case")?;
    ensure!(
        case_name == "base-ordinary-ironwood"
            || case_name == "base-owned-transparent-two-round"
            || case_name == "nfkd-hidden-owned-transparent-two-round",
        "case is not approved for application E2E"
    );
    let count = if case.shape == CaseShape::Ordinary {
        1
    } else {
        2
    };
    let target = usize::try_from(round_index)?;
    ensure!(
        target < count,
        "captured response round is outside the case"
    );
    let base = root.join("testnet").join(case.directory);
    let manifest = LogicalSigningManifest::decode(&fs::read(base.join("manifest.cbor"))?)?;
    let pairing_bytes = fs::read(base.join("account-export.cbor"))?;
    let Message::AccountExport(pairing) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::Account.as_str(),
        &pairing_bytes,
    )?
    else {
        bail!("fixture pairing kind");
    };
    ensure!(
        Message::AccountExport(pairing.clone()).encode()? == pairing_bytes,
        "pairing canonical replay"
    );
    let material = public_material(case.network)?;
    let hidden = match case.identity {
        IdentityProfile::Base => None,
        IdentityProfile::NfkdHidden => Some(
            NativePassphrase::from_utf8("Café".as_bytes().to_vec().into()).map_err(debug_error)?,
        ),
    };
    let (identity, expected_pairing, _) = selected_identity(&material, hidden.as_ref())?;
    validate_captured_account_identity(case.directory, &pairing, &expected_pairing)?;
    ensure!(
        manifest.network() == case.network
            && manifest.account_commitment() == pairing.account_commitment
            && manifest.rounds().len() == count,
        "fixture manifest identity"
    );
    let mut members = Vec::with_capacity(count);
    for index in 0..count {
        let original = fs::read(base.join(format!("members/{index:03}-original.pczt")))?;
        let signer = fs::read(base.join(format!("members/{index:03}-signer.pczt")))?;
        ensure!(
            signer_view_bytes(&original)? == signer,
            "original Compact continuity"
        );
        let request = SigningRoundRequest::decode(&fs::read(
            base.join(format!("rounds/{index:03}-request.cbor")),
        )?)?;
        let child = request
            .children()
            .first()
            .context("fixture request child")?;
        ensure!(
            child.global_ordinal() == index as u32 && child.request().pczt() == signer,
            "fixture child binding"
        );
        members.push(MemberCapture {
            original,
            signer,
            request: child.request().clone(),
        });
    }
    let protected = material.protected_payload().map_err(debug_error)?;
    let mut prior: Option<Arc<ComputedSigningPrefix>> = None;
    let mut verified = None;
    for index in 0..=target {
        let request = SigningRoundRequest::decode(&fs::read(
            base.join(format!("rounds/{index:03}-request.cbor")),
        )?)?;
        ensure!(request.round_index() == index as u32, "fixture round index");
        if index == 0 {
            ensure!(
                request.manifest() == Some(&manifest),
                "fixture embedded manifest"
            );
        }
        let prepared = if index == 0 {
            identity
                .prepare_signing_round_zero(
                    SpendPolicyV2::provisional(case.network),
                    request.clone(),
                    limits(),
                )
                .map_err(debug_error)?
        } else {
            identity
                .prepare_signing_round_continuation(
                    SpendPolicyV2::provisional(case.network),
                    request.clone(),
                    Arc::clone(prior.as_ref().context("captured response prior prefix")?),
                    limits(),
                )
                .map_err(debug_error)?
        };
        let review_payload = prepared
            .encode_member_review_payload()
            .map_err(debug_error)?;
        let review_hashes = parse_member_review_hashes(&review_payload, &prepared)?;
        let member_reviews = prepared
            .member_reviews()
            .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
            .map(|(ordinal, review)| (ordinal, review.clone()))
            .collect::<Vec<_>>();
        let expectations = ResponseExpectations {
            review_hashes: &review_hashes,
            member_reviews: &member_reviews,
            pairing: &pairing,
            aggregate: ReviewHash::new(*prepared.review().binding().as_bytes()),
            prefix: prepared.projected_prefix_digest(),
        };
        if index == target {
            let response = SigningRoundResponse::decode(response_bytes)?;
            verify_response(&members[index..=index], &request, &response, &expectations)?;
            verified = Some(CapturedSigningRoundVerification {
                case: case_name.to_owned(),
                round_index,
                response_sha256: sha256_hex(response_bytes),
                child_count: response.children().len(),
                signature_count: response
                    .children()
                    .iter()
                    .map(|child| child.response().signatures.len())
                    .sum(),
            });
            break;
        }

        // Only a fresh protected completion creates the opaque continuation
        // prefix used to prepare a later captured round.
        let observed = prepared.review().binding();
        let operation = prepared.approve(observed).map_err(debug_error)?;
        let lease = *operation.lease_bytes();
        let fresh = VaultMaterial::from_protected_payload_for_network(&protected[..], case.network)
            .map_err(debug_error)?;
        let completed = match hidden.as_ref() {
            None => fresh
                .finish_signing_round(operation, &lease)
                .map_err(debug_error)?,
            Some(_) => {
                let equivalent =
                    NativePassphrase::from_utf8("Cafe\u{301}".as_bytes().to_vec().into())
                        .map_err(debug_error)?;
                fresh
                    .finish_signing_round_with_passphrase(operation, &lease, &equivalent)
                    .map_err(debug_error)?
            }
        };
        ensure!(
            completed.candidate().digest() == expectations.prefix,
            "captured response continuation projection"
        );
        let (_, candidate) = completed.into_publication_parts();
        prior = Some(Arc::new(candidate));
    }
    verified.context("captured response verification did not run")
}

fn verify_transparent_signatures(
    member: &MemberCapture,
    request: &SigningRoundRequest,
    child: &vault_protocol::signing_round::SigningRoundResponseItem,
    live_review: &SpendReviewV2,
    pairing: &vault_protocol::AccountExport,
) -> Result<()> {
    let req = child_request(request, child.global_ordinal())?;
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
                ReviewPoolV2::Transparent => PoolId::Transparent,
                ReviewPoolV2::Orchard => PoolId::Orchard,
                ReviewPoolV2::Ironwood => PoolId::Ironwood,
                ReviewPoolV2::Sapling => PoolId::Sapling,
            };
            (pool, location.action_index)
        })
        .collect::<Vec<_>>();
    let actual = child
        .response()
        .signatures
        .iter()
        .map(|signature| (signature.pool, signature.action_index))
        .collect::<Vec<_>>();
    ensure!(actual == expected, "transparent signature coordinates");
    for actual in &child.response().signatures {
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
    child: &vault_protocol::signing_round::SigningRoundResponseItem,
    live_review: &SpendReviewV2,
) -> Result<()> {
    let req = child_request(request, child.global_ordinal())?;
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
                ReviewPoolV2::Orchard => PoolId::Orchard,
                ReviewPoolV2::Ironwood => PoolId::Ironwood,
                _ => bail!("unsupported shielded review pool"),
            };
            Ok((pool as u8, location.action_index))
        })
        .collect::<Result<BTreeSet<_>>>()?;
    let actual = child
        .response()
        .signatures
        .iter()
        .map(|signature| (signature.pool as u8, signature.action_index))
        .collect::<BTreeSet<_>>();
    ensure!(
        actual.len() == child.response().signatures.len() && actual == expected,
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
        .response()
        .signatures
        .iter()
        .map(|signature| {
            (
                (signature.pool as u8, signature.action_index),
                signature.signature,
            )
        })
        .collect::<BTreeMap<_, _>>();
    ensure!(
        baseline_map.len() == baseline.len()
            && response_map.len() == child.response().signatures.len()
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
    for signature in &child.response().signatures {
        let pool = match signature.pool {
            PoolId::Orchard => orchard::ValuePool::Orchard,
            PoolId::Ironwood => orchard::ValuePool::Ironwood,
            _ => bail!("unsupported shielded response pool"),
        };
        signer
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                pool,
                usize::try_from(signature.action_index)?,
                signature.signature,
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
            expected_map.insert(location, signature).is_none(),
            "shielded signature replacement"
        );
    }
    ensure!(
        extracted_map == expected_map,
        "shielded signature byte union"
    );
    Ok(())
}

fn signing_context(pairing: &vault_protocol::AccountExport) -> Result<SigningAccountContext> {
    Ok(SigningAccountContext::from_account_export(pairing)?)
}

fn child_request(request: &SigningRoundRequest, ordinal: u32) -> Result<&SigningRequest> {
    request
        .children()
        .iter()
        .find(|c| c.global_ordinal() == ordinal)
        .map(|c| c.request())
        .context("round child")
}

fn review_json(
    prepared: &PreparedSigningRound,
    request: &SigningRoundRequest,
    hashes: &[(u32, ReviewHash)],
    members: &[MemberCapture],
) -> Value {
    let review: &SigningRoundReview = prepared.review();
    let projected_prefix_digest = prepared.projected_prefix_digest();
    json!({
        "roundIndex": request.round_index(), "roundDigest": hex32(request.round_digest().as_bytes()), "finalRound": prepared.final_round(),
        "projectedPrefixDigest": hex32(&projected_prefix_digest), "aggregateReviewBinding": hex32(review.binding().as_bytes()),
        "feeZat": review.fee_zat(), "totalLeavingZat": review.total_leaving_zat(),
        "pools": review.pools().iter().map(|p| json!({"pool":format!("{:?}",p.pool()).to_lowercase(),"inputZat":p.input_zat(),"ownedOutputZat":p.owned_output_zat(),"externalOutputZat":p.external_output_zat(),"netZat":p.net_zat().to_string()})).collect::<Vec<_>>(),
        "verifiedIntermediates": review.verified_intermediates().iter().map(|v| json!({"parentOrdinal":v.parent_ordinal(),"pool":format!("{:?}",v.pool()).to_lowercase(),"actionIndex":v.action_index(),"valueZat":v.value_zat()})).collect::<Vec<_>>(),
        "memberReviewHashes": hashes.iter().map(|(o,h)|json!({"ordinal":o,"reviewHash":hex32(h.as_bytes())})).collect::<Vec<_>>(),
        "members": members.iter().zip(prepared.member_reviews().map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))).map(|(member,(ordinal,review))| member_audit_json(ordinal, member, review)).collect::<Vec<_>>(),
    })
}

fn member_audit_json(ordinal: u32, member: &MemberCapture, review: &SpendReviewV2) -> Value {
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

fn edge_json(edge: &LogicalManifestEdge) -> Value {
    json!({
        "parentOrdinal": edge.parent_ordinal(),
        "parentPool": format!("{:?}", edge.parent_pool()).to_lowercase(),
        "parentOutputIndex": edge.parent_output_index(),
        "childOrdinal": edge.child_ordinal(),
        "childPool": format!("{:?}", edge.child_pool()).to_lowercase(),
        "childInputIndex": edge.child_input_index(),
    })
}

fn limits_json() -> Value {
    json!({"members":64,"facts":4096,"signatures":64,"prefixBytes":8388608,"reviewBytes":8388608,"responseItems":64})
}

fn replay_cases(root: &Path) -> Result<()> {
    for case in CASES {
        let base = root.join(network_label(case.network)).join(case.directory);
        let manifest_bytes = fs::read(base.join("manifest.cbor"))?;
        let manifest = LogicalSigningManifest::decode(&manifest_bytes)?;
        ensure!(
            manifest.encode()? == manifest_bytes,
            "manifest canonical replay"
        );
        let pairing_bytes = fs::read(base.join("account-export.cbor"))?;
        let Message::AccountExport(pairing) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            &pairing_bytes,
        )?
        else {
            bail!("fixture pairing kind");
        };
        ensure!(
            Message::AccountExport(pairing.clone()).encode()? == pairing_bytes,
            "pairing canonical replay"
        );
        let material = public_material(case.network)?;
        let hidden = match case.identity {
            IdentityProfile::Base => None,
            IdentityProfile::NfkdHidden => Some(
                NativePassphrase::from_utf8("Café".as_bytes().to_vec().into())
                    .map_err(debug_error)?,
            ),
        };
        let (identity, expected_pairing, _) = selected_identity(&material, hidden.as_ref())?;
        validate_captured_account_identity(case.directory, &pairing, &expected_pairing)?;
        let count = if case.shape == CaseShape::Ordinary {
            1
        } else {
            2
        };
        ensure!(
            manifest.operation_id() == LogicalOperationId::new(id_bytes(case, 0, b"operation"))
                && manifest.network() == case.network
                && manifest.account_commitment() == pairing.account_commitment
                && manifest.rounds().len() == count
                && manifest.rounds().iter().enumerate().all(|(index, round)| {
                    round.round_index() == index as u32
                        && round.start_ordinal() == index as u32
                        && round.end_ordinal_exclusive() == index as u32 + 1
                }),
            "manifest fixed structural fields"
        );
        let mut members = Vec::with_capacity(count);
        for i in 0..count {
            let original = fs::read(base.join(format!("members/{i:03}-original.pczt")))?;
            let signer = fs::read(base.join(format!("members/{i:03}-signer.pczt")))?;
            ensure!(
                signer_view_bytes(&original)? == signer,
                "original Compact continuity"
            );
            let request = SigningRoundRequest::decode(&fs::read(
                base.join(format!("rounds/{i:03}-request.cbor")),
            )?)?;
            let child = request
                .children()
                .first()
                .context("fixture request child")?;
            ensure!(child.global_ordinal() == i as u32, "fixture child ordinal");
            ensure!(child.request().pczt() == signer, "fixture request Compact");
            members.push(MemberCapture {
                original,
                signer,
                request: child.request().clone(),
            });
        }
        ensure!(
            manifest
                .children()
                .iter()
                .zip(&members)
                .enumerate()
                .all(|(index, (child, member))| child.ordinal() == index as u32
                    && child.request_id() == member.request.request_id
                    && child.request_digest() == member.request.request_digest),
            "manifest capture-local child bindings"
        );
        let protected = material.protected_payload().map_err(debug_error)?;
        let mut prior: Option<Arc<ComputedSigningPrefix>> = None;
        let mut expected_member_audits = Vec::new();
        let mut expected_rounds = Vec::new();
        for i in 0..count {
            let req = SigningRoundRequest::decode(&fs::read(
                base.join(format!("rounds/{i:03}-request.cbor")),
            )?)?;
            ensure!(req.round_index() == i as u32, "fixture round index");
            if i == 0 {
                ensure!(
                    req.manifest() == Some(&manifest),
                    "fixture embedded manifest"
                );
            }
            let response_bytes = fs::read(base.join(format!("rounds/{i:03}-response.cbor")))?;
            let response = SigningRoundResponse::decode(&response_bytes)?;
            let prepared = if i == 0 {
                identity
                    .prepare_signing_round_zero(
                        SpendPolicyV2::provisional(case.network),
                        req.clone(),
                        limits(),
                    )
                    .map_err(debug_error)?
            } else {
                identity
                    .prepare_signing_round_continuation(
                        SpendPolicyV2::provisional(case.network),
                        req.clone(),
                        Arc::clone(prior.as_ref().context("replay prior prefix")?),
                        limits(),
                    )
                    .map_err(debug_error)?
            };
            let projection = prepared
                .response_projection(FRAGMENT_DATA_BYTES)
                .map_err(debug_error)?;
            ensure!(
                projection.fragment_count() <= MAX_PRIMARY_FRAGMENTS,
                "replay projected fragments"
            );
            let review_payload = prepared
                .encode_member_review_payload()
                .map_err(debug_error)?;
            let review_hashes = parse_member_review_hashes(&review_payload, &prepared)?;
            let member_reviews = prepared
                .member_reviews()
                .map(|(ordinal, review)| (ordinal, review.payment().expect("payment fixture")))
                .map(|(ordinal, review)| (ordinal, review.clone()))
                .collect::<Vec<_>>();
            let expected_aggregate = ReviewHash::new(*prepared.review().binding().as_bytes());
            let expected_prefix = prepared.projected_prefix_digest();
            let current_members = &members[i..=i];
            let expected_review = review_json(&prepared, &req, &review_hashes, current_members);
            let stored_review: Value = serde_json::from_slice(&fs::read(
                base.join(format!("rounds/{i:03}-review.json")),
            )?)?;
            ensure!(stored_review == expected_review, "replay review facts");
            let expectations = ResponseExpectations {
                review_hashes: &review_hashes,
                member_reviews: &member_reviews,
                pairing: &pairing,
                aggregate: expected_aggregate,
                prefix: expected_prefix,
            };
            verify_response(&members[i..=i], &req, &response, &expectations)?;
            let actual_encoder =
                UrFragmentEncoder::for_signing_round_response(&response, FRAGMENT_DATA_BYTES)?;
            ensure!(
                actual_encoder.fragment_count() <= MAX_PRIMARY_FRAGMENTS,
                "replay actual fragments"
            );
            let expected_projection = json!({
                "fragmentDataBytes": FRAGMENT_DATA_BYTES,
                "projectedCanonicalBytes": projection.canonical_bytes(),
                "projectedPrimaryFragmentCount": projection.fragment_count(),
                "actualCanonicalBytes": response_bytes.len(),
                "actualPrimaryFragmentCount": actual_encoder.fragment_count(),
                "maximumPrimaryFragments": MAX_PRIMARY_FRAGMENTS,
            });
            let stored_projection: Value = serde_json::from_slice(&fs::read(
                base.join(format!("rounds/{i:03}-projection.json")),
            )?)?;
            ensure!(
                stored_projection == expected_projection,
                "replay response geometry"
            );
            expected_member_audits.extend(
                current_members
                    .iter()
                    .zip(&member_reviews)
                    .map(|(member, (ordinal, review))| member_audit_json(*ordinal, member, review)),
            );
            expected_rounds.push(json!({
                "roundIndex": i,
                "requestDigest": hex32(req.round_digest().as_bytes()),
                "prefixDigest": hex32(&expected_prefix),
            }));

            // A fresh public native completion supplies the opaque computed prefix.
            // The stored response never grants continuation authority.
            let observed = prepared.review().binding();
            let operation = prepared.approve(observed).map_err(debug_error)?;
            let lease = *operation.lease_bytes();
            let fresh =
                VaultMaterial::from_protected_payload_for_network(&protected[..], case.network)
                    .map_err(debug_error)?;
            let completed = match hidden.as_ref() {
                None => fresh
                    .finish_signing_round(operation, &lease)
                    .map_err(debug_error)?,
                Some(_) => {
                    let equivalent =
                        NativePassphrase::from_utf8("Cafe\u{301}".as_bytes().to_vec().into())
                            .map_err(debug_error)?;
                    fresh
                        .finish_signing_round_with_passphrase(operation, &lease, &equivalent)
                        .map_err(debug_error)?
                }
            };
            ensure!(
                completed.candidate().digest() == expected_prefix,
                "replay candidate projection"
            );
            let (_, candidate) = completed.into_publication_parts();
            prior = Some(Arc::new(candidate));
        }
        let case_json: Value = serde_json::from_slice(&fs::read(base.join("case.json"))?)?;
        let expected_case = json!({
            "schema": "vizor-signing-round-verification-case-v1",
            "case": case.directory,
            "network": network_label(case.network),
            "identityProfile": case.identity.label(),
            "producer": match case.shape { CaseShape::Ordinary | CaseShape::Independent => "build_independent_batch_item_for_seed_and_network", CaseShape::OwnedTransparent => "build_owned_round_tex_fixture_for_seed_and_network" },
            "memberCount": count,
            "roundCount": count,
            "operationId": hex32(manifest.operation_id().as_bytes()),
            "accountCommitment": hex32(manifest.account_commitment().as_bytes()),
            "manifestDigest": hex32(manifest.digest().as_bytes()),
            "rounds": expected_rounds,
            "members": expected_member_audits,
            "edges": manifest.edges().iter().map(edge_json).collect::<Vec<_>>(),
            "limits": limits_json(),
            "typedTransparentApplication": if case.shape == CaseShape::OwnedTransparent { "open_missing_preimage" } else { "not_applicable" },
            "originalAndSignerLabelsPreserved": true,
        });
        ensure!(case_json == expected_case, "replay case semantic fields");
    }
    Ok(())
}

fn write_case_json(
    root: &Path,
    path: &Path,
    value: &Value,
    class: ComparisonClass,
    d: &mut Vec<FileDescriptor>,
) -> Result<()> {
    let bytes = serde_json::to_vec_pretty(value)?;
    write_case_file(root, path, &bytes, class, d)
}
fn write_case_file(
    root: &Path,
    path: &Path,
    bytes: &[u8],
    class: ComparisonClass,
    d: &mut Vec<FileDescriptor>,
) -> Result<()> {
    let full = root.join(path);
    if let Some(parent) = full.parent() {
        fs::create_dir_all(parent)?;
    }
    ensure!(!full.exists(), "case artifact already exists");
    fs::write(&full, bytes)?;
    ensure!(
        comparison_class_for_path(&path.to_string_lossy())? == class,
        "descriptor class disagrees with static map"
    );
    d.push(FileDescriptor {
        path: path.to_string_lossy().into_owned(),
        bytes: bytes.len(),
        sha256: sha256_hex(bytes),
        comparison: class,
    });
    Ok(())
}
fn write_json(path: PathBuf, value: &Value) -> Result<()> {
    fs::write(path, serde_json::to_vec_pretty(value)?)?;
    Ok(())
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
        "account-export.cbor" => ComparisonClass::ExactBytes,
        "manifest.cbor" | "case.json" | "provenance.json" | "SHA256SUMS" => {
            ComparisonClass::RandomizedBoundAndVerified
        }
        value
            if value.ends_with("-original.pczt")
                || value.ends_with("-signer.pczt")
                || value.ends_with("-request.cbor")
                || value.ends_with("-response.cbor")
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
fn command_output(program: &str, args: &[&str]) -> Result<String> {
    let o = Command::new(program).args(args).output()?;
    ensure!(o.status.success(), "{program} failed");
    Ok(String::from_utf8(o.stdout)?)
}
fn debug_error(error: impl std::fmt::Debug) -> anyhow::Error {
    anyhow::anyhow!("{error:?}")
}
fn git_output<const N: usize>(args: [&str; N]) -> Result<String> {
    command_output("git", &args)
}
fn source_manifest() -> Result<Vec<Value>> {
    CURRENT_SOURCE_PATHS
        .iter()
        .map(|p| {
            let full = workspace_root().join(p);
            let b = fs::read(&full)?;
            #[cfg(unix)]
            use std::os::unix::fs::PermissionsExt;
            #[cfg(unix)]
            let mode = fs::metadata(&full)?.permissions().mode() & 0o7777;
            #[cfg(not(unix))]
            let mode = 0u32;
            Ok(json!({"path":p,"mode":mode,"bytes":b.len(),"sha256":sha256_hex(&b)}))
        })
        .collect()
}
fn source_manifest_digest(sources: &[Value]) -> Result<String> {
    let mut hash = Sha256::new();
    hash.update(b"vizor-signing-round-source-closure/v1\0");
    for source in sources {
        let path = source["path"].as_str().context("source path")?;
        let mode = u32::try_from(source["mode"].as_u64().context("source mode")?)?;
        let bytes = source["bytes"].as_u64().context("source bytes")?;
        let digest = hex::decode(source["sha256"].as_str().context("source digest")?)?;
        ensure!(digest.len() == 32, "source digest length");
        hash.update((path.len() as u64).to_be_bytes());
        hash.update(path.as_bytes());
        hash.update(mode.to_be_bytes());
        hash.update(bytes.to_be_bytes());
        hash.update(digest);
    }
    Ok(hex::encode(hash.finalize()))
}

fn workspace_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn comparison_contract_is_static_and_complete() {
        assert_eq!(COMPARISON_RULES.len(), 13);
        assert!(
            COMPARISON_RULES
                .iter()
                .any(|r| r.class == ComparisonClass::ExactBytes)
        );
        assert!(
            COMPARISON_RULES
                .iter()
                .any(|r| r.class == ComparisonClass::RandomizedBoundAndVerified)
        );
        let paths = expected_relative_paths();
        assert_eq!(paths.len(), TOTAL_FILE_COUNT);
        assert_eq!(
            paths.iter().collect::<BTreeSet<_>>().len(),
            TOTAL_FILE_COUNT
        );
        for path in paths {
            comparison_class_for_path(&path).unwrap();
        }
    }

    #[test]
    fn captured_response_fixture_authority_is_explicit_and_strict() {
        let frozen = workspace_root().join(FIXTURE_RELATIVE_DESTINATION);
        assert_eq!(captured_signing_round_fixture_root(None), frozen);

        let staged = tempfile::tempdir().unwrap();
        let selected = captured_signing_round_fixture_root(Some(staged.path().as_os_str().into()));
        assert_eq!(selected, staged.path().join(FIXTURE_RELATIVE_DESTINATION));

        let ordinary = fs::read(
            workspace_root()
                .join(FIXTURE_RELATIVE_DESTINATION)
                .join("testnet/base-ordinary-ironwood/rounds/000-response.cbor"),
        )
        .unwrap();
        assert!(
            verify_captured_signing_round_response_at(
                &selected,
                "base-ordinary-ironwood",
                0,
                &ordinary,
            )
            .is_err()
        );
    }

    #[test]
    fn captured_app_response_uses_original_bound_crypto_verification() {
        let root = workspace_root().join(FIXTURE_RELATIVE_DESTINATION);
        let ordinary =
            fs::read(root.join("testnet/base-ordinary-ironwood/rounds/000-response.cbor")).unwrap();
        let receipt = verify_captured_signing_round_response_at(
            &root,
            "base-ordinary-ironwood",
            0,
            &ordinary,
        )
        .unwrap();
        assert_eq!(receipt.child_count, 1);
        assert_eq!(receipt.signature_count, 1);

        fn signature_start(bytes: &[u8]) -> usize {
            let response = SigningRoundResponse::decode(bytes).unwrap();
            let signature = &response.children()[0].response().signatures[0].signature;
            let offsets = bytes
                .windows(signature.len())
                .enumerate()
                .filter_map(|(index, bytes)| (bytes == signature).then_some(index))
                .collect::<Vec<_>>();
            assert_eq!(offsets.len(), 1);
            offsets[0]
        }
        let ordinary_signature_start = signature_start(&ordinary);
        let mut wrong_signature = ordinary.clone();
        wrong_signature[ordinary_signature_start..ordinary_signature_start + 64].fill(0);
        assert!(
            verify_captured_signing_round_response_at(
                &root,
                "base-ordinary-ironwood",
                0,
                &wrong_signature,
            )
            .is_err()
        );

        let mut bit_flipped_signature = ordinary.clone();
        bit_flipped_signature[ordinary_signature_start + 63] ^= 1;
        assert!(
            verify_captured_signing_round_response_at(
                &root,
                "base-ordinary-ironwood",
                0,
                &bit_flipped_signature,
            )
            .is_err()
        );

        let linked_round_zero = fs::read(
            root.join("testnet/base-owned-transparent-two-round/rounds/000-response.cbor"),
        )
        .unwrap();
        assert!(
            verify_captured_signing_round_response_at(
                &root,
                "base-ordinary-ironwood",
                0,
                &linked_round_zero,
            )
            .is_err()
        );
        assert!(
            verify_captured_signing_round_response_at(
                &root,
                "base-owned-transparent-two-round",
                1,
                &linked_round_zero,
            )
            .is_err()
        );
        let request =
            fs::read(root.join("testnet/base-ordinary-ironwood/rounds/000-request.cbor")).unwrap();
        assert!(
            verify_captured_signing_round_response_at(
                &root,
                "base-ordinary-ironwood",
                0,
                &request,
            )
            .is_err()
        );
        assert!(verify_captured_signing_round_response_at(&root, "unknown", 0, &ordinary).is_err());

        for round_index in 0..2 {
            let hidden = fs::read(root.join(format!(
                "testnet/nfkd-hidden-owned-transparent-two-round/rounds/{round_index:03}-response.cbor"
            )))
            .unwrap();
            let receipt = verify_captured_signing_round_response_at(
                &root,
                "nfkd-hidden-owned-transparent-two-round",
                round_index,
                &hidden,
            )
            .unwrap();
            assert_eq!(receipt.round_index, round_index);
            assert_eq!(receipt.child_count, 1);
            assert_eq!(receipt.signature_count, 1);

            let hidden_signature_start = signature_start(&hidden);
            let mut corrupt = hidden.clone();
            corrupt[hidden_signature_start + 63] ^= 1;
            assert!(
                verify_captured_signing_round_response_at(
                    &root,
                    "nfkd-hidden-owned-transparent-two-round",
                    round_index,
                    &corrupt,
                )
                .is_err()
            );
            assert!(
                verify_captured_signing_round_response_at(
                    &root,
                    "base-owned-transparent-two-round",
                    round_index,
                    &hidden,
                )
                .is_err()
            );
            let base_response = fs::read(root.join(format!(
                "testnet/base-owned-transparent-two-round/rounds/{round_index:03}-response.cbor"
            )))
            .unwrap();
            assert!(
                verify_captured_signing_round_response_at(
                    &root,
                    "nfkd-hidden-owned-transparent-two-round",
                    round_index,
                    &base_response,
                )
                .is_err()
            );
        }
    }
}
