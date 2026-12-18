//! Publish and remove vault files through the Android filesystem APIs.

use super::*;

use std::{
    ffi::CString,
    fs::File,
    os::fd::{AsRawFd, FromRawFd},
    os::unix::fs::MetadataExt,
};

static REMOVAL_FILES: crate::vault_files::VaultFileOwners =
    crate::vault_files::VaultFileOwners::new();

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_beginVaultRemovalFiles<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    directory: JByteArray<'local>,
) -> jbyteArray {
    catch_unwind(AssertUnwindSafe(|| {
        let opened = (|| {
            let length = env
                .get_array_length(&directory)
                .map_err(|_| VaultNativeStatus::InvalidInput)?;
            if !(1..=4096).contains(&length) {
                return Err(VaultNativeStatus::InvalidInput);
            }
            let bytes = env
                .convert_byte_array(&directory)
                .map_err(|_| VaultNativeStatus::InvalidInput)?;
            let path = CString::new(bytes).map_err(|_| VaultNativeStatus::InvalidInput)?;
            REMOVAL_FILES.begin(path)
        })();
        let (status, token) = match opened {
            Ok(token) => (VaultNativeStatus::Ok, token),
            Err(status) => (status, [0; 32]),
        };
        match native_packet(&env, status, &token) {
            Ok(packet) => packet,
            Err(_) => {
                if status == VaultNativeStatus::Ok {
                    let _ = REMOVAL_FILES.close(&token);
                }
                ptr::null_mut()
            }
        }
    }))
    .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_stepVaultRemovalFiles<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
    stage: jint,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let token = match native_token(&env, &token) {
            Ok(token) => token,
            Err(status) => return status as jint,
        };
        if stage < 0 {
            return VaultNativeStatus::InvalidInput as jint;
        }
        REMOVAL_FILES.step(&token.bytes, stage as u32) as jint
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_closeVaultRemovalFiles<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    token: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| match native_token(&env, &token) {
        Ok(token) => REMOVAL_FILES.close(&token.bytes) as jint,
        Err(status) => status as jint,
    }))
    .unwrap_or(VaultNativeStatus::Internal as jint)
}

/// Publish one enumerated fixed vault filename using Android API 30's atomic
/// no-replace rename. App SELinux policy prohibits hard links.
/// Status: 0 published, 1 target exists, 2 unsupported, 3 storage/input failure.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_keplr_vizor_vault_NativeBridge_publishVaultFile<'local>(
    env: JNIEnv<'local>,
    _object: JObject<'local>,
    directory: JByteArray<'local>,
    temporary: JByteArray<'local>,
    target: JByteArray<'local>,
) -> jint {
    catch_unwind(AssertUnwindSafe(|| {
        let bounded = |array: &JByteArray<'_>, maximum| {
            let length = env.get_array_length(array).ok()?;
            if length <= 0 || length as usize > maximum {
                return None;
            }
            env.convert_byte_array(array).ok()
        };
        let Some(directory) = bounded(&directory, 4096) else {
            return 3;
        };
        let Some(temporary) = bounded(&temporary, 128) else {
            return 3;
        };
        let Some(target) = bounded(&target, 128) else {
            return 3;
        };
        let Some(target) = VaultPublishTarget::parse(&target, &temporary) else {
            return 3;
        };
        if !directory.starts_with(b"/") {
            return 3;
        }
        let (Ok(directory), Ok(temporary)) = (CString::new(directory), CString::new(temporary))
        else {
            return 3;
        };
        publish_vault_file(&directory, &temporary, target).unwrap_or(3)
    }))
    .unwrap_or(3)
}

#[derive(Clone, Copy)]
enum VaultPublishTarget {
    Record,
    Expectation,
    PendingCreation,
}

impl VaultPublishTarget {
    fn parse(name: &[u8], temporary: &[u8]) -> Option<Self> {
        let (target, prefix, middle_suffix) = match name {
            b"vault.bin" => (Self::Record, b".vault-".as_slice(), b".tmp".as_slice()),
            b"vault.expected" => (
                Self::Expectation,
                b".expected-".as_slice(),
                b".tmp".as_slice(),
            ),
            b"vault.creation.pending" => (
                Self::PendingCreation,
                b".creation-".as_slice(),
                b".prepare.tmp".as_slice(),
            ),
            _ => return None,
        };
        if !temporary.starts_with(prefix)
            || !temporary.ends_with(middle_suffix)
            || temporary.len() <= prefix.len() + middle_suffix.len()
            || !temporary[prefix.len()..temporary.len() - middle_suffix.len()]
                .iter()
                .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
        {
            return None;
        }
        Some(target)
    }

    fn name(self) -> &'static std::ffi::CStr {
        match self {
            Self::Record => c"vault.bin",
            Self::Expectation => c"vault.expected",
            Self::PendingCreation => c"vault.creation.pending",
        }
    }

    fn size(self) -> u64 {
        match self {
            Self::Record => 119,
            Self::Expectation => 16,
            Self::PendingCreation => 247,
        }
    }
}

fn publish_vault_file(
    directory: &CString,
    temporary: &CString,
    target: VaultPublishTarget,
) -> Option<jint> {
    // SAFETY: Both C strings are bounded, NUL-terminated and live through the
    // call. Owned Files close each successfully opened descriptor exactly once.
    let directory_fd = unsafe {
        libc::open(
            directory.as_ptr(),
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if directory_fd < 0 {
        return None;
    }
    let directory = unsafe { File::from_raw_fd(directory_fd) };
    let source_fd = unsafe {
        libc::openat(
            directory.as_raw_fd(),
            temporary.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
        )
    };
    if source_fd < 0 {
        return None;
    }
    let source = unsafe { File::from_raw_fd(source_fd) };
    let metadata = source.metadata().ok()?;
    if !metadata.is_file()
        || metadata.len() != target.size()
        || metadata.nlink() != 1
        || metadata.uid() != unsafe { libc::getuid() }
        || metadata.mode() & 0o077 != 0
    {
        return None;
    }
    // The same opened directory anchors both names. An existing regular file,
    // directory or symlink is preserved by the kernel, without a check/use race.
    let result = unsafe {
        libc::renameat2(
            directory.as_raw_fd(),
            temporary.as_ptr(),
            directory.as_raw_fd(),
            target.name().as_ptr(),
            libc::RENAME_NOREPLACE as libc::c_uint,
        )
    };
    if result == 0 {
        return Some(0);
    }
    Some(match std::io::Error::last_os_error().raw_os_error() {
        Some(libc::EEXIST) => 1,
        Some(libc::ENOSYS | libc::EOPNOTSUPP | libc::EINVAL) => 2,
        _ => 3,
    })
}
