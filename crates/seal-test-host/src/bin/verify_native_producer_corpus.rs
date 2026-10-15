use std::{env, path::Path};

use anyhow::{Result, ensure};
use seal_test_host::{
    native_producer_corpus::{NativeCorpusCase, verify_and_finalize_case},
    native_producer_finalization::load_verified_sapling_parameters,
};
use serde_json::json;

fn main() -> Result<()> {
    let args = env::args().collect::<Vec<_>>();
    ensure!(
        args.len() == 4,
        "usage: verify_native_producer_corpus <case|all> <sapling-spend.params> <sapling-output.params>"
    );
    let parameters = load_verified_sapling_parameters(Path::new(&args[2]), Path::new(&args[3]))?;
    let cases = if args[1] == "all" {
        NativeCorpusCase::ALL.to_vec()
    } else {
        vec![NativeCorpusCase::parse(&args[1])?]
    };
    let mut results = Vec::with_capacity(cases.len());
    for case in cases {
        let finalized = verify_and_finalize_case(case, &parameters)?;
        results.push(json!({
            "case": case.label(),
            "network": match case.network() {
                seal_protocol::NetworkId::Mainnet => "mainnet",
                seal_protocol::NetworkId::Testnet => "testnet",
            },
            "txid": hex::encode(finalized.txid),
            "transactionBytes": finalized.bytes.len(),
            "signatureCount": finalized.signature_count,
        }));
    }
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "schema": "seal.native-producer-corpus-verification.v1",
            "cases": results,
            "saplingSpendParametersBlake2b": parameters.spend_blake2b,
            "saplingOutputParametersBlake2b": parameters.output_blake2b,
        }))?
    );
    Ok(())
}
