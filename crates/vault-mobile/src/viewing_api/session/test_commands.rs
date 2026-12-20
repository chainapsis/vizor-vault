//! Single executor and close steps for tests that hold one exact moment.
//! Production reaches the same steps through `vault_lifecycle_event`.

use super::*;

pub(crate) const SESSION_LOCK_CLAIM: u32 = 2;
pub(crate) const SESSION_LOCK_STEP: u32 = 3;
pub(crate) const SESSION_LOCK_ABANDON: u32 = 4;
pub(crate) const SESSION_LOCK_FAILED: u32 = 5;
pub(crate) const SESSION_CLOSE_REQUEST: u32 = 6;
pub(crate) const SESSION_CLOSE_STEP: u32 = 7;
pub(crate) const SESSION_LOCK_RECEIPT: u32 = 12;

pub(crate) fn session_command(event: u32, now: u64, ticket: u64) -> VaultSessionTransitionResult {
    if matches!(event, SESSION_LOCK_CLAIM..=SESSION_CLOSE_STEP) && cleanup_if_poisoned() {
        if matches!(event, SESSION_LOCK_CLAIM | SESSION_LOCK_STEP) {
            crate::wallet_api::invalidate_pending();
        }
        return VaultSessionTransitionResult::failure(VaultNativeStatus::Internal);
    }
    let action = match event {
        SESSION_LOCK_RECEIPT => {
            return healthy_lock().map_or_else(VaultSessionTransitionResult::failure, |owner| {
                let current = owner.lifecycle.session_control.lock_receipt
                    == Some((
                        ticket,
                        owner.selection.generation,
                        owner.selection.wallet_epoch,
                    ));
                let status = if current {
                    VaultNativeStatus::Ok
                } else {
                    VaultNativeStatus::ViewingStale
                };
                result(&owner, status, ticket)
            });
        }
        SESSION_LOCK_STEP => return snapshot(lock_step(ticket, Some(now)), ticket),
        SESSION_CLOSE_STEP => return snapshot(close_step(ticket, now), ticket),
        SESSION_CLOSE_REQUEST => request_close(now).map(|(id, _)| id),
        SESSION_LOCK_CLAIM | SESSION_LOCK_ABANDON | SESSION_LOCK_FAILED => (|| {
            let _gate = crate::wallet_api::transition_gate()?;
            let mut owner = healthy_lock()?;
            if event == SESSION_LOCK_CLAIM {
                owner
                    .lifecycle
                    .private_work
                    .retire_all(private_work::VAULT_WORK_RETIRE_LOCK);
                return owner.lifecycle.session_control.claim(Some(now));
            }
            let (generation, wallet_epoch) =
                (owner.selection.generation, owner.selection.wallet_epoch);
            let control = &mut owner.lifecycle.session_control;
            let failed = event == SESSION_LOCK_FAILED;
            if !control.release_executor(ticket, failed) {
                return Err(VaultNativeStatus::ViewingStale);
            }
            if failed {
                control.retirement_owed = Some(RetirementDebt {
                    executor: ticket,
                    generation: control.lock_bumped_epoch.then_some(generation),
                    wallet_epoch,
                    draining: false,
                });
            }
            Ok(0)
        })(),
        _ => return vault_session_transition(event, ticket),
    };
    if matches!(event, SESSION_LOCK_FAILED | SESSION_LOCK_ABANDON) && action.is_ok() {
        pay_retirement_owed();
    }
    match action {
        Ok(ticket) => snapshot(VaultNativeStatus::Ok, ticket),
        Err(status) => {
            if event == SESSION_LOCK_CLAIM && status != VaultNativeStatus::Pending {
                retire_failed_lock(None);
            }
            snapshot(status, 0)
        }
    }
}
