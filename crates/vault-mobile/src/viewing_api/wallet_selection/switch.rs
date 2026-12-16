//! Drain the previous selection before installing the newly confirmed wallet.

use super::*;
use vault_store::multi_wallet::UnlockedWallet;

/// Erase the selected key before starting the existing full retirement/drain sequence.
pub fn begin_switch() -> Result<SwitchTicket, VaultNativeStatus> {
    start_switch(None, true, None)
}
pub(super) fn start_switch(
    action: Option<&WalletAction>,
    discard_draft: bool,
    setup: Option<SetupTicket>,
) -> Result<SwitchTicket, VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    if owner.wallet_transition || owner.session_control.lock_or_fault() {
        return Err(VaultNativeStatus::Pending);
    }
    if setup.is_some_and(|ticket| {
        owner.wallet.is_some()
            || owner.wallet_epoch != ticket.epoch
            || crate::selected_network() != ticket.network
            || network::activation_epoch() != ticket.activation
    }) {
        return Err(VaultNativeStatus::ViewingStale);
    }
    if action.is_some_and(|action| !matches_action(&owner, action)) {
        return Err(VaultNativeStatus::ViewingStale);
    }
    owner.wallet_addition = None;
    owner.wallet = None;
    owner.wallet_identity = None;
    owner.wallet_epoch = owner
        .wallet_epoch
        .checked_add(1)
        .ok_or(VaultNativeStatus::Internal)?;
    owner.wallet_transition = true;
    let epoch = owner.wallet_epoch;
    owner.session_control.supersede_close_by_switch(epoch);
    owner.generation = owner.generation.wrapping_add(1);
    let ticket = SwitchTicket {
        epoch: owner.wallet_epoch,
    };
    drop(owner);
    if discard_draft {
        crate::vault_api::reset_draft();
    }
    Ok(ticket)
}

/// Drain the exact selection transition before publication.
pub fn poll_switch(ticket: &SwitchTicket) -> VaultNativeStatus {
    invalidate_viewing(Some(ticket.epoch), false)
}

/// Cancel only the exact not-yet-published transition and wait for its old claims.
/// No global gate is touched, so this cannot erase another native action's token.
pub(crate) fn cancel_switch(ticket: &SwitchTicket) -> VaultNativeStatus {
    {
        let owner = match healthy_lock() {
            Ok(owner) => owner,
            Err(status) => return status,
        };
        if owner.wallet_epoch != ticket.epoch || !owner.wallet_transition {
            return VaultNativeStatus::Ok;
        }
    }
    let status = poll_switch(ticket);
    if status != VaultNativeStatus::Ok {
        return status;
    }
    let mut owner = match healthy_lock() {
        Ok(owner) => owner,
        Err(status) => return status,
    };
    if owner.wallet_epoch == ticket.epoch && owner.wallet_transition {
        owner.wallet_transition = false;
        owner.wallet_epoch = match owner.wallet_epoch.checked_add(1) {
            Some(epoch) => epoch,
            None => return VaultNativeStatus::Internal,
        };
    }
    VaultNativeStatus::Ok
}

/// Only invoke after poll_switch is Ok and the opened document's durable ACK.
pub fn commit_switch(
    ticket: SwitchTicket,
    opened: UnlockedWallet,
    committed: &CommittedDocument,
) -> VaultNativeStatus {
    let _retirement = RetirementOnDrop;
    let status = poll_switch(&ticket);
    if status != VaultNativeStatus::Ok {
        return status;
    }
    let (selected, plaintext) = opened.into_parts();
    if !selected.confirmed_by(committed) {
        return VaultNativeStatus::BindingMismatch;
    }
    let marker = Arc::new(());
    {
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(status) => return status,
        };
        if owner.session_control.lock_or_fault()
            || !owner.wallet_transition
            || owner.wallet_epoch != ticket.epoch
        {
            return VaultNativeStatus::ViewingStale;
        }
        if owner.wallet_worker.strong_count() != 0 {
            return VaultNativeStatus::Pending;
        }
        owner.wallet_worker = Arc::downgrade(&marker);
    }
    let identity = plaintext
        .into_material(crate::selected_network())
        .map_err(|_| VaultNativeStatus::Internal)
        .and_then(|material| {
            material
                .into_process_viewing_identity()
                .map_err(|_| VaultNativeStatus::Internal)
        });
    // All entropy is gone before the worker marker stops blocking the next selection.
    drop(marker);
    let identity = match identity {
        Ok(value) => Arc::new(value),
        Err(status) => return status,
    };
    let mut owner = match healthy_lock() {
        Ok(value) => value,
        Err(status) => return status,
    };
    if owner.session_control.lock_or_fault()
        || !owner.wallet_transition
        || owner.wallet_epoch != ticket.epoch
    {
        return VaultNativeStatus::ViewingStale;
    }
    owner.wallet = Some(Arc::new(selected));
    owner.wallet_identity = Some(Arc::clone(&identity));
    owner.base_ready = Some(identity);
    owner.wallet_transition = false;
    owner.generation = owner.generation.wrapping_add(1);
    VaultNativeStatus::Ok
}
