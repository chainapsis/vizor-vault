//! Fixed-name Android ciphertext removal, anchored to one verified directory.
//! The platform coordinator owns intent, Keystore deletion and exclusion. This
//! module reads only public installation metadata, never a vault payload.

use std::{
    ffi::{CStr, CString},
    fs::{File, Metadata},
    io::{self, ErrorKind},
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::fs::{FileExt, MetadataExt},
    },
};

const MAX_ENTRIES: usize = 256;
const MAX_TEMPORARIES: usize = 64;

fn invalid() -> io::Error {
    io::Error::from(ErrorKind::InvalidData)
}
fn same(a: &Metadata, b: &Metadata) -> bool {
    a.dev() == b.dev() && a.ino() == b.ino()
}
/// Exact Android expectation forms that explicit removal may retire: the
/// historical unbound version 1 and the network-bound version 2. Removal
/// never needs the protected record, so a foreign or legacy installation is
/// removable only through this same explicit final intent.
fn known_marker(bytes: &[u8; 16]) -> bool {
    const DOMAIN: [u8; 9] = [83, 69, 65, 76, 69, 88, 80, 0, 0];
    bytes[..9] == DOMAIN
        && [1, 2].contains(&bytes[10])
        && match bytes[9] {
            1 => bytes[11..] == [0; 5],
            2 => [1, 2].contains(&bytes[11]) && bytes[12..] == [0; 4],
            _ => false,
        }
}
fn private_file(meta: &Metadata) -> bool {
    // SAFETY: getuid has no pointer or ownership arguments.
    meta.is_file()
        && meta.uid() == unsafe { libc::getuid() }
        && meta.nlink() == 1
        && meta.mode() & 0o077 == 0
}

pub(super) struct VaultFiles {
    directory: File,
    path: CString,
    identity: Metadata,
    marker: File,
    marker_identity: Metadata,
    marker_bytes: [u8; 16],
}

impl VaultFiles {
    pub(super) fn open(path: CString) -> io::Result<Self> {
        if !path.as_bytes().starts_with(b"/") || path.as_bytes().len() > 4096 {
            return Err(invalid());
        }
        // SAFETY: bounded C string lives through open; File takes this fresh fd.
        let descriptor = unsafe {
            libc::open(
                path.as_ptr(),
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            )
        };
        if descriptor < 0 {
            return Err(io::Error::last_os_error());
        }
        let directory = unsafe { File::from_raw_fd(descriptor) };
        let identity = directory.metadata()?;
        if !identity.is_dir()
            || identity.uid() != unsafe { libc::getuid() }
            || identity.mode() & 0o077 != 0
        {
            return Err(invalid());
        }
        let marker = Self::open_at(&directory, c"vault.expected")?.ok_or_else(invalid)?;
        let marker_identity = marker.metadata()?;
        if !private_file(&marker_identity) || marker_identity.len() != 16 {
            return Err(invalid());
        }
        let mut marker_bytes = [0; 16];
        marker.read_exact_at(&mut marker_bytes, 0)?;
        if !known_marker(&marker_bytes) {
            return Err(invalid());
        }
        let value = Self {
            directory,
            path,
            identity,
            marker,
            marker_identity,
            marker_bytes,
        };
        value.require_marker()?;
        // Explicit removal never interprets or cleans creation transactions.
        // Reconciliation under the process storage owner must remove every
        // matching artifact first; any leftover blocks retirement unchanged.
        value.require_no_creation_artifacts()?;
        Ok(value)
    }

    fn open_at(directory: &File, name: &CStr) -> io::Result<Option<File>> {
        // SAFETY: directory owns a live fd; name is a fixed or bounded basename.
        // NONBLOCK makes FIFO/special-file corruption a bounded failure.
        let descriptor = unsafe {
            libc::openat(
                directory.as_raw_fd(),
                name.as_ptr(),
                libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
            )
        };
        if descriptor >= 0 {
            return Ok(Some(unsafe { File::from_raw_fd(descriptor) }));
        }
        let failure = io::Error::last_os_error();
        if failure.raw_os_error() == Some(libc::ENOENT) {
            Ok(None)
        } else {
            Err(failure)
        }
    }

    fn require_directory(&self) -> io::Result<()> {
        let current = std::fs::symlink_metadata(std::path::Path::new(
            std::ffi::OsStr::from_bytes(self.path.as_bytes()),
        ))?;
        if !current.is_dir()
            || !same(&self.identity, &current)
            || current.uid() != self.identity.uid()
            || current.mode() & 0o077 != 0
        {
            return Err(invalid());
        }
        Ok(())
    }

    fn require_marker(&self) -> io::Result<()> {
        self.require_directory()?;
        let current = Self::open_at(&self.directory, c"vault.expected")?.ok_or_else(invalid)?;
        let meta = current.metadata()?;
        if !same(&self.marker_identity, &meta) || !private_file(&meta) || meta.len() != 16 {
            return Err(invalid());
        }
        let mut bytes = [0; 16];
        self.marker.read_exact_at(&mut bytes, 0)?;
        if bytes != self.marker_bytes {
            return Err(invalid());
        }
        Ok(())
    }

    fn creation_artifact(name: &[u8]) -> bool {
        name == b"vault.creation.pending"
            || name.starts_with(b".creation-")
            || name.starts_with(b".expected-")
    }

    fn temporary(name: &[u8]) -> io::Result<bool> {
        if !name.starts_with(b".vault-") {
            return Ok(false);
        }
        if name.len() <= 11
            || name.len() > 64
            || !name.ends_with(b".tmp")
            || !name[7..name.len() - 4]
                .iter()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
        {
            return Err(invalid());
        }
        Ok(true)
    }

    fn names(&self) -> io::Result<Vec<CString>> {
        // Open a fresh directory description so enumeration never shares a
        // consumed offset with a previous verification on the held directory.
        let fresh = Self::open_at(&self.directory, c".")?.ok_or_else(invalid)?;
        let descriptor = std::os::fd::IntoRawFd::into_raw_fd(fresh);
        let pointer = unsafe { libc::fdopendir(descriptor) };
        if pointer.is_null() {
            let failure = io::Error::last_os_error();
            unsafe {
                libc::close(descriptor);
            }
            return Err(failure);
        }
        struct Entries(*mut libc::DIR);
        impl Drop for Entries {
            fn drop(&mut self) {
                unsafe {
                    libc::closedir(self.0);
                }
            }
        }
        let entries = Entries(pointer);
        let mut result = Vec::new();
        for _ in 0..=MAX_ENTRIES {
            // SAFETY: readdir's name lives until the next call on this exclusively
            // owned DIR. Copy it before continuing; errno distinguishes EOF.
            unsafe {
                *errno_pointer() = 0;
            }
            let entry = unsafe { libc::readdir(entries.0) };
            if entry.is_null() {
                if io::Error::last_os_error().raw_os_error() != Some(0) {
                    return Err(io::Error::last_os_error());
                }
                return Ok(result);
            }
            let name = unsafe { CStr::from_ptr((*entry).d_name.as_ptr()) };
            result.push(name.to_owned());
        }
        Err(invalid())
    }

    fn require_no_creation_artifacts(&self) -> io::Result<()> {
        if self
            .names()?
            .iter()
            .any(|name| Self::creation_artifact(name.to_bytes()))
        {
            return Err(invalid());
        }
        Ok(())
    }

    fn temporaries(&self) -> io::Result<Vec<CString>> {
        let mut result = Vec::new();
        for name in self.names()? {
            if Self::creation_artifact(name.to_bytes()) {
                return Err(invalid());
            }
            if Self::temporary(name.to_bytes())? {
                if result.len() == MAX_TEMPORARIES {
                    return Err(invalid());
                }
                result.push(name);
            }
        }
        Ok(result)
    }

    fn checked_file(&self, name: &CStr, temporary: bool) -> io::Result<Option<File>> {
        let Some(file) = Self::open_at(&self.directory, name)? else {
            return Ok(None);
        };
        let metadata = file.metadata()?;
        if !private_file(&metadata) || (temporary && metadata.len() > 119) {
            return Err(invalid());
        }
        Ok(Some(file))
    }

    fn unlink_exact(&self, name: &CStr, expected: &File) -> io::Result<()> {
        let current = Self::open_at(&self.directory, name)?.ok_or_else(invalid)?;
        let metadata = current.metadata()?;
        if !same(&expected.metadata()?, &metadata) || !private_file(&metadata) {
            return Err(invalid());
        }
        if unsafe { libc::unlinkat(self.directory.as_raw_fd(), name.as_ptr(), 0) } != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    pub(super) fn remove_ciphertext(&self) -> io::Result<()> {
        self.remove_ciphertext_with(&mut |_| Ok(()))
    }

    fn remove_ciphertext_with(
        &self,
        step: &mut dyn FnMut(&str) -> io::Result<()>,
    ) -> io::Result<()> {
        self.require_marker()?;
        let mut files = Vec::new();
        if let Some(file) = self.checked_file(c"vault.bin", false)? {
            files.push((CString::from(c"vault.bin"), file));
        }
        for name in self.temporaries()? {
            let file = self.checked_file(&name, true)?.ok_or_else(invalid)?;
            files.push((name, file));
        }
        for (name, file) in files {
            step("ciphertext-unlink")?;
            self.unlink_exact(&name, &file)?;
        }
        step("ciphertext-sync")?;
        self.directory.sync_all()?;
        step("ciphertext-absence")?;
        self.require_ciphertext_absent()?;
        self.require_marker()
    }

    pub(super) fn require_ciphertext_absent(&self) -> io::Result<()> {
        self.require_directory()?;
        if Self::open_at(&self.directory, c"vault.bin")?.is_some()
            || !self.temporaries()?.is_empty()
        {
            return Err(invalid());
        }
        Ok(())
    }

    pub(super) fn remove_marker(&self) -> io::Result<()> {
        self.remove_marker_with(&mut |_| Ok(()))
    }

    fn remove_marker_with(&self, step: &mut dyn FnMut(&str) -> io::Result<()>) -> io::Result<()> {
        self.require_marker()?;
        self.require_ciphertext_absent()?;
        step("marker-unlink")?;
        self.unlink_exact(c"vault.expected", &self.marker)?;
        step("marker-sync")?;
        self.directory.sync_all()?;
        step("marker-absence")?;
        self.require_ciphertext_absent()?;
        if Self::open_at(&self.directory, c"vault.expected")?.is_some() {
            return Err(invalid());
        }
        Ok(())
    }
}

use std::os::unix::ffi::OsStrExt;
unsafe fn errno_pointer() -> *mut libc::c_int {
    #[cfg(target_os = "android")]
    {
        unsafe { libc::__errno() }
    }
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        unsafe { libc::__error() }
    }
    #[cfg(target_os = "linux")]
    {
        unsafe { libc::__errno_location() }
    }
}

/// Native-only exact ownership of the held filesystem descriptors. Unknown or
/// stale tokens cannot close or mutate a replacement directory reservation.
pub(super) struct VaultFileOwners(std::sync::Mutex<Option<([u8; 32], VaultFiles)>>);
impl VaultFileOwners {
    pub(super) const fn new() -> Self {
        Self(std::sync::Mutex::new(None))
    }

    pub(super) fn begin(&self, path: CString) -> Result<[u8; 32], super::SealNativeStatus> {
        use super::SealNativeStatus as Status;
        let mut slot = self.0.lock().map_err(|_| Status::Internal)?;
        if slot.is_some() {
            return Err(Status::Pending);
        }
        let mut token = [0; 32];
        getrandom::fill(&mut token).map_err(|_| Status::Unavailable)?;
        if token == [0; 32] {
            return Err(Status::Unavailable);
        }
        let files = VaultFiles::open(path).map_err(|_| Status::Internal)?;
        *slot = Some((token, files));
        Ok(token)
    }

    pub(super) fn step(&self, token: &[u8; 32], stage: u32) -> super::SealNativeStatus {
        use super::SealNativeStatus as Status;
        let Ok(slot) = self.0.lock() else {
            return Status::Internal;
        };
        let Some((expected, files)) = slot.as_ref() else {
            return Status::InvalidHandle;
        };
        if expected != token {
            return Status::InvalidHandle;
        }
        let result = match stage {
            0 => files.remove_ciphertext(),
            1 => files
                .require_ciphertext_absent()
                .and_then(|()| files.require_marker()),
            2 => files.remove_marker(),
            3 => files.require_ciphertext_absent().and_then(|()| {
                if VaultFiles::open_at(&files.directory, c"vault.expected")?.is_some() {
                    Err(invalid())
                } else {
                    Ok(())
                }
            }),
            _ => return Status::InvalidInput,
        };
        if result.is_ok() {
            Status::Ok
        } else {
            Status::Internal
        }
    }

    pub(super) fn close(&self, token: &[u8; 32]) -> super::SealNativeStatus {
        use super::SealNativeStatus as Status;
        let Ok(mut slot) = self.0.lock() else {
            return Status::Internal;
        };
        if slot.as_ref().is_none_or(|(expected, _)| expected != token) {
            return Status::InvalidHandle;
        }
        slot.take();
        Status::Ok
    }
}

#[cfg(test)]
mod tests {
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
            let root = std::env::temp_dir().join(format!("seal-removal-{}", hex::encode(nonce)));
            let directory = root.join("vault");
            fs::create_dir_all(&directory).unwrap();
            fs::set_permissions(&directory, fs::Permissions::from_mode(0o700)).unwrap();
            let value = Self { root, directory };
            value.write(
                "vault.expected",
                &[83, 69, 65, 76, 69, 88, 80, 0, 0, 1, 1, 0, 0, 0, 0, 0],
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
    fn legacy_and_network_bound_markers_are_both_removable() {
        for marker in [
            [83, 69, 65, 76, 69, 88, 80, 0, 0, 1, 2, 0, 0, 0, 0, 0],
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
            match VaultFiles::open(f.path()) {
                Ok(files) => assert!(files.remove_ciphertext().is_err()),
                Err(_) => {}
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
        use super::super::SealNativeStatus as Status;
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
}
