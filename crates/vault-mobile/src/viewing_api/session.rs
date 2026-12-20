//! Shared selected-session transitions. Native owns scheduling and OS effects;
//! this owner holds exact drain executors, deadlines and terminal receipts.

use super::*;

mod attempt;
mod close;
mod lock;

#[cfg(test)]
pub(super) use attempt::user_lock;
pub(super) use attempt::{drain, settle, user_lock_locked};
pub(super) fn retire_failed_user_lock() {
    retire_failed_lock(None);
}
use close::close_step;
pub(super) use close::{request_close, request_close_locked};
pub(crate) use lock::pay_retirement_owed;
pub(super) use lock::{lock_once, lock_once_preserving_setup};
use lock::{lock_step, retire_failed_lock};

pub const SESSION_STATE: u32 = 8;
pub const SESSION_ADMISSION_BEGIN: u32 = 9;
pub const SESSION_ADMISSION_END: u32 = 10;
pub const SESSION_CLEANUP_FAILED: u32 = 11;

pub const SESSION_LOCK_PENDING: u32 = 1;
pub const SESSION_LOCK_IN_FLIGHT: u32 = 2;
pub const SESSION_LOCK_FAILURE: u32 = 4;
pub const SESSION_CLOSE_PENDING: u32 = 8;
pub const SESSION_SWITCH_PENDING: u32 = 16;
pub const SESSION_CLEANUP_FAULT: u32 = 32;
const DRAIN_BUDGET_MS: u64 = crate::SESSION_TIMEOUT.as_millis() as u64;
const MAX_ADMISSIONS: usize = 16;

#[derive(Clone, Copy, PartialEq, Eq)]
struct RetirementDebt {
    executor: u64,
    // Before invalidation, install expiry can advance generation without
    // replacing this wallet. Pin it only once retirement has actually begun.
    generation: Option<u64>,
    wallet_epoch: u64,
    draining: bool,
}

#[repr(C)]
pub struct VaultSessionTransitionResult {
    pub status: VaultNativeStatus,
    pub flags: u32,
    /// Exact admission id. Zero means none was granted.
    pub ticket: u64,
    pub revision: u64,
    pub generation: u64,
    pub wallet_epoch: u64,
}

impl VaultSessionTransitionResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            flags: SESSION_LOCK_PENDING | SESSION_CLEANUP_FAULT,
            ticket: 0,
            revision: 0,
            generation: 0,
            wallet_epoch: 0,
        }
    }
}

struct LockExecutor {
    id: u64,
    deadline: Option<u64>,
    stepping: bool,
}

struct CloseRequest {
    id: u64,
    deadline: u64,
    had_context: bool,
    stepping: bool,
    started: bool,
    switch: Option<u64>,
}

struct CloseReceipt {
    id: u64,
    generation: u64,
    changed: bool,
    status: VaultNativeStatus,
}

#[derive(Default)]
pub(super) struct SessionControl {
    serial: u64,
    revision: u64,
    lock_pending: bool,
    lock_bumped_epoch: bool,
    lock_failed: bool,
    executor: Option<LockExecutor>,
    lock_receipt: Option<(u64, u64, u64)>,
    close: Option<CloseRequest>,
    close_receipt: Option<CloseReceipt>,
    cleanup_faults: u32,
    admissions: Vec<u64>,
    retirement_owed: Option<RetirementDebt>,
    policy: attempt::LockPolicy,
}

impl SessionControl {
    /// Invalidating the same wallet advances its epoch without replacing the
    /// closing owner. Never carry stale debt across a selection switch.
    pub(super) fn advance_retirement_epoch(&mut self, previous: u64, current: u64) {
        if let Some(debt) = &mut self.retirement_owed
            && debt.wallet_epoch == previous
        {
            debt.wallet_epoch = current;
        }
    }

    pub(super) fn discard_retirement_debt(&mut self) {
        self.retirement_owed = None;
    }

    #[cfg(any(test, feature = "native-test-isolation"))]
    pub(super) fn reset_drained_native_test(&mut self) -> bool {
        if self.executor.is_some() || self.close.is_some() || !self.admissions.is_empty() {
            return false;
        }
        // Old native callbacks can outlive their XCTest scope. Never recycle
        // a ticket or transition revision into a later independent fixture.
        let serial = self.serial;
        let revision = self.revision;
        *self = Self {
            serial,
            revision,
            ..Self::default()
        };
        self.touch();
        true
    }

    /// The managed Lock's existing retirement epoch, including before its first
    /// drain step. Retries share that epoch; a settled receipt must still match
    /// the exact current selection. This is observation, never admission.
    pub(super) fn privacy_lock_epoch(
        &self,
        generation: u64,
        wallet_epoch: u64,
    ) -> Result<Option<u64>, VaultNativeStatus> {
        if self.lock_pending {
            wallet_epoch
                .checked_add(u64::from(!self.lock_bumped_epoch))
                .map(Some)
                .ok_or(VaultNativeStatus::Internal)
        } else {
            Ok(self
                .lock_receipt
                .filter(|(_, current_generation, current_epoch)| {
                    *current_generation == generation && *current_epoch == wallet_epoch
                })
                .map(|_| wallet_epoch))
        }
    }

    pub(super) fn presentation_flags(&self) -> (bool, bool) {
        (self.lock_failed, self.close.is_some())
    }

    pub(super) fn report_cleanup_fault(&mut self) {
        self.report_work_fault(private_work::UNATTRIBUTED);
    }

    pub(super) fn report_work_fault(&mut self, mask: u32) {
        let faults = self.cleanup_faults | mask;
        if faults != self.cleanup_faults {
            self.cleanup_faults = faults;
            self.touch();
        }
    }

    pub(super) fn cleanup_faulted(&self) -> bool {
        self.cleanup_faults != 0
    }

    pub(super) fn cleanup_faults(&self) -> u32 {
        self.cleanup_faults
    }

    #[cfg(test)]
    pub(super) fn reset_work_faults_for_test(&mut self) {
        self.cleanup_faults = 0;
    }
    pub(super) fn recovery_admitted(&mut self) {
        // A fresh recovery owner supersedes an undelivered old Lock receipt.
        if self.lock_receipt.take().is_some() {
            self.touch();
        }
    }

    fn next_id(&mut self) -> Result<u64, VaultNativeStatus> {
        let id = self
            .serial
            .checked_add(1)
            .filter(|id| *id <= i64::MAX as u64)
            .ok_or(VaultNativeStatus::Internal)?;
        self.serial = id;
        Ok(id)
    }

    fn touch(&mut self) {
        self.revision = self.revision.saturating_add(1);
    }

    pub(super) fn admission_blocked(&self) -> bool {
        self.lock_pending || self.close.is_some() || self.cleanup_faulted()
    }

    pub(super) fn lock_pending(&self) -> bool {
        self.lock_pending
    }

    pub(super) fn lock_or_fault(&self) -> bool {
        self.lock_pending || self.cleanup_faulted()
    }

    pub(super) fn fence(&mut self) {
        if !self.lock_pending {
            self.lock_pending = true;
            self.lock_bumped_epoch = false;
            self.lock_receipt = None;
            self.touch();
        }
    }

    fn claim(&mut self, now: Option<u64>) -> Result<u64, VaultNativeStatus> {
        self.fence();
        if self.executor.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let deadline = now
            .map(|now| {
                now.checked_add(DRAIN_BUDGET_MS)
                    .ok_or(VaultNativeStatus::Internal)
            })
            .transpose()?;
        let id = self.next_id()?;
        self.executor = Some(LockExecutor {
            id,
            deadline,
            stepping: false,
        });
        self.lock_failed = false;
        self.touch();
        Ok(id)
    }

    pub(super) fn owns_close(&self, id: u64) -> bool {
        self.close
            .as_ref()
            .is_some_and(|value| value.id == id && id != 0)
    }

    fn owns_executor(&self, id: u64) -> bool {
        self.executor
            .as_ref()
            .is_some_and(|value| value.id == id && id != 0)
    }

    fn release_executor(&mut self, id: u64, failed: bool) -> bool {
        if !self.owns_executor(id) {
            return false;
        }
        self.executor = None;
        self.lock_failed = failed;
        self.touch();
        true
    }

    pub(super) fn supersede_close_by_switch(&mut self, epoch: u64) {
        if let Some(close) = self.close.as_mut() {
            close.switch = Some(epoch);
        }
        self.touch();
    }

    fn finish_close(&mut self, generation: u64, status: VaultNativeStatus) {
        if let Some(close) = self.close.take() {
            self.close_receipt = Some(CloseReceipt {
                id: close.id,
                generation,
                changed: close.had_context,
                status,
            });
            self.touch();
        }
    }

    fn fail_close(&mut self, generation: u64) {
        self.report_cleanup_fault();
        self.finish_close(generation, VaultNativeStatus::Internal);
    }

    pub(super) fn superseding_drain_finished(&mut self, generation: u64) {
        self.finish_close(generation, VaultNativeStatus::Ok);
    }
}

fn result(
    owner: &ViewingOwner,
    status: VaultNativeStatus,
    ticket: u64,
) -> VaultSessionTransitionResult {
    let control = &owner.lifecycle.session_control;
    let mut flags = 0;
    if control.lock_pending {
        flags |= SESSION_LOCK_PENDING;
    }
    if control.executor.is_some() {
        flags |= SESSION_LOCK_IN_FLIGHT;
    }
    if control.lock_failed {
        flags |= SESSION_LOCK_FAILURE;
    }
    if control.close.is_some() {
        flags |= SESSION_CLOSE_PENDING;
    }
    if owner.selection.wallet_transition {
        flags |= SESSION_SWITCH_PENDING;
    }
    if control.cleanup_faulted() {
        flags |= SESSION_CLEANUP_FAULT;
    }
    VaultSessionTransitionResult {
        status,
        flags,
        ticket,
        revision: control.revision,
        generation: owner.selection.generation,
        wallet_epoch: owner.selection.wallet_epoch,
    }
}

fn snapshot(status: VaultNativeStatus, ticket: u64) -> VaultSessionTransitionResult {
    healthy_lock().map_or_else(VaultSessionTransitionResult::failure, |owner| {
        result(&owner, status, ticket)
    })
}

/// Session state, the short admission permit and the native fault report. Lock
/// and hidden close belong to [`vault_lifecycle_event`](super::lifecycle).
#[unsafe(no_mangle)]
pub extern "C" fn vault_session_transition(
    event: u32,
    ticket: u64,
) -> VaultSessionTransitionResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let valid = match event {
            SESSION_STATE | SESSION_ADMISSION_BEGIN => ticket == 0,
            SESSION_ADMISSION_END => ticket != 0 && ticket <= i64::MAX as u64,
            SESSION_CLEANUP_FAILED => ticket <= i64::MAX as u64,
            _ => false,
        };
        if !valid {
            return VaultSessionTransitionResult::failure(VaultNativeStatus::InvalidInput);
        }
        if event == SESSION_STATE {
            return snapshot(VaultNativeStatus::Ok, 0);
        }
        let action = (|| {
            let _gate = crate::wallet_api::transition_gate()?;
            let mut owner = healthy_lock()?;
            let switching = owner.selection.wallet_transition;
            let generation = owner.selection.generation;
            let control = &mut owner.lifecycle.session_control;
            match event {
                SESSION_ADMISSION_BEGIN => {
                    if control.cleanup_faulted() {
                        return Err(VaultNativeStatus::Internal);
                    }
                    if switching
                        || control.admission_blocked()
                        || control.admissions.len() >= MAX_ADMISSIONS
                    {
                        return Err(VaultNativeStatus::Pending);
                    }
                    let id = control.next_id()?;
                    control.admissions.push(id);
                    Ok(id)
                }
                SESSION_ADMISSION_END => {
                    if let Some(index) = control.admissions.iter().position(|id| *id == ticket) {
                        control.admissions.swap_remove(index);
                        Ok(0)
                    } else {
                        control.report_cleanup_fault();
                        Err(VaultNativeStatus::InvalidHandle)
                    }
                }
                _ => {
                    control.fail_close(generation);
                    control.report_cleanup_fault();
                    Err(VaultNativeStatus::Internal)
                }
            }
        })();
        if event == SESSION_ADMISSION_END && action.is_ok() {
            pay_retirement_owed();
        }
        match action {
            Ok(ticket) => snapshot(VaultNativeStatus::Ok, ticket),
            Err(status) => snapshot(status, 0),
        }
    })
    .unwrap_or_else(|_| VaultSessionTransitionResult::failure(VaultNativeStatus::Internal))
}

/// A JNI destination failure cannot strand a short admission whose id never
/// reached its native owner. Release only the exact new grant.
#[cfg(any(test, target_os = "android"))]
pub(crate) fn session_delivery_failed(event: u32, value: &VaultSessionTransitionResult) {
    if event == SESSION_ADMISSION_BEGIN && value.status == VaultNativeStatus::Ok {
        let _ = vault_session_transition(SESSION_ADMISSION_END, value.ticket);
    }
}

#[cfg(test)]
pub(crate) mod test_commands;
#[cfg(test)]
pub(in crate::viewing_api) mod tests;
