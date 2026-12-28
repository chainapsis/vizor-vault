//! Process-wide native storage areas and the fixed-name settings policy.

use std::{
    ffi::{c_char, c_void},
    io,
    panic::{AssertUnwindSafe, catch_unwind},
    slice,
    sync::Mutex,
};

use crate::native_api::VaultNativeStatus;

pub(crate) mod files;
mod policy;
pub(crate) mod security_log;
pub(crate) mod wallet_files;

pub use files::vault_take_storage_full_notice;
use files::{Directory, Protection};
use policy::policy_setting_logged;
pub use security_log::{
    VAULT_SECURITY_EVENT_BEGIN, VAULT_SECURITY_EVENT_CANCEL, VAULT_SECURITY_EVENT_END,
    VAULT_SECURITY_EVENT_FLUSH_PENDING, VAULT_SECURITY_EVENT_RECORD, VAULT_SECURITY_FLAG_LOG_FLUSH,
    VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED, VAULT_SECURITY_SOURCE_IGNORED,
    VAULT_SECURITY_SOURCE_NETWORK, VAULT_SECURITY_SOURCE_PASSCODE_CHANGED,
    VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED, VAULT_SECURITY_SOURCE_ROUND_RESPONSE,
    VAULT_SECURITY_SOURCE_SETUP_CREATED, VAULT_SECURITY_SOURCE_SETUP_RESTORED,
    VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED, vault_security_event,
    vault_security_log_flush, vault_security_log_read, vault_security_signal,
};
use wallet_files::WalletFiles;

pub const VAULT_STORAGE_AREA_VAULT: u32 = 1;
pub const VAULT_STORAGE_AREA_SECURITY_LOG: u32 = 2;
pub const VAULT_STORAGE_AREA_POLICY: u32 = 3;

pub const VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION: u32 = 1;
pub const VAULT_POLICY_SETTING_AUTO_LOCK: u32 = 2;

pub const VAULT_POLICY_OP_BOOTSTRAP: u32 = 1;
pub const VAULT_POLICY_OP_READ: u32 = 2;
pub const VAULT_POLICY_OP_SET: u32 = 3;
/// Reads only the in-memory cached value without file I/O; unavailable when
/// not loaded or failed.
pub const VAULT_POLICY_OP_READ_CACHED: u32 = 4;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VaultStorageProtection {
    pub context: *mut c_void,
    pub apply: Option<unsafe extern "C" fn(*mut c_void, *const c_char, u32) -> u32>,
    pub verify: Option<unsafe extern "C" fn(*mut c_void, *const c_char, u32) -> u32>,
}

struct Areas {
    vault: Option<WalletFiles>,
    security_log_installed: bool,
    policy: Option<Directory>,
}

impl Areas {
    const fn new() -> Self {
        Self {
            vault: None,
            security_log_installed: false,
            policy: None,
        }
    }
}

static AREAS: Mutex<Areas> = Mutex::new(Areas::new());

#[cfg(test)]
thread_local! {
    static WALLET_HOLD_COUNT: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
pub(crate) fn reset_wallet_hold_count() {
    WALLET_HOLD_COUNT.with(|count| count.set(0));
}

#[cfg(test)]
pub(crate) fn wallet_hold_count() -> usize {
    WALLET_HOLD_COUNT.with(|count| count.get())
}

fn storage_error() -> io::Error {
    io::Error::new(io::ErrorKind::NotFound, "storage area is not installed")
}

pub(crate) fn with_policy<R>(body: impl FnOnce(&Directory) -> io::Result<R>) -> io::Result<R> {
    let areas = AREAS
        .lock()
        .map_err(|_| io::Error::other("storage lock poisoned"))?;
    let directory = areas.policy.as_ref().ok_or_else(storage_error)?;
    body(directory)
}

pub(crate) fn with_wallet<R>(
    body: impl FnOnce(&mut WalletFiles) -> io::Result<R>,
) -> io::Result<R> {
    #[cfg(test)]
    WALLET_HOLD_COUNT.with(|count| count.set(count.get().saturating_add(1)));
    let mut areas = AREAS
        .lock()
        .map_err(|_| io::Error::other("storage lock poisoned"))?;
    let wallet = areas.vault.as_mut().ok_or_else(storage_error)?;
    body(wallet)
}

/// Installs one fixed storage area once per process. `area` is
/// `VAULT_STORAGE_AREA_*`; `path` is an absolute directory path. iOS requires
/// both protection callbacks, while Android passes a null callback pointer and
/// Rust enforces owner, link count and permissions directly.
///
/// # Safety
/// `path` must be valid for `len` readable bytes. When `protection` is non-null
/// it must point to a valid `VaultStorageProtection` whose callbacks remain
/// callable for the life of the process and never re-enter Rust.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_storage_install(
    area: u32,
    path: *const u8,
    len: usize,
    protection: *const VaultStorageProtection,
) -> VaultNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        if !matches!(
            area,
            VAULT_STORAGE_AREA_VAULT | VAULT_STORAGE_AREA_SECURITY_LOG | VAULT_STORAGE_AREA_POLICY
        ) {
            return VaultNativeStatus::InvalidInput;
        }
        let protection = if protection.is_null() {
            None
        } else {
            // SAFETY: the caller supplies a live protection descriptor for this call.
            let raw = unsafe { *protection };
            let Some(protection) = Protection::new(raw.context, raw.apply, raw.verify) else {
                return VaultNativeStatus::InvalidInput;
            };
            Some(protection)
        };
        if cfg!(target_os = "ios") && protection.is_none() {
            return VaultNativeStatus::Unavailable;
        }
        if path.is_null() || len == 0 || len > 4096 {
            return VaultNativeStatus::InvalidInput;
        }
        // SAFETY: the caller guarantees `len` readable bytes at `path`.
        let path = unsafe { slice::from_raw_parts(path, len) };
        {
            let Ok(mut areas) = AREAS.lock() else {
                return VaultNativeStatus::Internal;
            };
            let occupied = match area {
                VAULT_STORAGE_AREA_VAULT => areas.vault.is_some(),
                VAULT_STORAGE_AREA_SECURITY_LOG => areas.security_log_installed,
                VAULT_STORAGE_AREA_POLICY => areas.policy.is_some(),
                _ => return VaultNativeStatus::InvalidInput,
            };
            if occupied {
                return VaultNativeStatus::Pending;
            }
            let directory = match Directory::open_or_create(path, protection) {
                Ok(directory) => directory,
                Err(_) => return VaultNativeStatus::Unavailable,
            };
            match area {
                VAULT_STORAGE_AREA_VAULT => {
                    let Ok(wallet) = WalletFiles::new(directory) else {
                        return VaultNativeStatus::Unavailable;
                    };
                    areas.vault = Some(wallet);
                }
                VAULT_STORAGE_AREA_SECURITY_LOG => {
                    if security_log::install(directory).is_err() {
                        return VaultNativeStatus::Unavailable;
                    }
                    areas.security_log_installed = true;
                }
                VAULT_STORAGE_AREA_POLICY => areas.policy = Some(directory),
                _ => return VaultNativeStatus::InvalidInput,
            }
        }
        if area == VAULT_STORAGE_AREA_POLICY {
            policy::storage_installed();
        }
        VaultNativeStatus::Ok
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VaultPolicyResult {
    pub status: VaultNativeStatus,
    pub value: u32,
    /// `VAULT_SECURITY_FLAG_LOG_FLUSH` when native should schedule
    /// `vault_security_log_flush` on the log worker.
    pub flags: u32,
}

/// Applies one settings policy operation and, on a changed `SET` in an
/// eligible open vault, queues `ActivityKind::Settings` with `local_day` in
/// Rust's security log owner.
#[unsafe(no_mangle)]
pub extern "C" fn vault_policy_setting_logged(
    setting: u32,
    op: u32,
    value: u32,
    facts: u32,
    local_day: u32,
) -> VaultPolicyResult {
    catch_unwind(AssertUnwindSafe(|| {
        let (status, result, flags) = policy_setting_logged(setting, op, value, facts, local_day);
        VaultPolicyResult {
            status,
            value: result,
            flags,
        }
    }))
    .unwrap_or(VaultPolicyResult {
        status: VaultNativeStatus::Internal,
        value: 0,
        flags: 0,
    })
}

/// XCTest isolation for per-test temporary vault areas. Only the Simulator
/// Debug testable feature exports this symbol; device and release builds omit it.
#[cfg(feature = "native-test-isolation")]
#[unsafe(no_mangle)]
pub extern "C" fn vault_test_reset_vault_storage() -> VaultNativeStatus {
    crate::ffi_guard(
        || match AREAS.lock() {
            Ok(mut areas) => {
                areas.vault = None;
                VaultNativeStatus::Ok
            }
            Err(_) => VaultNativeStatus::Internal,
        },
        || crate::VaultNativeStatus::Internal,
    )
}

#[cfg(test)]
static TEST_VAULT_PATH: Mutex<Option<std::path::PathBuf>> = Mutex::new(None);
#[cfg(test)]
static TEST_SECURITY_LOG_PATH: Mutex<Option<std::path::PathBuf>> = Mutex::new(None);

/// Installs a fresh vault-area directory for the legacy wallet API tests that
/// still drive the replacement field contract through their shared call helper.
#[cfg(test)]
pub(crate) fn ensure_test_wallet_storage() {
    {
        let Ok(areas) = AREAS.lock() else {
            return;
        };
        if areas.vault.is_some() {
            return;
        }
    }
    let mut nonce = [0u8; 8];
    if getrandom::fill(&mut nonce).is_err() {
        return;
    }
    let directory = std::env::temp_dir().join(format!(
        "vault-wallet-helper-{}-{}",
        std::process::id(),
        hex::encode(nonce)
    ));
    use std::os::unix::ffi::OsStrExt;
    let path = directory.as_os_str().as_bytes().to_vec();
    // SAFETY: path is live for this call and host tests use null protection.
    let status = unsafe {
        vault_storage_install(
            VAULT_STORAGE_AREA_VAULT,
            path.as_ptr(),
            path.len(),
            std::ptr::null(),
        )
    };
    if status == VaultNativeStatus::Ok
        && let Ok(mut tracked) = TEST_VAULT_PATH.lock()
    {
        *tracked = Some(directory);
    }
    let log_installed = AREAS.lock().is_ok_and(|areas| areas.security_log_installed);
    if !log_installed {
        let mut nonce = [0_u8; 8];
        if getrandom::fill(&mut nonce).is_err() {
            return;
        }
        let directory = std::env::temp_dir().join(format!(
            "vault-wallet-helper-log-{}-{}",
            std::process::id(),
            hex::encode(nonce)
        ));
        use std::os::unix::ffi::OsStrExt;
        let path = directory.as_os_str().as_bytes().to_vec();
        // SAFETY: path is live for this call and host tests use null protection.
        let status = unsafe {
            vault_storage_install(
                VAULT_STORAGE_AREA_SECURITY_LOG,
                path.as_ptr(),
                path.len(),
                std::ptr::null(),
            )
        };
        if status == VaultNativeStatus::Ok
            && let Ok(mut tracked) = TEST_SECURITY_LOG_PATH.lock()
        {
            *tracked = Some(directory);
        }
    }
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    if let Ok(mut areas) = AREAS.lock() {
        areas.vault = None;
        areas.security_log_installed = false;
        areas.policy = None;
    } else {
        let mut areas = AREAS
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        areas.vault = None;
        areas.security_log_installed = false;
        areas.policy = None;
        AREAS.clear_poison();
    }
    if let Ok(mut tracked) = TEST_VAULT_PATH.lock()
        && let Some(directory) = tracked.take()
    {
        let _ = std::fs::remove_dir_all(directory);
    }
    if let Ok(mut tracked) = TEST_SECURITY_LOG_PATH.lock()
        && let Some(directory) = tracked.take()
    {
        let _ = std::fs::remove_dir_all(directory);
    }
    files::clear_fault();
    policy::reset_for_test();
    security_log::reset_for_test();
}
