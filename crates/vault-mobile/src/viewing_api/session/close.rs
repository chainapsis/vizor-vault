//! Request and advance a hidden context close against the current session.

use super::*;

pub(in crate::viewing_api) fn request_close(now: u64) -> Result<(u64, bool), VaultNativeStatus> {
    // Publish the request under Viewing only. close_step checks the Lock fence
    // and any GATE-backed cleanup runs later on the worker, not on this thread.
    let mut owner = healthy_lock()?;
    request_close_locked(&mut owner, now)
}

pub(in crate::viewing_api) fn request_close_locked(
    owner: &mut ViewingOwner,
    now: u64,
) -> Result<(u64, bool), VaultNativeStatus> {
    let owner = &mut *owner;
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

pub(super) fn close_step(id: u64, now: u64) -> VaultNativeStatus {
    enum Action {
        Begin,
        Commit(VaultNativeToken),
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
                Some(token) => Action::Commit(token),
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
        Action::Commit(token) => (vault_passphrase_context_close_commit(token), false),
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
