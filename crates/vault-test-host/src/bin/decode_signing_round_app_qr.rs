//! Decodes one bounded primary signing-round QR cycle into canonical CBOR.
//!
//! This is transport tooling only. Completion does not verify signatures,
//! original PCZT facts, prefix continuity, or signing authority.

use std::{
    env,
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
    process::ExitCode,
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use serde_json::json;
use sha2::{Digest as _, Sha256};
use vault_core::AccountContext;
use vault_protocol::{
    MAX_CUMULATIVE_UR_BYTES, MAX_FRAGMENT_COUNT, MAX_INGEST_ATTEMPTS, MAX_UR_FRAGMENT_BYTES,
    Message, ReceiveStatus, UrMessageType, UrReassembler,
    signing_round::{
        SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
        SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus,
    },
};

const USAGE: &str = "usage: decode_signing_round_app_qr <account|request|response> <decoded-frames.json> <fresh-output.cbor>";
const MAX_FRAMES_JSON_BYTES: usize = MAX_CUMULATIVE_UR_BYTES + MAX_INGEST_ATTEMPTS * 4 + 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Kind {
    Account,
    Request,
    Response,
}

impl Kind {
    fn parse(value: &str) -> Result<Self> {
        match value {
            "account" => Ok(Self::Account),
            "request" => Ok(Self::Request),
            "response" => Ok(Self::Response),
            _ => bail!(USAGE),
        }
    }

    const fn label(self) -> &'static str {
        match self {
            Self::Account => "account",
            Self::Request => "request",
            Self::Response => "response",
        }
    }

    fn ur_type(self) -> UrMessageType {
        match self {
            Self::Account => UrMessageType::Account,
            Self::Request => UrMessageType::RoundRequest,
            Self::Response => UrMessageType::RoundResponse,
        }
    }
}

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
    let mut arguments = env::args_os().skip(1);
    let kind = arguments
        .next()
        .context(USAGE)?
        .into_string()
        .map_err(|_| anyhow::anyhow!(USAGE))?;
    let frames_path = arguments.next().context(USAGE)?;
    let output = PathBuf::from(arguments.next().context(USAGE)?);
    ensure!(arguments.next().is_none(), USAGE);

    let kind = Kind::parse(&kind)?;
    let frames = read_frames(Path::new(&frames_path))?;
    let canonical = decode_to_path(kind, &frames, &output)?;
    println!(
        "{}",
        serde_json::to_string(&json!({
            "kind": kind.label(),
            "urType": kind.ur_type().as_str(),
            "bytes": canonical.len(),
            "frameCount": frames.len(),
            "sha256": format!("{:x}", Sha256::digest(&canonical)),
            "verification": "transport-only",
        }))?
    );
    Ok(())
}

fn read_frames(path: &Path) -> Result<Vec<String>> {
    let json = read_bounded(path, MAX_FRAMES_JSON_BYTES)?;
    serde_json::from_slice(&json).context("parse decoded frames JSON")
}

fn read_bounded(path: &Path, limit: usize) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    File::open(path)?
        .take(u64::try_from(limit)?.saturating_add(1))
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= limit, "decoded frames JSON is too large");
    Ok(bytes)
}

fn decode_primary_cycle(kind: Kind, frames: &[String]) -> Result<Vec<u8>> {
    validate_primary_cycle(kind, frames)?;
    match kind {
        Kind::Account => decode_account(frames),
        Kind::Request => decode_request(frames),
        Kind::Response => decode_response(frames),
    }
}

fn decode_account(frames: &[String]) -> Result<Vec<u8>> {
    let mut reassembler = UrReassembler::new_for(UrMessageType::Account);
    let mut complete = None;
    for (index, frame) in frames.iter().enumerate() {
        match reassembler.receive(frame, Duration::from_millis(u64::try_from(index)?))? {
            ReceiveStatus::Incomplete { .. } => ensure!(
                index + 1 < frames.len(),
                "account remained pending after the final frame"
            ),
            ReceiveStatus::Duplicate { .. } => {
                bail!("decoded account frames contain a duplicate")
            }
            ReceiveStatus::Complete(message) => {
                ensure!(
                    index + 1 == frames.len(),
                    "account completed before the final frame"
                );
                let Message::AccountExport(pairing) = message else {
                    bail!("decoded frames are not an account export")
                };
                AccountContext::from_account_export(&pairing)
                    .context("validate canonical account context")?;
                ensure!(
                    complete.replace(pairing).is_none(),
                    "account completed twice"
                );
            }
        }
    }
    Message::AccountExport(complete.context("decoded account frames did not complete")?)
        .encode()
        .context("encode canonical account export")
}

fn decode_to_path(kind: Kind, frames: &[String], output: &Path) -> Result<Vec<u8>> {
    let canonical = decode_primary_cycle(kind, frames)?;
    write_new(output, &canonical)?;
    Ok(canonical)
}

fn validate_primary_cycle(kind: Kind, frames: &[String]) -> Result<()> {
    ensure!(!frames.is_empty(), "decoded frames are empty");
    ensure!(
        frames.len() <= MAX_FRAGMENT_COUNT as usize,
        "decoded primary cycle has too many frames"
    );
    let mut cumulative = 0usize;
    for (index, frame) in frames.iter().enumerate() {
        ensure!(
            frame.len() <= MAX_UR_FRAGMENT_BYTES,
            "decoded frame is too large"
        );
        cumulative = cumulative
            .checked_add(frame.len())
            .context("decoded frame byte count overflow")?;
        ensure!(
            cumulative <= MAX_CUMULATIVE_UR_BYTES,
            "decoded frame bytes exceed the cumulative limit"
        );
        let prefix = format!("ur:{}/", kind.ur_type().as_str());
        ensure!(
            frame.starts_with(&prefix),
            "decoded frame has the wrong UR type"
        );
        let suffix = &frame[prefix.len()..];
        if frames.len() == 1 {
            ensure!(
                !suffix.contains('/'),
                "single-part frame has multipart metadata"
            );
            ensure!(!suffix.is_empty(), "single-part frame payload is empty");
        } else {
            let (metadata, payload) = suffix
                .split_once('/')
                .context("multipart frame metadata is missing")?;
            ensure!(
                !payload.is_empty() && !payload.contains('/'),
                "invalid multipart payload"
            );
            let (sequence, count) = metadata
                .split_once('-')
                .context("multipart sequence metadata is missing")?;
            let expected_sequence = index + 1;
            ensure!(
                sequence == expected_sequence.to_string(),
                "decoded frames are not one ordered primary cycle"
            );
            ensure!(
                count == frames.len().to_string(),
                "decoded frame count does not match the primary cycle"
            );
        }
    }
    Ok(())
}

fn decode_request(frames: &[String]) -> Result<Vec<u8>> {
    let mut reassembler = SigningRoundRequestReassembler::new();
    let mut complete = None;
    for (index, frame) in frames.iter().enumerate() {
        match reassembler.receive(frame, Duration::from_millis(u64::try_from(index)?))? {
            SigningRoundRequestReceiveStatus::Pending { .. } => ensure!(
                index + 1 < frames.len(),
                "request remained pending after the final frame"
            ),
            SigningRoundRequestReceiveStatus::Duplicate { .. } => {
                bail!("decoded request frames contain a duplicate")
            }
            SigningRoundRequestReceiveStatus::Complete(value) => {
                ensure!(
                    index + 1 == frames.len(),
                    "request completed before the final frame"
                );
                ensure!(
                    complete.replace(*value).is_none(),
                    "request completed twice"
                );
            }
        }
    }
    complete
        .context("decoded request frames did not complete")?
        .encode()
        .context("encode canonical signing-round request")
}

fn decode_response(frames: &[String]) -> Result<Vec<u8>> {
    let mut reassembler = SigningRoundResponseReassembler::new();
    let mut complete = None;
    for (index, frame) in frames.iter().enumerate() {
        match reassembler.receive(frame, Duration::from_millis(u64::try_from(index)?))? {
            SigningRoundResponseReceiveStatus::Pending { .. } => ensure!(
                index + 1 < frames.len(),
                "response remained pending after the final frame"
            ),
            SigningRoundResponseReceiveStatus::Duplicate { .. } => {
                bail!("decoded response frames contain a duplicate")
            }
            SigningRoundResponseReceiveStatus::Complete(value) => {
                ensure!(
                    index + 1 == frames.len(),
                    "response completed before the final frame"
                );
                ensure!(
                    complete.replace(*value).is_none(),
                    "response completed twice"
                );
            }
        }
    }
    complete
        .context("decoded response frames did not complete")?
        .encode()
        .context("encode canonical signing-round response")
}

fn write_new(path: &Path, bytes: &[u8]) -> Result<()> {
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .context("create fresh canonical CBOR output")?;
    if let Err(error) = file.write_all(bytes).and_then(|_| file.flush()) {
        drop(file);
        let _ = fs::remove_file(path);
        return Err(error).context("write canonical CBOR output");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_protocol::{
        UrFragmentEncoder,
        signing_round::{SigningRoundRequest, SigningRoundResponse},
    };

    fn case_fixture(case: &str, name: &str) -> Vec<u8> {
        let root = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../vault-core/tests/fixtures/signing-round-v1");
        let projected =
            vault_test_host::signing_round_verification_fixture::load_captured_case(&root, case)
                .unwrap();
        match name {
            "account-export.cbor" => projected.account_export,
            "rounds/000-request.cbor" => projected.rounds[0].request.clone(),
            "rounds/000-response.cbor" => projected.rounds[0].response.clone(),
            _ => panic!("unsupported public decoder fixture"),
        }
    }

    fn fixture(name: &str) -> Vec<u8> {
        case_fixture("base-ordinary-ironwood", &format!("rounds/{name}"))
    }

    fn account_frames(case: &str) -> Vec<String> {
        let message = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::Account.as_str(),
            &case_fixture(case, "account-export.cbor"),
        )
        .unwrap();
        let mut encoder = UrFragmentEncoder::new(&message, 200).unwrap();
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect()
    }

    fn request_frames() -> Vec<String> {
        let request = SigningRoundRequest::decode(&fixture("000-request.cbor")).unwrap();
        let mut encoder = UrFragmentEncoder::for_signing_round_request(&request, 200).unwrap();
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect()
    }

    fn response_frames() -> Vec<String> {
        let response = SigningRoundResponse::decode(&fixture("000-response.cbor")).unwrap();
        let mut encoder = UrFragmentEncoder::for_signing_round_response(&response, 200).unwrap();
        (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect()
    }

    #[test]
    fn actual_accepted_account_request_and_response_round_trip_to_fresh_canonical_outputs() {
        let directory = tempfile::tempdir().unwrap();
        for (kind, frames, expected_name, output_name) in [
            (
                Kind::Request,
                request_frames(),
                "000-request.cbor",
                "request.cbor",
            ),
            (
                Kind::Response,
                response_frames(),
                "000-response.cbor",
                "response.cbor",
            ),
        ] {
            let canonical = decode_primary_cycle(kind, &frames).unwrap();
            assert_eq!(canonical, fixture(expected_name));
            let output = directory.path().join(output_name);
            decode_to_path(kind, &frames, &output).unwrap();
            assert_eq!(fs::read(output).unwrap(), fixture(expected_name));
        }

        for case in [
            "base-ordinary-ironwood",
            "nfkd-hidden-owned-transparent-two-round",
        ] {
            let frames = account_frames(case);
            let expected = case_fixture(case, "account-export.cbor");
            assert_eq!(
                decode_primary_cycle(Kind::Account, &frames).unwrap(),
                expected
            );
            let output = directory.path().join(format!("{case}-account.cbor"));
            decode_to_path(Kind::Account, &frames, &output).unwrap();
            assert_eq!(fs::read(output).unwrap(), expected);
        }
    }

    #[test]
    fn invalid_cycles_never_publish_and_existing_outputs_are_not_overwritten() {
        let valid_request = request_frames();
        let valid_response = response_frames();
        let valid_account = account_frames("base-ordinary-ironwood");
        let mut duplicate = valid_request.clone();
        duplicate.insert(1, duplicate[0].clone());
        let mut incomplete = valid_request.clone();
        incomplete.pop();
        let mut trailing = valid_request.clone();
        trailing.push(valid_request[0].clone());
        let cases = [
            (Kind::Request, duplicate),
            (Kind::Request, incomplete),
            (Kind::Request, trailing),
            (Kind::Request, valid_response),
            (Kind::Request, valid_account.clone()),
            (Kind::Account, valid_request.clone()),
            (Kind::Response, valid_request.clone()),
            (Kind::Response, vec!["not-a-ur-frame".to_owned()]),
        ];
        let directory = tempfile::tempdir().unwrap();
        for (index, (kind, frames)) in cases.into_iter().enumerate() {
            let output = directory.path().join(format!("invalid-{index}.cbor"));
            assert!(decode_to_path(kind, &frames, &output).is_err());
            assert!(!output.exists());
        }

        let output = directory.path().join("existing.cbor");
        fs::write(&output, b"sentinel").unwrap();
        let canonical = decode_primary_cycle(Kind::Request, &valid_request).unwrap();
        assert!(write_new(&output, &canonical).is_err());
        assert_eq!(fs::read(output).unwrap(), b"sentinel");

        let malformed = directory.path().join("malformed.json");
        fs::write(&malformed, b"not-json").unwrap();
        assert!(read_frames(&malformed).is_err());
        let oversized = directory.path().join("oversized.json");
        fs::write(&oversized, vec![b' '; MAX_FRAMES_JSON_BYTES + 1]).unwrap();
        assert!(read_frames(&oversized).is_err());
    }
}
