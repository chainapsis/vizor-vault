use std::env;

use anyhow::{Result, ensure};
use serde_json::json;
use vizor_vault_test_host::native_producer_corpus::{NativeCorpusCase, verify_and_finalize_case};

fn main() -> Result<()> {
    let args = env::args().collect::<Vec<_>>();
    ensure!(
        args.len() == 2,
        "usage: verify_native_producer_corpus <case|all>"
    );
    let cases = if args[1] == "all" {
        NativeCorpusCase::ALL.to_vec()
    } else {
        vec![NativeCorpusCase::parse(&args[1])?]
    };
    let mut results = Vec::with_capacity(cases.len());
    for case in cases {
        let finalized = verify_and_finalize_case(case)?;
        results.push(json!({
            "case": case.label(),
            "network": match case.network() {
                vizor_vault_protocol::NetworkId::Mainnet => "mainnet",
                vizor_vault_protocol::NetworkId::Testnet => "testnet",
            },
            "txid": hex::encode(finalized.txid),
            "transactionBytes": finalized.bytes.len(),
            "signatureCount": finalized.signature_count,
        }));
    }
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "schema": "vault.native-producer-corpus-verification.v1",
            "cases": results,
        }))?
    );
    Ok(())
}
