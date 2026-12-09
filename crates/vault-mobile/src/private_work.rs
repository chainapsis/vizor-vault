//! Process registry of admitted private native work and its cleanup-fault latch.
//!
//! Native owners register an operation when they admit it and unregister it
//! after its exact cleanup is acknowledged. They report uncertain cleanup here
//! as soon as they observe it, and ask here whether a fault is latched. The
//! latch is process-sticky: no production entry point clears it, and lock,
//! selection or viewing changes never touch it. This mutex is a leaf: nothing
//! else is locked while it is held. Every entry point is panic-free; poison
//! still reads as a latched fault.

use std::sync::Mutex;

use crate::native_api::VaultNativeStatus;

/// Receive-address verification, from its one-use owner to the hidden ACK.
pub const VAULT_WORK_ADDRESS_SCAN: u32 = 1;

/// Fault bit for a cleanup result that names no known work.
const UNATTRIBUTED: u32 = 1;
/// Bounds leaked registrations; each kind admits one owner at a time today.
const MAX_PENDING: usize = 16;

struct Registry {
    last_ticket: u64,
    pending: Vec<(u64, u32)>,
    faults: u32,
}

static REGISTRY: Mutex<Registry> = Mutex::new(Registry {
    last_ticket: 0,
    pending: Vec::new(),
    faults: 0,
});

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
    let Ok(mut registry) = REGISTRY.lock() else {
        return 0;
    };
    let ticket = registry.last_ticket.saturating_add(1);
    if registry.faults != 0 || registry.pending.len() >= MAX_PENDING || ticket > i64::MAX as u64 {
        return 0;
    }
    registry.last_ticket = ticket;
    registry.pending.push((ticket, bit));
    ticket
}

/// Unregisters work after its exact cleanup. An unknown ticket is an unknown
/// cleanup result and latches a fault.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_end(ticket: u64) -> VaultNativeStatus {
    let Ok(mut registry) = REGISTRY.lock() else {
        return VaultNativeStatus::Internal;
    };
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
    let Ok(mut registry) = REGISTRY.lock() else {
        return VaultNativeStatus::Internal;
    };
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
    REGISTRY.lock().map_or(u32::MAX, |registry| registry.faults)
}

/// Kinds with registered work, `1 << kind`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_pending() -> u32 {
    REGISTRY.lock().map_or(u32::MAX, |registry| {
        registry
            .pending
            .iter()
            .fold(0, |mask, &(_, bit)| mask | bit)
    })
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    let mut registry = REGISTRY
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    *registry = Registry {
        last_ticket: 0,
        pending: Vec::new(),
        faults: 0,
    };
    drop(registry);
    REGISTRY.clear_poison();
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
        assert_eq!(
            vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
            VaultNativeStatus::Ok
        );
        let _ = crate::vault_viewing_invalidate();
        assert_eq!(vault_work_faults(), ADDRESS);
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
            let _held = REGISTRY.lock();
            panic!("poison the registry for this test");
        })
        .join();
        assert!(REGISTRY.is_poisoned());
        assert_eq!(vault_work_faults(), u32::MAX);
        assert_eq!(vault_work_pending(), u32::MAX);
        assert_eq!(vault_work_begin(VAULT_WORK_ADDRESS_SCAN), 0);
        assert_eq!(
            vault_work_fault(VAULT_WORK_ADDRESS_SCAN),
            VaultNativeStatus::Internal
        );
    }
}
