//! Decodes one bounded primary signing-round QR cycle into canonical PROTOBUF.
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
use vizor_vault_core::AccountContext;
use vizor_vault_protocol::{
    MAX_CUMULATIVE_QR_COST, MAX_FRAGMENT_COUNT, MAX_QR_FRAME_BYTES,
    MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST, MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS, Message,
    MessageKind, QrReassembler, ReceiveStatus,
    signing_limits::ORDINARY_RESPONSE,
    signing_round::{
        SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
        SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus,
    },
};

const USAGE: &str = "usage: decode_signing_round_app_qr <account|request|response> <decoded-frames.json> <fresh-output.pb>";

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

    fn primary_limits(self) -> (usize, usize) {
        match self {
            Kind::Account => (MAX_FRAGMENT_COUNT as usize, MAX_CUMULATIVE_QR_COST),
            Kind::Request => (
                MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize,
                MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST,
            ),
            Kind::Response => (
                ORDINARY_RESPONSE.frames,
                MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST,
            ),
        }
    }

    fn max_json_bytes(self) -> usize {
        let (parts, max_cost) = self.primary_limits();
        // Keep the host file cap independent of the actual frame charges.
        // Compact integer arrays require at most four characters per octet.
        max_cost + parts * 4 + 2
    }

    fn message_kind(self) -> MessageKind {
        match self {
            Self::Account => MessageKind::Account,
            Self::Request => MessageKind::RoundRequest,
            Self::Response => MessageKind::RoundResponse,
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
    let frames = read_frames(kind, Path::new(&frames_path))?;
    let canonical = decode_to_path(kind, &frames, &output)?;
    println!(
        "{}",
        serde_json::to_string(&json!({
            "kind": kind.message_kind() as u8,
            "bytes": canonical.len(),
            "frameCount": frames.len(),
            "sha256": format!("{:x}", Sha256::digest(&canonical)),
            "verification": "transport-only",
        }))?
    );
    Ok(())
}

fn read_frames(kind: Kind, path: &Path) -> Result<Vec<zeroize::Zeroizing<Vec<u8>>>> {
    let json = read_bounded(path, kind.max_json_bytes())?;
    serde_json::from_slice(&json).map_err(|_| anyhow::anyhow!("invalid decoded frames JSON"))
}

fn read_bounded(path: &Path, limit: usize) -> Result<zeroize::Zeroizing<Vec<u8>>> {
    let mut bytes = zeroize::Zeroizing::new(Vec::new());
    File::open(path)?
        .take(u64::try_from(limit)?.saturating_add(1))
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= limit, "decoded frames JSON is too large");
    Ok(bytes)
}

fn decode_primary_cycle(
    kind: Kind,
    frames: &[zeroize::Zeroizing<Vec<u8>>],
) -> Result<zeroize::Zeroizing<Vec<u8>>> {
    validate_primary_cycle(kind, frames)?;
    match kind {
        Kind::Account => decode_account(frames),
        Kind::Request => decode_request(frames).map(zeroize::Zeroizing::new),
        Kind::Response => decode_response(frames).map(zeroize::Zeroizing::new),
    }
}

fn decode_account(frames: &[zeroize::Zeroizing<Vec<u8>>]) -> Result<zeroize::Zeroizing<Vec<u8>>> {
    let mut reassembler = QrReassembler::new_for(MessageKind::Account);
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
        .encode_zeroizing()
        .context("encode canonical account export")
}

fn decode_to_path(
    kind: Kind,
    frames: &[zeroize::Zeroizing<Vec<u8>>],
    output: &Path,
) -> Result<zeroize::Zeroizing<Vec<u8>>> {
    let canonical = decode_primary_cycle(kind, frames)?;
    write_new(output, &canonical)?;
    Ok(canonical)
}

fn validate_primary_cycle(kind: Kind, frames: &[zeroize::Zeroizing<Vec<u8>>]) -> Result<()> {
    ensure!(!frames.is_empty(), "decoded frames are empty");
    let (parts, max_cost) = kind.primary_limits();
    ensure!(
        frames.len() <= parts,
        "decoded primary cycle has too many frames"
    );
    let mut cumulative = 0usize;
    for (index, frame) in frames.iter().enumerate() {
        ensure!(
            frame.len() <= MAX_QR_FRAME_BYTES,
            "decoded frame is too large"
        );
        cumulative = cumulative
            .checked_add(vizor_vault_protocol::frame_cost(frame.len()))
            .context("decoded frame cost overflow")?;
        ensure!(
            cumulative <= max_cost,
            "decoded frame cost exceeds the cumulative limit"
        );
        ensure!(
            vizor_vault_protocol::is_primary_frame(frame, kind.message_kind(), index, frames.len()),
            "expected an ordered primary frame"
        );
    }
    Ok(())
}

fn decode_request(frames: &[zeroize::Zeroizing<Vec<u8>>]) -> Result<Vec<u8>> {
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

fn decode_response(frames: &[zeroize::Zeroizing<Vec<u8>>]) -> Result<Vec<u8>> {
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
        .context("create fresh canonical PROTOBUF output")?;
    if let Err(error) = file.write_all(bytes).and_then(|_| file.flush()) {
        drop(file);
        let _ = fs::remove_file(path);
        return Err(error).context("write canonical PROTOBUF output");
    }
    Ok(())
}

#[cfg(test)]
#[path = "decode_signing_round_app_qr/tests.rs"]
mod tests;
