//! Fixed-name settings policy: one-time address verification publication and
//! the Auto-lock delay. Both records live under the installed policy directory
//! and use the same versioned `[1, ...]` byte form.

use std::{ffi::CStr, io, sync::Mutex};

use super::{
    VAULT_POLICY_OP_BOOTSTRAP, VAULT_POLICY_OP_READ, VAULT_POLICY_OP_READ_CACHED,
    VAULT_POLICY_OP_SET, VAULT_POLICY_SETTING_AUTO_LOCK,
    VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION, files::Directory, with_policy,
};
use crate::{
    native_api::VaultNativeStatus,
    one_time_policy::POLICY,
    viewing_api::{self, auto_lock::AUTO_LOCK_DELAYS_SECONDS},
};

const ONE_TIME_FILE: &CStr = c"one-time-address-verification";
const ONE_TIME_PENDING: &CStr = c"one-time-address-verification.pending";
const AUTO_LOCK_FILE: &CStr = c"auto-lock";
const RECORD_VERSION: u8 = 1;
const PENDING_RECORD: [u8; 1] = [RECORD_VERSION];
const DEFAULT_AUTO_LOCK_DELAY: u32 = 30;

#[derive(Default)]
struct OneTimeState {
    initialized: bool,
    acknowledged: bool,
    unavailable: bool,
}

impl OneTimeState {
    const fn new() -> Self {
        Self {
            initialized: false,
            acknowledged: false,
            unavailable: false,
        }
    }
}

#[derive(Clone, Copy)]
enum AutoLockState {
    Unloaded,
    Ready(u32),
    Failed,
}

struct PolicyOwner {
    one_time: OneTimeState,
    auto_lock: AutoLockState,
}

impl PolicyOwner {
    const fn new() -> Self {
        Self {
            one_time: OneTimeState::new(),
            auto_lock: AutoLockState::Unloaded,
        }
    }

    fn load_auto_lock(&mut self) -> (VaultNativeStatus, u32) {
        let loaded = load_auto_lock_value();
        let result = apply_loaded_auto_lock(loaded);
        self.auto_lock = match loaded {
            Ok(delay) => AutoLockState::Ready(delay),
            Err(()) => AutoLockState::Failed,
        };
        result
    }

    fn read_auto_lock(&mut self) -> (VaultNativeStatus, u32) {
        match self.auto_lock {
            AutoLockState::Ready(delay) => (VaultNativeStatus::Ok, delay),
            AutoLockState::Failed => self.load_auto_lock(),
            AutoLockState::Unloaded => (VaultNativeStatus::Unavailable, 0),
        }
    }

    /// Memory-only read for native observers on the main thread. Never reads
    /// the file; the worker-thread bootstrap owns loading.
    fn read_cached_auto_lock(&self) -> (VaultNativeStatus, u32) {
        match self.auto_lock {
            AutoLockState::Ready(delay) => (VaultNativeStatus::Ok, delay),
            AutoLockState::Unloaded | AutoLockState::Failed => (VaultNativeStatus::Unavailable, 0),
        }
    }

    fn read_cached_one_time(&self) -> (VaultNativeStatus, u32) {
        if self.one_time.initialized && !self.one_time.unavailable {
            (VaultNativeStatus::Ok, u32::from(self.one_time.acknowledged))
        } else {
            (VaultNativeStatus::Unavailable, 0)
        }
    }

    fn bootstrap_one_time(&mut self) -> (VaultNativeStatus, u32) {
        if self.one_time.unavailable {
            if !self.one_time.initialized {
                let status = POLICY.set(0);
                if status == VaultNativeStatus::Ok {
                    self.one_time.initialized = true;
                    return (VaultNativeStatus::Ok, 0);
                }
                return (status, 0);
            }
            return (VaultNativeStatus::Ok, 0);
        }
        if self.one_time.initialized {
            return (VaultNativeStatus::Ok, u32::from(self.one_time.acknowledged));
        }
        let (enabled, failed) = match load_one_time_value() {
            Ok(value) => (value, false),
            Err(()) => (false, true),
        };
        let status = POLICY.set(u32::from(enabled));
        if status != VaultNativeStatus::Ok {
            return (status, 0);
        }
        self.one_time.acknowledged = enabled;
        self.one_time.unavailable = failed;
        self.one_time.initialized = true;
        (VaultNativeStatus::Ok, u32::from(enabled))
    }

    fn read_one_time(&mut self) -> (VaultNativeStatus, u32) {
        let (status, _) = self.bootstrap_one_time();
        if status != VaultNativeStatus::Ok {
            return (status, 0);
        }
        if self.one_time.unavailable {
            (VaultNativeStatus::Unavailable, 0)
        } else {
            (VaultNativeStatus::Ok, u32::from(self.one_time.acknowledged))
        }
    }

    fn set_one_time(&mut self, enabled: bool, facts: u32) -> (VaultNativeStatus, u32) {
        // Refuse before any bootstrap, publication or file write changes state.
        let idle = viewing_api::with_experimental_policy_update(Some(facts), || Ok(()));
        if idle != VaultNativeStatus::Ok {
            return (idle, 0);
        }
        let (bootstrapped, _) = self.bootstrap_one_time();
        if bootstrapped != VaultNativeStatus::Ok {
            return (bootstrapped, 0);
        }
        // Publish OFF first while Rust's own admission still refuses busy work.
        let revoked = POLICY.set(0);
        if revoked != VaultNativeStatus::Ok {
            return (revoked, 0);
        }
        self.one_time.acknowledged = false;
        self.one_time.unavailable = true;
        let mutated = write_one_time_value(enabled).and_then(|()| {
            if enabled && POLICY.set(1) != VaultNativeStatus::Ok {
                return Err(());
            }
            commit_one_time_pending()
        });
        if mutated.is_ok() {
            self.one_time.acknowledged = enabled;
            self.one_time.unavailable = false;
            return (VaultNativeStatus::Ok, u32::from(enabled));
        }
        // A failed publication keeps OFF latched and records whether OFF could
        // be confirmed so the next bootstrap retries publication if not.
        let confirmed = POLICY.set(0) == VaultNativeStatus::Ok;
        self.one_time.initialized = confirmed;
        self.one_time.acknowledged = false;
        self.one_time.unavailable = true;
        (VaultNativeStatus::Unavailable, 0)
    }
}

static OWNER: Mutex<PolicyOwner> = Mutex::new(PolicyOwner::new());

fn invalid() -> io::Error {
    io::Error::from(io::ErrorKind::InvalidData)
}

fn read_record(directory: &Directory, name: &CStr, length: usize) -> io::Result<Option<Vec<u8>>> {
    directory.read_exact(name, length)
}

fn load_one_time_value() -> Result<bool, ()> {
    let pending =
        with_policy(|directory| read_record(directory, ONE_TIME_PENDING, 1)).map_err(|_| ())?;
    if let Some(bytes) = pending {
        if bytes == PENDING_RECORD {
            // An interrupted mutation always reads as the setting fault, OFF.
            return Err(());
        }
        return Err(());
    }
    let value =
        with_policy(|directory| read_record(directory, ONE_TIME_FILE, 2)).map_err(|_| ())?;
    match value {
        None => Ok(false),
        Some(bytes) if bytes[0] == RECORD_VERSION && bytes[1] <= 1 => Ok(bytes[1] == 1),
        Some(_) => Err(()),
    }
}

fn pending_present() -> Result<bool, ()> {
    let pending =
        with_policy(|directory| read_record(directory, ONE_TIME_PENDING, 1)).map_err(|_| ())?;
    match pending {
        None => Ok(false),
        Some(bytes) if bytes == PENDING_RECORD => Ok(true),
        Some(_) => Err(()),
    }
}

fn write_one_time_value(enabled: bool) -> Result<(), ()> {
    with_policy(|directory| directory.write_atomic(ONE_TIME_PENDING, &PENDING_RECORD))
        .map_err(|_| ())?;
    if !pending_present()? {
        return Err(());
    }
    let record = [RECORD_VERSION, u8::from(enabled)];
    with_policy(|directory| directory.write_atomic(ONE_TIME_FILE, &record)).map_err(|_| ())?;
    let observed =
        with_policy(|directory| read_record(directory, ONE_TIME_FILE, 2)).map_err(|_| ())?;
    match observed {
        Some(bytes) if bytes == record => Ok(()),
        _ => Err(()),
    }
}

fn commit_one_time_pending() -> Result<(), ()> {
    if !pending_present()? {
        return Err(());
    }
    // An unlink followed by a durability failure is the existing uncertain
    // commit: the marker is gone, which only reduces capability after reboot.
    with_policy(|directory| directory.remove_and_sync(ONE_TIME_PENDING))
        .map_err(|_| ())
        .map(|_| ())
}

fn valid_delay(value: u32) -> bool {
    AUTO_LOCK_DELAYS_SECONDS.contains(&u64::from(value))
}

fn load_auto_lock_value() -> Result<u32, ()> {
    let record =
        with_policy(|directory| read_record(directory, AUTO_LOCK_FILE, 2)).map_err(|_| ())?;
    match record {
        None => Ok(DEFAULT_AUTO_LOCK_DELAY),
        Some(bytes) if bytes[0] == RECORD_VERSION && valid_delay(u32::from(bytes[1])) => {
            Ok(u32::from(bytes[1]))
        }
        Some(_) => Err(()),
    }
}

fn apply_loaded_auto_lock(result: Result<u32, ()>) -> (VaultNativeStatus, u32) {
    match result {
        Ok(delay) => {
            viewing_api::set_auto_lock_delay_seconds(delay);
            (VaultNativeStatus::Ok, delay)
        }
        Err(()) => {
            // An unreadable preference is an immediate lock, never a grace
            // default.
            viewing_api::set_auto_lock_delay_seconds(0);
            (VaultNativeStatus::Unavailable, 0)
        }
    }
}

fn set_auto_lock(owner: &mut PolicyOwner, value: u32, facts: u32) -> (VaultNativeStatus, u32) {
    if !valid_delay(value) {
        return (VaultNativeStatus::InvalidInput, 0);
    }
    if facts & viewing_api::admission::VAULT_FACT_FOREGROUND == 0 {
        return (VaultNativeStatus::Unavailable, 0);
    }
    let record = [RECORD_VERSION, value as u8];
    let outcome = with_policy(|directory| {
        directory.write_atomic(AUTO_LOCK_FILE, &record)?;
        let observed = read_record(directory, AUTO_LOCK_FILE, 2)?.ok_or_else(invalid)?;
        if observed != record {
            return Err(invalid());
        }
        Ok(())
    });
    if outcome.is_ok() {
        owner.auto_lock = AutoLockState::Ready(value);
        viewing_api::set_auto_lock_delay_seconds(value);
        (VaultNativeStatus::Ok, value)
    } else {
        owner.auto_lock = AutoLockState::Failed;
        viewing_api::set_auto_lock_delay_seconds(0);
        (VaultNativeStatus::Unavailable, 0)
    }
}

pub(super) fn storage_installed() {
    let Ok(mut owner) = OWNER.lock() else {
        return;
    };
    let _ = owner.load_auto_lock();
}

fn policy_setting(setting: u32, op: u32, value: u32, facts: u32) -> (VaultNativeStatus, u32) {
    match setting {
        VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION => {
            if !matches!(
                op,
                VAULT_POLICY_OP_BOOTSTRAP
                    | VAULT_POLICY_OP_READ
                    | VAULT_POLICY_OP_READ_CACHED
                    | VAULT_POLICY_OP_SET
            ) {
                return (VaultNativeStatus::InvalidInput, 0);
            }
            if op == VAULT_POLICY_OP_SET && value > 1 {
                return (VaultNativeStatus::InvalidInput, 0);
            }
            let Ok(mut owner) = OWNER.lock() else {
                return (VaultNativeStatus::Internal, 0);
            };
            match op {
                VAULT_POLICY_OP_BOOTSTRAP => owner.bootstrap_one_time(),
                VAULT_POLICY_OP_READ => owner.read_one_time(),
                VAULT_POLICY_OP_READ_CACHED => owner.read_cached_one_time(),
                VAULT_POLICY_OP_SET => owner.set_one_time(value == 1, facts),
                _ => (VaultNativeStatus::InvalidInput, 0),
            }
        }
        VAULT_POLICY_SETTING_AUTO_LOCK => {
            if !matches!(
                op,
                VAULT_POLICY_OP_BOOTSTRAP
                    | VAULT_POLICY_OP_READ
                    | VAULT_POLICY_OP_READ_CACHED
                    | VAULT_POLICY_OP_SET
            ) {
                return (VaultNativeStatus::InvalidInput, 0);
            }
            let Ok(mut owner) = OWNER.lock() else {
                return (VaultNativeStatus::Internal, 0);
            };
            match op {
                VAULT_POLICY_OP_BOOTSTRAP => owner.load_auto_lock(),
                VAULT_POLICY_OP_READ => owner.read_auto_lock(),
                VAULT_POLICY_OP_READ_CACHED => owner.read_cached_auto_lock(),
                VAULT_POLICY_OP_SET => set_auto_lock(&mut owner, value, facts),
                _ => (VaultNativeStatus::InvalidInput, 0),
            }
        }
        _ => (VaultNativeStatus::InvalidInput, 0),
    }
}

pub(crate) fn policy_setting_logged(
    setting: u32,
    op: u32,
    value: u32,
    facts: u32,
    local_day: u32,
) -> (VaultNativeStatus, u32, u32) {
    // Pause one-time signing until NU9 stabilizes. Both mobile bridges enter
    // here. Leave the process policy at its initial OFF epoch and never load
    // or overwrite a previously enabled record, even on a stale SET.
    if setting == VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION {
        let status = match op {
            VAULT_POLICY_OP_BOOTSTRAP | VAULT_POLICY_OP_READ | VAULT_POLICY_OP_READ_CACHED => {
                VaultNativeStatus::Ok
            }
            VAULT_POLICY_OP_SET if value <= 1 => {
                VaultNativeStatus::OneTimeAddressVerificationDisabled
            }
            _ => VaultNativeStatus::InvalidInput,
        };
        return (status, 0, 0);
    }
    stored_policy_setting_logged(setting, op, value, facts, local_day)
}

fn stored_policy_setting_logged(
    setting: u32,
    op: u32,
    value: u32,
    facts: u32,
    local_day: u32,
) -> (VaultNativeStatus, u32, u32) {
    if op != VAULT_POLICY_OP_SET {
        let (status, result) = policy_setting(setting, op, value, facts);
        return (status, result, 0);
    }
    match setting {
        VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION => {
            if value > 1 {
                return (VaultNativeStatus::InvalidInput, 0, 0);
            }
            let Ok(mut owner) = OWNER.lock() else {
                return (VaultNativeStatus::Internal, 0, 0);
            };
            let previous = owner.read_cached_one_time();
            let initial = super::security_log::begin_policy_capture(facts);
            let (status, result) = owner.set_one_time(value == 1, facts);
            let flags = if status == VaultNativeStatus::Ok
                && previous.0 == VaultNativeStatus::Ok
                && previous.1 != result
            {
                initial.map_or(0, |capture| {
                    super::security_log::complete_policy_change(capture, facts, local_day)
                })
            } else {
                0
            };
            (status, result, flags)
        }
        VAULT_POLICY_SETTING_AUTO_LOCK => {
            let Ok(mut owner) = OWNER.lock() else {
                return (VaultNativeStatus::Internal, 0, 0);
            };
            let previous = owner.read_cached_auto_lock();
            let initial = super::security_log::begin_policy_capture(facts);
            let (status, result) = set_auto_lock(&mut owner, value, facts);
            let flags = if status == VaultNativeStatus::Ok
                && previous.0 == VaultNativeStatus::Ok
                && previous.1 != result
            {
                initial.map_or(0, |capture| {
                    super::security_log::complete_policy_change(capture, facts, local_day)
                })
            } else {
                0
            };
            (status, result, flags)
        }
        _ => (VaultNativeStatus::InvalidInput, 0, 0),
    }
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    if let Ok(mut owner) = OWNER.lock() {
        *owner = PolicyOwner::new();
    } else {
        let mut owner = OWNER
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *owner = PolicyOwner::new();
        OWNER.clear_poison();
    }
}

#[cfg(test)]
mod tests;
