//! Installs current public fixtures only after the whole manifest is verified.
use anyhow::{Context, Result, ensure};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{
    fs::{self, OpenOptions},
    io::Write,
    os::unix::fs::OpenOptionsExt,
    path::{Component, Path, PathBuf},
};
const PREFIXES: [&str; 1] = ["fixtures/"];
const RETIRED: [&str; 9] = [
    "fixtures/ordinary-send",
    "fixtures/multiple-recipient",
    "fixtures/independent-batch",
    "fixtures/baseline",
    "fixtures/current-account-binding-vectors",
    "fixtures/current-signing-round-bindings",
    "crates/vizor-vault-mobile/test-fixtures/multiple-recipient-native-vault",
    "crates/vizor-vault-mobile/test-fixtures/independent-batch-native-vault",
    "crates/vizor-vault-mobile/test-fixtures/linked-tex-native-vault",
];
const RETIRED_FILES: [&str; 8] = [
    "fixtures/wire-binding-vectors/approved-consolidation-digest.bin",
    "fixtures/wire-binding-vectors/approved-direct-canonical-digest.bin",
    "fixtures/wire-binding-vectors/approved-fanout-digest.bin",
    "fixtures/wire-binding-vectors/approved-multi-stage-digest.bin",
    "fixtures/wire-binding-vectors/independent-batch-digest.bin",
    "fixtures/wire-binding-vectors/independent-batch-request.bin",
    "fixtures/wire-binding-vectors/independent-batch-response.bin",
    "fixtures/wire-binding-vectors/ordinary-review-hash.bin",
];
/// Families whose every file the generator publishes. When the manifest
/// writes into one, publication replaces it as a unit: a file the current
/// corpus no longer lists is removed, so no earlier capture stays beside it.
/// `fixtures/native-vault` and `fixtures/native-vault-v2` also hold files
/// the generator does not write, so they are not listed.
const OWNED_FAMILIES: [&str; 12] = [
    "fixtures/governance-bip39-v1",
    "fixtures/governance-v3",
    "fixtures/signing-round-v1",
    "fixtures/approved-schedule-producer",
    "fixtures/companion-account",
    "fixtures/native-immediate-producer",
    "fixtures/native-producer-roundtrip",
    "fixtures/pczt-validation",
    "fixtures/source-part-boundary",
    "fixtures/transparent-operations",
    "fixtures/transparent-tex-operations",
    "fixtures/wire-binding-vectors",
];
fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let source = PathBuf::from(args.next().context("generated fixture root")?).canonicalize()?;
    let workspace = PathBuf::from(args.next().context("target workspace")?).canonicalize()?;
    ensure!(args.next().is_none(), "two arguments required");
    ensure!(
        workspace
            .join("crates/vizor-vault-protocol/Cargo.toml")
            .is_file(),
        "Vault workspace required"
    );
    println!(
        "installed {} verified public files",
        install(&source, &workspace)?
    );
    Ok(())
}
fn plain(relative: &Path) -> Result<()> {
    ensure!(
        relative.to_str().is_some_and(str::is_ascii),
        "ASCII fixture paths required"
    );
    ensure!(
        relative
            .components()
            .all(|v| matches!(v, Component::Normal(_))),
        "plain relative path required"
    );
    ensure!(
        relative.as_os_str() == relative.components().collect::<PathBuf>().as_os_str(),
        "canonical relative path required"
    );
    Ok(())
}
fn checked_path(root: &Path, relative: &Path) -> Result<PathBuf> {
    plain(relative)?;
    let mut path = root.to_owned();
    for part in relative.components() {
        if path.is_dir() {
            let exact = fs::read_dir(&path)?
                .collect::<std::io::Result<Vec<_>>>()?
                .iter()
                .any(|e| e.file_name() == part.as_os_str());
            let requested = path.join(part);
            ensure!(
                !requested.exists() || exact,
                "fixture path spelling differs from its directory entry"
            );
        }
        path.push(part);
        match fs::symlink_metadata(&path) {
            Ok(metadata) => {
                ensure!(
                    !metadata.file_type().is_symlink(),
                    "no symlink in fixture path: {}",
                    path.display()
                );
                ensure!(
                    path.canonicalize()?.starts_with(root),
                    "fixture path leaves root"
                );
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
    }
    Ok(path)
}
fn install(source: &Path, workspace: &Path) -> Result<usize> {
    let source_root = source.canonicalize()?;
    let workspace_root = workspace.canonicalize()?;
    let source = source_root.as_path();
    let workspace = workspace_root.as_path();
    let manifest: Value =
        serde_json::from_slice(&fs::read(source.join("protocol-v1-manifest.json"))?)?;
    ensure!(
        manifest["protocolNamespace"] == "vv",
        "current namespace required"
    );
    let mut verified = Vec::new();
    let mut names = std::collections::BTreeSet::new();
    for entry in manifest["files"].as_array().context("manifest files")? {
        let relative = entry["path"].as_str().context("file path")?;
        plain(Path::new(relative))?;
        ensure!(
            names.insert(relative.to_ascii_lowercase()),
            "duplicate fixture path"
        );
        let input = checked_path(source, Path::new(relative))?;
        ensure!(input.is_file(), "regular generated file required");
        let bytes = fs::read(input)?;
        ensure!(
            entry["bytes"].as_u64() == Some(bytes.len() as u64),
            "generated size mismatch: {relative}"
        );
        ensure!(
            entry["sha256"].as_str() == Some(hex::encode(Sha256::digest(&bytes)).as_str()),
            "generated hash mismatch: {relative}"
        );
        if !PREFIXES.iter().any(|prefix| relative.starts_with(prefix)) {
            continue;
        }
        let target = checked_path(workspace, Path::new(relative))?;
        ensure!(
            !target.exists() || target.is_file(),
            "regular target file required"
        );
        let mut name = target.file_name().context("target name")?.to_os_string();
        name.push(".fixture-tmp");
        let temporary = target.with_file_name(name);
        ensure!(
            fs::symlink_metadata(&temporary)
                .is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound),
            "fresh temporary required"
        );
        verified.push((target, temporary, bytes));
    }
    ensure!(!verified.is_empty(), "no public outputs");
    // Validate all removals and all writes before changing any target file.
    let mut retired = Vec::new();
    for relative in RETIRED {
        ensure!(
            !names
                .iter()
                .any(|p| p == relative || p.starts_with(&format!("{relative}/"))),
            "retired family in manifest"
        );
        let path = checked_path(workspace, Path::new(relative))?;
        ensure!(
            !path.exists() || path.is_dir(),
            "retired family must be a directory"
        );
        retired.push(path);
    }
    let mut retired_files = Vec::new();
    for relative in RETIRED_FILES {
        ensure!(!names.contains(relative), "retired vector in manifest");
        let path = checked_path(workspace, Path::new(relative))?;
        ensure!(
            !path.exists() || path.is_file(),
            "retired vector must be a file"
        );
        retired_files.push(path);
    }
    let mut unlisted = Vec::new();
    for relative in OWNED_FAMILIES {
        if !names.iter().any(|p| p.starts_with(&format!("{relative}/"))) {
            continue;
        }
        let root = checked_path(workspace, Path::new(relative))?;
        if root.exists() {
            ensure!(root.is_dir(), "owned family must be a directory");
            collect_unlisted(workspace, &root, &names, &mut unlisted)?;
        }
    }
    // Targets and temporary files share one namespace, including ancestors.
    // Comparison also closes aliases on the case-insensitive macOS volume.
    let mut paths = std::collections::BTreeSet::new();
    for (target, temporary, _) in &verified {
        for path in [target, temporary] {
            ensure!(
                paths.insert(path.to_string_lossy().to_ascii_lowercase()),
                "publication path collision"
            );
        }
    }
    for path in &paths {
        for removal in retired.iter().chain(&retired_files) {
            let removal = removal.to_string_lossy().to_ascii_lowercase();
            ensure!(
                path != &removal
                    && !path.starts_with(&format!("{removal}/"))
                    && !removal.starts_with(&format!("{path}/")),
                "publication conflicts with a retired path"
            );
        }
    }
    for path in &paths {
        ensure!(
            !Path::new(path)
                .ancestors()
                .skip(1)
                .any(|p| paths.contains(p.to_string_lossy().as_ref())),
            "publication path ancestor conflict"
        );
    }
    for (target, temporary, bytes) in &verified {
        fs::create_dir_all(target.parent().context("target parent")?)?;
        checked_path(workspace, target.strip_prefix(workspace)?)?;
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .custom_flags(libc::O_NOFOLLOW)
            .open(temporary)?;
        file.write_all(bytes)?;
        drop(file);
        fs::rename(temporary, target)?;
    }
    for path in retired {
        if path.exists() {
            ensure!(path.is_dir(), "retired family must be a directory");
            fs::remove_dir_all(path)?;
        }
    }
    for path in retired_files {
        if path.exists() {
            fs::remove_file(path)?;
        }
    }
    for path in unlisted {
        fs::remove_file(path)?;
    }
    Ok(verified.len())
}
/// Collects the files under `directory` that the manifest does not list.
/// Retired vectors are left to their own removal.
fn collect_unlisted(
    workspace: &Path,
    directory: &Path,
    names: &std::collections::BTreeSet<String>,
    out: &mut Vec<PathBuf>,
) -> Result<()> {
    let mut entries = fs::read_dir(directory)?.collect::<std::io::Result<Vec<_>>>()?;
    entries.sort_by_key(|entry| entry.file_name());
    for entry in entries {
        let path = entry.path();
        let kind = fs::symlink_metadata(&path)?.file_type();
        ensure!(
            !kind.is_symlink(),
            "no symlink in fixture path: {}",
            path.display()
        );
        if kind.is_dir() {
            collect_unlisted(workspace, &path, names, out)?;
            continue;
        }
        ensure!(
            kind.is_file(),
            "unsupported entry in an owned family: {}",
            path.display()
        );
        let relative = path
            .strip_prefix(workspace)?
            .to_str()
            .context("UTF-8 fixture path required")?
            .to_ascii_lowercase();
        if !names.contains(&relative) && !RETIRED_FILES.contains(&relative.as_str()) {
            out.push(path);
        }
    }
    Ok(())
}
#[cfg(test)]
#[path = "publish_protocol_v1_fixtures/tests.rs"]
mod tests;
