//! Verifies decoded application response QR frames against accepted originals.

use std::{env, fs::File, io::Read, path::Path, process::ExitCode, time::Duration};

use anyhow::{Context, Result, bail, ensure};
use vault_protocol::{
    MAX_CUMULATIVE_UR_BYTES, MAX_FRAGMENT_COUNT, MAX_INGEST_ATTEMPTS, MAX_UR_FRAGMENT_BYTES,
    signing_round::{SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus},
};
use vault_test_host::signing_round_verification_fixture::{
    CapturedSigningRoundVerification, verify_captured_signing_round_response,
};

/// The frames JSON may hold at most the cumulative UR bytes plus quoting and separators.
const MAX_FRAMES_JSON_BYTES: usize = MAX_CUMULATIVE_UR_BYTES + MAX_INGEST_ATTEMPTS * 4 + 2;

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

fn read_frames(path: &Path) -> Result<Vec<String>> {
    let mut bytes = Vec::new();
    File::open(path)?
        .take(u64::try_from(MAX_FRAMES_JSON_BYTES)?.saturating_add(1))
        .read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() <= MAX_FRAMES_JSON_BYTES,
        "decoded frames JSON is too large"
    );
    serde_json::from_slice(&bytes).context("parse decoded frames JSON")
}

/// Applies the app intake bounds before any frame reaches the reassembler.
fn check_frame_bounds(frames: &[String]) -> Result<()> {
    ensure!(
        frames.len() <= MAX_FRAGMENT_COUNT as usize,
        "decoded response has too many frames"
    );
    let mut cumulative = 0usize;
    for frame in frames {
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
    }
    Ok(())
}

fn verify_pq3(round: u32, frames: &[String]) -> Result<CapturedSigningRoundVerification> {
    use sha2::{Digest as _, Sha256};
    use vault_protocol::{
        ReassemblyLifetime,
        pq_transparent::{PqTransparentReassembler, PqTransparentReceiveStatus},
    };
    ensure!(
        round == 0 && matches!(frames.len(), 40 | 118),
        "expected the full PQ3 primary or coarser cycle"
    );
    ensure!(
        frames
            .iter()
            .enumerate()
            .all(|(i, frame)| frame.len() <= MAX_UR_FRAGMENT_BYTES
                && frame.starts_with(&format!("ur:vv-pq-response/{}-{}/", i + 1, frames.len()))),
        "expected ordered PQ3 fragments"
    );
    let mut decoder = PqTransparentReassembler::responses(ReassemblyLifetime::Untimed);
    for (index, frame) in frames.iter().enumerate() {
        match decoder.receive(frame, Duration::from_millis(index as u64))? {
            PqTransparentReceiveStatus::Pending { .. } => continue,
            PqTransparentReceiveStatus::Complete(response) if index + 1 == frames.len() => {
                let (request, expected, unsigned) = vault_test_host::pq_wallet::pq3_fixture()?;
                response.verify_binding(&request)?;
                ensure!(
                    response == expected && response.signatures().len() == 3,
                    "PQ3 signature mismatch"
                );
                let signatures = response
                    .signatures()
                    .iter()
                    .map(|s| (s.input_index(), s.signature()))
                    .collect::<Vec<_>>();
                unsigned.complete(&signatures)?;
                let bytes = response.encode()?;
                ensure!(bytes.len() == 23_524, "PQ3 response length changed");
                return Ok(CapturedSigningRoundVerification {
                    case: "pq3".to_owned(),
                    round_index: round,
                    response_sha256: format!("{:x}", Sha256::digest(bytes.as_slice())),
                    child_count: 1,
                    signature_count: 3,
                });
            }
            _ => bail!("unexpected PQ3 frame sequence"),
        }
    }
    bail!("incomplete PQ3 response")
}

fn verify_frames(
    case: &str,
    round: u32,
    frames: &[String],
    verify_capture: impl FnOnce(&str, u32, &[u8]) -> Result<CapturedSigningRoundVerification>,
) -> Result<CapturedSigningRoundVerification> {
    ensure!(!frames.is_empty(), "decoded response frames are empty");
    if case == "pq3" {
        return verify_pq3(round, frames);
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
    if let Some((_, destination)) = vault_test_host::sapling_signing_measurement::APP_CASES
        .iter()
        .find(|(name, _)| *name == case)
    {
        ensure!(round == 0, "Sapling app fixture has one round");
        return vault_test_host::sapling_signing_measurement::verify_public_case_response(
            destination,
            &canonical,
        );
    }
    if vault_test_host::governance_app_fixture::CASES
        .iter()
        .any(|(name, _)| *name == case)
    {
        ensure!(round == 0, "voting app fixture has one round");
        vault_test_host::governance_app_fixture::verify_response(case, &canonical)
    } else {
        verify_capture(case, round, &canonical)
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use vault_test_host::signing_round_verification_fixture::{
        InjectedFailure, generate_to_absent_destination, verify_captured_signing_round_response_at,
    };

    use vault_protocol::{UrFragmentEncoder, signing_round::SigningRoundResponse};

    use super::*;

    #[test]
    fn pq3_display_cycle_verifies_original_and_rejects_partial_capture() {
        let (request, response, unsigned) = vault_test_host::pq_wallet::pq3_fixture().unwrap();
        let count = UrFragmentEncoder::for_pq_transparent_request(&request, 200)
            .unwrap()
            .fragment_count();
        assert_eq!((count, unsigned.fee), (7, 150_000));
        for (piece, count) in [(600, 40), (200, 118)] {
            let mut encoder =
                UrFragmentEncoder::for_pq_transparent_response(&response, piece).unwrap();
            let frames = (0..encoder.fragment_count())
                .map(|_| encoder.next_fragment().unwrap())
                .collect::<Vec<_>>();
            assert_eq!(frames.len(), count);
            let check = |frames: &[String]| {
                verify_frames("pq3", 0, frames, |_, _, _| panic!("ordinary verifier"))
            };
            assert!(check(&frames[..count - 1]).is_err());
            assert_eq!(check(&frames).unwrap().signature_count, 3);
            let mut duplicated = frames;
            duplicated[1] = duplicated[0].clone();
            assert!(check(&duplicated).is_err());
        }
    }

    #[test]
    fn decoded_frames_reassemble_before_original_bound_verification() {
        // Use the same current authority as the app packager. The checked-in
        // corpus predates independent requests and cannot be decoded directly.
        let stage = tempfile::tempdir().unwrap();
        let root = stage.path().join("capture");
        generate_to_absent_destination(&root, InjectedFailure::None).unwrap();
        let verify = |frames: &[String]| {
            verify_frames("base-ordinary-ironwood", 0, frames, |case, round, bytes| {
                verify_captured_signing_round_response_at(&root, case, round, bytes)
            })
        };
        let bytes =
            fs::read(root.join("testnet/base-ordinary-ironwood/rounds/000-response.cbor")).unwrap();
        let response = SigningRoundResponse::decode(&bytes).unwrap();
        let mut encoder = UrFragmentEncoder::for_signing_round_response(&response, 400).unwrap();
        let frames = (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect::<Vec<_>>();
        let receipt = verify(&frames).unwrap();
        assert_eq!(receipt.signature_count, 1);

        let mut duplicate = frames.clone();
        duplicate.insert(1, duplicate[0].clone());
        assert!(verify(&duplicate).is_err());
    }

    #[test]
    fn oversized_input_is_rejected_before_parsing_or_reassembly() {
        let temp = tempfile::tempdir().unwrap();
        let oversized = temp.path().join("frames.json");
        fs::write(&oversized, vec![b' '; MAX_FRAMES_JSON_BYTES + 1]).unwrap();
        assert!(
            read_frames(&oversized)
                .unwrap_err()
                .to_string()
                .contains("too large")
        );

        let too_many =
            vec![String::from("ur:vv-round-response/x"); MAX_FRAGMENT_COUNT as usize + 1];
        assert!(check_frame_bounds(&too_many).is_err());
        let too_long = vec!["x".repeat(MAX_UR_FRAGMENT_BYTES + 1)];
        assert!(check_frame_bounds(&too_long).is_err());
    }
}
