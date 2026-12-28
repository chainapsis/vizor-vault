use std::{env, path::Path};

use anyhow::{Result, ensure};
use serde_json::json;
use vizor_vault_test_host::{
    native_producer_corpus::{NativeCorpusCase, verify_and_finalize_case_response},
    read_captured_response,
};

fn main() -> Result<()> {
    let args = env::args().collect::<Vec<_>>();
    ensure!(
        args.len() == 3,
        "usage: finalize_native_corpus_response <case> <response.pb>"
    );
    let case = NativeCorpusCase::parse(&args[1])?;
    let response = read_captured_response(Path::new(&args[2]))?;
    let finalized = verify_and_finalize_case_response(case, &response)?;
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "schema": "vault.native-corpus-response-finalization.v1",
            "case": case.label(),
            "network": match case.network() {
                vizor_vault_protocol::NetworkId::Mainnet => "mainnet",
                vizor_vault_protocol::NetworkId::Testnet => "testnet",
            },
            "txid": hex::encode(finalized.txid),
            "transactionBytes": finalized.bytes.len(),
            "signatureCount": finalized.signature_count,
        }))?
    );
    Ok(())
}
