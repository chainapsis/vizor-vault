//! Process registry of admitted private native work, sharing the session fault.
//!
//! Native owners register an operation when they admit it and unregister it
//! once its exact cleanup settles. They report uncertain cleanup here
//! as soon as they observe it, and ask here whether a fault is latched. The
//! latch lives in the existing session control inside ViewingOwner: no
//! production entry point clears it, and
//! lock, selection or viewing changes never touch it. Entry points take only
//! the viewing mutex and never call native code while it is held. Poison
//! still reads as a latched fault.

use super::owner;
use crate::native_api::VaultNativeStatus;

/// Native receive-address verification work, ending at its exact cleanup.
/// Camera/callback debt and the hidden presentation root have separate owners.
pub const VAULT_WORK_ADDRESS_SCAN: u32 = 1;
pub const VAULT_WORK_SECRET_REVEAL: u32 = 2;
pub const VAULT_WORK_SIGNING_ROUND: u32 = 3;
pub const VAULT_WORK_UNIFIED_SCAN: u32 = 4;
pub const VAULT_WORK_CREDENTIAL: u32 = 5;
pub const VAULT_WORK_SETUP: u32 = 6;

pub const VAULT_WORK_PHASE_PRIVATE: u32 = 1;
pub const VAULT_WORK_PHASE_RETAINED: u32 = 2;
pub const VAULT_WORK_RETIRE_INACTIVE: u32 = 1;
pub const VAULT_WORK_RETIRE_BACKGROUND: u32 = 2;
pub const VAULT_WORK_RETIRE_LOCK: u32 = 3;

#[derive(Debug, PartialEq, Eq)]
struct Work {
    ticket: u64,
    kind: u32,
    phase: u32,
    retirement: u32,
}

/// Fault bit for a cleanup result that names no known work.
pub(super) const UNATTRIBUTED: u32 = 1;
/// Bounds registrations across parent operations and their input/display owners.
const MAX_PENDING: usize = 16;

#[derive(Default)]
pub(super) struct Registry {
    last_ticket: u64,
    pending: Vec<Work>,
    inactive: bool,
}

impl Registry {
    pub(super) fn active(&mut self) {
        self.inactive = false;
    }

    pub(super) fn inactive(&mut self) {
        self.inactive = true;
        for work in &mut self.pending {
            if work.phase == VAULT_WORK_PHASE_PRIVATE && work.retirement == 0 {
                work.retirement = VAULT_WORK_RETIRE_INACTIVE;
            }
        }
    }

    pub(super) fn background(&mut self) {
        self.inactive = true;
        self.retire_all(VAULT_WORK_RETIRE_BACKGROUND);
    }

    pub(super) fn retire_all(&mut self, reason: u32) {
        for work in &mut self.pending {
            if work.retirement == 0 {
                work.retirement = reason;
            }
        }
    }
}

fn kind_bit(kind: u32) -> Option<u32> {
    match kind {
        VAULT_WORK_ADDRESS_SCAN..=VAULT_WORK_SETUP => Some(1 << kind),
        _ => None,
    }
}

/// Registers admitted private work and returns its nonzero ticket, below
/// 2^63 so JNI carries it as a positive long. Returns 0 while any cleanup
/// fault/session fence is latched, while inactive, for an unknown kind, or
/// when the registry is full. A registration is accounting, not custody or
/// wallet-context authorization; callers still need their existing admission.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_begin(kind: u32) -> u64 {
    let Some(_) = kind_bit(kind) else {
        return 0;
    };
    if crate::ensure_custody_healthy().is_err() {
        return 0;
    }
    let Ok(mut viewing) = owner().lock() else {
        return 0;
    };
    if viewing.session_control.admission_blocked() || viewing.private_work.inactive {
        return 0;
    }
    let registry = &mut viewing.private_work;
    let ticket = registry.last_ticket.saturating_add(1);
    if registry.pending.len() >= MAX_PENDING || ticket > i64::MAX as u64 {
        return 0;
    }
    registry.last_ticket = ticket;
    registry.pending.push(Work {
        ticket,
        kind,
        phase: if matches!(
            kind,
            VAULT_WORK_SIGNING_ROUND | VAULT_WORK_UNIFIED_SCAN | VAULT_WORK_CREDENTIAL
        ) {
            VAULT_WORK_PHASE_RETAINED
        } else {
            VAULT_WORK_PHASE_PRIVATE
        },
        retirement: 0,
    });
    ticket
}

/// Reports an actual owner phase. A retired ticket cannot become live again.
/// Reveal/address work can never opt into transient retention.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_phase(ticket: u64, phase: u32) -> VaultNativeStatus {
    if !matches!(phase, VAULT_WORK_PHASE_PRIVATE | VAULT_WORK_PHASE_RETAINED) {
        return VaultNativeStatus::InvalidInput;
    }
    let Ok(mut viewing) = owner().lock() else {
        return VaultNativeStatus::Internal;
    };
    let inactive = viewing.private_work.inactive;
    let Some(work) = viewing
        .private_work
        .pending
        .iter_mut()
        .find(|work| work.ticket == ticket && ticket != 0)
    else {
        return VaultNativeStatus::InvalidHandle;
    };
    if work.retirement != 0 {
        return VaultNativeStatus::ViewingStale;
    }
    if phase == VAULT_WORK_PHASE_RETAINED
        && matches!(
            work.kind,
            VAULT_WORK_ADDRESS_SCAN | VAULT_WORK_SECRET_REVEAL
        )
    {
        return VaultNativeStatus::InvalidInput;
    }
    work.phase = phase;
    if inactive && phase == VAULT_WORK_PHASE_PRIVATE {
        work.retirement = VAULT_WORK_RETIRE_INACTIVE;
        return VaultNativeStatus::ViewingStale;
    }
    VaultNativeStatus::Ok
}

/// Zero means live. A nonzero reason requires the native owner to perform its
/// exact cleanup outside this mutex, then end this ticket. Unknown/poisoned
/// tickets return UINT32_MAX; querying never claims cleanup has completed.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_retirement(ticket: u64) -> u32 {
    // A healthy viewing mutex cannot attest live work if another custody
    // owner is poisoned. Native must conceal and drain that exact work.
    if crate::ensure_custody_healthy().is_err() {
        return u32::MAX;
    }
    owner().lock().map_or(u32::MAX, |viewing| {
        viewing
            .private_work
            .pending
            .iter()
            .find(|work| work.ticket == ticket && ticket != 0)
            .map_or(u32::MAX, |work| work.retirement)
    })
}

/// Unregisters work once its exact cleanup settles. An unknown ticket is an unknown
/// cleanup result and latches a fault.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_end(ticket: u64) -> VaultNativeStatus {
    let Ok(mut viewing) = owner().lock() else {
        return VaultNativeStatus::Internal;
    };
    let registry = &mut viewing.private_work;
    let found = registry
        .pending
        .iter()
        .position(|work| ticket != 0 && work.ticket == ticket);
    match found {
        Some(index) => {
            registry.pending.swap_remove(index);
            VaultNativeStatus::Ok
        }
        None => {
            viewing.session_control.report_cleanup_fault();
            VaultNativeStatus::InvalidHandle
        }
    }
}

/// Latches uncertain cleanup observed by a native owner. An unknown kind still
/// latches, as an unattributed fault.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_fault(kind: u32) -> VaultNativeStatus {
    let Ok(mut viewing) = owner().lock() else {
        return VaultNativeStatus::Internal;
    };
    viewing
        .session_control
        .report_work_fault(kind_bit(kind).unwrap_or(UNATTRIBUTED));
    if kind_bit(kind).is_some() {
        VaultNativeStatus::Ok
    } else {
        VaultNativeStatus::InvalidInput
    }
}

/// Latched fault bits, `1 << kind` with bit 0 unattributed. Nonzero refuses
/// private work for the rest of the process.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_faults() -> u32 {
    if crate::ensure_custody_healthy().is_err() {
        return u32::MAX;
    }
    owner()
        .lock()
        .map_or(u32::MAX, |viewing| viewing.session_control.cleanup_faults())
}

/// Kinds with registered work, `1 << kind`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_pending() -> u32 {
    owner().lock().map_or(u32::MAX, |viewing| {
        viewing
            .private_work
            .pending
            .iter()
            .fold(0, |mask, work| mask | (1 << work.kind))
    })
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    let mut viewing = owner()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    viewing.private_work = Registry::default();
    viewing.session_control.reset_work_faults_for_test();
    drop(viewing);
    owner().clear_poison();
}

#[cfg(test)]
mod tests {
    use super::*;

    const ADDRESS: u32 = 1 << VAULT_WORK_ADDRESS_SCAN;

    fn begin() -> u64 {
        let ticket = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
        assert_ne!(ticket, 0);
        ticket
    }

    #[test]
    fn inactive_retires_reveals_but_preserves_exact_retained_work() {
        let _guard = crate::lock_process_owner_for_test();
        let address = begin();
        let reveal = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
        let signing = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
        let unified = vault_work_begin(VAULT_WORK_UNIFIED_SCAN);
        let credential = vault_work_begin(VAULT_WORK_CREDENTIAL);
        let setup = vault_work_begin(VAULT_WORK_SETUP);
        assert_eq!(
            vault_work_phase(setup, VAULT_WORK_PHASE_RETAINED),
            VaultNativeStatus::Ok
        );
        let retained = [signing, unified, credential, setup];
        assert!(retained.iter().all(|ticket| *ticket != 0));
        let decision =
            crate::vault_auto_lock_event(super::super::auto_lock::AUTO_LOCK_INACTIVE, 100, 1, 0, 0);
        assert_eq!(decision.lock, 0);
        for ticket in [address, reveal] {
            assert_eq!(vault_work_retirement(ticket), VAULT_WORK_RETIRE_INACTIVE);
        }
        for ticket in retained {
            assert_eq!(vault_work_retirement(ticket), 0);
        }
        assert_eq!(vault_work_begin(VAULT_WORK_CREDENTIAL), 0);
        // Foreground never revives a retired ticket or silently drops debt.
        crate::vault_auto_lock_event(super::super::auto_lock::AUTO_LOCK_ACTIVE, 110, 1, 0, 0);
        assert_eq!(vault_work_retirement(address), VAULT_WORK_RETIRE_INACTIVE);
        assert_eq!(
            vault_work_phase(address, VAULT_WORK_PHASE_RETAINED),
            VaultNativeStatus::ViewingStale
        );
        assert_eq!(vault_work_pending(), (1 << (VAULT_WORK_SETUP + 1)) - 2);
        for ticket in [address, reveal, signing, unified, credential, setup] {
            assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        }
        assert_eq!(vault_work_pending(), 0);
        assert_eq!(vault_work_faults(), 0);
    }

    #[test]
    fn background_retires_retained_work_during_grace_without_claiming_cleanup() {
        let _guard = crate::lock_process_owner_for_test();
        let signing = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
        let result = crate::vault_auto_lock_event(
            super::super::auto_lock::AUTO_LOCK_BACKGROUND,
            1_000,
            1,
            30,
            0,
        );
        assert_eq!(result.lock, 0);
        assert_eq!(result.background, 1);
        assert_eq!(vault_work_retirement(signing), VAULT_WORK_RETIRE_BACKGROUND);
        assert_eq!(vault_work_pending(), 1 << VAULT_WORK_SIGNING_ROUND);
        assert_eq!(vault_work_begin(VAULT_WORK_SIGNING_ROUND), 0);
        crate::vault_auto_lock_event(super::super::auto_lock::AUTO_LOCK_ACTIVE, 1_100, 1, 0, 0);
        assert_eq!(vault_work_retirement(signing), VAULT_WORK_RETIRE_BACKGROUND);
        assert_eq!(vault_work_end(signing), VaultNativeStatus::Ok);
        assert_eq!(vault_work_retirement(signing), u32::MAX);
    }

    #[test]
    fn lock_fences_new_registrations_and_retains_exact_cleanup_debt() {
        let _guard = crate::lock_process_owner_for_test();
        let address = begin();
        let signing = vault_work_begin(VAULT_WORK_SIGNING_ROUND);
        let result =
            crate::vault_session_transition(super::super::session::SESSION_LOCK_FENCE, 1, 0);
        assert_eq!(result.status, VaultNativeStatus::Ok);
        for ticket in [address, signing] {
            assert_eq!(vault_work_retirement(ticket), VAULT_WORK_RETIRE_LOCK);
        }
        assert_eq!(vault_work_begin(VAULT_WORK_CREDENTIAL), 0);
        assert_eq!(
            vault_work_pending(),
            ADDRESS | 1 << VAULT_WORK_SIGNING_ROUND
        );
        for ticket in [address, signing] {
            assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        }
        assert_eq!(vault_work_faults(), 0);
    }

    #[test]
    fn reveal_cannot_claim_retention_and_phase_cannot_revive_an_old_ticket() {
        let _guard = crate::lock_process_owner_for_test();
        let reveal = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
        assert_eq!(
            vault_work_phase(reveal, VAULT_WORK_PHASE_RETAINED),
            VaultNativeStatus::InvalidInput
        );
        assert_eq!(vault_work_phase(reveal, 0), VaultNativeStatus::InvalidInput);
        assert_eq!(
            vault_work_phase(0, VAULT_WORK_PHASE_PRIVATE),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(vault_work_end(reveal), VaultNativeStatus::Ok);
        let next = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
        assert_ne!(next, reveal);
        assert_eq!(
            vault_work_phase(reveal, VAULT_WORK_PHASE_PRIVATE),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(vault_work_retirement(next), 0);
        assert_eq!(vault_work_faults(), 0);
    }

    #[test]
    fn retained_owner_entering_private_phase_while_inactive_is_retired() {
        let _guard = crate::lock_process_owner_for_test();
        let setup = vault_work_begin(VAULT_WORK_SETUP);
        assert_eq!(
            vault_work_phase(setup, VAULT_WORK_PHASE_RETAINED),
            VaultNativeStatus::Ok
        );
        crate::vault_auto_lock_event(super::super::auto_lock::AUTO_LOCK_INACTIVE, 100, 1, 0, 0);
        assert_eq!(vault_work_retirement(setup), 0);
        assert_eq!(
            vault_work_phase(setup, VAULT_WORK_PHASE_PRIVATE),
            VaultNativeStatus::ViewingStale
        );
        assert_eq!(vault_work_retirement(setup), VAULT_WORK_RETIRE_INACTIVE);
        assert_eq!(
            vault_work_phase(setup, VAULT_WORK_PHASE_RETAINED),
            VaultNativeStatus::ViewingStale
        );
        assert_eq!(vault_work_pending(), 1 << VAULT_WORK_SETUP);
        assert_eq!(vault_work_end(setup), VaultNativeStatus::Ok);
        assert_eq!(vault_work_faults(), 0);
    }

    #[test]
    fn exhausted_signed_ticket_range_does_not_reissue_the_last_ticket() {
        let _guard = crate::lock_process_owner_for_test();
        let previous = {
            let mut viewing = owner().lock().unwrap();
            std::mem::replace(&mut viewing.private_work.last_ticket, i64::MAX as u64)
        };
        let ticket = vault_work_begin(VAULT_WORK_ADDRESS_SCAN);
        owner().lock().unwrap().private_work.last_ticket = previous;
        assert_eq!(ticket, 0);
        assert_eq!(vault_work_pending(), 0);
    }

    #[test]
    fn registers_and_unregisters_exact_tickets_without_fault() {
        let _guard = crate::lock_process_owner_for_test();
        let first = begin();
        let second = begin();
        assert_ne!(first, second);
        assert_eq!(vault_work_pending(), ADDRESS);
        assert_eq!(vault_work_end(first), VaultNativeStatus::Ok);
        assert_eq!(vault_work_pending(), ADDRESS);
        assert_eq!(vault_work_end(second), VaultNativeStatus::Ok);
        assert_eq!(vault_work_pending(), 0);
        assert_eq!(vault_work_faults(), 0);
    }

    #[test]
    fn native_session_fault_refuses_work_but_preserves_its_exact_cleanup() {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin();
        let projection = crate::vault_session_snapshot(1);
        assert_eq!(projection.status, VaultNativeStatus::Ok);
        assert_eq!(projection.fault, 1);
        assert_eq!(vault_work_faults(), UNATTRIBUTED);
        assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
        assert_eq!(vault_work_pending(), ADDRESS);
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        assert_eq!(vault_work_pending(), 0);
        assert_eq!(vault_work_faults(), UNATTRIBUTED);
    }

    #[test]
    fn work_fault_fences_session_admission_and_keeps_each_reported_source() {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin();
        assert_eq!(
            vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
            VaultNativeStatus::Ok
        );
        let state = crate::vault_session_transition(super::super::session::SESSION_STATE, 0, 0);
        assert_ne!(
            state.flags & super::super::session::SESSION_CLEANUP_FAULT,
            0
        );
        let refused =
            crate::vault_session_transition(super::super::session::SESSION_ADMISSION_BEGIN, 0, 0);
        assert_eq!(refused.status, VaultNativeStatus::Pending);
        assert_eq!(vault_work_faults(), ADDRESS);
        assert_eq!(crate::vault_session_snapshot(1).fault, 1);
        assert_eq!(vault_work_faults(), ADDRESS | UNATTRIBUTED);
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        assert_eq!(vault_work_faults(), ADDRESS | UNATTRIBUTED);
    }

    #[test]
    fn session_cleanup_failure_is_the_same_fault_seen_by_private_work() {
        let _guard = crate::lock_process_owner_for_test();
        let failed =
            crate::vault_session_transition(super::super::session::SESSION_CLEANUP_FAILED, 0, 0);
        assert_eq!(failed.status, VaultNativeStatus::Internal);
        assert_ne!(
            failed.flags & super::super::session::SESSION_CLEANUP_FAULT,
            0
        );
        assert_eq!(vault_work_faults(), UNATTRIBUTED);
        assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
        assert_eq!(crate::vault_session_snapshot(0).fault, 1);
    }

    #[test]
    fn reported_fault_refuses_new_work_and_survives_every_end() {
        let _guard = crate::lock_process_owner_for_test();
        let pending = begin();
        assert_eq!(
            vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_work_faults(), ADDRESS);
        assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
        // Ending the faulted work's registration never clears the latch.
        assert_eq!(vault_work_end(pending), VaultNativeStatus::Ok);
        assert_eq!(vault_work_pending(), 0);
        assert_eq!(vault_work_faults(), ADDRESS);
    }

    #[test]
    fn lock_and_viewing_invalidation_do_not_clear_the_latch() {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin();
        assert_eq!(
            vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
            VaultNativeStatus::Ok
        );
        let _ = crate::vault_viewing_invalidate();
        assert_eq!(vault_work_pending(), ADDRESS);
        assert_eq!(vault_work_faults(), ADDRESS);
        assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        assert_eq!(vault_work_pending(), 0);
        assert_eq!(vault_work_faults(), ADDRESS);
    }

    #[test]
    fn poisoned_secret_cleanup_preserves_registered_work_and_fault_receipts() {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = begin();
        assert_eq!(
            vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
            VaultNativeStatus::Ok
        );
        let _ = std::thread::spawn(|| {
            let _held = owner().lock();
            panic!("poison the viewing owner for this test");
        })
        .join();
        assert!(super::super::cleanup_if_poisoned());
        assert!(super::super::cleanup_if_poisoned());
        let viewing = super::super::cleanup_lock();
        assert_eq!(viewing.private_work.pending.len(), 1);
        assert_eq!(viewing.private_work.pending[0].ticket, ticket);
        assert_eq!(
            viewing.private_work.pending[0].kind,
            VAULT_WORK_ADDRESS_SCAN
        );
        assert_eq!(viewing.session_control.cleanup_faults(), ADDRESS);
        drop(viewing);
        assert_eq!(vault_work_faults(), u32::MAX);
        assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
    }

    #[test]
    fn unknown_end_or_kind_latches_an_unattributed_fault() {
        let _guard = crate::lock_process_owner_for_test();
        assert_eq!(vault_work_end(0), VaultNativeStatus::InvalidHandle);
        assert_eq!(vault_work_faults(), UNATTRIBUTED);
        reset_for_test();

        let ticket = begin();
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::InvalidHandle);
        assert_eq!(vault_work_faults(), UNATTRIBUTED);
        assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
    }

    #[test]
    fn unknown_kind_is_refused_or_latched() {
        let _guard = crate::lock_process_owner_for_test();
        for kind in [0, VAULT_WORK_SETUP + 1, u32::MAX] {
            assert_eq!(vault_work_begin(kind), 0);
        }
        assert_eq!(vault_work_faults(), 0);
        assert_eq!(vault_work_fault(7), VaultNativeStatus::InvalidInput);
        assert_eq!(vault_work_faults(), UNATTRIBUTED);
    }

    #[test]
    fn pending_registrations_are_bounded() {
        let _guard = crate::lock_process_owner_for_test();
        let tickets: Vec<u64> = (0..MAX_PENDING).map(|_| begin()).collect();
        assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
        for ticket in tickets {
            assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        }
        assert_eq!(vault_work_faults(), 0);
        begin();
    }

    #[test]
    fn poisoned_registry_reads_as_faulted_and_refuses_work() {
        let _guard = crate::lock_process_owner_for_test();
        let _ = std::thread::spawn(|| {
            let _held = owner().lock();
            panic!("poison the registry for this test");
        })
        .join();
        assert!(owner().is_poisoned());
        assert_eq!(vault_work_faults(), u32::MAX);
        assert_eq!(vault_work_pending(), u32::MAX);
        assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
        assert_eq!(
            vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
            VaultNativeStatus::Internal
        );
    }

    #[test]
    fn poisoned_session_cannot_report_registered_secret_work_as_live() {
        let _guard = crate::lock_process_owner_for_test();
        let ticket = vault_work_begin(VAULT_WORK_SECRET_REVEAL);
        assert_ne!(ticket, 0);
        assert_eq!(vault_work_retirement(ticket), 0);
        let _ = std::thread::spawn(|| {
            let _held = crate::OWNER.get().unwrap().lock();
            panic!("poison the session owner for this test");
        })
        .join();
        assert!(!owner().is_poisoned());
        assert_eq!(vault_work_retirement(ticket), u32::MAX);
        // Unknown liveness is not an end receipt; exact native drain still owes end.
        assert_eq!(vault_work_pending(), 1 << VAULT_WORK_SECRET_REVEAL);
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        assert_eq!(vault_work_pending(), 0);
        assert_eq!(vault_work_retirement(ticket), u32::MAX);
    }
}
