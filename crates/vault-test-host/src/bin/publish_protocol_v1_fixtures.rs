//! Installs only the coordinated public fixture outputs after manifest verification.
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    fs,
    path::{Component, Path, PathBuf},
};
fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let generated = PathBuf::from(args.next().context("generated fixture root")?).canonicalize()?;
    let workspace = PathBuf::from(args.next().context("target workspace")?).canonicalize()?;
    ensure!(args.next().is_none(), "two arguments required");
    ensure!(
        workspace.join("crates/vault-protocol/Cargo.toml").is_file(),
        "Vault workspace required"
    );
    let manifest_bytes = fs::read(generated.join("protocol-v1-manifest.json"))?;
    let manifest: Value = serde_json::from_slice(&manifest_bytes)?;
    ensure!(
        manifest["protocolNamespace"] == "vv",
        "current fixture namespace required"
    );
    let mut installed = Vec::new();
    for entry in manifest["files"]
        .as_array()
        .context("public manifest files")?
    {
        let relative = entry["path"].as_str().context("public file path")?;
        ensure!(
            Path::new(relative)
                .components()
                .all(|v| matches!(v, Component::Normal(_))),
            "plain relative path"
        );
        let source = generated.join(relative);
        ensure!(
            source.is_file() && !source.is_symlink(),
            "regular generated file"
        );
        let bytes = fs::read(&source)?;
        ensure!(
            hex::encode(Sha256::digest(&bytes))
                == entry["sha256"].as_str().context("public SHA")?,
            "generated hash mismatch: {relative}"
        );
        ensure!(
            bytes.len() as u64 == entry["bytes"].as_u64().context("public byte count")?,
            "generated size mismatch: {relative}"
        );
        if ![
            "fixtures/",
            "crates/vault-core/tests/fixtures/",
            "crates/vault-mobile/test-fixtures/",
        ]
        .iter()
        .any(|prefix| relative.starts_with(prefix))
        {
            continue;
        }
        let target = workspace.join(relative);
        fs::create_dir_all(target.parent().context("public target parent")?)?;
        ensure!(!target.is_symlink(), "no target symlink");
        let temporary = target.with_extension("fixture-tmp");
        ensure!(!temporary.exists(), "fresh publication temporary");
        fs::write(&temporary, &bytes)?;
        fs::rename(&temporary, &target)?;
        installed.push(entry.clone());
    }
    ensure!(!installed.is_empty(), "no public outputs");
    let receipt = json!({"schema":"vizor.vault-protocol-publication.v1","protocolNamespace":"vv","syntheticOnly":true,"generator":"generate_protocol_v1_fixtures","publisher":"publish_protocol_v1_fixtures","coordinatedManifestSha256":hex::encode(Sha256::digest(&manifest_bytes)),"coordinatedOutputFiles":manifest["files"].as_array().unwrap().len(),"installedFiles":installed});
    fs::write(
        workspace.join("fixtures/protocol-v1-publication.json"),
        serde_json::to_vec_pretty(&receipt)?,
    )?;
    println!(
        "installed {} verified public files; runtime inputs remain in generated evidence",
        receipt["installedFiles"].as_array().unwrap().len()
    );
    Ok(())
}
