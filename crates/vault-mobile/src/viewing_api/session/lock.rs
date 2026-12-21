//! Execute a managed lock and settle outstanding retirement work.

use super::*;

/// One step validates the executor while holding Gate -> Viewing, detaches
/// admissions and session payloads, releases all guards, then destroys them.
/// The final fence validates that same executor before publishing a receipt.
pub(super) fn lock_step(id: u64, now: Option<u64>) -> VaultNativeStatus {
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
pub(super) fn retire_failed_lock(id: Option<u64>) {
    let retired = match crate::wallet_api::transition_gate() {
        Ok(mut gate) => {
            let retired = match healthy_lock() {
                Ok(mut owner) => {
                    if id.map_or_else(
                        || !owner.lifecycle.session_control.lock_pending,
                        |id| !owner.lifecycle.session_control.owns_executor(id),
                    ) {
                        return;
                    }
                    if let Some(id) = id {
                        owner.lifecycle.session_control.release_executor(id, true);
                    } else {
                        owner.lifecycle.session_control.lock_failed = true;
                    }
                    owner.lifecycle.session_control.retirement_owed = Some(RetirementDebt {
                        executor: id.unwrap_or(0),
                        generation: owner
                            .lifecycle
                            .session_control
                            .lock_bumped_epoch
                            .then_some(owner.selection.generation),
                        wallet_epoch: owner.selection.wallet_epoch,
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
                .lifecycle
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
    let ready =
        healthy_lock().is_ok_and(|owner| owner.lifecycle.session_control.retirement_owed.is_some());
    if !ready {
        return;
    }
    let attempt: Result<_, VaultNativeStatus> = (|| {
        let mut gate = crate::wallet_api::transition_gate()?;
        let mut owner = healthy_lock()?;
        let Some(mut debt) = owner.lifecycle.session_control.retirement_owed else {
            return Ok(None);
        };
        if debt
            .generation
            .is_some_and(|generation| generation != owner.selection.generation)
            || debt.wallet_epoch != owner.selection.wallet_epoch
            || !owner.lifecycle.session_control.lock_pending
        {
            owner.lifecycle.session_control.retirement_owed = None;
            return Ok(None);
        }
        if debt.draining || owner.lifecycle.session_control.executor.is_some() {
            return Ok(None);
        }
        if owner.scans.round.worker_faulted() {
            owner.lifecycle.session_control.retirement_owed = None;
            owner.lifecycle.session_control.report_cleanup_fault();
            return Ok(Some((debt, gate.invalidate_for_lock(), None)));
        }
        if !owner.lifecycle.session_control.admissions.is_empty() {
            return Ok(None);
        }
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        let retired_gate = gate.invalidate_for_lock();
        debt.draining = true;
        owner.lifecycle.session_control.retirement_owed = Some(debt);
        let bump = !owner.lifecycle.session_control.lock_bumped_epoch;
        let retirement = begin_invalidation(&mut owner, &mut session, None, true, bump);
        debt.wallet_epoch = owner.selection.wallet_epoch;
        if retirement.is_ok() {
            debt.generation = Some(owner.selection.generation);
            owner.lifecycle.session_control.lock_bumped_epoch = true;
        } else {
            debt.draining = false;
        }
        owner.lifecycle.session_control.retirement_owed = Some(debt);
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
            wallet_epoch: owner.selection.wallet_epoch,
            ..debt
        };
        if owner.lifecycle.session_control.retirement_owed != Some(debt)
            || debt.generation != Some(owner.selection.generation)
            || !owner.lifecycle.session_control.lock_pending
        {
            return Ok(None);
        }
        if owner.lifecycle.session_control.executor.is_some() {
            // A fresh executor can temporarily own the final fence. Preserve
            // the same owner's debt for its eventual abandon/release hook.
            owner.lifecycle.session_control.retirement_owed = Some(RetirementDebt {
                draining: false,
                ..debt
            });
            return Ok(None);
        }
        let finished = finish_invalidation_inner(&mut owner, retirement, None, false);
        match finished {
            Ok(VaultNativeStatus::Ok) => {
                owner.lifecycle.session_control.retirement_owed = None;
                Ok(owner.selection.closing_hidden.take())
            }
            Ok(VaultNativeStatus::Pending) => {
                owner.lifecycle.session_control.retirement_owed = Some(RetirementDebt {
                    draining: false,
                    ..debt
                });
                Ok(None)
            }
            Ok(_) => unreachable!("invalidation returns only completed or pending"),
            Err(status) => {
                owner.lifecycle.session_control.retirement_owed = Some(RetirementDebt {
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
        if owner.lifecycle.session_control.lock_receipt
            == Some((id, owner.selection.generation, owner.selection.wallet_epoch))
        {
            return Ok(None);
        }
        let Some(executor) = owner
            .lifecycle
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
        if !owner.lifecycle.session_control.admissions.is_empty() {
            return Err(VaultNativeStatus::Pending);
        }
        owner
            .lifecycle
            .session_control
            .executor
            .as_mut()
            .ok_or(VaultNativeStatus::Internal)?
            .stepping = true;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        round_api::preflight_lifecycle_retirement(&owner, &session)?;
        let retired_gate = gate.invalidate_for_lock();
        let bump_epoch = !owner.lifecycle.session_control.lock_bumped_epoch;
        let retired = begin_invalidation(&mut owner, &mut session, None, true, bump_epoch);
        if retired.is_ok() {
            owner.lifecycle.session_control.lock_bumped_epoch = true;
        } else {
            owner.lifecycle.session_control.release_executor(id, true);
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
        if !owner.lifecycle.session_control.owns_executor(id) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let status = finish_invalidation(&mut owner, receipt, None)?;
        if status == VaultNativeStatus::Ok {
            owner.lifecycle.session_control.retirement_owed = None;
            owner.lifecycle.session_control.executor = None;
            owner.lifecycle.session_control.lock_pending = false;
            // An Active event during the drain could not reactivate private work.
            // Only fresh work may start now. Retired tickets stay retired.
            if owner.lifecycle.auto_lock.is_foreground() {
                owner.lifecycle.private_work.active();
            }
            owner.lifecycle.session_control.lock_failed = false;
            owner.lifecycle.session_control.lock_receipt =
                Some((id, owner.selection.generation, owner.selection.wallet_epoch));
            let generation = owner.selection.generation;
            owner
                .lifecycle
                .session_control
                .superseding_drain_finished(generation);
            owner.lifecycle.session_control.touch();
        } else if let Some(executor) = owner.lifecycle.session_control.executor.as_mut() {
            executor.stepping = false;
        }
        drop(owner);
        drop(gate);
        Ok(status)
    })()
    .unwrap_or_else(|status| status)
}

/// Trusted synchronous cleanup calls use the same managed retirement body.
/// They release their executor on Pending so an OS-host executor can take over.
pub(in crate::viewing_api) fn lock_once() -> VaultNativeStatus {
    lock_once_except(0)
}

/// Empty-store setup admission runs the bootstrap Lock before its own flow is
/// admitted. Only the caller's exact setup ticket must stay live so its
/// credential child can begin.
pub(in crate::viewing_api) fn lock_once_preserving_setup(ticket: u64) -> VaultNativeStatus {
    lock_once_except(ticket)
}

fn lock_once_except(preserve_setup_ticket: u64) -> VaultNativeStatus {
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
            if preserve_setup_ticket == 0 {
                super::setup_flow::lock_owner(&mut owner);
            }
            owner
                .lifecycle
                .private_work
                .retire_all_except(private_work::VAULT_WORK_RETIRE_LOCK, preserve_setup_ticket);
            owner.lifecycle.session_control.lock_pending
        }
        Err(status) => return status,
    };
    if !managed {
        let status = invalidate_viewing(None, true);
        if status == VaultNativeStatus::Internal
            && let Ok(mut owner) = healthy_lock()
            && owner.scans.round.worker_faulted()
        {
            owner.lifecycle.session_control.report_cleanup_fault();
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
        let (id, claimed) = match owner.lifecycle.session_control.executor.as_ref() {
            Some(executor) => (executor.id, false),
            None => (owner.lifecycle.session_control.claim(None)?, true),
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
            .lifecycle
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
