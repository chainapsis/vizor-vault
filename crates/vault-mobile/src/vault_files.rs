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
/// Every expectation marker starts with its domain and form, then has the
/// platform's profile, the network and four zero bytes.
pub(crate) const MARKER_HEAD: [u8; 10] = [83, 69, 65, 76, 69, 88, 80, 0, 0, 2];
/// Exact current Android expectation form that explicit removal may retire.
/// Removal never needs the protected record, so either current network value
/// remains removable through the same explicit final intent.
fn known_marker(bytes: &[u8; 16]) -> bool {
    bytes[..10] == MARKER_HEAD
        && [1, 2].contains(&bytes[10])
        && [1, 2].contains(&bytes[11])
        && bytes[12..] == [0; 4]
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

    pub(super) fn begin(&self, path: CString) -> Result<[u8; 32], super::VaultNativeStatus> {
        use super::VaultNativeStatus as Status;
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

    pub(super) fn step(&self, token: &[u8; 32], stage: u32) -> super::VaultNativeStatus {
        use super::VaultNativeStatus as Status;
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

    pub(super) fn close(&self, token: &[u8; 32]) -> super::VaultNativeStatus {
        use super::VaultNativeStatus as Status;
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
mod tests;
