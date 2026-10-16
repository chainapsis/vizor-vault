use std::{env, path::Path};

use anyhow::{Result, ensure};
use seal_test_host::{
    native_producer_corpus::{NativeCorpusCase, verify_and_finalize_case_response},
    native_producer_finalization::load_verified_sapling_parameters,
    read_captured_response,
};
use serde_json::json;

fn main() -> Result<()> {
    let args = env::args().collect::<Vec<_>>();
    ensure!(
        args.len() == 5,
        "usage: finalize_native_corpus_response <case> <response.cbor> <sapling-spend.params> <sapling-output.params>"
    );
    let case = NativeCorpusCase::parse(&args[1])?;
    let response = read_captured_response(Path::new(&args[2]))?;
    let parameters = load_verified_sapling_parameters(Path::new(&args[3]), Path::new(&args[4]))?;
    let finalized = verify_and_finalize_case_response(case, &response, &parameters)?;
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "schema": "seal.native-corpus-response-finalization.v1",
            "case": case.label(),
            "network": match case.network() {
                seal_protocol::NetworkId::Mainnet => "mainnet",
                seal_protocol::NetworkId::Testnet => "testnet",
            },
            "txid": hex::encode(finalized.txid),
            "transactionBytes": finalized.bytes.len(),
            "signatureCount": finalized.signature_count,
            "saplingSpendParametersBlake2b": parameters.spend_blake2b,
            "saplingOutputParametersBlake2b": parameters.output_blake2b,
        }))?
    );
    Ok(())
}
