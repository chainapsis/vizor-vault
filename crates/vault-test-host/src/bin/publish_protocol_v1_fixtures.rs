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
const PREFIXES: [&str; 3] = [
    "fixtures/",
    "crates/vault-core/tests/fixtures/",
    "crates/vault-mobile/test-fixtures/",
];
const RETIRED: [&str; 9] = [
    "fixtures/ordinary-send",
    "fixtures/multiple-recipient",
    "fixtures/independent-batch",
    "fixtures/baseline",
    "fixtures/current-account-binding-vectors",
    "fixtures/current-signing-round-bindings",
    "crates/vault-mobile/test-fixtures/multiple-recipient-native-vault",
    "crates/vault-mobile/test-fixtures/independent-batch-native-vault",
    "crates/vault-mobile/test-fixtures/linked-tex-native-vault",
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
    "crates/vault-core/tests/fixtures/governance-bip39-v1",
    "crates/vault-core/tests/fixtures/governance-v3",
    "crates/vault-core/tests/fixtures/signing-round-v1",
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
        workspace.join("crates/vault-protocol/Cargo.toml").is_file(),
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
mod tests {
    use super::*;
    fn packet(root: &Path, files: &[(&str, &[u8])]) {
        let mut entries = Vec::new();
        for (name, bytes) in files {
            let p = root.join(name);
            fs::create_dir_all(p.parent().unwrap()).unwrap();
            fs::write(p, bytes).unwrap();
            entries.push(serde_json::json!({"path":name,"bytes":bytes.len(),"sha256":hex::encode(Sha256::digest(bytes))}));
        }
        fs::write(
            root.join("protocol-v1-manifest.json"),
            serde_json::to_vec(&serde_json::json!({"protocolNamespace":"vv","files":entries}))
                .unwrap(),
        )
        .unwrap();
    }
    #[test]
    fn verifies_last_entry_before_first_write() {
        let source = tempfile::tempdir().unwrap();
        let target = tempfile::tempdir().unwrap();
        packet(
            source.path(),
            &[("fixtures/a", b"new"), ("fixtures/b", b"valid")],
        );
        fs::create_dir(target.path().join("fixtures")).unwrap();
        fs::write(target.path().join("fixtures/a"), b"old").unwrap();
        fs::write(source.path().join("fixtures/b"), b"corrupt").unwrap();
        assert!(install(source.path(), target.path()).is_err());
        assert_eq!(fs::read(target.path().join("fixtures/a")).unwrap(), b"old");
    }
    #[test]
    fn refuses_symlinked_ancestor_and_dangling_temporary() {
        let source = tempfile::tempdir().unwrap();
        let target = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        packet(source.path(), &[("fixtures/a", b"new")]);
        std::os::unix::fs::symlink(outside.path(), target.path().join("fixtures")).unwrap();
        assert!(install(source.path(), target.path()).is_err());
        assert!(!outside.path().join("a").exists());
        fs::remove_file(target.path().join("fixtures")).unwrap();
        fs::create_dir(target.path().join("fixtures")).unwrap();
        std::os::unix::fs::symlink(
            outside.path().join("missing"),
            target.path().join("fixtures/a.fixture-tmp"),
        )
        .unwrap();
        assert!(install(source.path(), target.path()).is_err());
        assert!(!outside.path().join("missing").exists());
    }
    #[test]
    fn removes_only_explicit_retired_families() {
        let source = tempfile::tempdir().unwrap();
        let target = tempfile::tempdir().unwrap();
        packet(source.path(), &[("fixtures/current/data", b"current")]);
        let retired = target
            .path()
            .join("crates/vault-mobile/test-fixtures/linked-tex-native-vault");
        fs::create_dir_all(&retired).unwrap();
        fs::write(retired.join("stale"), b"old").unwrap();
        fs::create_dir_all(target.path().join("fixtures/unrelated")).unwrap();
        assert_eq!(install(source.path(), target.path()).unwrap(), 1);
        assert!(!retired.exists());
        assert!(target.path().join("fixtures/unrelated").is_dir());
    }
    #[test]
    fn refuses_noncanonical_paths_and_aliased_duplicates() {
        for files in [
            vec![("fixtures//ordinary-send/request.cbor", b"x".as_slice())],
            vec![
                ("fixtures/a", b"x".as_slice()),
                ("fixtures//a", b"x".as_slice()),
            ],
        ] {
            let source = tempfile::tempdir().unwrap();
            let target = tempfile::tempdir().unwrap();
            packet(source.path(), &files);
            assert!(install(source.path(), target.path()).is_err());
            assert!(!target.path().join("fixtures").exists());
        }
    }
    #[test]
    fn invalid_target_topology_never_mutates_an_earlier_file() {
        for case in 0..4 {
            let source = tempfile::tempdir().unwrap();
            let target = tempfile::tempdir().unwrap();
            let second = if case == 2 {
                "fixtures/a.fixture-tmp"
            } else if case == 3 {
                "fixtures/a/child"
            } else {
                "fixtures/b"
            };
            if case == 3 {
                // A regular source file cannot also be a directory. Keep the
                // malformed second manifest entry without inventing that tree.
                packet(source.path(), &[("fixtures/a", b"new")]);
                let path = source.path().join("protocol-v1-manifest.json");
                let mut manifest: Value =
                    serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
                manifest["files"].as_array_mut().unwrap().push(serde_json::json!({"path":second,"bytes":6,"sha256":hex::encode(Sha256::digest(b"second"))}));
                fs::write(path, serde_json::to_vec(&manifest).unwrap()).unwrap();
            } else {
                packet(
                    source.path(),
                    &[("fixtures/a", b"new"), (second, b"second")],
                );
            }
            fs::create_dir(target.path().join("fixtures")).unwrap();
            fs::write(target.path().join("fixtures/a"), b"old").unwrap();
            if case == 0 {
                fs::create_dir(target.path().join("fixtures/b")).unwrap();
            }
            if case == 1 {
                fs::write(target.path().join("fixtures/ordinary-send"), b"wrong kind").unwrap();
            }
            assert!(install(source.path(), target.path()).is_err());
            assert_eq!(fs::read(target.path().join("fixtures/a")).unwrap(), b"old");
        }
    }
    #[test]
    fn refuses_cross_temporary_ancestors_and_case_aliases_before_any_write() {
        for files in [
            vec![
                ("fixtures/a.fixture-tmp/child", b"x".as_slice()),
                ("fixtures/a", b"x".as_slice()),
            ],
            vec![("fixtures/ORDINARY-SEND/request.cbor", b"x".as_slice())],
            vec![
                ("fixtures/A", b"x".as_slice()),
                ("fixtures/a", b"x".as_slice()),
            ],
        ] {
            let source = tempfile::tempdir().unwrap();
            let target = tempfile::tempdir().unwrap();
            packet(source.path(), &files);
            assert!(install(source.path(), target.path()).is_err());
            assert!(!target.path().join("fixtures").exists());
        }
    }
    #[test]
    fn replaces_a_published_owned_family_as_a_unit() {
        let source = tempfile::tempdir().unwrap();
        let target = tempfile::tempdir().unwrap();
        let current = "crates/vault-core/tests/fixtures/governance-v3/current.json";
        packet(source.path(), &[(current, b"current")]);
        let family = target
            .path()
            .join("crates/vault-core/tests/fixtures/governance-v3");
        fs::create_dir_all(family.join("nested")).unwrap();
        fs::write(family.join("mainnet.pairing.cbor"), b"old").unwrap();
        fs::write(family.join("nested/bundle-0-keystone.pczt"), b"old").unwrap();
        let kept = [
            // Not owned: the family also holds files the generator does not write.
            "fixtures/native-vault/README.md",
            // Owned, but this manifest publishes nothing into it.
            "fixtures/pczt-validation/input.pczt",
        ];
        for path in kept {
            let path = target.path().join(path);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, b"kept").unwrap();
        }
        assert_eq!(install(source.path(), target.path()).unwrap(), 1);
        assert_eq!(fs::read(target.path().join(current)).unwrap(), b"current");
        assert!(!family.join("mainnet.pairing.cbor").exists());
        assert!(!family.join("nested/bundle-0-keystone.pczt").exists());
        for path in kept {
            assert_eq!(fs::read(target.path().join(path)).unwrap(), b"kept");
        }
    }
    #[test]
    fn refuses_a_symlink_in_an_owned_family_before_writing() {
        let source = tempfile::tempdir().unwrap();
        let target = tempfile::tempdir().unwrap();
        let vectors = target.path().join("fixtures/wire-binding-vectors");
        packet(
            source.path(),
            &[
                ("fixtures/a", b"new"),
                ("fixtures/wire-binding-vectors/current.bin", b"x"),
            ],
        );
        fs::create_dir_all(&vectors).unwrap();
        fs::write(target.path().join("fixtures/a"), b"old").unwrap();
        std::os::unix::fs::symlink("/nonexistent", vectors.join("link.bin")).unwrap();
        assert!(install(source.path(), target.path()).is_err());
        assert_eq!(fs::read(target.path().join("fixtures/a")).unwrap(), b"old");
        assert!(!vectors.join("current.bin").exists());
    }
    #[test]
    fn refuses_retired_file_ancestors_and_descendants_before_writing() {
        for second in [
            "fixtures/wire-binding-vectors/ordinary-review-hash.bin/child",
            "fixtures/wire-binding-vectors",
        ] {
            let source = tempfile::tempdir().unwrap();
            let target = tempfile::tempdir().unwrap();
            packet(source.path(), &[("fixtures/a", b"new"), (second, b"x")]);
            fs::create_dir(target.path().join("fixtures")).unwrap();
            fs::write(target.path().join("fixtures/a"), b"old").unwrap();
            assert!(install(source.path(), target.path()).is_err());
            assert_eq!(fs::read(target.path().join("fixtures/a")).unwrap(), b"old");
        }
    }
}
