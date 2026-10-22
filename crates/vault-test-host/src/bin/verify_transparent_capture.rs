//! Verify fresh native-app responses against retained synthetic producer PCZTs.

use anyhow::{Context, Result, ensure};
use std::{fs::File, io::Read, path::Path};
use vault_core::transparent_operation::TransparentOperationContext;
use vault_protocol::Message;

fn read(path: &Path, maximum: usize) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    File::open(path)?
        .take(maximum as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() <= maximum,
        "file exceeds the verification budget"
    );
    Ok(bytes)
}

fn main() -> Result<()> {
    let args = std::env::args().collect::<Vec<_>>();
    ensure!(
        args.len() == 3,
        "usage: verify_transparent_capture <synthetic-case-directory> <response.cbor>"
    );
    let root = Path::new(&args[1]);
    let manifest: serde_json::Value =
        serde_json::from_slice(&read(&root.join("manifest.json"), 16 * 1024)?)?;
    ensure!(
        manifest["synthetic_only"] == true,
        "only public synthetic fixtures are accepted"
    );
    let Message::AccountPairingEnvelopeV1(account) =
        Message::decode(&read(&root.join("account.cbor"), 4096)?)?
    else {
        anyhow::bail!("wrong account kind")
    };
    let Message::TransparentOperationRequest(request) = Message::decode(&read(
        &root.join("request.cbor"),
        vault_protocol::MAX_ENVELOPE_BYTES,
    )?)?
    else {
        anyhow::bail!("wrong request kind")
    };
    let Message::TransparentOperationResponse(response) =
        Message::decode(&read(Path::new(&args[2]), 8192)?)?
    else {
        anyhow::bail!("wrong response kind")
    };
    let names: &[&str] = if request.transactions.len() == 2 {
        &["parent", "child"]
    } else {
        &["base"]
    };
    let originals = names
        .iter()
        .map(|name| read(&root.join(format!("{name}.pczt")), 128 * 1024))
        .collect::<Result<Vec<_>>>()?;
    let proven = names
        .iter()
        .map(|name| {
            read(
                &root.join(if *name == "base" {
                    "proven.pczt".to_owned()
                } else {
                    format!("{name}-proven.pczt")
                }),
                128 * 1024,
            )
        })
        .collect::<Result<Vec<_>>>()?;
    let context = TransparentOperationContext::from_pairing(&account)?;
    let transactions = vault_test_host::transparent_operation::verify_and_finalize_operation(
        &context, &request, &response, &originals, &proven,
    )
    .context("fresh response original-PCZT/proof verification")?;
    println!(
        "Verified {} complete transaction(s): native response, exact original PCZTs, signatures, proofs and extraction.",
        transactions.len()
    );
    Ok(())
}
