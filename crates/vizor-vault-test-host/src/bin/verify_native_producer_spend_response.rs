use std::{env, path::Path};

use anyhow::{Context, Result, ensure};
use serde_json::json;
use vizor_vault_test_host::native_producer_spend_fixture::{
    NativeProducerProfile, verify_response_file,
};

fn main() -> Result<()> {
    let args = env::args().collect::<Vec<_>>();
    ensure!(
        args.len() == 3,
        "usage: verify_native_producer_spend_response <profile> <response.pb>"
    );
    let profile = NativeProducerProfile::parse(&args[1])?;
    let verified = verify_response_file(profile, Path::new(&args[2]))
        .with_context(|| format!("verify {} protected response", profile.label()))?;
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "schema": "vault.native-producer-spend-authorization.v1",
            "profile": profile.label(),
            "effectHash": hex::encode(verified.effect_hash),
            "signatureCount": verified.signature_count,
            "proofAndFinalTransaction": "pending-proven-pczt-and-sapling-verification-keys",
        }))?
    );
    Ok(())
}
