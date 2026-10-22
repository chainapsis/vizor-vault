//! Verify a fresh native response against the frozen public synthetic TEX pair.

use anyhow::{Context, Result, bail, ensure};
use std::{fs, path::PathBuf};
use vault_protocol::Message;

fn main() -> Result<()> {
    let mut arguments = std::env::args_os().skip(1);
    let path = PathBuf::from(arguments.next().context("Expected response CBOR path")?);
    ensure!(
        arguments.next().is_none(),
        "Expected one response CBOR path"
    );
    ensure!(
        fs::metadata(&path)?.len() <= 1536,
        "Response exceeds native bound"
    );
    let bytes = fs::read(path)?;
    ensure!(bytes.len() <= 1536, "Response changed beyond native bound");
    let Message::LinkedTexRequest(request) = Message::decode(include_bytes!(
        "../../vault-mobile/test-fixtures/linked-tex-native-vault/request.cbor"
    ))?
    else {
        bail!("Expected frozen linked TEX request");
    };
    let Message::LinkedTexResponse(response) = Message::decode(&bytes)? else {
        bail!("Expected complete linked TEX response");
    };
    let (funding, payment) = vault_test_host::linked_tex_fixture::verify_and_finalize_linked_tex(
        include_bytes!(
            "../../vault-mobile/test-fixtures/linked-tex-native-vault/funding-proven.pczt"
        ),
        &request,
        &response,
    )?;
    ensure!(
        funding.txid == *request.funding.effect_hash.as_bytes(),
        "Funding effects changed"
    );
    ensure!(
        payment.txid == *request.payment.effect_hash.as_bytes(),
        "Payment effects changed"
    );
    println!(
        "Fresh linked TEX response: both original-PCZT signatures, extraction and exact effect transaction IDs verified (public synthetic fixture only)."
    );
    Ok(())
}
