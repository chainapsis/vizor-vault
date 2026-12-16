use super::*;
use std::{
    fs,
    os::unix::fs::{PermissionsExt, symlink},
    path::PathBuf,
};

struct Fixture {
    root: PathBuf,
    directory: PathBuf,
}
impl Fixture {
    fn new() -> Self {
        let mut nonce = [0; 16];
        getrandom::fill(&mut nonce).unwrap();
        let root = std::env::temp_dir().join(format!("vault-removal-{}", hex::encode(nonce)));
        let directory = root.join("vault");
        fs::create_dir_all(&directory).unwrap();
        fs::set_permissions(&directory, fs::Permissions::from_mode(0o700)).unwrap();
        let value = Self { root, directory };
        value.write(
            "vault.expected",
            &[83, 69, 65, 76, 69, 88, 80, 0, 0, 2, 1, 2, 0, 0, 0, 0],
        );
        value.write("vault.bin", &[0; 119]);
        value.write("neighbor", b"public-neighbor-fixture");
        value
    }
    fn write(&self, name: &str, bytes: &[u8]) {
        let path = self.directory.join(name);
        fs::write(&path, bytes).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
    }
    fn path(&self) -> CString {
        CString::new(self.directory.as_os_str().as_bytes()).unwrap()
    }
    fn open(&self) -> VaultFiles {
        VaultFiles::open(self.path()).unwrap()
    }
    fn marker_present(&self) -> bool {
        fs::symlink_metadata(self.directory.join("vault.expected")).is_ok()
    }
    fn neighbor(&self) {
        assert_eq!(
            fs::read(self.directory.join("neighbor")).unwrap(),
            b"public-neighbor-fixture"
        );
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

#[test]
fn valid_removal_deletes_ciphertext_temporaries_then_marker_and_keeps_neighbors() {
    let f = Fixture::new();
    f.write(".vault-public_fixture.tmp", &[0; 80]);
    f.write(".vault-interrupted.tmp", &[]);
    let files = f.open();
    assert!(files.remove_marker().is_err());
    assert!(f.marker_present());
    files.remove_ciphertext().unwrap();
    assert!(f.marker_present());
    files.require_ciphertext_absent().unwrap();
    files.remove_marker().unwrap();
    assert!(!f.marker_present());
    assert!(VaultFiles::open(f.path()).is_err());
    f.neighbor();
}

#[test]
fn explicit_partial_removal_is_idempotent_until_marker_last_completion() {
    let f = Fixture::new();
    fs::remove_file(f.directory.join("vault.bin")).unwrap();
    let files = f.open();
    files.remove_ciphertext().unwrap();
    files.remove_ciphertext().unwrap();
    files.remove_marker().unwrap();
    assert!(files.remove_marker().is_err());
    f.neighbor();
}

#[test]
fn creation_journal_and_temporaries_block_removal_without_cleanup() {
    for name in [
        "vault.creation.pending",
        ".creation-owned.update.tmp",
        ".creation-owned.prepare.tmp",
        ".expected-owned.tmp",
    ] {
        let f = Fixture::new();
        f.write(name, &[7; 8]);
        assert!(VaultFiles::open(f.path()).is_err());
        assert!(f.directory.join(name).exists());
        assert!(f.directory.join("vault.bin").exists());
        assert!(f.marker_present());
    }

    let f = Fixture::new();
    let files = f.open();
    f.write(".expected-late.tmp", &[9; 4]);
    assert!(files.remove_ciphertext().is_err());
    assert!(f.directory.join(".expected-late.tmp").exists());
    assert!(f.directory.join("vault.bin").exists());
    assert!(f.marker_present());
}

#[test]
fn current_network_bound_markers_are_removable_for_both_networks() {
    for marker in [
        [83, 69, 65, 76, 69, 88, 80, 0, 0, 2, 1, 1, 0, 0, 0, 0],
        [83, 69, 65, 76, 69, 88, 80, 0, 0, 2, 2, 2, 0, 0, 0, 0],
    ] {
        let f = Fixture::new();
        f.write("vault.expected", &marker);
        let files = f.open();
        files.remove_ciphertext().unwrap();
        files.remove_marker().unwrap();
        assert!(!f.directory.join("vault.expected").exists());
        f.neighbor();
    }
}

#[test]
fn expectation_preconditions_never_create_or_modify_storage() {
    let f = Fixture::new();
    let absent = f.root.join("absent");
    assert!(VaultFiles::open(CString::new(absent.as_os_str().as_bytes()).unwrap()).is_err());
    assert!(!absent.exists());
    for bytes in [
        vec![],
        vec![0; 16],
        vec![0; 17],
        vec![83, 69, 65, 76, 69, 88, 80, 0, 0, 1, 1, 0, 0, 0, 0, 0],
        vec![83, 69, 65, 76, 69, 88, 80, 0, 0, 1, 2, 0, 0, 0, 0, 0],
        vec![83, 69, 65, 76, 69, 88, 80, 0, 0, 1, 3, 0, 0, 0, 0, 0],
        vec![83, 69, 65, 76, 69, 88, 80, 0, 0, 1, 1, 1, 0, 0, 0, 0],
        vec![83, 69, 65, 76, 69, 88, 80, 0, 0, 2, 1, 0, 0, 0, 0, 0],
        vec![83, 69, 65, 76, 69, 88, 80, 0, 0, 2, 1, 3, 0, 0, 0, 0],
        vec![83, 69, 65, 76, 69, 88, 80, 0, 0, 2, 1, 1, 1, 0, 0, 0],
        vec![83, 69, 65, 76, 69, 88, 80, 0, 0, 3, 1, 1, 0, 0, 0, 0],
    ] {
        f.write("vault.expected", &bytes);
        assert!(VaultFiles::open(f.path()).is_err());
        assert_eq!(fs::read(f.directory.join("vault.expected")).unwrap(), bytes);
        assert_eq!(fs::read(f.directory.join("vault.bin")).unwrap().len(), 119);
        f.neighbor();
    }
}

#[test]
fn unsafe_marker_and_directory_metadata_never_admit_removal() {
    for variant in [
        "symlink",
        "hardlink",
        "directory",
        "fifo",
        "mode",
        "directory-mode",
    ] {
        let f = Fixture::new();
        let path = f.directory.join("vault.expected");
        match variant {
            "symlink" => {
                fs::remove_file(&path).unwrap();
                symlink(f.directory.join("neighbor"), &path).unwrap();
            }
            "hardlink" => fs::hard_link(&path, f.directory.join("alias")).unwrap(),
            "directory" => {
                fs::remove_file(&path).unwrap();
                fs::create_dir(&path).unwrap();
            }
            "fifo" => {
                fs::remove_file(&path).unwrap();
                let name = CString::new(path.as_os_str().as_bytes()).unwrap();
                assert_eq!(unsafe { libc::mkfifo(name.as_ptr(), 0o600) }, 0);
            }
            "mode" => fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap(),
            _ => fs::set_permissions(&f.directory, fs::Permissions::from_mode(0o755)).unwrap(),
        }
        assert!(VaultFiles::open(f.path()).is_err());
        assert!(f.marker_present());
        assert!(f.directory.join("vault.bin").exists());
        f.neighbor();
    }
}

#[test]
fn metadata_change_after_preflight_preserves_ciphertext_and_marker() {
    let f = Fixture::new();
    let files = f.open();
    let mut linked = false;
    let result = files.remove_ciphertext_with(&mut |stage| {
        if stage == "ciphertext-unlink" && !linked {
            linked = true;
            fs::hard_link(
                f.directory.join("vault.bin"),
                f.directory.join("late-alias"),
            )?;
        }
        Ok(())
    });
    assert!(linked && result.is_err());
    assert!(f.directory.join("vault.bin").exists());
    assert!(f.marker_present());
    f.neighbor();
}

#[test]
fn malformed_linked_special_or_public_ciphertext_is_not_removed() {
    for variant in ["symlink", "hardlink", "directory", "fifo", "mode"] {
        let f = Fixture::new();
        let path = f.directory.join("vault.bin");
        match variant {
            "symlink" => {
                fs::remove_file(&path).unwrap();
                symlink(f.directory.join("neighbor"), &path).unwrap();
            }
            "hardlink" => {
                fs::hard_link(&path, f.directory.join("alias")).unwrap();
            }
            "directory" => {
                fs::remove_file(&path).unwrap();
                fs::create_dir(&path).unwrap();
            }
            "fifo" => {
                fs::remove_file(&path).unwrap();
                let name = CString::new(path.as_os_str().as_bytes()).unwrap();
                assert_eq!(unsafe { libc::mkfifo(name.as_ptr(), 0o600) }, 0);
            }
            _ => fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap(),
        }
        assert!(f.open().remove_ciphertext().is_err());
        assert!(fs::symlink_metadata(path).is_ok());
        assert!(f.marker_present());
        f.neighbor();
    }
}

#[test]
fn malformed_or_unsafe_temporary_fails_preflight_before_any_unlink() {
    for variant in [
        "symlink",
        "hardlink",
        "directory",
        "mode",
        "oversize",
        "name",
    ] {
        let f = Fixture::new();
        let path = f.directory.join(".vault-stale.tmp");
        f.write(".vault-stale.tmp", &[0; 80]);
        match variant {
            "symlink" => {
                fs::remove_file(&path).unwrap();
                symlink(f.directory.join("neighbor"), &path).unwrap();
            }
            "hardlink" => fs::hard_link(&path, f.directory.join("alias")).unwrap(),
            "directory" => {
                fs::remove_file(&path).unwrap();
                fs::create_dir(&path).unwrap();
            }
            "mode" => fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap(),
            "oversize" => f.write(".vault-stale.tmp", &[0; 120]),
            _ => f.write(".vault-!.tmp", &[0; 80]),
        }
        assert!(f.open().remove_ciphertext().is_err());
        assert_eq!(fs::read(f.directory.join("vault.bin")).unwrap().len(), 119);
        assert!(f.marker_present());
        f.neighbor();
    }
}

#[test]
fn bounded_enumeration_refuses_overfull_storage_without_unlinking() {
    for temporary in [false, true] {
        let f = Fixture::new();
        for i in 0..if temporary { 65 } else { 257 } {
            f.write(
                &if temporary {
                    format!(".vault-{i}.tmp")
                } else {
                    format!("neighbor-{i}")
                },
                &[],
            );
        }
        if let Ok(files) = VaultFiles::open(f.path()) {
            assert!(files.remove_ciphertext().is_err());
        }
        assert!(f.marker_present());
        assert!(f.directory.join("vault.bin").exists());
        f.neighbor();
    }
}

#[test]
fn replaced_directory_or_marker_is_preserved_and_rejected() {
    let f = Fixture::new();
    let files = f.open();
    fs::rename(
        f.directory.join("vault.expected"),
        f.directory.join("old-marker"),
    )
    .unwrap();
    f.write("vault.expected", &files.marker_bytes);
    assert!(files.remove_ciphertext().is_err());
    assert!(f.marker_present());
    let original = f.root.join("original");
    fs::rename(&f.directory, &original).unwrap();
    fs::create_dir(&f.directory).unwrap();
    fs::set_permissions(&f.directory, fs::Permissions::from_mode(0o700)).unwrap();
    assert!(files.remove_ciphertext().is_err());
    assert!(original.join("vault.bin").exists());
    assert!(original.join("vault.expected").exists());
}

#[test]
fn file_mutation_failure_cuts_never_remove_marker_early_or_touch_neighbors() {
    for stage in [
        "ciphertext-unlink",
        "ciphertext-sync",
        "ciphertext-absence",
        "marker-unlink",
        "marker-sync",
        "marker-absence",
    ] {
        let f = Fixture::new();
        let files = f.open();
        let mut reached = false;
        let mut fail = |step: &str| {
            if step == stage {
                reached = true;
                Err(io::Error::from(ErrorKind::Other))
            } else {
                Ok(())
            }
        };
        if stage.starts_with("ciphertext") {
            assert!(files.remove_ciphertext_with(&mut fail).is_err());
        } else {
            files.remove_ciphertext().unwrap();
            assert!(files.remove_marker_with(&mut fail).is_err());
        }
        assert!(reached);
        assert_eq!(
            f.marker_present(),
            !["marker-sync", "marker-absence"].contains(&stage)
        );
        f.neighbor();
    }
}

#[test]
fn native_file_ownership_rejects_stale_steps_and_close_without_touching_replacement() {
    use super::super::VaultNativeStatus as Status;
    let first = Fixture::new();
    let second = Fixture::new();
    let owners = VaultFileOwners::new();
    let old = owners.begin(first.path()).unwrap();
    assert!(matches!(owners.begin(second.path()), Err(Status::Pending)));
    assert_eq!(owners.step(&[0; 32], 0), Status::InvalidHandle);
    assert_eq!(owners.close(&old), Status::Ok);
    assert!(first.marker_present());
    assert!(first.directory.join("vault.bin").exists());
    let current = owners.begin(second.path()).unwrap();
    assert_ne!(current, old);
    assert_eq!(owners.step(&old, 0), Status::InvalidHandle);
    assert_eq!(owners.close(&old), Status::InvalidHandle);
    assert_eq!(owners.step(&current, 99), Status::InvalidInput);
    assert_eq!(owners.step(&current, 0), Status::Ok);
    assert_eq!(owners.step(&current, 1), Status::Ok);
    assert!(second.marker_present());
    assert_eq!(owners.step(&current, 2), Status::Ok);
    assert_eq!(owners.step(&current, 3), Status::Ok);
    assert_eq!(owners.close(&current), Status::Ok);
    assert_eq!(owners.close(&current), Status::InvalidHandle);
    first.neighbor();
    second.neighbor();
}
