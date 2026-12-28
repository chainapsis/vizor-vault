//! Fixed-name storage primitives anchored to one verified directory descriptor.
//!
//! Every path operation uses the held directory fd (`openat`, `renameat`,
//! `unlinkat`). Files must be regular, owned by this process, single-link and
//! private. The optional platform protection callback applies before the first
//! byte of a new temporary or directory and verifies every read and renamed
//! target.

use std::{
    ffi::{CStr, CString, c_char, c_void},
    fs::{File, Metadata},
    io::{self, ErrorKind, Write},
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::{
            ffi::OsStrExt,
            fs::{DirBuilderExt, FileExt, MetadataExt},
        },
    },
    path::Path,
};

// One process-wide notice, independent of operation results and durability.
// Concurrent failures coalesce. No path, wallet identity or retry authority.
static STORAGE_FULL: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

fn observe_write_error(error: &io::Error) {
    if error.kind() == ErrorKind::StorageFull || error.raw_os_error() == Some(libc::ENOSPC) {
        STORAGE_FULL.store(true, std::sync::atomic::Ordering::Relaxed);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_take_storage_full_notice() -> u32 {
    crate::ffi_guard(
        || {
            STORAGE_FULL
                .swap(false, std::sync::atomic::Ordering::Relaxed)
                .into()
        },
        || 0,
    )
}

const MAX_PATH_BYTES: usize = 4096;

fn invalid() -> io::Error {
    io::Error::from(ErrorKind::InvalidData)
}

fn same(a: &Metadata, b: &Metadata) -> bool {
    a.dev() == b.dev() && a.ino() == b.ino()
}

fn private_file(meta: &Metadata) -> bool {
    // SAFETY: getuid has no pointer or ownership arguments.
    meta.is_file()
        && meta.uid() == unsafe { libc::getuid() }
        && meta.nlink() == 1
        && meta.mode() & 0o077 == 0
}

type ProtectionCallback = unsafe extern "C" fn(*mut c_void, *const c_char, u32) -> u32;

#[derive(Debug)]
pub(crate) struct ProtectionFailure;
impl std::fmt::Display for ProtectionFailure {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("storage protection failed")
    }
}
impl std::error::Error for ProtectionFailure {}

#[derive(Clone, Copy)]
pub(crate) struct Protection {
    context: usize,
    apply: ProtectionCallback,
    verify: ProtectionCallback,
}

impl Protection {
    pub(crate) fn new(
        context: *mut c_void,
        apply: Option<ProtectionCallback>,
        verify: Option<ProtectionCallback>,
    ) -> Option<Self> {
        Some(Self {
            context: context as usize,
            apply: apply?,
            verify: verify?,
        })
    }

    fn call(&self, apply: bool, path: &CStr, directory: bool) -> io::Result<()> {
        let callback = if apply { self.apply } else { self.verify };
        // SAFETY: the native callback owns its context, path is a live NUL
        // terminated string for this call, and the contract forbids re-entry
        // into Rust. A nonzero answer is a storage failure at this point.
        let status = unsafe {
            callback(
                self.context as *mut c_void,
                path.as_ptr(),
                u32::from(directory),
            )
        };
        if status == 0 {
            Ok(())
        } else if apply && status == 3 {
            Err(ErrorKind::StorageFull.into())
        } else if status == 2 {
            // Callback code 2 is a confirmed protection mismatch; any other
            // nonzero answer means the check could not establish mismatch.
            Err(io::Error::new(
                ErrorKind::PermissionDenied,
                ProtectionFailure,
            ))
        } else {
            Err(io::Error::new(
                ErrorKind::PermissionDenied,
                "storage protection check failed",
            ))
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum FaultStage {
    BeforeParentSync,
    BeforeWrite,
    BeforeRename,
    AfterRename,
    BeforeDirectorySync,
    BeforeUnlink,
    AfterUnlink,
    BeforeCommitDirectorySync,
}

#[cfg(feature = "native-test-isolation")]
static TEST_FILE_SYNC_FAILURE: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

/// XCTest-only F_FULLFSYNC/fsync failure injection for the installed vault area.
#[cfg(feature = "native-test-isolation")]
#[unsafe(no_mangle)]
pub extern "C" fn vault_test_fail_next_file_sync() -> crate::native_api::VaultNativeStatus {
    crate::ffi_guard(
        || {
            TEST_FILE_SYNC_FAILURE.store(true, std::sync::atomic::Ordering::SeqCst);
            crate::native_api::VaultNativeStatus::Ok
        },
        || crate::VaultNativeStatus::Internal,
    )
}

#[cfg(test)]
type FaultAction = Box<dyn FnOnce() -> io::Result<()>>;

#[cfg(test)]
thread_local! {
    static FAULT: std::cell::RefCell<Option<(FaultStage, usize, FaultAction)>> =
        const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
pub(crate) fn arm_fault(stage: FaultStage, action: impl FnOnce() -> io::Result<()> + 'static) {
    FAULT.with(|slot| *slot.borrow_mut() = Some((stage, 0, Box::new(action))));
}

#[cfg(test)]
pub(crate) fn arm_fault_after(
    stage: FaultStage,
    skip: usize,
    action: impl FnOnce() -> io::Result<()> + 'static,
) {
    FAULT.with(|slot| *slot.borrow_mut() = Some((stage, skip, Box::new(action))));
}

#[cfg(test)]
pub(crate) fn clear_fault() {
    FAULT.with(|slot| {
        slot.borrow_mut().take();
    });
}

fn fault(stage: FaultStage) -> io::Result<()> {
    #[cfg(test)]
    {
        let armed = FAULT.with(|slot| {
            let mut current = slot.borrow_mut();
            if current
                .as_ref()
                .is_some_and(|(armed, _, _)| *armed == stage)
            {
                if current.as_ref().is_some_and(|(_, skip, _)| *skip == 0) {
                    current.take().map(|(_, _, action)| action)
                } else {
                    if let Some((_, skip, _)) = current.as_mut() {
                        *skip -= 1;
                    }
                    None
                }
            } else {
                None
            }
        });
        if let Some(action) = armed {
            return action();
        }
    }
    let _ = stage;
    Ok(())
}

#[cfg_attr(not(test), allow(dead_code))]
pub(crate) struct Directory {
    path: CString,
    fd: File,
    device: u64,
    inode: u64,
    uid: u32,
    protection: Option<Protection>,
}

fn sync_parent(path: &Path) -> io::Result<()> {
    let parent = path.parent().ok_or_else(invalid)?;
    let fd = File::open(parent)?;
    fault(FaultStage::BeforeParentSync)?;
    // SAFETY: fd owns the open parent. Apple directory metadata uses fsync.
    if unsafe { libc::fsync(fd.as_raw_fd()) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

fn create_parent_directories(path: &CStr) -> io::Result<()> {
    let item = Path::new(std::ffi::OsStr::from_bytes(path.to_bytes()));
    let mut missing = Vec::new();
    for ancestor in item.ancestors().skip(1) {
        match std::fs::metadata(ancestor) {
            Ok(meta) if meta.is_dir() => {
                // A previous attempt may have created this level but failed to
                // sync its parent. Deeper levels are only created after sync.
                if ancestor.parent().is_some() {
                    sync_parent(ancestor)?;
                }
                break;
            }
            Ok(_) => return Err(invalid()),
            Err(err) if err.kind() == ErrorKind::NotFound => missing.push(ancestor),
            Err(err) => return Err(err),
        }
    }
    for directory in missing.into_iter().rev() {
        if let Err(err) = std::fs::DirBuilder::new().mode(0o700).create(directory)
            && err.kind() != ErrorKind::AlreadyExists
        {
            return Err(err);
        }
        sync_parent(directory)?;
    }
    Ok(())
}

fn open_descriptor(path: &CStr) -> io::Result<File> {
    // SAFETY: `path` is a live NUL terminated absolute path. O_NOFOLLOW refuses
    // a final symlink; File takes this fresh descriptor.
    let descriptor = unsafe {
        libc::open(
            path.as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if descriptor < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(unsafe { File::from_raw_fd(descriptor) })
}

impl Directory {
    pub(crate) fn open_or_create(path: &[u8], protection: Option<Protection>) -> io::Result<Self> {
        Self::install_directory(path, protection).inspect_err(observe_write_error)
    }

    fn install_directory(path: &[u8], protection: Option<Protection>) -> io::Result<Self> {
        if path.is_empty()
            || !path.starts_with(b"/")
            || path.len() > MAX_PATH_BYTES
            || path.contains(&0)
        {
            return Err(invalid());
        }
        let path = CString::new(path).map_err(|_| invalid())?;
        let fd = match open_descriptor(&path) {
            Ok(fd) => {
                // A prior mkdir may have succeeded just before fsync failed.
                sync_parent(Path::new(std::ffi::OsStr::from_bytes(path.as_bytes())))?;
                fd
            }
            Err(failure) if failure.raw_os_error() == Some(libc::ENOENT) => {
                create_parent_directories(&path)?;
                // SAFETY: `path` is a live NUL terminated absolute path whose
                // parent directories now exist.
                let status = unsafe { libc::mkdir(path.as_ptr(), 0o700) };
                if status != 0 {
                    let failure = io::Error::last_os_error();
                    if failure.raw_os_error() != Some(libc::EEXIST) {
                        return Err(failure);
                    }
                }
                let fd = open_descriptor(&path)?;
                // SAFETY: fd is a fresh live descriptor owned by `fd`.
                if unsafe { libc::fchmod(fd.as_raw_fd(), 0o700) } != 0 {
                    return Err(io::Error::last_os_error());
                }
                sync_parent(Path::new(std::ffi::OsStr::from_bytes(path.as_bytes())))?;
                fd
            }
            Err(failure) => return Err(failure),
        };
        let meta = fd.metadata()?;
        // SAFETY: getuid has no pointer or ownership arguments.
        let own_uid = unsafe { libc::getuid() };
        if !meta.is_dir() || meta.uid() != own_uid || meta.mode() & 0o077 != 0 {
            return Err(invalid());
        }
        let value = Self {
            path,
            fd,
            device: meta.dev(),
            inode: meta.ino(),
            uid: meta.uid(),
            protection,
        };
        if let Some(protection) = value.protection {
            protection.call(true, &value.path, true)?;
            protection.call(false, &value.path, true)?;
        }
        Ok(value)
    }

    #[cfg(test)]
    pub(crate) fn path_for_test(&self) -> &CString {
        &self.path
    }

    /// Whether a read failure proves the fixed file's own shape, type, mode,
    /// owner, link count or protection is unusable rather than a transient
    /// descriptor/device/permission failure.
    pub(crate) fn structural_error(error: &io::Error) -> bool {
        error.kind() == ErrorKind::InvalidData
            || error.raw_os_error() == Some(libc::ELOOP)
            || error
                .get_ref()
                .is_some_and(|inner| inner.downcast_ref::<ProtectionFailure>().is_some())
    }

    pub(crate) fn require_directory(&self) -> io::Result<()> {
        let current = std::fs::symlink_metadata(Path::new(std::ffi::OsStr::from_bytes(
            self.path.as_bytes(),
        )))?;
        if !current.is_dir()
            || current.dev() != self.device
            || current.ino() != self.inode
            || current.uid() != self.uid
            || current.mode() & 0o077 != 0
        {
            return Err(invalid());
        }
        Ok(())
    }

    fn file_path(&self, name: &CStr) -> io::Result<CString> {
        let directory = self.path.to_str().map_err(|_| invalid())?;
        let name = name.to_str().map_err(|_| invalid())?;
        if name.is_empty() || name.contains('/') {
            return Err(invalid());
        }
        let full = format!("{directory}/{name}");
        if full.len() > MAX_PATH_BYTES {
            return Err(invalid());
        }
        CString::new(full).map_err(|_| invalid())
    }

    fn apply_file(&self, name: &CStr) -> io::Result<()> {
        if let Some(protection) = self.protection {
            let path = self.file_path(name)?;
            protection.call(true, &path, false)?;
        }
        Ok(())
    }

    fn verify_file(&self, name: &CStr) -> io::Result<()> {
        if let Some(protection) = self.protection {
            let path = self.file_path(name)?;
            protection.call(false, &path, false)?;
        }
        Ok(())
    }

    fn open_at(&self, name: &CStr) -> io::Result<Option<File>> {
        // SAFETY: the directory owns a live fd and `name` is a bounded basename.
        // O_NONBLOCK makes FIFO or special-file corruption a bounded failure.
        let descriptor = unsafe {
            libc::openat(
                self.fd.as_raw_fd(),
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

    pub(crate) fn read_exact(
        &self,
        name: &CStr,
        expected_len: usize,
    ) -> io::Result<Option<Vec<u8>>> {
        self.require_directory()?;
        let file = match self.open_at(name) {
            Ok(Some(file)) => file,
            Ok(None) => return Ok(None),
            Err(error) => {
                if error.raw_os_error() == Some(libc::EACCES) {
                    // A mode that removes owner read still proves the fixed
                    // file is structurally unusable; transient descriptor/device
                    // permission failures stay non-structural.
                    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
                    // SAFETY: directory owns a live fd and name is bounded;
                    // AT_SYMLINK_NOFOLLOW stats the entry without opening it.
                    if unsafe {
                        libc::fstatat(
                            self.fd.as_raw_fd(),
                            name.as_ptr(),
                            &mut stat,
                            libc::AT_SYMLINK_NOFOLLOW,
                        )
                    } == 0
                    {
                        let mode = stat.st_mode;
                        let regular = (mode & libc::S_IFMT) == libc::S_IFREG;
                        let own = stat.st_uid == unsafe { libc::getuid() };
                        let private = stat.st_nlink == 1 && mode & 0o077 == 0;
                        let readable = mode & 0o400 != 0;
                        if !regular || !own || !private || !readable {
                            return Err(invalid());
                        }
                    }
                }
                return Err(error);
            }
        };
        let meta = file.metadata()?;
        if !private_file(&meta) || meta.len() != expected_len as u64 {
            return Err(invalid());
        }
        self.verify_file(name)?;
        let mut bytes = vec![0u8; expected_len];
        file.read_exact_at(&mut bytes, 0)?;
        let after = file.metadata()?;
        if !same(&meta, &after) || !private_file(&after) || after.len() != expected_len as u64 {
            return Err(invalid());
        }
        Ok(Some(bytes))
    }

    fn require_replaceable(&self, name: &CStr) -> io::Result<()> {
        let Some(existing) = self.open_at(name)? else {
            return Ok(());
        };
        let meta = existing.metadata()?;
        if !private_file(&meta) {
            return Err(invalid());
        }
        Ok(())
    }

    pub(crate) fn write_atomic(&self, name: &CStr, bytes: &[u8]) -> io::Result<()> {
        self.write_atomic_disposition(name, bytes)
            .map_err(|(error, _)| error)
    }

    /// Reports whether the target name may already point at the new bytes.
    pub(crate) fn write_atomic_disposition(
        &self,
        name: &CStr,
        bytes: &[u8],
    ) -> Result<(), (io::Error, bool)> {
        self.replace_file(name, bytes)
            .inspect_err(|(error, _)| observe_write_error(error))
    }

    fn replace_file(&self, name: &CStr, bytes: &[u8]) -> Result<(), (io::Error, bool)> {
        self.require_directory().map_err(|error| (error, false))?;
        self.require_replaceable(name)
            .map_err(|error| (error, false))?;
        fault(FaultStage::BeforeWrite).map_err(|error| (error, false))?;
        let mut nonce = [0u8; 8];
        getrandom::fill(&mut nonce)
            .map_err(|_| (io::Error::other("random source unavailable"), false))?;
        let name_text = name.to_str().map_err(|_| (invalid(), false))?;
        if name_text.is_empty() || name_text.contains('/') || name_text.len() > 64 {
            return Err((invalid(), false));
        }
        let temporary = CString::new(format!(".{name_text}.{}.tmp", hex::encode(nonce)))
            .map_err(|_| (invalid(), false))?;
        // SAFETY: directory owns a live fd; temporary is a fixed bounded
        // basename; the mode creates a private regular file exactly once.
        let descriptor = unsafe {
            libc::openat(
                self.fd.as_raw_fd(),
                temporary.as_ptr(),
                libc::O_WRONLY
                    | libc::O_CREAT
                    | libc::O_EXCL
                    | libc::O_NOFOLLOW
                    | libc::O_NONBLOCK
                    | libc::O_CLOEXEC,
                0o600,
            )
        };
        if descriptor < 0 {
            return Err((io::Error::last_os_error(), false));
        }
        let mut file = unsafe { File::from_raw_fd(descriptor) };
        let mut renamed = false;
        let outcome = (|| -> io::Result<()> {
            // SAFETY: file is a live fresh regular-file descriptor.
            if unsafe { libc::fchmod(file.as_raw_fd(), 0o600) } != 0 {
                return Err(io::Error::last_os_error());
            }
            self.apply_file(&temporary)?;
            file.write_all(bytes)?;
            // SAFETY: file is a live descriptor; fsync or F_FULLFSYNC is
            // required before the rename and never degrades to the other.
            #[cfg(target_os = "ios")]
            let synced = unsafe { libc::fcntl(file.as_raw_fd(), libc::F_FULLFSYNC) } == 0;
            #[cfg(not(target_os = "ios"))]
            let synced = unsafe { libc::fsync(file.as_raw_fd()) } == 0;
            #[cfg(feature = "native-test-isolation")]
            let injected_sync_failure =
                TEST_FILE_SYNC_FAILURE.swap(false, std::sync::atomic::Ordering::SeqCst);
            #[cfg(not(feature = "native-test-isolation"))]
            let injected_sync_failure = false;
            if injected_sync_failure || !synced {
                return Err(if injected_sync_failure {
                    io::Error::from_raw_os_error(libc::EIO)
                } else {
                    io::Error::last_os_error()
                });
            }
            fault(FaultStage::BeforeRename)?;
            // SAFETY: both names are live NUL terminated basenames and both
            // operations stay anchored to the held directory descriptor.
            if unsafe {
                libc::renameat(
                    self.fd.as_raw_fd(),
                    temporary.as_ptr(),
                    self.fd.as_raw_fd(),
                    name.as_ptr(),
                )
            } != 0
            {
                return Err(io::Error::last_os_error());
            }
            renamed = true;
            self.verify_file(name)?;
            fault(FaultStage::AfterRename)?;
            fault(FaultStage::BeforeDirectorySync)?;
            self.sync_directory()
        })();
        drop(file);
        if outcome.is_err() && !renamed {
            // Abandoned temporary cleanup ignores protection verification.
            // SAFETY: temporary is a live basename in the held directory.
            unsafe {
                libc::unlinkat(self.fd.as_raw_fd(), temporary.as_ptr(), 0);
            }
        }
        outcome.map_err(|error| (error, renamed))
    }

    pub(crate) fn sync_directory(&self) -> io::Result<()> {
        // SAFETY: the directory owns a live directory descriptor. Both
        // platforms use directory fsync, never Apple F_FULLFSYNC, for mkdir-like
        // metadata durability.
        if unsafe { libc::fsync(self.fd.as_raw_fd()) } != 0 {
            return Err(io::Error::last_os_error()).inspect_err(observe_write_error);
        }
        Ok(())
    }

    /// Removes abandoned atomic-write temporaries for the fixed vault names at
    /// startup so an old encrypted document cannot outlive its deletion. Only
    /// exact `.<name>.<16 hex>.tmp` entries are unlinked, without following links.
    pub(crate) fn remove_abandoned_temporaries(&self, bases: &[&[u8]]) -> io::Result<()> {
        self.require_directory()?;
        let path = Path::new(std::ffi::OsStr::from_bytes(self.path.to_bytes()));
        let mut removed = false;
        for entry in std::fs::read_dir(path)? {
            let entry = entry?;
            let name = entry.file_name();
            let bytes = name.as_bytes();
            let abandoned = bases.iter().any(|base| {
                let prefix = 1 + base.len() + 1;
                bytes.len() == prefix + 16 + 4
                    && bytes.first() == Some(&b'.')
                    && &bytes[1..1 + base.len()] == *base
                    && bytes[1 + base.len()] == b'.'
                    && bytes[prefix..prefix + 16].iter().all(u8::is_ascii_hexdigit)
                    && bytes[prefix + 16..] == *b".tmp"
            });
            if !abandoned {
                continue;
            }
            let name = CString::new(bytes).map_err(|_| invalid())?;
            fault(FaultStage::BeforeUnlink)?;
            // SAFETY: name is a live basename in the held directory.
            if unsafe { libc::unlinkat(self.fd.as_raw_fd(), name.as_ptr(), 0) } != 0 {
                let error = io::Error::last_os_error();
                if error.raw_os_error() != Some(libc::ENOENT) {
                    return Err(error);
                }
            } else {
                removed = true;
            }
        }
        if removed {
            self.sync_directory()?;
        }
        Ok(())
    }

    /// Unlinks one exact basename without following links and without syncing
    /// the directory. Returns `Ok(true)` if an entry was removed, `Ok(false)` if
    /// it was already absent.
    pub(crate) fn unlink_if_present(&self, name: &CStr) -> io::Result<bool> {
        self.require_directory()?;
        fault(FaultStage::BeforeUnlink)?;
        // SAFETY: name is a live basename in the held directory; unlinkat
        // removes the named entry without following a symbolic link.
        if unsafe { libc::unlinkat(self.fd.as_raw_fd(), name.as_ptr(), 0) } != 0 {
            let failure = io::Error::last_os_error();
            if failure.raw_os_error() == Some(libc::ENOENT) {
                return Ok(false);
            }
            return Err(failure);
        }
        Ok(true)
    }

    /// Removes abandoned atomic-write temporaries for 64-hex security-log files
    /// (`.<64 hex>.<16 hex>.tmp` or legacy `.<64 hex>.tmp`) without following
    /// links, then syncs the directory when any entry was removed.
    pub(crate) fn remove_abandoned_hex_temporaries(&self) -> io::Result<()> {
        self.require_directory()?;
        let path = Path::new(std::ffi::OsStr::from_bytes(self.path.to_bytes()));
        let mut removed = false;
        for entry in std::fs::read_dir(path)? {
            let entry = entry?;
            let name = entry.file_name();
            let bytes = name.as_bytes();
            let is_legacy = bytes.len() == 1 + 64 + 4
                && bytes[0] == b'.'
                && bytes[1..65].iter().all(u8::is_ascii_hexdigit)
                && &bytes[65..] == b".tmp";
            let is_staged = bytes.len() == 1 + 64 + 1 + 16 + 4
                && bytes[0] == b'.'
                && bytes[1..65].iter().all(u8::is_ascii_hexdigit)
                && bytes[65] == b'.'
                && bytes[66..82].iter().all(u8::is_ascii_hexdigit)
                && &bytes[82..] == b".tmp";
            if !is_legacy && !is_staged {
                continue;
            }
            let name = CString::new(bytes).map_err(|_| invalid())?;
            if self.unlink_if_present(&name)? {
                removed = true;
            }
        }
        if removed {
            self.sync_directory()?;
        }
        Ok(())
    }

    /// Unlinks the exact fixed name without following links or accepting its
    /// type, mode or link count, then syncs the directory. Used only to discard
    /// an unusable auxiliary checkpoint so the fixed name can be recreated.
    pub(crate) fn unlink_fixed_and_sync(&self, name: &CStr) -> io::Result<()> {
        self.require_directory()?;
        fault(FaultStage::BeforeUnlink)?;
        // SAFETY: name is a live basename in the held directory; unlinkat
        // removes the named entry without following a symbolic link.
        if unsafe { libc::unlinkat(self.fd.as_raw_fd(), name.as_ptr(), 0) } != 0 {
            let failure = io::Error::last_os_error();
            if failure.raw_os_error() == Some(libc::ENOENT) {
                return Ok(());
            }
            return Err(failure);
        }
        if fault(FaultStage::AfterUnlink).is_err()
            || fault(FaultStage::BeforeCommitDirectorySync).is_err()
        {
            return Err(io::Error::other("unlink durability fence failed"));
        }
        self.sync_directory()
    }

    /// Removes a validated existing file and syncs the directory. `Ok(false)`
    /// means the unlink happened but the durability barrier failed after it.
    pub(crate) fn remove_and_sync(&self, name: &CStr) -> io::Result<bool> {
        self.require_directory()?;
        let Some(file) = self.open_at(name)? else {
            return Err(invalid());
        };
        let meta = file.metadata()?;
        if !private_file(&meta) {
            return Err(invalid());
        }
        drop(file);
        fault(FaultStage::BeforeUnlink)?;
        // SAFETY: name is a live basename in the held directory.
        if unsafe { libc::unlinkat(self.fd.as_raw_fd(), name.as_ptr(), 0) } != 0 {
            return Err(io::Error::last_os_error());
        }
        if fault(FaultStage::AfterUnlink).is_err()
            || fault(FaultStage::BeforeCommitDirectorySync).is_err()
        {
            return Ok(false);
        }
        match self.sync_directory() {
            Ok(()) => Ok(true),
            Err(_) => Ok(false),
        }
    }
}

#[cfg(test)]
mod tests;
