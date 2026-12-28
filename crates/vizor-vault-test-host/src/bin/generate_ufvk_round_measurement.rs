use std::{env, path::PathBuf, process::ExitCode};

use anyhow::{Context, Result, ensure};
use vizor_vault_protocol::NetworkId;
use vizor_vault_test_host::ufvk_round_measurement::{
    generate, read_private_account_export, write_measurement,
};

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
    let account = PathBuf::from(arguments.next().context("usage: generate_ufvk_round_measurement <private-account-file> mainnet <absent-output-directory>")?);
    let network = arguments.next().context("usage: generate_ufvk_round_measurement <private-account-file> mainnet <absent-output-directory>")?
        .into_string().map_err(|_| anyhow::anyhow!("network is not UTF-8"))?;
    ensure!(network == "mainnet", "measurement CLI accepts mainnet only");
    let destination = PathBuf::from(arguments.next().context("usage: generate_ufvk_round_measurement <private-account-file> mainnet <absent-output-directory>")?);
    ensure!(
        arguments.next().is_none(),
        "usage: generate_ufvk_round_measurement <private-account-file> mainnet <absent-output-directory>"
    );
    let pairing = read_private_account_export(&account, NetworkId::Mainnet)?;
    let measurement = generate(pairing)?;
    write_measurement(&measurement, &destination)?;
    println!("measurement written");
    Ok(())
}
