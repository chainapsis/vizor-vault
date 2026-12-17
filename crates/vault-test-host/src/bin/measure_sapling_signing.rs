//! Fresh-process public-fixture measurement, never an offline-app prover.

use anyhow::{Context, Result, bail};
use std::{env, path::PathBuf};
use vault_protocol::NetworkId;
use vault_test_host::sapling_signing_measurement::{
    Destination, measure_capture_for_branch, measure_capture_upstream,
};

fn main() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    if !(3..=8).contains(&args.len()) {
        bail!(
            "usage: measure_sapling_signing mainnet|testnet sapling|orchard|ironwood|external-ironwood|transparent|owned-transparent|transparent-script-hash spends [verified-params-directory|-] [fresh-public-capture-directory|-] [nu6.3|nu7] [v5|v6|-] [owned|upstream]"
        );
    }
    let network = match args[0].as_str() {
        "mainnet" => NetworkId::Mainnet,
        "testnet" => NetworkId::Testnet,
        _ => bail!("network"),
    };
    let destination = match args[1].as_str() {
        "sapling" => Destination::Sapling,
        "orchard" => Destination::Orchard,
        "ironwood" => Destination::Ironwood,
        "external-ironwood" => Destination::ExternalIronwood,
        "transparent" => Destination::Transparent,
        "owned-transparent" => Destination::OwnedTransparent,
        "transparent-script-hash" => Destination::TransparentScriptHash,
        _ => bail!("destination"),
    };
    let spends = args[2].parse().context("spend count")?;
    let params = args.get(3).filter(|p| p.as_str() != "-").map(PathBuf::from);
    let capture = args.get(4).filter(|p| p.as_str() != "-").map(PathBuf::from);
    let branch = match args.get(5).map(String::as_str).unwrap_or("nu6.3") {
        "nu6.3" => vault_core::SupportedConsensusBranch::Nu6_3,
        "nu7" => vault_core::SupportedConsensusBranch::Nu7,
        _ => bail!("consensus branch"),
    };
    let version = match args.get(6).map(String::as_str) {
        None | Some("-") => None,
        Some("v5") => Some(zcash_primitives::transaction::TxVersion::V5),
        Some("v6") => Some(zcash_primitives::transaction::TxVersion::V6),
        _ => bail!("transaction version"),
    };
    let mut result = match args.get(7).map(String::as_str).unwrap_or("owned") {
        "owned" => measure_capture_for_branch(
            network,
            spends,
            destination,
            branch,
            version,
            params.as_deref(),
            capture.as_deref(),
        )?,
        "upstream" if version.is_none() => measure_capture_upstream(
            network,
            spends,
            destination,
            branch,
            params.as_deref(),
            capture.as_deref(),
        )?,
        _ => bail!("padding"),
    };
    let mut usage = std::mem::MaybeUninit::<libc::rusage>::zeroed();
    // SAFETY: usage is aligned writable storage for exactly one rusage; the
    // synchronous call retains no pointer. Read it only after successful init.
    let status = unsafe { libc::getrusage(libc::RUSAGE_SELF, usage.as_mut_ptr()) };
    anyhow::ensure!(status == 0, "host process accounting failed");
    // SAFETY: getrusage returned zero and initialized the whole rusage object.
    let maximum = unsafe { usage.assume_init() }.ru_maxrss as u64;
    result["processRssHighWaterBytes"] = serde_json::json!(if cfg!(target_os = "linux") {
        maximum * 1024
    } else {
        maximum
    });
    println!("{}", serde_json::to_string(&result)?);
    Ok(())
}
