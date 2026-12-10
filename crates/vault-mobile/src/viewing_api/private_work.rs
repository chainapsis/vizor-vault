//! Process registry of admitted private native work and its cleanup-fault latch.
//!
//! Native owners register an operation when they admit it and unregister it
//! once its exact cleanup settles. They report uncertain cleanup here
//! as soon as they observe it, and ask here whether a fault is latched. The
//! latch lives inside ViewingOwner: no production entry point clears it, and
//! lock, selection or viewing changes never touch it. Entry points take only
//! the viewing mutex and never call native code while it is held. Poison
//! still reads as a latched fault.

use super::owner;
use crate::native_api::VaultNativeStatus;

/// Native receive-address verification work, ending at its exact cleanup.
/// Camera/callback debt and the hidden presentation root have separate owners.
pub const VAULT_WORK_ADDRESS_SCAN: u32 = 1;

/// Fault bit for a cleanup result that names no known work.
const UNATTRIBUTED: u32 = 1;
/// Bounds leaked registrations; each kind admits one owner at a time today.
const MAX_PENDING: usize = 16;

#[derive(Default)]
pub(super) struct Registry {
    last_ticket: u64,
    pending: Vec<(u64, u32)>,
    faults: u32,
}

impl Registry {
    pub(super) fn faulted(&self) -> bool {
        self.faults != 0
    }
}

fn kind_bit(kind: u32) -> Option<u32> {
    match kind {
        VAULT_WORK_ADDRESS_SCAN => Some(1 << VAULT_WORK_ADDRESS_SCAN),
        _ => None,
    }
}

/// Registers admitted private work and returns its nonzero ticket, below
/// 2^63 so JNI carries it as a positive long. Returns 0 while any cleanup
/// fault is latched, for an unknown kind, or when the registry is full.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_begin(kind: u32) -> u64 {
    let Some(bit) = kind_bit(kind) else {
        return 0;
    };
    if crate::ensure_custody_healthy().is_err() {
        return 0;
    }
    let Ok(mut viewing) = owner().lock() else {
        return 0;
    };
    let registry = &mut viewing.private_work;
    let ticket = registry.last_ticket.saturating_add(1);
    if registry.faults != 0 || registry.pending.len() >= MAX_PENDING || ticket > i64::MAX as u64 {
        return 0;
    }
    registry.last_ticket = ticket;
    registry.pending.push((ticket, bit));
    ticket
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
        .position(|&(pending, _)| ticket != 0 && pending == ticket);
    match found {
        Some(index) => {
            registry.pending.swap_remove(index);
            VaultNativeStatus::Ok
        }
        None => {
            registry.faults |= UNATTRIBUTED;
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
    let registry = &mut viewing.private_work;
    registry.faults |= kind_bit(kind).unwrap_or(UNATTRIBUTED);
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
        .map_or(u32::MAX, |viewing| viewing.private_work.faults)
}

/// Kinds with registered work, `1 << kind`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_pending() -> u32 {
    owner().lock().map_or(u32::MAX, |viewing| {
        viewing
            .private_work
            .pending
            .iter()
            .fold(0, |mask, &(_, bit)| mask | bit)
    })
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    let mut viewing = owner()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    viewing.private_work = Registry::default();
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
        assert_eq!(viewing.private_work.pending, vec![(ticket, ADDRESS)]);
        assert_eq!(viewing.private_work.faults, ADDRESS);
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
        for kind in [0, 2, u32::MAX] {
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
}
