//! Packages current-account projections of accepted public signing-round captures.
//! Replay a coordinated stage or pin one shared capture for this host build.

use std::{
    collections::BTreeMap,
    env, fs,
    path::{Path, PathBuf},
    process::ExitCode,
};

use anyhow::{Context, Result, bail, ensure};
use serde_json::json;
use sha2::{Digest as _, Sha256};
use vizor_vault_protocol::{
    Message, MessageKind, QrFrameEncoder,
    signing_round::{SigningRoundRequest, SigningRoundRequestReassembler},
};
use vizor_vault_test_host::signing_round_verification_fixture::app_capture_for_packaging;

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
    let faults = args.next().map(PathBuf::from);
    ensure!(
        args.next().is_none(),
        "expected destination and optional signer fault directory"
    );
    ensure!(!destination.try_exists()?, "destination already exists");
    if let Some(path) = &faults {
        ensure!(
            path.parent() == destination.parent() && path != &destination && !path.try_exists()?,
            "expected an absent sibling for signer faults"
        );
    }
    let parent = destination.parent().context("destination has no parent")?;
    fs::create_dir_all(parent).context("create destination parent")?;
    let stage = parent.join(format!(".signing-round-app-e2e-{}", std::process::id()));
    ensure!(fs::symlink_metadata(&stage).is_err(), "staging path exists");
    fs::create_dir(&stage).context("create staging directory")?;
    let result = (|| {
        let root = app_capture_for_packaging()?;
        let output = stage.join("package");
        fs::create_dir(&output)?;
        package(&root, &output, &checksum_inventory(&root)?)?;
        if let Some(path) = &faults {
            let controls = stage.join("controls");
            signer_faults(&root, &controls)?;
            fs::rename(&controls, path)?;
        }
        fs::rename(&output, &destination).context("publish fixture directory")
    })();
    fs::remove_dir_all(&stage)?;
    result
}

fn signer_faults(root: &Path, output: &Path) -> Result<()> {
    use vizor_vault_protocol::{
        NetworkId, signing_round::SigningRoundRequestReceiveStatus as Status,
    };
    // package() has replayed all eight cases, including the alternate identity and network.
    let ordinary = "testnet/base-ordinary-ironwood";
    let load = |case: &str| fs::read(root.join(case).join("rounds/000-request.pb"));
    let valid = load(ordinary)?;
    let selected = SigningRoundRequest::decode(&valid)?;
    ensure!(selected.network() == NetworkId::Testnet);
    let malformed = valid.clone();
    let mut cases = Vec::new();
    for (name, payload, expected) in [
        ("valid-current-request", valid, "accepted"),
        (
            "wrong-account-request",
            load("testnet/nfkd-hidden-owned-transparent-two-round")?,
            "binding_mismatch",
        ),
        (
            "wrong-network-request",
            load("mainnet/base-ordinary-ironwood")?,
            "network_mismatch",
        ),
        ("malformed-envelope", malformed, "invalid_input"),
    ] {
        let mut encoder = QrFrameEncoder::from_encoded_message(
            MessageKind::RoundRequest,
            &payload,
            FRAGMENT_BYTES,
        )?;
        let count = encoder.fragment_count();
        ensure!(
            (2..=vizor_vault_protocol::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize)
                .contains(&count)
        );
        let mut frames = Vec::new();
        let mut replay = SigningRoundRequestReassembler::new();
        for index in 0..count {
            let mut frame = encoder.next_frame()?;
            if name == "malformed-envelope" && index + 1 == count {
                *frame.last_mut().context("empty frame")? ^= 1;
            }
            ensure!(frame.len() <= vizor_vault_protocol::MAX_QR_FRAME_BYTES);
            let result = replay.receive(&frame, std::time::Duration::from_millis(index as u64));
            frames.push(frame);
            if index + 1 != count {
                ensure!(matches!(result?, Status::Pending { .. }));
                continue;
            }
            let outcome = match result {
                Ok(Status::Complete(request)) => {
                    ensure!(request.encode()? == payload);
                    if request.network() != selected.network() {
                        "network_mismatch"
                    } else if request.account_commitment() != selected.account_commitment() {
                        "binding_mismatch"
                    } else {
                        "accepted"
                    }
                }
                Err(vizor_vault_protocol::Error::InvalidQrFrame) => "invalid_input",
                Err(_) => bail!("unexpected {name} refusal"),
                _ => bail!("unexpected {name} terminal state"),
            };
            ensure!(
                outcome == expected,
                "unexpected signer control admission for {name}"
            );
        }
        let dir = output.join("signer").join(name);
        fs::create_dir_all(&dir)?;
        let encoded = serde_json::to_vec(&frames)?;
        fs::write(dir.join("frames.json"), &encoded)?;
        fs::write(dir.join("payload.pb"), &payload)?;
        cases.push(json!({
            "name": name, "expectation": expected, "kind": MessageKind::RoundRequest as u8,
            "wireType": if expected == "invalid_input" { "raw-envelope" } else { "SigningRoundRequest" },
            "payloadBytes": payload.len(), "payloadSha256": sha256(&payload),
            "frameCount": count, "maximumFrameBytes": frames.iter().map(|frame|frame.len()).max(),
            "framesJsonBytes": encoded.len(), "framesSha256": sha256(&encoded),
        }));
    }
    fs::write(
        output.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.signer-fault-fixtures.v1", "synthetic": true, "publicTestMaterialOnly": true,
            "requestKind": MessageKind::RoundRequest as u8,
            "responseKind": MessageKind::RoundResponse as u8,
            "fragmentDataBytes": FRAGMENT_BYTES, "cases": cases,
        }))?,
    )?;
    Ok(())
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
        result.len() == vizor_vault_test_host::signing_round_verification_fixture::SHA_ENTRY_COUNT,
        "accepted fixture inventory changed"
    );
    Ok(result)
}

fn package(root: &Path, output: &Path, expected: &BTreeMap<String, String>) -> Result<()> {
    let mut descriptors = Vec::new();
    for (case, round_count) in CASES {
        let relative = format!("testnet/{case}");
        let projected =
            vizor_vault_test_host::signing_round_verification_fixture::load_captured_case(
                root, case,
            )?;
        ensure!(
            projected.rounds.len() == *round_count,
            "projected round count"
        );
        let target = output.join(case);
        fs::create_dir(&target)?;
        for name in ["account-export.pb", "case.json"] {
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
                "account-export.pb" => &projected.account_export,
                "case.json" => &projected.case_json,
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
                "request.pb",
                "response.pb",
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
                    "request.pb" => &current.request,
                    "response.pb" => &current.response,
                    "review.json" => &current.review,
                    "projection.json" => &current.projection,
                    _ => unreachable!("closed projected round file set"),
                };
                let path = rounds.join(format!("{round:03}-{suffix}"));
                fs::write(&path, current)?;
                *descriptors.last_mut().context("checked round descriptor")? =
                    descriptor(output, &path)?;
            }
            let request_bytes = fs::read(rounds.join(format!("{round:03}-request.pb")))?;
            let request = SigningRoundRequest::decode(&request_bytes)
                .context("decode accepted signing-round request")?;
            let mut encoder = QrFrameEncoder::for_signing_round_request(&request, FRAGMENT_BYTES)
                .context("encode signing-round request frames")?;
            let frames = (0..encoder.fragment_count())
                .map(|_| encoder.next_frame().context("encode request fragment"))
                .collect::<Result<Vec<_>>>()?;
            ensure!(
                frames.len() <= 70
                    && frames
                        .iter()
                        .all(|frame| frame.len() <= vizor_vault_protocol::MAX_QR_FRAME_BYTES),
                "request frame bounds"
            );
            let frames_path = rounds.join(format!("{round:03}-request-frames.json"));
            let frame_bytes = serde_json::to_vec(&json!({
                "schema": "vault.signing-round-app-e2e-frames.v1",
                "message": "SigningRoundRequest",
                "kind": MessageKind::RoundRequest as u8,
                "fragmentDataBytes": FRAGMENT_BYTES,
                "frames": &frames,
            }))?;
            fs::write(&frames_path, [&frame_bytes[..], b"\n"].concat())?;
            descriptors.push(descriptor(output, &frames_path)?);

            let mut replay = SigningRoundRequestReassembler::new();
            let mut completed = None;
            for (index, frame) in frames.iter().enumerate() {
                use vizor_vault_protocol::signing_round::SigningRoundRequestReceiveStatus as Status;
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
    descriptors.extend(vizor_vault_test_host::governance_app_fixture::package(
        output,
    )?);
    for &(case, destination) in vizor_vault_test_host::sapling_signing_measurement::APP_CASES {
        descriptors.extend(
            vizor_vault_test_host::sapling_signing_measurement::package_app_case(
                output,
                case,
                destination,
            )?,
        );
    }
    let (request, response, _) = vizor_vault_test_host::pq_wallet::pq16_fixture()?;
    let rounds = output.join("pq16/rounds");
    fs::create_dir_all(&rounds)?;
    let mut encoder = QrFrameEncoder::for_signing_round_request(&request, FRAGMENT_BYTES)?;
    let frames = (0..encoder.fragment_count())
        .map(|_| encoder.next_frame())
        .collect::<Result<Vec<_>, _>>()?;
    let manifest = serde_json::to_vec(&json!({
        "schema":"vault.signing-round-app-e2e-frames.v1", "message":"SigningRoundRequest",
        "kind":MessageKind::RoundRequest as u8,"fragmentDataBytes":FRAGMENT_BYTES, "frames":frames
    }))?;
    let request_bytes = request.encode()?;
    let response_bytes = response.encode()?;
    for (name, bytes) in [
        ("request.pb", request_bytes.as_slice()),
        ("response.pb", response_bytes.as_slice()),
        ("request-frames.json", manifest.as_slice()),
    ] {
        let path = rounds.join(format!("000-{name}"));
        fs::write(&path, bytes)?;
        descriptors.push(descriptor(output, &path)?);
    }
    let account_path = output.join("pq16/account-export.pb");
    fs::copy(
        output.join("base-ordinary-ironwood/account-export.pb"),
        &account_path,
    )?;
    descriptors.push(descriptor(output, &account_path)?);
    annotate_native_account_exports(output, &mut descriptors)?;
    descriptors.sort_by(|left, right| left["path"].as_str().cmp(&right["path"].as_str()));
    let index = output.join("index.json");
    fs::write(
        &index,
        [
            serde_json::to_vec_pretty(&json!({
                "schema": "vault.signing-round-app-e2e-fixtures.v1",
                "network": "testnet",
                "kinds": {
                    "account": MessageKind::Account as u8,
                    "roundRequest": MessageKind::RoundRequest as u8,
                    "roundResponse": MessageKind::RoundResponse as u8,
                },
                "cases": CASES.iter().map(|(name, rounds)| json!({"case": name, "roundCount": rounds}))
                    .chain(vizor_vault_test_host::governance_app_fixture::CASES.iter().map(|(name, _)| json!({"case": name, "roundCount": 1})))
                    .chain(vizor_vault_test_host::sapling_signing_measurement::APP_CASES.iter().map(|(case, _)| json!({"case": case, "roundCount": 1})))
                    .chain(std::iter::once(json!({"case":"pq16", "roundCount":1})))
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
        .map(|(case, _)| format!("{case}/account-export.pb"))
        .chain(
            vizor_vault_test_host::governance_app_fixture::CASES
                .iter()
                .map(|(case, _)| format!("{case}/account-export.pb")),
        )
        .chain(
            vizor_vault_test_host::sapling_signing_measurement::APP_CASES
                .iter()
                .map(|(case, _)| format!("{case}/account-export.pb")),
        )
        .chain(std::iter::once(String::from("pq16/account-export.pb")))
        .collect::<std::collections::BTreeSet<_>>();
    let mut annotated_paths = std::collections::BTreeSet::new();

    for entry in descriptors.iter_mut() {
        let relative = entry["path"].as_str().context("fixture descriptor path")?;
        if !relative.ends_with("/account-export.pb") {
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
    let message = Message::decode_for_kind(MessageKind::Account, source)
        .context("decode packaged account export")?;
    ensure!(
        matches!(&message, Message::AccountExport(account)
            if account.display_name.is_none() && account.pq_keys.is_none()),
        "packaged fixture must contain only account identity; runtime names are checked separately"
    );
    ensure!(
        message.encode_zeroizing()?.as_slice() == source,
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
#[path = "package_signing_round_app_e2e/tests.rs"]
mod tests;
