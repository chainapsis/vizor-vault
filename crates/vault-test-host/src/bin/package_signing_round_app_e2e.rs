//! Packages current-account projections of accepted public signing-round captures.
//! Frozen source bytes are checked before any account-dependent wrapper changes.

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
    Message, UrFragmentEncoder, UrMessageType,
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
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/signing-round-v1")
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
    ensure!(
        result.len() == vault_test_host::signing_round_verification_fixture::SHA_ENTRY_COUNT,
        "accepted fixture inventory changed"
    );
    Ok(result)
}

fn package(root: &Path, output: &Path, expected: &BTreeMap<String, String>) -> Result<()> {
    let mut descriptors = Vec::new();
    for (case, round_count) in CASES {
        let relative = format!("testnet/{case}");
        let projected =
            vault_test_host::signing_round_verification_fixture::load_captured_case(root, case)?;
        ensure!(
            projected.rounds.len() == *round_count,
            "projected round count"
        );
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
            let current = match name {
                "account-export.cbor" => &projected.account_export,
                "case.json" => &projected.case_json,
                "manifest.cbor" => &projected.manifest,
                _ => unreachable!("closed projected case file set"),
            };
            fs::write(target.join(name), current)?;
            *descriptors.last_mut().context("checked case descriptor")? =
                descriptor(output, &target.join(name))?;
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
                let current = &projected.rounds[round];
                let current = match suffix {
                    "request.cbor" => &current.request,
                    "response.cbor" => &current.response,
                    "review.json" => &current.review,
                    "projection.json" => &current.projection,
                    _ => unreachable!("closed projected round file set"),
                };
                let path = rounds.join(format!("{round:03}-{suffix}"));
                fs::write(&path, current)?;
                *descriptors.last_mut().context("checked round descriptor")? =
                    descriptor(output, &path)?;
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
                "schema": "vault.signing-round-app-e2e-frames.v1",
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
    for &(case, destination) in vault_test_host::sapling_signing_measurement::APP_CASES {
        descriptors.extend(
            vault_test_host::sapling_signing_measurement::package_app_case(
                output,
                case,
                destination,
            )?,
        );
    }
    annotate_native_account_exports(output, &mut descriptors)?;
    descriptors.sort_by(|left, right| left["path"].as_str().cmp(&right["path"].as_str()));
    let index = output.join("index.json");
    fs::write(
        &index,
        [
            serde_json::to_vec_pretty(&json!({
                "schema": "vault.signing-round-app-e2e-fixtures.v1",
                "network": "testnet",
                "urTypes": {
                    "account": UrMessageType::Account.as_str(),
                    "roundRequest": UrMessageType::RoundRequest.as_str(),
                    "roundResponse": UrMessageType::RoundResponse.as_str(),
                },
                "cases": CASES.iter().map(|(name, rounds)| json!({"case": name, "roundCount": rounds}))
                    .chain(vault_test_host::governance_app_fixture::CASES.iter().map(|(name, _)| json!({"case": name, "roundCount": 1})))
                    .chain(vault_test_host::sapling_signing_measurement::APP_CASES.iter().map(|(case, _)| json!({"case": case, "roundCount": 1})))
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
        .chain(
            vault_test_host::sapling_signing_measurement::APP_CASES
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
    let message = Message::decode_for_ur_type(UrMessageType::Account.as_str(), source)
        .context("decode packaged account export")?;
    ensure!(
        matches!(&message, Message::AccountExport(account)
            if account.display_name.is_none() && account.pq_keys.is_none()),
        "packaged fixture must contain only account identity; runtime names are checked separately"
    );
    ensure!(
        message.encode()? == source,
        "packaged account bytes changed"
    );
    Ok(source.to_vec())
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
    fn packaged_native_accounts_preserve_canonical_bytes() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/signing-round-v1");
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
            CASES.len() + vault_test_host::governance_app_fixture::CASES.len() + 2
        );
        let ordinary_account = fs::read(
            output
                .path()
                .join("base-ordinary-ironwood/account-export.cbor"),
        )
        .unwrap();
        for relative in [
            "base-owned-sapling-ironwood/account-export.cbor",
            "base-external-sapling-ironwood/account-export.cbor",
        ] {
            assert!(account_paths.contains(&relative));
            assert_eq!(
                fs::read(output.path().join(relative)).unwrap(),
                ordinary_account
            );
        }
        for relative in account_paths {
            let bytes = fs::read(output.path().join(relative)).unwrap();
            let Message::AccountExport(account) =
                Message::decode_for_ur_type(UrMessageType::Account.as_str(), &bytes).unwrap()
            else {
                panic!("account fixture decoded as another message type")
            };
            vault_core::signing_account::SigningAccountContext::from_account_export(&account)
                .unwrap();
            assert_eq!(Message::AccountExport(account).encode().unwrap(), bytes);
        }
    }
}
