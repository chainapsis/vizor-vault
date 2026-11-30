//! Verifies decoded application response QR frames against accepted originals.

use std::{env, fs, process::ExitCode, time::Duration};

use anyhow::{Context, Result, bail, ensure};
use vault_protocol::signing_round::{
    SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus,
};
use vault_test_host::signing_round_verification_fixture::verify_captured_signing_round_response;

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
    let frames: Vec<String> = serde_json::from_slice(&fs::read(frames_path)?)?;
    let receipt = verify_frames(&case, round, &frames)?;
    println!("{}", serde_json::to_string(&receipt)?);
    Ok(())
}

fn verify_frames(
    case: &str,
    round: u32,
    frames: &[String],
) -> Result<vault_test_host::signing_round_verification_fixture::CapturedSigningRoundVerification> {
    ensure!(!frames.is_empty(), "decoded response frames are empty");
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
        verify_captured_signing_round_response(case, round, &canonical)
    }
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use vault_protocol::{UrFragmentEncoder, signing_round::SigningRoundResponse};

    use super::*;

    #[test]
    fn decoded_frames_reassemble_before_original_bound_verification() {
        let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../..")
            .join("crates/vault-core/tests/fixtures/signing-round-v1");
        let bytes =
            fs::read(root.join("testnet/base-ordinary-ironwood/rounds/000-response.cbor")).unwrap();
        let response = SigningRoundResponse::decode(&bytes).unwrap();
        let mut encoder = UrFragmentEncoder::for_signing_round_response(&response, 400).unwrap();
        let frames = (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect::<Vec<_>>();
        let receipt = verify_frames("base-ordinary-ironwood", 0, &frames).unwrap();
        assert_eq!(receipt.signature_count, 1);

        let mut duplicate = frames.clone();
        duplicate.insert(1, duplicate[0].clone());
        assert!(verify_frames("base-ordinary-ironwood", 0, &duplicate).is_err());
    }
}
