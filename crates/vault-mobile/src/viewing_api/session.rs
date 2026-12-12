//! Shared selected-session transitions. Native owns scheduling and OS effects;
//! this owner holds exact drain executors, deadlines and terminal receipts.

use super::*;

pub const SESSION_LOCK_FENCE: u32 = 1;
pub const SESSION_LOCK_CLAIM: u32 = 2;
pub const SESSION_LOCK_STEP: u32 = 3;
pub const SESSION_LOCK_ABANDON: u32 = 4;
pub const SESSION_LOCK_FAILED: u32 = 5;
pub const SESSION_CLOSE_REQUEST: u32 = 6;
pub const SESSION_CLOSE_STEP: u32 = 7;
pub const SESSION_STATE: u32 = 8;
pub const SESSION_ADMISSION_BEGIN: u32 = 9;
pub const SESSION_ADMISSION_END: u32 = 10;
pub const SESSION_CLEANUP_FAILED: u32 = 11;
pub const SESSION_LOCK_RECEIPT: u32 = 12;

pub const SESSION_LOCK_PENDING: u32 = 1;
pub const SESSION_LOCK_IN_FLIGHT: u32 = 2;
pub const SESSION_LOCK_FAILURE: u32 = 4;
pub const SESSION_CLOSE_PENDING: u32 = 8;
pub const SESSION_SWITCH_PENDING: u32 = 16;
pub const SESSION_CLEANUP_FAULT: u32 = 32;
const DRAIN_BUDGET_MS: u64 = 120_000;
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
    /// Exact executor/close id. Zero means no executor was granted.
    pub ticket: u64,
    pub revision: u64,
    pub generation: u64,
    pub wallet_epoch: u64,
    /// A close request owned a pending or open hidden context.
    pub changed: u32,
    pub reserved: u32,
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
            changed: 0,
            reserved: 0,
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

    fn fence(&mut self) {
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
    changed: bool,
) -> VaultSessionTransitionResult {
    let control = &owner.session_control;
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
    if owner.wallet_transition {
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
        generation: owner.generation,
        wallet_epoch: owner.wallet_epoch,
        changed: changed.into(),
        reserved: 0,
    }
}

fn snapshot(status: VaultNativeStatus, ticket: u64, changed: bool) -> VaultSessionTransitionResult {
    healthy_lock().map_or_else(VaultSessionTransitionResult::failure, |owner| {
        let changed = owner
            .session_control
            .close_receipt
            .as_ref()
            .filter(|receipt| receipt.id == ticket && ticket != 0)
            .map_or(changed, |receipt| receipt.changed);
        result(&owner, status, ticket, changed)
    })
}

/// One step validates the executor while holding Gate -> Viewing, detaches
/// admissions and session payloads, releases all guards, then destroys them.
/// The final fence validates that same executor before publishing a receipt.
fn lock_step(id: u64, now: Option<u64>) -> VaultNativeStatus {
    let status = lock_step_inner(id, now);
    if !matches!(status, VaultNativeStatus::Ok | VaultNativeStatus::Pending) {
        retire_failed_lock(Some(id));
    }
    status
}

/// A failed Lock cannot retain Gate capabilities or a recovery draft merely
/// because viewing/round retirement was refused. Only its current executor may
/// retire them; a failed claim still needs the live Lock fence. Poison remains
/// terminal for the process. Detached payloads drop after all owner guards.
fn retire_failed_lock(id: Option<u64>) {
    let retired = match crate::wallet_api::transition_gate() {
        Ok(mut gate) => {
            let retired = match healthy_lock() {
                Ok(mut owner) => {
                    if id.map_or_else(
                        || !owner.session_control.lock_pending,
                        |id| !owner.session_control.owns_executor(id),
                    ) {
                        return;
                    }
                    if let Some(id) = id {
                        owner.session_control.release_executor(id, true);
                    } else {
                        owner.session_control.lock_failed = true;
                    }
                    owner.session_control.retirement_owed = Some(RetirementDebt {
                        executor: id.unwrap_or(0),
                        generation: owner
                            .session_control
                            .lock_bumped_epoch
                            .then_some(owner.generation),
                        wallet_epoch: owner.wallet_epoch,
                        draining: false,
                    });
                    gate.invalidate_for_lock()
                }
                // A poisoned custody owner permits erasure, never admission.
                Err(_) => gate.invalidate_for_lock(),
            };
            drop(gate);
            Some(retired)
        }
        Err(_) => {
            // The poisoned Gate erased itself; finish the remaining owners.
            // Native setup still needs its exact retirement and end receipt.
            cleanup_lock()
                .private_work
                .retire_all(private_work::VAULT_WORK_RETIRE_LOCK);
            let _ = invalidate_viewing(None, true);
            crate::vault_api::reset_draft();
            None
        }
    };
    drop(retired);
    if !cleanup_if_poisoned() {
        pay_retirement_owed();
    }
}

/// Erases only the failed owner. Debt settlement never publishes a Lock receipt
/// or removes the failed admission fence. Call only after releasing owner guards.
pub(crate) fn pay_retirement_owed() {
    let ready = healthy_lock().is_ok_and(|owner| owner.session_control.retirement_owed.is_some());
    if !ready {
        return;
    }
    let attempt: Result<_, VaultNativeStatus> = (|| {
        let mut gate = crate::wallet_api::transition_gate()?;
        let mut owner = healthy_lock()?;
        let Some(mut debt) = owner.session_control.retirement_owed else {
            return Ok(None);
        };
        if debt
            .generation
            .is_some_and(|generation| generation != owner.generation)
            || debt.wallet_epoch != owner.wallet_epoch
            || !owner.session_control.lock_pending
        {
            owner.session_control.retirement_owed = None;
            return Ok(None);
        }
        if debt.draining || owner.session_control.executor.is_some() {
            return Ok(None);
        }
        if owner.round.worker_faulted() {
            owner.session_control.retirement_owed = None;
            owner.session_control.report_cleanup_fault();
            return Ok(Some((debt, gate.invalidate_for_lock(), None)));
        }
        if !owner.session_control.admissions.is_empty() {
            return Ok(None);
        }
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        let retired_gate = gate.invalidate_for_lock();
        debt.draining = true;
        owner.session_control.retirement_owed = Some(debt);
        let bump = !owner.session_control.lock_bumped_epoch;
        let retirement = begin_invalidation(&mut owner, &mut session, None, true, bump);
        debt.wallet_epoch = owner.wallet_epoch;
        if retirement.is_ok() {
            debt.generation = Some(owner.generation);
            owner.session_control.lock_bumped_epoch = true;
        } else {
            debt.draining = false;
        }
        owner.session_control.retirement_owed = Some(debt);
        Ok(Some((debt, retired_gate, Some(retirement))))
    })();
    let (debt, retired_gate, retirement) = match attempt {
        Ok(Some(attempt)) => attempt,
        Ok(None) => return,
        Err(_) => {
            cleanup_if_poisoned();
            return;
        }
    };
    drop(retired_gate);
    #[cfg(test)]
    tests::pause_after_retired_gate_drop();
    let retirement = match retirement {
        None => {
            erase_terminal_owned_state();
            return;
        }
        Some(Ok(retirement)) => retirement.release(),
        Some(Err(_)) => {
            cleanup_if_poisoned();
            return;
        }
    };
    #[cfg(test)]
    tests::pause_retirement_final_fence();
    let retired_hidden: Result<_, VaultNativeStatus> = (|| {
        let _gate = crate::wallet_api::transition_gate()?;
        let mut owner = healthy_lock()?;
        // A concurrent invalidation may have advanced this exact debt while
        // payloads dropped. Only the stored debt can attest the new epoch.
        let debt = RetirementDebt {
            wallet_epoch: owner.wallet_epoch,
            ..debt
        };
        if owner.session_control.retirement_owed != Some(debt)
            || debt.generation != Some(owner.generation)
            || !owner.session_control.lock_pending
        {
            return Ok(None);
        }
        if owner.session_control.executor.is_some() {
            // A fresh executor can temporarily own the final fence. Preserve
            // the same owner's debt for its eventual abandon/release hook.
            owner.session_control.retirement_owed = Some(RetirementDebt {
                draining: false,
                ..debt
            });
            return Ok(None);
        }
        let finished = finish_invalidation_inner(&mut owner, retirement, None, false);
        match finished {
            Ok(VaultNativeStatus::Ok) => {
                owner.session_control.retirement_owed = None;
                Ok(owner.closing_hidden.take())
            }
            Ok(VaultNativeStatus::Pending) => {
                owner.session_control.retirement_owed = Some(RetirementDebt {
                    draining: false,
                    ..debt
                });
                Ok(None)
            }
            Ok(_) => unreachable!("invalidation returns only completed or pending"),
            Err(status) => {
                owner.session_control.retirement_owed = Some(RetirementDebt {
                    draining: false,
                    ..debt
                });
                Err(status)
            }
        }
    })();
    match retired_hidden {
        Ok(retired) => drop(retired),
        Err(_) => {
            cleanup_if_poisoned();
        }
    }
}

fn lock_step_inner(id: u64, now: Option<u64>) -> VaultNativeStatus {
    let begun = (|| {
        let mut gate = crate::wallet_api::transition_gate()?;
        let mut owner = healthy_lock()?;
        if owner.session_control.lock_receipt == Some((id, owner.generation, owner.wallet_epoch)) {
            return Ok(None);
        }
        let Some(executor) = owner
            .session_control
            .executor
            .as_ref()
            .filter(|value| value.id == id && id != 0)
        else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if now
            .zip(executor.deadline)
            .is_some_and(|(now, deadline)| now >= deadline)
        {
            return Err(VaultNativeStatus::Expired);
        }
        if executor.stepping {
            return Err(VaultNativeStatus::Pending);
        }
        if !owner.session_control.admissions.is_empty() {
            return Err(VaultNativeStatus::Pending);
        }
        owner
            .session_control
            .executor
            .as_mut()
            .ok_or(VaultNativeStatus::Internal)?
            .stepping = true;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        round_api::preflight_lifecycle_retirement(&owner, &session)?;
        let retired_gate = gate.invalidate_for_lock();
        let bump_epoch = !owner.session_control.lock_bumped_epoch;
        let retired = begin_invalidation(&mut owner, &mut session, None, true, bump_epoch);
        if retired.is_ok() {
            owner.session_control.lock_bumped_epoch = true;
        } else {
            owner.session_control.release_executor(id, true);
        }
        drop(session);
        drop(owner);
        drop(gate);
        match retired {
            Ok(retired) => Ok(Some((retired_gate, retired))),
            Err(status) => {
                drop(retired_gate);
                Err(status)
            }
        }
    })();
    let (retired_gate, retired) = match begun {
        Ok(Some(retired)) => retired,
        Ok(None) => return VaultNativeStatus::Ok,
        Err(status) => return status,
    };
    #[cfg(test)]
    round_api::pause_before_lifecycle_retirement_drop_for_test();
    drop(retired_gate);
    let receipt = retired.release();
    #[cfg(test)]
    round_api::pause_before_lifecycle_final_fence_for_test();
    #[cfg(test)]
    tests::pause_final_fence();
    (|| {
        let gate = crate::wallet_api::transition_gate()?;
        let mut owner = healthy_lock()?;
        if !owner.session_control.owns_executor(id) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let status = finish_invalidation(&mut owner, receipt, None)?;
        if status == VaultNativeStatus::Ok {
            owner.session_control.retirement_owed = None;
            owner.session_control.executor = None;
            owner.session_control.lock_pending = false;
            owner.session_control.lock_failed = false;
            owner.session_control.lock_receipt = Some((id, owner.generation, owner.wallet_epoch));
            let generation = owner.generation;
            owner.session_control.superseding_drain_finished(generation);
            owner.session_control.touch();
        } else if let Some(executor) = owner.session_control.executor.as_mut() {
            executor.stepping = false;
        }
        drop(owner);
        drop(gate);
        Ok(status)
    })()
    .unwrap_or_else(|status| status)
}

fn request_close(now: u64) -> Result<(u64, bool), VaultNativeStatus> {
    let _gate = crate::wallet_api::transition_gate()?;
    let mut owner = healthy_lock()?;
    if owner.session_control.cleanup_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    if let Some(close) = owner.session_control.close.as_ref() {
        return Ok((close.id, close.had_context));
    }
    // A duplicate OS callback may arrive after Lock finished the same close,
    // but before its original native worker delivered the receipt. Preserve
    // that exact acknowledgement until a new hidden owner or generation exists.
    if owner.active_hidden.is_none()
        && owner.pending_hidden.is_none()
        && owner.closing_hidden.is_none()
        && let Some(receipt) = owner.session_control.close_receipt.as_ref()
        && receipt.generation == owner.generation
        && receipt.status == VaultNativeStatus::Ok
    {
        return Ok((receipt.id, receipt.changed));
    }
    let had_context = owner.active_hidden.is_some()
        || owner.pending_hidden.is_some()
        || owner.closing_hidden.is_some()
        || owner
            .locked_hidden_close
            .as_ref()
            .is_some_and(|(generation, _)| *generation == owner.generation);
    let deadline = now
        .checked_add(DRAIN_BUDGET_MS)
        .ok_or(VaultNativeStatus::Internal)?;
    let id = owner.session_control.next_id()?;
    let switch = owner.wallet_transition.then_some(owner.wallet_epoch);
    owner.session_control.close = Some(CloseRequest {
        id,
        deadline,
        had_context,
        stepping: false,
        started: false,
        switch,
    });
    owner.session_control.close_receipt = None;
    owner.session_control.touch();
    // There is no hidden payload to drain. In particular, an unrelated Lock
    // fence must not turn this no-op into a timed-out hidden cleanup fault.
    if !had_context && switch.is_none() {
        let generation = owner.generation;
        owner
            .session_control
            .finish_close(generation, VaultNativeStatus::Ok);
    }
    Ok((id, had_context))
}

fn close_step(id: u64, now: u64) -> VaultNativeStatus {
    enum Action {
        Begin,
        Commit(Zeroizing<VaultNativeToken>),
        Switch(u64),
    }
    let action = (|| {
        let mut owner = healthy_lock()?;
        if let Some(receipt) = owner
            .session_control
            .close_receipt
            .as_ref()
            .filter(|receipt| receipt.id == id && id != 0)
        {
            return Err(if receipt.generation == owner.generation {
                receipt.status
            } else {
                VaultNativeStatus::ViewingStale
            });
        }
        let generation = owner.generation;
        let close = owner
            .session_control
            .close
            .as_ref()
            .filter(|close| close.id == id && id != 0)
            .ok_or(if id <= owner.session_control.serial {
                VaultNativeStatus::ViewingStale
            } else {
                VaultNativeStatus::InvalidHandle
            })?;
        if now >= close.deadline {
            owner.session_control.fail_close(generation);
            return Err(VaultNativeStatus::Internal);
        }
        if close.stepping || owner.session_control.lock_pending {
            return Err(VaultNativeStatus::Pending);
        }
        let switch = close.switch;
        let started = close.started;
        let action = if let Some(epoch) = switch {
            Action::Switch(epoch)
        } else if started {
            let token = owner
                .closing_hidden
                .as_ref()
                .map(|closing| VaultNativeToken {
                    bytes: *closing.token,
                });
            match token {
                Some(token) => Action::Commit(Zeroizing::new(token)),
                None => {
                    owner
                        .session_control
                        .finish_close(generation, VaultNativeStatus::Ok);
                    return Err(VaultNativeStatus::Ok);
                }
            }
        } else {
            Action::Begin
        };
        owner
            .session_control
            .close
            .as_mut()
            .ok_or(VaultNativeStatus::Internal)?
            .stepping = true;
        Ok(action)
    })();
    let action = match action {
        Ok(action) => action,
        Err(status) => return status,
    };
    let (status, started) = match action {
        Action::Begin => {
            let mut begun = passphrase_context::close_begin_for_request(Some(id));
            let status = begun.status;
            begun.close.zeroize();
            (status, status == VaultNativeStatus::Ok)
        }
        Action::Commit(token) => (vault_passphrase_context_close_commit(*token), false),
        Action::Switch(epoch) => (invalidate_viewing(Some(epoch), false), false),
    };
    let mut owner = match healthy_lock() {
        Ok(owner) => owner,
        Err(status) => return status,
    };
    let generation = owner.generation;
    if let Some(receipt) = owner
        .session_control
        .close_receipt
        .as_ref()
        .filter(|receipt| receipt.id == id)
    {
        return if receipt.generation == generation {
            receipt.status
        } else {
            VaultNativeStatus::ViewingStale
        };
    }
    let Some(close) = owner
        .session_control
        .close
        .as_mut()
        .filter(|close| close.id == id)
    else {
        return VaultNativeStatus::ViewingStale;
    };
    close.stepping = false;
    close.started |= started;
    if owner.session_control.lock_pending {
        return VaultNativeStatus::Pending;
    }
    if started {
        return VaultNativeStatus::Pending;
    }
    match status {
        VaultNativeStatus::Ok => owner
            .session_control
            .finish_close(generation, VaultNativeStatus::Ok),
        VaultNativeStatus::Pending => return status,
        VaultNativeStatus::ViewingStale
            if owner.active_hidden.is_none() && owner.closing_hidden.is_none() =>
        {
            owner
                .session_control
                .finish_close(generation, VaultNativeStatus::Ok);
        }
        _ => {
            owner.session_control.fail_close(generation);
            return VaultNativeStatus::Internal;
        }
    }
    VaultNativeStatus::Ok
}

/// Trusted synchronous cleanup calls use the same managed retirement body.
/// They release their executor on Pending so an OS-host executor can take over.
pub(super) fn lock_once() -> VaultNativeStatus {
    // Gate-owned decrypted publications must retire even when another custody
    // owner is poisoned. Cleanup failure cannot skip the remaining owners.
    crate::wallet_api::invalidate_pending();
    if cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    // Custody failure/cancellation also retires a selection, but its caller
    // may be the last worker being drained and cannot own a polling executor.
    // Join a managed OS/user Lock when present; otherwise retain the primitive
    // retirement contract (new publication still waits for its real claims).
    let managed = match healthy_lock() {
        Ok(mut owner) => {
            owner
                .private_work
                .retire_all(private_work::VAULT_WORK_RETIRE_LOCK);
            owner.session_control.lock_pending
        }
        Err(status) => return status,
    };
    if !managed {
        let status = invalidate_viewing(None, true);
        if status == VaultNativeStatus::Internal
            && let Ok(mut owner) = healthy_lock()
            && owner.round.worker_faulted()
        {
            owner.session_control.report_cleanup_fault();
            drop(owner);
            erase_terminal_owned_state();
        } else {
            crate::vault_api::reset_draft();
        }
        return status;
    }
    let claim = (|| {
        let _gate = crate::wallet_api::transition_gate()?;
        let mut owner = healthy_lock()?;
        let (id, claimed) = match owner.session_control.executor.as_ref() {
            Some(executor) => (executor.id, false),
            None => (owner.session_control.claim(None)?, true),
        };
        Ok((id, claimed))
    })();
    let (id, claimed) = match claim {
        Ok(value) => value,
        Err(status) => {
            let _ = invalidate_viewing(None, true);
            crate::vault_api::reset_draft();
            return status;
        }
    };
    let status = lock_step(id, None);
    #[cfg(test)]
    if claimed && status == VaultNativeStatus::Pending {
        tests::pause_before_executor_release();
    }
    if claimed
        && status != VaultNativeStatus::Ok
        && let Ok(gate) = crate::wallet_api::transition_gate()
        && let Ok(mut owner) = healthy_lock()
    {
        let released = owner
            .session_control
            .release_executor(id, status != VaultNativeStatus::Pending);
        drop(owner);
        drop(gate);
        // The last worker may have returned while our executor blocked payment.
        if released {
            pay_retirement_owed();
        }
    }
    status
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_session_transition(
    event: u32,
    now_ms: u64,
    ticket: u64,
) -> VaultSessionTransitionResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let needs_ticket = matches!(
            event,
            SESSION_LOCK_STEP
                | SESSION_LOCK_ABANDON
                | SESSION_LOCK_FAILED
                | SESSION_CLOSE_STEP
                | SESSION_ADMISSION_END
                | SESSION_LOCK_RECEIPT
        );
        if !(SESSION_LOCK_FENCE..=SESSION_LOCK_RECEIPT).contains(&event)
            || (needs_ticket && (ticket == 0 || ticket > i64::MAX as u64))
            || ticket > i64::MAX as u64
            || (!needs_ticket && event != SESSION_CLEANUP_FAILED && ticket != 0)
        {
            return VaultSessionTransitionResult::failure(VaultNativeStatus::InvalidInput);
        }
        if matches!(
            event,
            SESSION_LOCK_FENCE
                | SESSION_LOCK_CLAIM
                | SESSION_LOCK_STEP
                | SESSION_LOCK_ABANDON
                | SESSION_LOCK_FAILED
                | SESSION_CLOSE_REQUEST
                | SESSION_CLOSE_STEP
        ) && cleanup_if_poisoned()
        {
            if matches!(
                event,
                SESSION_LOCK_FENCE | SESSION_LOCK_CLAIM | SESSION_LOCK_STEP
            ) {
                crate::wallet_api::invalidate_pending();
            }
            return VaultSessionTransitionResult::failure(VaultNativeStatus::Internal);
        }
        let action = match event {
            SESSION_STATE => return snapshot(VaultNativeStatus::Ok, 0, false),
            SESSION_LOCK_RECEIPT => {
                return healthy_lock().map_or_else(
                    VaultSessionTransitionResult::failure,
                    |owner| {
                        let status = if owner.session_control.lock_receipt
                            == Some((ticket, owner.generation, owner.wallet_epoch))
                        {
                            VaultNativeStatus::Ok
                        } else {
                            VaultNativeStatus::ViewingStale
                        };
                        result(&owner, status, ticket, false)
                    },
                );
            }
            SESSION_LOCK_STEP => return snapshot(lock_step(ticket, Some(now_ms)), ticket, false),
            SESSION_CLOSE_STEP => return snapshot(close_step(ticket, now_ms), ticket, false),
            SESSION_CLOSE_REQUEST => request_close(now_ms),
            SESSION_LOCK_FENCE
            | SESSION_LOCK_CLAIM
            | SESSION_LOCK_ABANDON
            | SESSION_LOCK_FAILED
            | SESSION_ADMISSION_BEGIN
            | SESSION_ADMISSION_END
            | SESSION_CLEANUP_FAILED => (|| {
                let _gate = crate::wallet_api::transition_gate()?;
                let mut owner = healthy_lock()?;
                let switching = owner.wallet_transition;
                let generation = owner.generation;
                let wallet_epoch = owner.wallet_epoch;
                if matches!(event, SESSION_LOCK_FENCE | SESSION_LOCK_CLAIM) {
                    owner
                        .private_work
                        .retire_all(private_work::VAULT_WORK_RETIRE_LOCK);
                }
                let control = &mut owner.session_control;
                match event {
                    SESSION_LOCK_FENCE => {
                        control.fence();
                        Ok((0, false))
                    }
                    SESSION_LOCK_CLAIM => control.claim(Some(now_ms)).map(|id| (id, false)),
                    SESSION_ADMISSION_BEGIN => {
                        if switching
                            || control.admission_blocked()
                            || control.admissions.len() >= MAX_ADMISSIONS
                        {
                            return Err(VaultNativeStatus::Pending);
                        }
                        let id = control.next_id()?;
                        control.admissions.push(id);
                        Ok((id, false))
                    }
                    SESSION_ADMISSION_END => {
                        if let Some(index) = control
                            .admissions
                            .iter()
                            .position(|id| *id == ticket && ticket != 0)
                        {
                            control.admissions.swap_remove(index);
                            Ok((0, false))
                        } else {
                            control.report_cleanup_fault();
                            Err(VaultNativeStatus::InvalidHandle)
                        }
                    }
                    SESSION_LOCK_ABANDON | SESSION_LOCK_FAILED => {
                        if control.release_executor(ticket, event == SESSION_LOCK_FAILED) {
                            if event == SESSION_LOCK_FAILED {
                                control.retirement_owed = Some(RetirementDebt {
                                    executor: ticket,
                                    generation: control.lock_bumped_epoch.then_some(generation),
                                    wallet_epoch,
                                    draining: false,
                                });
                            }
                            Ok((0, false))
                        } else {
                            Err(VaultNativeStatus::ViewingStale)
                        }
                    }
                    SESSION_CLEANUP_FAILED => {
                        control.fail_close(generation);
                        control.report_cleanup_fault();
                        Err(VaultNativeStatus::Internal)
                    }
                    _ => unreachable!("validated session command"),
                }
            })(),
            _ => return VaultSessionTransitionResult::failure(VaultNativeStatus::InvalidInput),
        };
        if matches!(
            event,
            SESSION_ADMISSION_END | SESSION_LOCK_FAILED | SESSION_LOCK_ABANDON
        ) && action.is_ok()
        {
            pay_retirement_owed();
        }
        match action {
            Ok((ticket, changed)) => snapshot(VaultNativeStatus::Ok, ticket, changed),
            Err(status) => {
                if matches!(event, SESSION_LOCK_FENCE | SESSION_LOCK_CLAIM)
                    && status != VaultNativeStatus::Pending
                {
                    retire_failed_lock(None);
                }
                snapshot(status, 0, false)
            }
        }
    })
    .unwrap_or_else(|_| VaultSessionTransitionResult::failure(VaultNativeStatus::Internal))
}

/// A JNI destination failure cannot strand an executor or a short admission
/// whose id never reached its native owner. Release only the exact new grant.
#[cfg(any(test, target_os = "android"))]
pub(crate) fn session_delivery_failed(event: u32, now: u64, value: &VaultSessionTransitionResult) {
    if value.status != VaultNativeStatus::Ok || value.ticket == 0 {
        return;
    }
    let rollback = match event {
        SESSION_LOCK_CLAIM => SESSION_LOCK_ABANDON,
        SESSION_ADMISSION_BEGIN => SESSION_ADMISSION_END,
        _ => return,
    };
    let _ = vault_session_transition(rollback, now, value.ticket);
}

#[cfg(test)]
mod tests;
