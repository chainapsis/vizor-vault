use std::{env, path::Path};

use anyhow::{Context, Result, ensure};
use serde_json::json;
use vizor_vault_test_host::native_producer_finalization::{
    read_native_producer_response, read_proven_original, verify_and_finalize_native_producer,
};
use vizor_vault_test_host::native_producer_spend_fixture::NativeProducerProfile;

fn main() -> Result<()> {
    let args = env::args().collect::<Vec<_>>();
    ensure!(
        args.len() == 4,
        "usage: finalize_native_producer_spend <profile> <response.pb> <proven-original.pczt>"
    );
    let profile = NativeProducerProfile::parse(&args[1])?;
    let response =
        read_native_producer_response(Path::new(&args[2])).context("read captured response")?;
    let proven = read_proven_original(Path::new(&args[3]))?;
    let finalized = verify_and_finalize_native_producer(profile, &response, &proven)?;
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "schema": "vault.native-producer-final-transaction.v1",
            "profile": profile.label(),
            "effectHash": hex::encode(finalized.effect_hash),
            "txid": hex::encode(finalized.txid),
            "transactionBytes": finalized.bytes.len(),
            "signatureCount": finalized.signature_count,
        }))?
    );
    Ok(())
}
