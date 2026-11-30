//! One-shot protocol-v1 public fixture staging.
//!
//! The command writes only to a fresh destination. It deliberately keeps the
//! pre-v1 fixture reader in the host-only transition binary and never links it
//! into the protocol or signer crates.

#[path = "support/public_wire_inputs.rs"]
mod public_wire_inputs;

use std::{
    fs,
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

use anyhow::{Context, Result, bail, ensure};
use serde_json::json;
use sha2::{Digest, Sha256};
use vault_test_host::signing_round_verification_fixture::{
    FIXTURE_RELATIVE_DESTINATION, InjectedFailure, generate_to_absent_destination,
};

const NATIVE_MULTIPLE_RECIPIENT: &str =
    "crates/vault-mobile/test-fixtures/multiple-recipient-native-vault";
const NATIVE_INDEPENDENT_BATCH: &str =
    "crates/vault-mobile/test-fixtures/independent-batch-native-vault";
const NATIVE_CORPUS: &str = "fixtures/native-producer-roundtrip";
const NATIVE_VAULT: &str = "fixtures/native-vault";
const NATIVE_IMMEDIATE: &str = "fixtures/native-immediate-producer";
const APPROVED_SCHEDULE: &str = "fixtures/approved-schedule-producer";
const GOVERNANCE_BIP39: &str = "crates/vault-core/tests/fixtures/governance-bip39-v1";
const GOVERNANCE_RAW: &str = "crates/vault-core/tests/fixtures/governance-v3";
const INDEPENDENT_BATCH: &str = "fixtures/independent-batch";
const TRANSPARENT_OPERATIONS: &str = "fixtures/transparent-operations";
const TRANSPARENT_TEX_OPERATIONS: &str = "fixtures/transparent-tex-operations";
const ONE_TIME_DIRECTORY: &str = "crates/vault-mobile/test-fixtures";
const ONE_TIME_STEM: &str = "one-time-mixed-request";
const RUNTIME_INPUTS: &str = "runtime-inputs";
const NATIVE_PRODUCER_PROFILES: [&str; 3] = ["maximum-no-change", "ordinary", "self-payment"];
const NATIVE_CORPUS_CASES: [&str; 6] = [
    "testnet-maximum-no-change",
    "testnet-ordinary",
    "testnet-self-payment",
    "mainnet-maximum-no-change",
    "mainnet-ordinary",
    "mainnet-self-payment",
];
const NATIVE_IMMEDIATE_CASES: [&str; 4] = [
    "test-immediate-3",
    "test-immediate-17",
    "main-immediate-3",
    "main-immediate-17",
];

fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let source_root = existing_absolute(PathBuf::from(args.next().context(
        "usage: generate_protocol_v1_fixtures <workspace-source> <fresh-destination>",
    )?))?;
    let destination = absolute(PathBuf::from(args.next().context(
        "usage: generate_protocol_v1_fixtures <workspace-source> <fresh-destination>",
    )?))?;
    let binding_base = match args.next() {
        None => None,
        Some(flag) => {
            ensure!(
                flag == "--binding-vectors-from",
                "unknown fixture generation option"
            );
            Some(existing_absolute(PathBuf::from(
                args.next().context("existing verified fixture corpus")?,
            ))?)
        }
    };
    ensure!(
        args.next().is_none(),
        "unexpected fixture generation argument"
    );
    ensure!(
        source_root.join("Cargo.toml").is_file()
            && source_root.join("crates/vault-protocol").is_dir(),
        "workspace source is not a Vault source tree"
    );
    ensure!(!destination.exists(), "destination already exists");

    let parent = destination.parent().context("fixture destination parent")?;
    fs::create_dir_all(parent)?;
    let stage = parent.join(format!(
        ".protocol-v1-fixtures-stage-{}",
        std::process::id()
    ));
    ensure!(!stage.exists(), "fixture staging path already exists");
    let inputs = parent.join(format!(".protocol-public-inputs-{}", std::process::id()));
    ensure!(!inputs.exists(), "public input staging path already exists");

    let result = (|| {
        if let Some(base) = binding_base.as_ref() {
            extend_binding_vectors(&source_root, base, &stage)?;
            write_root_manifest(&stage)?;
            return publish_without_replacement(&stage, &destination);
        }
        public_wire_inputs::stage(&source_root, &inputs)?;
        stage_existing_public_families(&source_root, &inputs, &stage)?;
        public_wire_inputs::stage_ordinary_negative_vectors(&stage)?;
        stage_generated_families(&source_root, &stage)?;
        stage_binding_vectors(&source_root, &stage)?;
        stage_one_time_requests(&source_root, &stage)?;
        stage_retained_transparent_rounds(&source_root, &inputs, &stage)?;
        run_host_producer(
            &source_root,
            "companion-account-vectors",
            &[],
            &stage.join("fixtures/companion-account/vectors.json"),
        )?;
        stage_runtime_inputs(&source_root, &stage)?;
        stage_derived_wire_fixtures(&stage)?;
        write_root_manifest(&stage)?;
        publish_without_replacement(&stage, &destination)
    })();
    if result.is_err() && stage.exists() {
        fs::remove_dir_all(&stage).context("remove failed protocol-v1 fixture stage")?;
    }
    // The public inputs are a temporary copy of the source fixtures; never keep them.
    if inputs.exists() {
        fs::remove_dir_all(&inputs).context("remove protocol-v1 public input copy")?;
    }
    result
}

fn stage_existing_public_families(source_root: &Path, inputs: &Path, stage: &Path) -> Result<()> {
    let status = Command::new("cargo")
        .current_dir(source_root)
        .env("VAULT_PROTOCOL_V1_STAGED_ROOT", stage)
        .args([
            "run",
            "--locked",
            "--offline",
            "-p",
            "vault-test-host",
            "--bin",
            "stage_protocol_v1_source_fixtures",
            "--",
        ])
        .arg(inputs)
        .arg(stage)
        .stdin(Stdio::null())
        .status()
        .context("run host-only pre-v1 fixture transition")?;
    ensure!(status.success(), "pre-v1 fixture transition failed");
    Ok(())
}

fn stage_generated_families(source_root: &Path, stage: &Path) -> Result<()> {
    vault_test_host::vault_fixture::write_fixture(&stage.join(NATIVE_VAULT))
        .context("generate native Vault fixture")?;
    vault_test_host::vault_fixture::write_network_fixture(
        &stage.join("fixtures/native-vault-v2/mainnet"),
        vault_protocol::NetworkId::Mainnet,
    )
    .context("generate native Mainnet Vault fixture")?;
    generate_to_absent_destination(
        &stage.join(FIXTURE_RELATIVE_DESTINATION),
        InjectedFailure::None,
    )
    .context("generate signing-round fixtures")?;
    fs::create_dir_all(
        stage
            .join(NATIVE_MULTIPLE_RECIPIENT)
            .parent()
            .context("native mobile fixture parent")?,
    )?;
    vault_test_host::native_vault_multiple_recipient_fixture::write_public_native_vault_fixture(
        &stage.join(NATIVE_MULTIPLE_RECIPIENT),
    )
    .context("generate native multiple-recipient fixture")?;
    vault_test_host::native_vault_independent_batch_fixture::write_public_native_vault_batch_fixture(
        &stage.join(NATIVE_INDEPENDENT_BATCH),
    )
    .context("generate native independent-batch fixture")?;
    vault_test_host::independent_batch_fixture::write_public_vectors(
        &stage.join(INDEPENDENT_BATCH),
    )
    .context("generate independent-batch fixture")?;

    // Guard against accidentally staging the removed linked-TEX wire family.
    ensure!(
        !stage
            .join("crates/vault-mobile/test-fixtures/linked-tex-native-vault")
            .exists(),
        "removed linked-TEX wire fixture was staged"
    );
    ensure!(
        source_root == workspace_root()?,
        "generator source root changed"
    );
    Ok(())
}

/// Extends test vectors and restores recorded adversarial mutations, preserving
/// all captured positive QR/PCZT bytes.
fn extend_binding_vectors(source: &Path, base: &Path, stage: &Path) -> Result<()> {
    use std::path::Component;
    let manifest_bytes = fs::read(base.join("protocol-v1-manifest.json"))?;
    let manifest: serde_json::Value = serde_json::from_slice(&manifest_bytes)?;
    ensure!(
        manifest["protocolNamespace"] == vault_protocol::PROTOCOL_NAMESPACE,
        "current corpus namespace required"
    );
    let files = manifest["files"]
        .as_array()
        .context("existing corpus inventory")?;
    fs::create_dir(stage)?;
    for entry in files {
        let relative = entry["path"].as_str().context("existing corpus path")?;
        ensure!(
            Path::new(relative)
                .components()
                .all(|v| matches!(v, Component::Normal(_))),
            "plain existing corpus path"
        );
        let path = base.join(relative);
        ensure!(
            path.is_file() && !path.is_symlink(),
            "regular existing corpus file"
        );
        let bytes = fs::read(path)?;
        ensure!(
            bytes.len() as u64 == entry["bytes"].as_u64().context("existing corpus size")?,
            "existing corpus size mismatch"
        );
        ensure!(
            hex::encode(Sha256::digest(&bytes))
                == entry["sha256"].as_str().context("existing corpus hash")?,
            "existing corpus hash mismatch"
        );
        let target = stage.join(relative);
        fs::create_dir_all(target.parent().context("existing corpus parent")?)?;
        fs::write(target, bytes)?;
    }
    stage_binding_vectors(source, stage)?;
    let mainnet = stage.join("fixtures/native-vault-v2/mainnet");
    let generated_mainnet = !mainnet.exists();
    if generated_mainnet {
        vault_test_host::vault_fixture::write_network_fixture(
            &mainnet,
            vault_protocol::NetworkId::Mainnet,
        )
        .context("generate missing public Mainnet family")?;
    }
    for entry in files {
        let path = stage.join(entry["path"].as_str().unwrap());
        let bytes = fs::read(path)?;
        ensure!(
            hex::encode(Sha256::digest(&bytes)) == entry["sha256"].as_str().unwrap(),
            "binding extension changed captured input bytes"
        );
    }
    let repaired_negative_paths = public_wire_inputs::stage_ordinary_negative_vectors(stage)?;
    stage_derived_wire_fixtures(stage)?;
    fs::write(
        stage.join("binding-vector-extension.json"),
        serde_json::to_vec_pretty(&json!({
            "schema":"vizor.binding-vector-extension.v1", "baseManifestSha256":hex::encode(Sha256::digest(&manifest_bytes)),
            "baseFiles":files.len(),
            "allBaseEntriesByteIdenticalBeforeNegativeRepair":true,
            "repairedNegativePaths":repaired_negative_paths,
            "positiveQrAndPcztBytesPreserved":true,
            "generatedMissingMainnetFamily":generated_mainnet,
            "nativeRuntimeAndPreviousBindingVectorsRegenerated":false,
            "producer":"generate_protocol_v1_fixtures --binding-vectors-from"
        }))?,
    )?;
    Ok(())
}

/// Publish the live readers' derived copies from the same frozen producer data.
/// This must not build another PCZT, proof or signature.
fn stage_derived_wire_fixtures(stage: &Path) -> Result<()> {
    let source_parts = stage.join("runtime-inputs/source-part-boundary");
    let mut copied = Vec::new();
    for name in [
        "at-source-limit/frames.json",
        "expected-review-oracle.json",
        "manifest.json",
        "over-source-limit/frames.json",
        "recovery-request/frames.json",
        "request.cbor",
    ] {
        let relative = format!("fixtures/source-part-boundary/{name}");
        let target = stage.join(&relative);
        ensure!(!target.exists(), "fresh source-part fixture required");
        fs::create_dir_all(target.parent().context("source-part fixture parent")?)?;
        fs::copy(source_parts.join(name), target)?;
        copied.push(relative);
    }
    let native = stage.join(NATIVE_VAULT);
    let frames = native.join("request-frames.json");
    ensure!(!frames.exists(), "fresh native request frames required");
    fs::copy(stage.join("runtime-inputs/request-qr/frames.json"), &frames)?;
    copied.push(format!("{NATIVE_VAULT}/request-frames.json"));
    let receive = native.join("receive-addresses.json");
    ensure!(!receive.exists(), "fresh native receive fixture required");
    fs::write(
        &receive,
        vault_test_host::receive_fixture::fixture_for_network(
            vault_protocol::NetworkId::Testnet,
            &fs::read(native.join("account-export.cbor"))?,
            &fs::read(native.join("review.json"))?,
        )?,
    )?;
    copied.push(format!("{NATIVE_VAULT}/receive-addresses.json"));
    let mut files = Vec::new();
    for relative in copied {
        let bytes = fs::read(stage.join(&relative))?;
        files.push(json!({"path":relative,"bytes":bytes.len(),"sha256":hex::encode(Sha256::digest(bytes))}));
    }
    fs::write(
        stage.join("derived-wire-fixture-extension.json"),
        serde_json::to_vec_pretty(&json!({
            "syntheticOnly":true,"newPcztProofOrSignatureProduced":false,
            "sourcePartProducer":"runtime-inputs/source-part-boundary",
            "nativeRequestQrProducer":"runtime-inputs/request-qr/frames.json",
            "retiredNativeDtoFiles":["native-review.json","response-display.cbor","response-display.json"],
            "files":files,
        }))?,
    )?;
    Ok(())
}

fn stage_binding_vectors(source_root: &Path, stage: &Path) -> Result<()> {
    let output = stage.join("fixtures/wire-binding-vectors");
    for (package, target, test) in [
        (
            "vault-protocol",
            "independent_batch",
            "canonical_batch_messages_round_trip_with_frozen_bindings",
        ),
        (
            "vault-core",
            "lib",
            "tests::review_hash_schema_has_a_golden_value",
        ),
        (
            "vault-core",
            "lib",
            "spend_v2::tests::schema_two_review_hash_has_a_golden_value",
        ),
        (
            "vault-core",
            "lib",
            "native_operation::round_fixture_tests::shielded_complete_zero_display_fact_preserves_legacy_round_binding",
        ),
        (
            "vault-core",
            "lib",
            "verified_graph::prefix::tests::current_manifest_binding_vectors_cover_every_captured_shape",
        ),
        (
            "vault-core",
            "lib",
            "verified_graph::prefix::tests::canonical_prefix_binds_complete_manifest_members_and_facts",
        ),
        (
            "vault-core",
            "lib",
            "verified_graph::prefix::tests::actual_transparent_facts_are_included_in_canonical_prefix",
        ),
        (
            "vault-core",
            "lib",
            "operation_prototype::validates_all_actual_approved_schedules_under_the_paired_seed",
        ),
    ] {
        let mut command = Command::new("cargo");
        command
            .current_dir(source_root)
            .env("VAULT_BINDING_VECTOR_EXPORT_DIR", &output)
            .args(["test", "--locked", "--offline", "-p", package]);
        if target == "lib" {
            command.args(["--lib", "--features", "native-vault"]);
        } else {
            command.args(["--test", target]);
        }
        let status = command
            .args([test, "--", "--exact", "--test-threads=1"])
            .stdin(Stdio::null())
            .status()
            .context("generate shared wire binding vectors")?;
        ensure!(
            status.success(),
            "public binding vector producer failed: {test}"
        );
    }
    Ok(())
}

fn stage_one_time_requests(source_root: &Path, stage: &Path) -> Result<()> {
    let output_directory = stage.join(ONE_TIME_DIRECTORY);
    fs::create_dir_all(&output_directory)?;
    let output = output_directory.join(format!("{ONE_TIME_STEM}.cbor"));
    let status = Command::new("cargo")
        .current_dir(source_root)
        .env("VAULT_OTIVK_REQUEST_EXPORT_PATH", &output)
        .args([
            "test",
            "--locked",
            "--offline",
            "-p",
            "vault-core",
            "--lib",
            "--features",
            "native-vault",
            "one_time_spend::tests::native_one_time_round_signs_selected_base_and_hidden_accounts",
            "--",
            "--exact",
        ])
        .stdin(Stdio::null())
        .status()
        .context("generate public one-time signing requests")?;
    ensure!(status.success(), "one-time fixture producer failed");

    let mut files = Vec::new();
    for suffix in ["", ".receive", ".refund"] {
        let name = format!("{ONE_TIME_STEM}{suffix}.cbor");
        let bytes = fs::read(output_directory.join(&name))
            .with_context(|| format!("missing generated {name}"))?;
        files.push(json!({
            "path": name,
            "bytes": bytes.len(),
            "sha256": hex::encode(Sha256::digest(&bytes)),
        }));
    }
    fs::write(
        output_directory.join(format!("{ONE_TIME_STEM}.json")),
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.protocol-v1-one-time-fixtures.v1",
            "synthetic_only": true,
            "funded": false,
            "proven": false,
            "identity": "public BIP39 256-bit entropy-zero vector; Testnet canonical O+T account 0; empty passphrase",
            "metadata_key": vault_protocol::one_time_ivk_key(),
            "files": files,
        }))?,
    )?;
    Ok(())
}

fn stage_retained_transparent_rounds(
    source_root: &Path,
    inputs: &Path,
    stage: &Path,
) -> Result<()> {
    let status = Command::new("cargo")
        .current_dir(source_root)
        .args([
            "run",
            "--locked",
            "--offline",
            "-p",
            "vault-test-host",
            "--bin",
            "stage_protocol_v1_transparent_rounds",
            "--",
        ])
        .arg(inputs)
        .arg(stage)
        .stdin(Stdio::null())
        .status()
        .context("stage retained transparent protocol-v1 rounds")?;
    ensure!(
        status.success(),
        "retained transparent round staging failed"
    );
    Ok(())
}

/// Stage every generated input consumed by the Android and iOS app E2E
/// packaging lanes. These are existing producers and schemas; the coordinated
/// pass only gives them one stable root alongside the protocol fixture data.
fn stage_runtime_inputs(source_root: &Path, stage: &Path) -> Result<()> {
    let runtime = stage.join(RUNTIME_INPUTS);

    for (command, relative) in [
        ("vault-compiled-account-fixture", "compiled-account"),
        ("vault-request-qr-fixture", "request-qr"),
        ("app-fault-fixtures", "app-faults"),
        ("intake-budget-fixtures", "intake-budgets"),
        ("byte-boundary-fixtures", "byte-boundaries"),
        ("source-part-boundary-fixtures", "source-part-boundary"),
    ] {
        run_host_producer(source_root, command, &[], &runtime.join(relative))?;
    }
    let request_qr = runtime.join("request-qr");
    let status = Command::new("swift")
        .current_dir(source_root)
        .arg(source_root.join("scripts/receive-address-qr.swift"))
        .arg(&request_qr)
        .stdin(Stdio::null())
        .status()
        .context("generate receive-address QR decode input")?;
    ensure!(status.success(), "receive-address QR input producer failed");

    for profile in NATIVE_PRODUCER_PROFILES {
        run_host_producer(
            source_root,
            "native-producer-request-qr-fixture",
            &[profile],
            &runtime.join("native-producer-qr").join(profile),
        )?;
    }
    for case in NATIVE_CORPUS_CASES {
        run_host_producer(
            source_root,
            "native-corpus-request-qr-fixture",
            &[case],
            &runtime.join("native-corpus-qr").join(case),
        )?;
    }
    for case in NATIVE_IMMEDIATE_CASES {
        run_host_producer(
            source_root,
            "immediate-corpus-request-qr-fixture",
            &[case],
            &runtime.join("native-immediate-qr").join(case),
        )?;
    }

    let signing_round = runtime.join("signing-round-v1");
    create_parent(&signing_round)?;
    let status = Command::new("cargo")
        .current_dir(source_root)
        .env("VAULT_PROTOCOL_V1_STAGED_ROOT", stage)
        .args([
            "run",
            "--locked",
            "--offline",
            "-p",
            "vault-test-host",
            "--bin",
            "package_signing_round_app_e2e",
            "--",
        ])
        .arg(&signing_round)
        .stdin(Stdio::null())
        .status()
        .context("package signing-round app runtime inputs")?;
    ensure!(status.success(), "signing-round app input producer failed");
    Ok(())
}

fn run_host_producer(
    source_root: &Path,
    command: &str,
    qualifiers: &[&str],
    destination: &Path,
) -> Result<()> {
    create_parent(destination)?;
    let status = Command::new("cargo")
        .current_dir(source_root)
        .env(
            "VAULT_PROTOCOL_V1_STAGED_ROOT",
            destination_ancestor(destination)?,
        )
        .args([
            "run",
            "--locked",
            "--offline",
            "-p",
            "vault-test-host",
            "--",
        ])
        .arg(command)
        .args(qualifiers)
        .arg(destination)
        .stdin(Stdio::null())
        .status()
        .with_context(|| format!("run {command} runtime input producer"))?;
    ensure!(status.success(), "{command} runtime input producer failed");
    Ok(())
}

fn destination_ancestor(destination: &Path) -> Result<&Path> {
    destination
        .ancestors()
        .find(|candidate| candidate.join("fixtures").is_dir())
        .context("locate coordinated fixture stage")
}

fn create_parent(path: &Path) -> Result<()> {
    fs::create_dir_all(path.parent().context("runtime input parent")?)?;
    Ok(())
}

fn write_root_manifest(stage: &Path) -> Result<()> {
    let mut files = Vec::new();
    collect_files(stage, stage, &mut files)?;
    files.sort_by(|left, right| left["path"].as_str().cmp(&right["path"].as_str()));

    fs::write(
        stage.join("protocol-v1-manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.vault-protocol-fixtures.v1",
            "protocolNamespace": vault_protocol::PROTOCOL_NAMESPACE,
            "urTypes": {
                "account": vault_protocol::UrMessageType::Account.as_str(),
                "signRequest": vault_protocol::UrMessageType::SignRequest.as_str(),
                "signResponse": vault_protocol::UrMessageType::SignResponse.as_str(),
                "roundRequest": vault_protocol::UrMessageType::RoundRequest.as_str(),
                "roundResponse": vault_protocol::UrMessageType::RoundResponse.as_str(),
                "batchRequest": vault_protocol::UrMessageType::BatchRequest.as_str(),
                "batchResponse": vault_protocol::UrMessageType::BatchResponse.as_str(),
            },
            "generation": {
                "coordinatedPass": true,
                "freshDestinationRequired": true,
                "syntheticPublicMaterialOnly": true,
                "removedWireFamilies": ["linked-tex", "transparent-operation", "independent-spend-bundle"],
            },
            "families": {
                "nativeProducer": NATIVE_CORPUS,
                "nativeVault": NATIVE_VAULT,
                "nativeImmediate": NATIVE_IMMEDIATE,
                "approvedSchedule": APPROVED_SCHEDULE,
                "governanceBip39": GOVERNANCE_BIP39,
                "governanceRaw": GOVERNANCE_RAW,
                "signingRound": FIXTURE_RELATIVE_DESTINATION,
                "nativeMultipleRecipient": NATIVE_MULTIPLE_RECIPIENT,
                "nativeIndependentBatch": NATIVE_INDEPENDENT_BATCH,
                "independentBatch": INDEPENDENT_BATCH,
                "transparentOperations": TRANSPARENT_OPERATIONS,
                "transparentTexOperations": TRANSPARENT_TEX_OPERATIONS,
                "oneTimeRequests": ONE_TIME_DIRECTORY,
                "runtimeInputs": {
                    "root": RUNTIME_INPUTS,
                    "compiledAccount": format!("{RUNTIME_INPUTS}/compiled-account"),
                    "requestQr": format!("{RUNTIME_INPUTS}/request-qr"),
                    "appFaults": format!("{RUNTIME_INPUTS}/app-faults"),
                    "intakeBudgets": format!("{RUNTIME_INPUTS}/intake-budgets"),
                    "byteBoundaries": format!("{RUNTIME_INPUTS}/byte-boundaries"),
                    "sourcePartBoundary": format!("{RUNTIME_INPUTS}/source-part-boundary"),
                    "nativeProducerQr": format!("{RUNTIME_INPUTS}/native-producer-qr"),
                    "nativeCorpusQr": format!("{RUNTIME_INPUTS}/native-corpus-qr"),
                    "nativeImmediateQr": format!("{RUNTIME_INPUTS}/native-immediate-qr"),
                    "signingRound": format!("{RUNTIME_INPUTS}/signing-round-v1"),
                },
            },
            "files": files,
        }))?,
    )?;
    Ok(())
}

fn collect_files(root: &Path, directory: &Path, files: &mut Vec<serde_json::Value>) -> Result<()> {
    let mut entries = fs::read_dir(directory)?.collect::<std::io::Result<Vec<_>>>()?;
    entries.sort_by_key(|entry| entry.file_name());
    for entry in entries {
        let path = entry.path();
        let metadata = entry.metadata()?;
        if metadata.is_dir() {
            collect_files(root, &path, files)?;
            continue;
        }
        ensure!(
            metadata.is_file(),
            "fixture output contains a non-file entry"
        );
        let relative = path
            .strip_prefix(root)
            .context("fixture path escaped staging root")?;
        let bytes = fs::read(&path)?;
        files.push(json!({
            "path": relative.to_string_lossy().replace('\\', "/"),
            "bytes": bytes.len(),
            "sha256": hex::encode(Sha256::digest(&bytes)),
        }));
    }
    Ok(())
}

fn publish_without_replacement(stage: &Path, destination: &Path) -> Result<()> {
    ensure!(stage.is_dir(), "fixture stage is absent");
    match fs::rename(stage, destination) {
        Ok(()) => Ok(()),
        Err(_error) if destination.exists() => bail!("destination appeared during generation"),
        Err(error) => Err(error).context("publish protocol-v1 fixture tree"),
    }
}

fn workspace_root() -> Result<PathBuf> {
    existing_absolute(Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."))
}

fn absolute(path: PathBuf) -> Result<PathBuf> {
    if path.is_absolute() {
        Ok(path)
    } else {
        Ok(std::env::current_dir()?.join(path))
    }
}

fn existing_absolute(path: PathBuf) -> Result<PathBuf> {
    let path = absolute(path)?;
    fs::canonicalize(&path).with_context(|| format!("resolve {}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn derived_publication_does_not_require_a_retired_native_dto_exporter() {
        let stage = tempfile::tempdir().unwrap();
        let workspace = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
        for name in [
            "at-source-limit/frames.json",
            "expected-review-oracle.json",
            "manifest.json",
            "over-source-limit/frames.json",
            "recovery-request/frames.json",
            "request.cbor",
        ] {
            let destination = stage
                .path()
                .join("runtime-inputs/source-part-boundary")
                .join(name);
            fs::create_dir_all(destination.parent().unwrap()).unwrap();
            fs::copy(
                workspace.join("fixtures/source-part-boundary").join(name),
                destination,
            )
            .unwrap();
        }
        let native = stage.path().join(NATIVE_VAULT);
        fs::create_dir_all(&native).unwrap();
        for name in ["account-export.cbor", "review.json"] {
            fs::copy(workspace.join(NATIVE_VAULT).join(name), native.join(name)).unwrap();
        }
        fs::create_dir_all(stage.path().join("runtime-inputs/request-qr")).unwrap();
        fs::copy(
            workspace.join(NATIVE_VAULT).join("request-frames.json"),
            stage.path().join("runtime-inputs/request-qr/frames.json"),
        )
        .unwrap();
        stage_derived_wire_fixtures(stage.path()).unwrap();
        let extension: serde_json::Value = serde_json::from_slice(
            &fs::read(stage.path().join("derived-wire-fixture-extension.json")).unwrap(),
        )
        .unwrap();
        assert!(extension.get("nativeDtoProducer").is_none());
        assert_eq!(
            extension["retiredNativeDtoFiles"],
            json!([
                "native-review.json",
                "response-display.cbor",
                "response-display.json",
            ])
        );
        let files = extension["files"].as_array().unwrap();
        assert_eq!(files.len(), 8);
        for entry in files {
            let path = entry["path"].as_str().unwrap();
            let bytes = fs::read(stage.path().join(path)).unwrap();
            assert_eq!(entry["bytes"], bytes.len());
            assert_eq!(entry["sha256"], hex::encode(Sha256::digest(bytes)));
        }
        for name in [
            "native-review.json",
            "response-display.cbor",
            "response-display.json",
        ] {
            assert!(!native.join(name).exists());
        }
    }
}
