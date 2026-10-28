//! Packages accepted signing-round fixtures for isolated application E2E lanes.

use std::{
    collections::BTreeMap,
    env, fs,
    path::{Path, PathBuf},
    process::ExitCode,
};

use anyhow::{Context, Result, bail, ensure};
use serde_json::json;
use sha2::{Digest as _, Sha256};
use vault_protocol::{
    Message, UrFragmentEncoder, UrMessageType, current_software_version,
    signing_round::{SigningRoundRequest, SigningRoundRequestReassembler},
};

const CASES: &[(&str, usize)] = &[
    ("base-ordinary-ironwood", 1),
    ("base-owned-transparent-two-round", 2),
    ("nfkd-hidden-owned-transparent-two-round", 2),
];
const FRAGMENT_BYTES: usize = 200;

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{error:#}");
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<()> {
    let mut args = env::args_os().skip(1);
    let destination = PathBuf::from(
        args.next()
            .context("usage: package_signing_round_app_e2e <destination>")?,
    );
    ensure!(
        args.next().is_none(),
        "usage: package_signing_round_app_e2e <destination>"
    );
    ensure!(
        fs::symlink_metadata(&destination).is_err(),
        "destination already exists"
    );
    let root = if let Some(stage) = env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT") {
        PathBuf::from(stage)
            .join(vault_test_host::signing_round_verification_fixture::FIXTURE_RELATIVE_DESTINATION)
    } else {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../vault-core/tests/fixtures/signing-round-v1")
    };
    let expected = checksum_inventory(&root)?;
    let parent = destination.parent().context("destination has no parent")?;
    fs::create_dir_all(parent).context("create destination parent")?;
    let stage = parent.join(format!(".signing-round-app-e2e-{}", std::process::id()));
    ensure!(fs::symlink_metadata(&stage).is_err(), "staging path exists");
    fs::create_dir(&stage).context("create staging directory")?;
    let result = package(&root, &stage, &expected).and_then(|_| {
        ensure!(
            fs::symlink_metadata(&destination).is_err(),
            "destination appeared during packaging"
        );
        fs::rename(&stage, &destination).context("publish fixture directory")
    });
    if result.is_err() {
        let _ = fs::remove_dir_all(&stage);
    }
    result
}

fn checksum_inventory(root: &Path) -> Result<BTreeMap<String, String>> {
    let text = fs::read_to_string(root.join("SHA256SUMS")).context("read SHA256SUMS")?;
    let mut result = BTreeMap::new();
    for line in text.lines() {
        let (digest, path) = line.split_once("  ").context("invalid SHA256SUMS line")?;
        ensure!(
            digest.len() == 64 && digest.bytes().all(|byte| byte.is_ascii_hexdigit()),
            "invalid SHA256 digest"
        );
        ensure!(
            result.insert(path.to_owned(), digest.to_owned()).is_none(),
            "duplicate checksum path"
        );
    }
    ensure!(result.len() == 109, "accepted fixture inventory changed");
    Ok(result)
}

fn package(root: &Path, output: &Path, expected: &BTreeMap<String, String>) -> Result<()> {
    let mut descriptors = Vec::new();
    for (case, round_count) in CASES {
        let relative = format!("testnet/{case}");
        let target = output.join(case);
        fs::create_dir(&target)?;
        for name in ["account-export.cbor", "case.json", "manifest.cbor"] {
            copy_checked(
                root,
                output,
                expected,
                &relative,
                name,
                &target.join(name),
                &mut descriptors,
            )?;
        }
        let rounds = target.join("rounds");
        fs::create_dir(&rounds)?;
        for round in 0..*round_count {
            let prefix = format!("rounds/{round:03}");
            for suffix in [
                "request.cbor",
                "response.cbor",
                "review.json",
                "projection.json",
            ] {
                let source_name = format!("{prefix}-{suffix}");
                let destination_name = format!("{round:03}-{suffix}");
                copy_checked(
                    root,
                    output,
                    expected,
                    &relative,
                    &source_name,
                    &rounds.join(destination_name),
                    &mut descriptors,
                )?;
            }
            let request_bytes = fs::read(rounds.join(format!("{round:03}-request.cbor")))?;
            let request = SigningRoundRequest::decode(&request_bytes)
                .context("decode accepted signing-round request")?;
            let mut encoder =
                UrFragmentEncoder::for_signing_round_request(&request, FRAGMENT_BYTES)
                    .context("encode signing-round request frames")?;
            let frames = (0..encoder.fragment_count())
                .map(|_| encoder.next_fragment().context("encode request fragment"))
                .collect::<Result<Vec<_>>>()?;
            ensure!(
                frames.len() <= 70 && frames.iter().all(|frame| frame.len() <= 4096),
                "request frame bounds"
            );
            let frames_path = rounds.join(format!("{round:03}-request-frames.json"));
            let frame_bytes = serde_json::to_vec_pretty(&json!({
                "schema": "seal.signing-round-app-e2e-frames.v1",
                "message": "SigningRoundRequest",
                "urType": UrMessageType::RoundRequest.as_str(),
                "fragmentDataBytes": FRAGMENT_BYTES,
                "frames": &frames,
            }))?;
            fs::write(&frames_path, [&frame_bytes[..], b"\n"].concat())?;
            descriptors.push(descriptor(output, &frames_path)?);

            let mut replay = SigningRoundRequestReassembler::new();
            let mut completed = None;
            for (index, frame) in frames.iter().enumerate() {
                use vault_protocol::signing_round::SigningRoundRequestReceiveStatus as Status;
                match replay.receive(frame, std::time::Duration::from_millis(index as u64))? {
                    Status::Pending { .. } => {}
                    Status::Duplicate { .. } => bail!("primary request frames contain a duplicate"),
                    Status::Complete(value) => completed = Some(*value),
                }
            }
            ensure!(
                completed.as_ref() == Some(&request),
                "request frame replay changed bytes"
            );
        }
    }
    descriptors.extend(vault_test_host::governance_app_fixture::package(output)?);
    annotate_native_account_exports(output, &mut descriptors)?;
    descriptors.sort_by(|left, right| left["path"].as_str().cmp(&right["path"].as_str()));
    let index = output.join("index.json");
    fs::write(
        &index,
        [
            serde_json::to_vec_pretty(&json!({
                "schema": "seal.signing-round-app-e2e-fixtures.v1",
                "network": "testnet",
                "urTypes": {
                    "account": UrMessageType::Account.as_str(),
                    "roundRequest": UrMessageType::RoundRequest.as_str(),
                    "roundResponse": UrMessageType::RoundResponse.as_str(),
                },
                "cases": CASES.iter().map(|(name, rounds)| json!({"case": name, "roundCount": rounds}))
                    .chain(vault_test_host::governance_app_fixture::CASES.iter().map(|(name, _)| json!({"case": name, "roundCount": 1})))
                    .collect::<Vec<_>>(),
                "files": descriptors,
            }))?
            .as_slice(),
            b"\n",
        ]
        .concat(),
    )?;
    Ok(())
}

fn annotate_native_account_exports(
    output: &Path,
    descriptors: &mut [serde_json::Value],
) -> Result<()> {
    let expected_paths = CASES
        .iter()
        .map(|(case, _)| format!("{case}/account-export.cbor"))
        .chain(
            vault_test_host::governance_app_fixture::CASES
                .iter()
                .map(|(case, _)| format!("{case}/account-export.cbor")),
        )
        .collect::<std::collections::BTreeSet<_>>();
    let mut annotated_paths = std::collections::BTreeSet::new();

    for entry in descriptors.iter_mut() {
        let relative = entry["path"].as_str().context("fixture descriptor path")?;
        if !relative.ends_with("/account-export.cbor") {
            continue;
        }
        ensure!(
            expected_paths.contains(relative),
            "unexpected packaged account export: {relative}"
        );
        ensure!(
            annotated_paths.insert(relative.to_owned()),
            "duplicate packaged account export: {relative}"
        );
        let path = output.join(relative);
        let source = fs::read(&path).with_context(|| format!("read {relative}"))?;
        let annotated = annotate_native_account_export(&source)
            .with_context(|| format!("annotate {relative}"))?;
        fs::write(&path, annotated).with_context(|| format!("write {relative}"))?;
        *entry = descriptor(output, &path)?;
    }

    ensure!(
        annotated_paths == expected_paths,
        "packaged account export inventory changed"
    );
    Ok(())
}

fn annotate_native_account_export(source: &[u8]) -> Result<Vec<u8>> {
    let Message::AccountExport(original) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), source)
            .context("decode packaged account export")?
    else {
        bail!("packaged account export decoded as another message type")
    };
    ensure!(
        original.software_version.is_none(),
        "source account export unexpectedly carries software version"
    );

    let annotated = original
        .clone()
        .with_software_version(Some(current_software_version()));
    ensure!(
        original == annotated,
        "account identity changed while annotating"
    );
    ensure!(
        original.display_name == annotated.display_name,
        "account display name changed while annotating"
    );
    let encoded = Message::AccountExport(annotated.clone()).encode()?;
    let Message::AccountExport(round_trip) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), &encoded)?
    else {
        bail!("annotated account export decoded as another message type")
    };
    ensure!(
        round_trip == original
            && round_trip.display_name == original.display_name
            && round_trip.software_version == Some(current_software_version()),
        "annotated account export changed semantic identity"
    );
    ensure!(
        Message::AccountExport(round_trip.with_software_version(None)).encode()? == source,
        "software version was not the only account export change"
    );
    Ok(encoded)
}

fn copy_checked(
    root: &Path,
    output: &Path,
    expected: &BTreeMap<String, String>,
    case: &str,
    name: &str,
    destination: &Path,
    descriptors: &mut Vec<serde_json::Value>,
) -> Result<()> {
    let relative = format!("{case}/{name}");
    let source = root.join(&relative);
    let bytes = fs::read(&source).with_context(|| format!("read {relative}"))?;
    let actual = sha256(&bytes);
    ensure!(
        expected.get(&relative).map(String::as_str) == Some(actual.as_str()),
        "accepted fixture checksum changed: {relative}"
    );
    fs::write(destination, bytes)?;
    descriptors.push(descriptor(output, destination)?);
    Ok(())
}

fn descriptor(root: &Path, path: &Path) -> Result<serde_json::Value> {
    let bytes = fs::read(path)?;
    Ok(json!({
        "path": path.strip_prefix(root)?.to_string_lossy(),
        "bytes": bytes.len(),
        "sha256": sha256(&bytes),
    }))
}

fn sha256(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn packaged_native_accounts_add_only_current_software_version() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../vault-core/tests/fixtures/signing-round-v1");
        let output = tempfile::tempdir().unwrap();
        package(&root, output.path(), &checksum_inventory(&root).unwrap()).unwrap();

        let index: serde_json::Value =
            serde_json::from_slice(&fs::read(output.path().join("index.json")).unwrap()).unwrap();
        let account_paths = index["files"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|entry| entry["path"].as_str())
            .filter(|path| path.ends_with("/account-export.cbor"))
            .collect::<Vec<_>>();
        assert_eq!(
            account_paths.len(),
            CASES.len() + vault_test_host::governance_app_fixture::CASES.len()
        );
        for relative in account_paths {
            let bytes = fs::read(output.path().join(relative)).unwrap();
            let Message::AccountExport(account) =
                Message::decode_for_ur_type(UrMessageType::Account.as_str(), &bytes).unwrap()
            else {
                panic!("account fixture decoded as another message type")
            };
            assert_eq!(account.software_version, Some(current_software_version()));
        }
    }
}
