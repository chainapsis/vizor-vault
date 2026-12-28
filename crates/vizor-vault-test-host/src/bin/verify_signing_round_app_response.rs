//! Verifies decoded application response QR frames against accepted originals.

use std::{env, fs::File, io::Read, path::Path, process::ExitCode, time::Duration};

use anyhow::{Context, Result, bail, ensure};
use vizor_vault_protocol::{
    MAX_QR_FRAME_BYTES, MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST,
    MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS,
    signing_limits::ORDINARY_RESPONSE,
    signing_round::{SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus},
};
use vizor_vault_test_host::signing_round_verification_fixture::{
    CapturedSigningRoundVerification, verify_captured_signing_round_response,
};

/// Host input size cap. Charge decoded frames separately using frame_cost.
const MAX_FRAMES_JSON_BYTES: usize = MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST
    + MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS * 4
    + 2;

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
    let case = arguments
        .next()
        .context("usage: verify_signing_round_app_response <case> <round> <decoded-frames.json>")?
        .into_string()
        .map_err(|_| anyhow::anyhow!("case is not UTF-8"))?;
    let round = arguments
        .next()
        .context("usage: verify_signing_round_app_response <case> <round> <decoded-frames.json>")?
        .into_string()
        .map_err(|_| anyhow::anyhow!("round is not UTF-8"))?
        .parse::<u32>()
        .context("round is not an unsigned integer")?;
    let frames_path = arguments
        .next()
        .context("usage: verify_signing_round_app_response <case> <round> <decoded-frames.json>")?;
    ensure!(
        arguments.next().is_none(),
        "usage: verify_signing_round_app_response <case> <round> <decoded-frames.json>"
    );
    let frames = read_frames(Path::new(&frames_path))?;
    let receipt = verify_frames(
        &case,
        round,
        &frames,
        verify_captured_signing_round_response,
    )?;
    println!("{}", serde_json::to_string(&receipt)?);
    Ok(())
}

fn read_frames(path: &Path) -> Result<Vec<zeroize::Zeroizing<Vec<u8>>>> {
    let mut bytes = zeroize::Zeroizing::new(Vec::new());
    File::open(path)?
        .take(u64::try_from(MAX_FRAMES_JSON_BYTES)?.saturating_add(1))
        .read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() <= MAX_FRAMES_JSON_BYTES,
        "decoded frames JSON is too large"
    );
    serde_json::from_slice(&bytes).map_err(|_| anyhow::anyhow!("invalid decoded frames JSON"))
}

/// Applies the app intake bounds before any frame reaches the reassembler.
fn check_frame_bounds(frames: &[zeroize::Zeroizing<Vec<u8>>]) -> Result<()> {
    ensure!(
        frames.len() <= ORDINARY_RESPONSE.frames,
        "decoded response has too many frames"
    );
    let mut cumulative = 0usize;
    for frame in frames {
        ensure!(
            frame.len() <= MAX_QR_FRAME_BYTES,
            "decoded frame is too large"
        );
        cumulative = cumulative
            .checked_add(vizor_vault_protocol::frame_cost(frame.len()))
            .context("decoded frame cost overflow")?;
        ensure!(
            cumulative <= MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_QR_COST,
            "decoded frame cost exceeds the cumulative limit"
        );
    }
    Ok(())
}

fn verify_pq16(
    round: u32,
    frames: &[zeroize::Zeroizing<Vec<u8>>],
) -> Result<CapturedSigningRoundVerification> {
    use sha2::{Digest as _, Sha256};
    ensure!(
        round == 0 && frames.len() == 142,
        "expected the full PQ16 primary cycle"
    );
    ensure!(
        frames
            .iter()
            .enumerate()
            .all(|(i, frame)| frame.len() <= MAX_QR_FRAME_BYTES
                && vizor_vault_protocol::is_primary_frame(
                    frame,
                    vizor_vault_protocol::MessageKind::RoundResponse,
                    i,
                    frames.len()
                )),
        "expected ordered PQ16 primary fragments"
    );
    let mut decoder = SigningRoundResponseReassembler::for_pending_untimed(true);
    for (index, frame) in frames.iter().enumerate() {
        match decoder.receive(frame, Duration::from_millis(index as u64))? {
            SigningRoundResponseReceiveStatus::Pending { .. } => continue,
            SigningRoundResponseReceiveStatus::Complete(response) if index + 1 == frames.len() => {
                let (request, expected, unsigned) =
                    vizor_vault_test_host::pq_wallet::pq16_fixture()?;
                response.verify_binding(&request, expected.aggregate_review_hash())?;
                ensure!(
                    *response == expected && response.children()[0].signatures().len() == 16,
                    "PQ16 signature mismatch"
                );
                let signatures = response.children()[0]
                    .signatures()
                    .iter()
                    .map(|s| (s.action_index, s.signature.as_ref()))
                    .collect::<Vec<_>>();
                unsigned.complete(&signatures)?;
                let bytes = response.encode()?;
                ensure!(
                    bytes.len() == expected.encode()?.len(),
                    "PQ16 response length changed"
                );
                return Ok(CapturedSigningRoundVerification {
                    case: "pq16".to_owned(),
                    round_index: round,
                    response_sha256: format!("{:x}", Sha256::digest(bytes.as_slice())),
                    child_count: 1,
                    signature_count: 16,
                });
            }
            _ => bail!("unexpected PQ16 frame sequence"),
        }
    }
    bail!("incomplete PQ16 response")
}

fn verify_frames(
    case: &str,
    round: u32,
    frames: &[zeroize::Zeroizing<Vec<u8>>],
    verify_capture: impl FnOnce(&str, u32, &[u8]) -> Result<CapturedSigningRoundVerification>,
) -> Result<CapturedSigningRoundVerification> {
    ensure!(!frames.is_empty(), "decoded response frames are empty");
    if case == "pq16" {
        return verify_pq16(round, frames);
    }
    check_frame_bounds(frames)?;
    let mut reassembler = SigningRoundResponseReassembler::new();
    let mut response = None;
    for (index, frame) in frames.iter().enumerate() {
        match reassembler.receive(frame, Duration::from_millis(index as u64))? {
            SigningRoundResponseReceiveStatus::Pending { .. } => {
                ensure!(
                    index + 1 < frames.len(),
                    "response remained pending after final frame"
                );
            }
            SigningRoundResponseReceiveStatus::Duplicate { .. } => {
                bail!("decoded response frames contain a duplicate")
            }
            SigningRoundResponseReceiveStatus::Complete(value) => {
                ensure!(
                    index + 1 == frames.len(),
                    "response completed before final frame"
                );
                ensure!(
                    response.replace(*value).is_none(),
                    "response completed twice"
                );
            }
        }
    }
    let response = response.context("decoded response frames did not complete")?;
    let canonical = response.encode_sensitive()?;
    if let Some((_, destination)) = vizor_vault_test_host::sapling_signing_measurement::APP_CASES
        .iter()
        .find(|(name, _)| *name == case)
    {
        ensure!(round == 0, "Sapling app fixture has one round");
        return vizor_vault_test_host::sapling_signing_measurement::verify_public_case_response(
            destination,
            &canonical,
        );
    }
    if vizor_vault_test_host::governance_app_fixture::CASES
        .iter()
        .any(|(name, _)| *name == case)
    {
        ensure!(round == 0, "voting app fixture has one round");
        vizor_vault_test_host::governance_app_fixture::verify_response(case, &canonical)
    } else {
        verify_capture(case, round, &canonical)
    }
}

#[cfg(test)]
#[path = "verify_signing_round_app_response/tests.rs"]
mod tests;
