use super::*;
use std::{
    ffi::c_void,
    fs,
    os::unix::fs::{PermissionsExt, symlink},
};

struct Fixture {
    root: std::path::PathBuf,
    directory: std::path::PathBuf,
}

impl Fixture {
    fn new() -> Self {
        let mut nonce = [0u8; 16];
        getrandom::fill(&mut nonce).unwrap();
        let root = std::env::temp_dir().join(format!("vault-storage-{}", hex::encode(nonce)));
        fs::create_dir_all(&root).unwrap();
        let directory = root.join("policy");
        Self { root, directory }
    }

    fn path(&self) -> Vec<u8> {
        self.directory.as_os_str().as_bytes().to_vec()
    }

    fn open(&self) -> Directory {
        Directory::open_or_create(&self.path(), None).unwrap()
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

#[test]
fn storage_full_notice_preserves_atomic_disposition_and_is_consumed_once() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let directory = f.open();
    directory.write_atomic(c"value", &[1]).unwrap();
    assert_eq!(vault_take_storage_full_notice(), 0);
    for (stage, error, renamed, notice) in [
        (
            FaultStage::BeforeWrite,
            io::Error::other("ENOSPC"),
            false,
            0,
        ),
        (
            FaultStage::BeforeRename,
            io::Error::from_raw_os_error(libc::EIO),
            false,
            0,
        ),
        (
            FaultStage::BeforeRename,
            io::Error::from_raw_os_error(libc::ENOSPC),
            false,
            1,
        ),
        (
            FaultStage::BeforeDirectorySync,
            ErrorKind::StorageFull.into(),
            true,
            1,
        ),
    ] {
        arm_fault(stage, move || Err(error));
        let (_, published) = directory
            .write_atomic_disposition(c"value", &[2])
            .unwrap_err();
        assert_eq!(published, renamed);
        assert_eq!(vault_take_storage_full_notice(), notice);
        assert_eq!(vault_take_storage_full_notice(), 0);
        assert_eq!(
            directory.read_exact(c"value", 1).unwrap(),
            Some(vec![if renamed { 2 } else { 1 }])
        );
    }
}

#[test]
fn atomic_write_read_and_remove_are_exact_and_leave_no_temporary() {
    let f = Fixture::new();
    let directory = f.open();
    assert_eq!(directory.read_exact(c"value", 2).unwrap(), None);
    directory.write_atomic(c"value", &[1, 60]).unwrap();
    assert_eq!(
        directory.read_exact(c"value", 2).unwrap(),
        Some(vec![1, 60])
    );
    let meta = fs::symlink_metadata(f.directory.join("value")).unwrap();
    assert_eq!(meta.mode() & 0o777, 0o600);
    assert_eq!(meta.nlink(), 1);
    let names: Vec<_> = fs::read_dir(&f.directory)
        .unwrap()
        .map(|entry| entry.unwrap().file_name())
        .collect();
    assert_eq!(names, vec![std::ffi::OsString::from("value")]);
    assert!(directory.remove_and_sync(c"value").unwrap());
    assert_eq!(directory.read_exact(c"value", 2).unwrap(), None);
    assert!(directory.remove_and_sync(c"value").is_err());
}

#[test]
fn relaxed_or_wrongly_sized_files_are_rejected() {
    let f = Fixture::new();
    let directory = f.open();
    directory.write_atomic(c"value", &[1, 1]).unwrap();
    let path = f.directory.join("value");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o640)).unwrap();
    assert!(directory.read_exact(c"value", 2).is_err());

    fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
    assert!(directory.read_exact(c"value", 1).is_err());
    assert!(directory.read_exact(c"value", 3).is_err());
    assert_eq!(directory.read_exact(c"absent", 2).unwrap(), None);
}

#[test]
fn symlink_hardlink_fifo_and_directory_entries_are_rejected() {
    let f = Fixture::new();
    let directory = f.open();
    let outside = f.root.join("outside");
    fs::write(&outside, [1, 1]).unwrap();
    fs::set_permissions(&outside, fs::Permissions::from_mode(0o600)).unwrap();

    symlink(&outside, f.directory.join("link")).unwrap();
    assert!(directory.read_exact(c"link", 2).is_err());
    assert!(directory.write_atomic(c"link", &[1, 1]).is_err());
    assert!(directory.remove_and_sync(c"link").is_err());
    assert_eq!(fs::read(&outside).unwrap(), vec![1, 1]);

    fs::hard_link(&outside, f.directory.join("hard")).unwrap();
    assert!(directory.read_exact(c"hard", 2).is_err());

    let fifo = CString::new(f.directory.join("fifo").to_str().unwrap()).unwrap();
    // SAFETY: fifo is a live NUL terminated path in the fixture directory.
    assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
    assert!(directory.read_exact(c"fifo", 2).is_err());

    fs::create_dir(f.directory.join("dir")).unwrap();
    fs::set_permissions(f.directory.join("dir"), fs::Permissions::from_mode(0o700)).unwrap();
    assert!(directory.read_exact(c"dir", 2).is_err());

    let link = f.root.join("link-directory");
    symlink(&f.directory, &link).unwrap();
    assert!(Directory::open_or_create(link.to_str().unwrap().as_bytes(), None).is_err());

    let not_directory = f.root.join("file");
    fs::write(&not_directory, [1]).unwrap();
    fs::set_permissions(&not_directory, fs::Permissions::from_mode(0o600)).unwrap();
    assert!(Directory::open_or_create(not_directory.to_str().unwrap().as_bytes(), None).is_err());

    fs::set_permissions(&f.directory, fs::Permissions::from_mode(0o755)).unwrap();
    assert!(directory.read_exact(c"link", 2).is_err());
}

#[derive(Default)]
struct Probe {
    apply_fail: bool,
    verify_fail: bool,
    apply_calls: usize,
    verify_calls: usize,
    last_directory: Option<bool>,
}

unsafe extern "C" fn probe_apply(
    context: *mut c_void,
    _path: *const c_char,
    directory: u32,
) -> u32 {
    // SAFETY: the test passes a live Probe pointer as context.
    let probe = unsafe { &mut *context.cast::<Probe>() };
    probe.apply_calls += 1;
    probe.last_directory = Some(directory != 0);
    u32::from(probe.apply_fail)
}

unsafe extern "C" fn probe_verify(
    context: *mut c_void,
    _path: *const c_char,
    directory: u32,
) -> u32 {
    // SAFETY: the test passes a live Probe pointer as context.
    let probe = unsafe { &mut *context.cast::<Probe>() };
    probe.verify_calls += 1;
    probe.last_directory = Some(directory != 0);
    u32::from(probe.verify_fail)
}

fn protection(probe: &mut Probe) -> Option<Protection> {
    let context = (probe as *mut Probe).cast::<c_void>();
    Protection::new(context, Some(probe_apply), Some(probe_verify))
}

#[test]
fn protection_applies_to_created_directory_and_temporaries_and_verifies_reads_and_renames() {
    let f = Fixture::new();
    let mut probe = Probe::default();
    let directory = Directory::open_or_create(&f.path(), protection(&mut probe)).unwrap();
    assert_eq!(probe.apply_calls, 1);
    assert_eq!(probe.verify_calls, 1, "verify the directory");
    assert_eq!(probe.last_directory, Some(true));
    directory.write_atomic(c"value", &[1, 30]).unwrap();
    assert_eq!(probe.apply_calls, 2);
    assert_eq!(probe.verify_calls, 2, "verify after rename");
    assert_eq!(probe.last_directory, Some(false));
    assert_eq!(
        directory.read_exact(c"value", 2).unwrap(),
        Some(vec![1, 30])
    );
    assert_eq!(probe.verify_calls, 3, "verify every read");
    assert!(directory.remove_and_sync(c"value").unwrap());
}

#[test]
fn protection_applies_and_verifies_an_existing_directory_on_open() {
    let f = Fixture::new();
    fs::create_dir(&f.directory).unwrap();
    fs::set_permissions(&f.directory, fs::Permissions::from_mode(0o700)).unwrap();
    let mut probe = Probe::default();
    Directory::open_or_create(&f.path(), protection(&mut probe)).unwrap();
    assert_eq!(probe.apply_calls, 1);
    assert_eq!(probe.verify_calls, 1);
    assert_eq!(probe.last_directory, Some(true));

    let f = Fixture::new();
    fs::create_dir(&f.directory).unwrap();
    fs::set_permissions(&f.directory, fs::Permissions::from_mode(0o700)).unwrap();
    let mut probe = Probe {
        verify_fail: true,
        ..Probe::default()
    };
    assert!(Directory::open_or_create(&f.path(), protection(&mut probe)).is_err());
    assert_eq!(probe.apply_calls, 1);
    assert_eq!(probe.verify_calls, 1);
}

#[test]
fn missing_parent_directories_are_created_privately() {
    let f = Fixture::new();
    let nested = f.root.join("missing/child/policy");
    let directory = Directory::open_or_create(nested.as_os_str().as_bytes(), None).unwrap();
    for parent in [
        nested.parent().unwrap(),
        nested.parent().unwrap().parent().unwrap(),
    ] {
        let meta = fs::metadata(parent).unwrap();
        assert!(meta.is_dir());
        assert_eq!(meta.permissions().mode() & 0o777, 0o700);
    }
    directory.write_atomic(c"value", &[1, 30]).unwrap();
    assert_eq!(
        directory.read_exact(c"value", 2).unwrap(),
        Some(vec![1, 30])
    );
}

#[test]
fn protection_failure_at_apply_or_verify_is_storage_failure_and_cleans_temporary() {
    let f = Fixture::new();
    let mut probe = Probe {
        apply_fail: true,
        ..Probe::default()
    };
    assert!(Directory::open_or_create(&f.path(), protection(&mut probe)).is_err());

    let f = Fixture::new();
    let mut probe = Probe::default();
    let directory = Directory::open_or_create(&f.path(), protection(&mut probe)).unwrap();
    probe.apply_fail = true;
    assert!(directory.write_atomic(c"value", &[1, 30]).is_err());
    assert_eq!(fs::read_dir(&f.directory).unwrap().count(), 0);
    assert!(probe.apply_calls >= 2);
    probe.apply_fail = false;
    probe.verify_fail = true;
    assert!(directory.write_atomic(c"value", &[1, 30]).is_err());
    // The rename happened before target verification failed.
    assert!(f.directory.join("value").exists());
    assert!(probe.verify_calls >= 1);
    probe.verify_fail = false;
    probe.apply_fail = true;
    assert!(directory.write_atomic(c"value", &[1, 60]).is_err());
    assert!(directory.read_exact(c"value", 2).is_ok());
    assert!(probe.verify_calls >= 2);
    assert!(probe.apply_calls >= 4);
}

#[test]
fn abandoned_temporaries_of_fixed_wallet_names_are_removed_without_following_links() {
    let f = Fixture::new();
    let directory = f.open();
    let old_document = vec![7u8; 32];
    fs::write(
        f.directory.join(".wallets.bin.0123456789abcdef.tmp"),
        &old_document,
    )
    .unwrap();
    fs::write(
        f.directory.join(".attempts.bin.fedcba9876543210.tmp"),
        [1u8; 4],
    )
    .unwrap();
    fs::write(f.directory.join(".wallets.bin.nothex.tmp"), [2u8; 4]).unwrap();
    fs::write(f.directory.join("wallets.bin"), [3u8; 4]).unwrap();
    directory
        .remove_abandoned_temporaries(&[b"wallets.bin", b"attempts.bin"])
        .unwrap();
    assert!(
        !f.directory
            .join(".wallets.bin.0123456789abcdef.tmp")
            .exists()
    );
    assert!(
        !f.directory
            .join(".attempts.bin.fedcba9876543210.tmp")
            .exists()
    );
    assert_eq!(
        fs::read(f.directory.join(".wallets.bin.nothex.tmp")).unwrap(),
        vec![2; 4]
    );
    assert_eq!(
        fs::read(f.directory.join("wallets.bin")).unwrap(),
        vec![3; 4]
    );
}

#[test]
fn installing_nested_storage_requires_every_parent_sync() {
    for skip in 0..4 {
        let f = Fixture::new();
        let nested = f.directory.join("new").join("area");
        arm_fault_after(FaultStage::BeforeParentSync, skip, || {
            Err(io::Error::other("parent sync failed"))
        });
        let result = Directory::open_or_create(nested.as_os_str().as_bytes(), None);
        clear_fault();
        assert_eq!(result.err().unwrap().to_string(), "parent sync failed");
        arm_fault_after(FaultStage::BeforeParentSync, 0, || {
            Err(io::Error::other("retry sync failed"))
        });
        let retry = Directory::open_or_create(nested.as_os_str().as_bytes(), None);
        clear_fault();
        assert_eq!(retry.err().unwrap().to_string(), "retry sync failed");
        Directory::open_or_create(nested.as_os_str().as_bytes(), None).unwrap();
    }
}
