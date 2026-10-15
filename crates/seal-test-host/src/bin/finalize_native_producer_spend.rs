use std::{env, path::Path};

use anyhow::{Context, Result, ensure};
use seal_test_host::native_producer_finalization::{
    load_verified_sapling_parameters, read_native_producer_response, read_proven_original,
    verify_and_finalize_native_producer,
};
use seal_test_host::native_producer_spend_fixture::NativeProducerProfile;
use serde_json::json;

fn main() -> Result<()> {
    let args = env::args().collect::<Vec<_>>();
    ensure!(
        args.len() == 6,
        "usage: finalize_native_producer_spend <profile> <response.cbor> <proven-original.pczt> <sapling-spend.params> <sapling-output.params>"
    );
    let profile = NativeProducerProfile::parse(&args[1])?;
    let response =
        read_native_producer_response(Path::new(&args[2])).context("read captured response")?;
    let proven = read_proven_original(Path::new(&args[3]))?;
    let parameters = load_verified_sapling_parameters(Path::new(&args[4]), Path::new(&args[5]))?;
    let finalized = verify_and_finalize_native_producer(profile, &response, &proven, &parameters)?;
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "schema": "seal.native-producer-final-transaction.v1",
            "profile": profile.label(),
            "effectHash": hex::encode(finalized.effect_hash),
            "txid": hex::encode(finalized.txid),
            "transactionBytes": finalized.bytes.len(),
            "signatureCount": finalized.signature_count,
            "saplingSpendParametersBlake2b": parameters.spend_blake2b,
            "saplingOutputParametersBlake2b": parameters.output_blake2b,
        }))?
    );
    Ok(())
}
