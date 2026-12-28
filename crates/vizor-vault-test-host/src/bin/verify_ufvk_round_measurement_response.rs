use std::{env, path::PathBuf, process::ExitCode};

use anyhow::{Context, Result, ensure};
use vizor_vault_test_host::ufvk_round_measurement::verify_response_capture;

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
    let root = PathBuf::from(arguments.next().context("usage: verify_ufvk_round_measurement_response <measurement-directory> <target|comparative> <decoded-response-frames.json>")?);
    let shape = arguments.next().context("usage: verify_ufvk_round_measurement_response <measurement-directory> <target|comparative> <decoded-response-frames.json>")?
        .into_string().map_err(|_| anyhow::anyhow!("shape is not UTF-8"))?;
    let frames = PathBuf::from(arguments.next().context("usage: verify_ufvk_round_measurement_response <measurement-directory> <target|comparative> <decoded-response-frames.json>")?);
    ensure!(
        arguments.next().is_none(),
        "usage: verify_ufvk_round_measurement_response <measurement-directory> <target|comparative> <decoded-response-frames.json>"
    );
    let receipt = verify_response_capture(&root, &shape, &frames)?;
    println!("{}", serde_json::to_string(&receipt)?);
    Ok(())
}
