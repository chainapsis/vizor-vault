use std::{env, path::PathBuf};

use anyhow::{Context, Result, ensure};

fn main() -> Result<()> {
    let mut arguments = env::args_os().skip(1);
    let usage = "usage: verify_captured_multiple_recipient_response <account-export.cbor> <request-frames.json> <proof-pczt-batch.bin> <signature-pczt-batch.bin> <response.cbor>";
    let account = PathBuf::from(arguments.next().context(usage)?);
    let request_frames = PathBuf::from(arguments.next().context(usage)?);
    let proof_pczt_batch = PathBuf::from(arguments.next().context(usage)?);
    let signature_pczt_batch = PathBuf::from(arguments.next().context(usage)?);
    let response = PathBuf::from(arguments.next().context(usage)?);
    ensure!(arguments.next().is_none(), usage);
    let receipt =
        vault_test_host::native_vault_multiple_recipient_fixture::verify_dynamic_captured_response(
            &account,
            &request_frames,
            &proof_pczt_batch,
            &signature_pczt_batch,
            &response,
        )?;
    println!("{}", serde_json::to_string(&receipt)?);
    Ok(())
}
