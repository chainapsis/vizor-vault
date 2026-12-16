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
        serde_json::to_vec(&serde_json::json!({"protocolNamespace":"vv","files":entries})).unwrap(),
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
            let mut manifest: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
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
    let current = "fixtures/governance-v3/current.json";
    packet(source.path(), &[(current, b"current")]);
    let family = target.path().join("fixtures/governance-v3");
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
