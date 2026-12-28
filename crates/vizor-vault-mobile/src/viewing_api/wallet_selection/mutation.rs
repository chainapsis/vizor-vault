//! Coordinate wallet removal and passcode changes with durable document acknowledgements.

use super::*;
use vizor_vault_store::multi_wallet::{
    Attempt, Passcode, PasscodeChange, PendingWrite, RootRecord,
};

pub struct PreparedRemoval {
    action: WalletAction,
    write: PendingWrite,
    last_slot: bool,
}
pub struct CommittedRemoval {
    action: WalletAction,
    drain: Option<SwitchTicket>,
    completed: bool,
    last_slot: bool,
}
impl CommittedRemoval {
    pub(crate) fn into_drain(self) -> Option<SwitchTicket> {
        self.drain
    }
}

impl PreparedRemoval {
    pub(crate) fn credential_identity(&self) -> [u8; 17] {
        self.action.credential_identity()
    }
    pub(crate) fn wallet_id(&self) -> [u8; 16] {
        self.action.selection().wallet_id()
    }
    pub fn is_current(&self) -> bool {
        action_is_current(&self.action)
    }
    pub fn bytes(&self) -> &[u8] {
        self.write.bytes()
    }
    pub fn acknowledge(self, readback: &[u8]) -> Result<CommittedRemoval, MultiWalletError> {
        self.write.acknowledge(readback)?;
        Ok(CommittedRemoval {
            action: self.action,
            drain: None,
            completed: false,
            last_slot: self.last_slot,
        })
    }
}

/// A detached candidate only. Never write it if the post-check fails or the commit gate is stale.
pub fn prepare_remove(
    action: WalletAction,
    document: &mut VaultDocument,
    root: &RootRecord,
    pin: &Passcode,
    attempt: &mut Attempt,
) -> Result<PreparedRemoval, MultiWalletError> {
    if !document_is_current(&action, document) {
        return Err(MultiWalletError::StaleSelection);
    }
    document.remove(action.selection, pin, attempt)?;
    if !action_is_current(&action) {
        return Err(MultiWalletError::StaleSelection);
    }
    Ok(PreparedRemoval {
        action,
        write: document.prepare_write(root)?,
        last_slot: document.occupied() == 0,
    })
}

/// Poll the exact post-write retirement. UI success requires Ok, never Pending.
pub fn commit_remove(removal: &mut CommittedRemoval) -> VaultNativeStatus {
    if removal.completed {
        return VaultNativeStatus::InvalidHandle;
    }
    if removal.drain.is_none() {
        match start_switch(Some(&removal.action), true, None) {
            Ok(ticket) => removal.drain = Some(ticket),
            Err(status) => return status,
        }
    }
    let ticket = removal.drain.as_ref().expect("installed removal drain");
    let status = poll_switch(ticket);
    if status != VaultNativeStatus::Ok {
        return status;
    }
    if removal.last_slot {
        let status = network::complete_wallet_removal(Some(ticket.epoch));
        removal.completed = status == VaultNativeStatus::Ok;
        return status;
    }
    let mut owner = match healthy_lock() {
        Ok(value) => value,
        Err(status) => return status,
    };
    if owner.lifecycle.session_control.lock_or_fault()
        || !owner.selection.wallet_transition
        || owner.selection.wallet_epoch != ticket.epoch
    {
        return VaultNativeStatus::ViewingStale;
    }
    owner.selection.wallet_transition = false;
    removal.completed = true;
    VaultNativeStatus::Ok
}

/// Switch the live key only after the exact changed document has been confirmed durable.
pub fn commit_passcode_change(
    action: WalletAction,
    replacement: SelectedWallet,
    committed: &CommittedDocument,
) -> VaultNativeStatus {
    if !replacement.confirmed_by(committed)
        || replacement.selection().wallet_id() != action.selection.wallet_id()
        || replacement.selection().store_id() != action.selection.store_id()
    {
        return VaultNativeStatus::BindingMismatch;
    }
    let mut owner = match healthy_lock() {
        Ok(value) => value,
        Err(status) => return status,
    };
    if selection_mutation_pending(&owner)
        || owner.selection.wallet_epoch != action.epoch
        || crate::selected_network() != action.network
        || network::activation_epoch() != action.activation
        || !owner
            .selection
            .wallet
            .as_ref()
            .is_some_and(|selected| selected.selection() == action.selection)
    {
        return VaultNativeStatus::ViewingStale;
    }
    let epoch = match owner.selection.wallet_epoch.checked_add(1) {
        Some(value) => value,
        None => return VaultNativeStatus::Internal,
    };
    owner.selection.wallet = Some(Arc::new(replacement));
    owner.selection.wallet_epoch = epoch;
    VaultNativeStatus::Ok
}

/// Called only after native input has collected and confirmed the new PIN and read a fresh root.
/// Keep the existing session key alive only as a drained worker, never copy the key or entropy
/// into the input-screen authorization. Lock revokes publication and waits for this claim.
pub fn finish_passcode_change(
    action: &WalletAction,
    document: &mut VaultDocument,
    change: &mut PasscodeChange,
    new: &Passcode,
    attempt: &mut Attempt,
) -> Result<SelectedWallet, MultiWalletError> {
    let _retirement = RetirementOnDrop;
    let marker = Arc::new(());
    let session = {
        let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
        if !matches_action(&owner, action) || owner.selection.wallet_worker.strong_count() != 0 {
            return Err(MultiWalletError::StaleSelection);
        }
        let session = Arc::clone(
            owner
                .selection
                .wallet
                .as_ref()
                .ok_or(MultiWalletError::StaleSelection)?,
        );
        owner.selection.wallet_worker = Arc::downgrade(&marker);
        session
    };
    let result = document.finish_passcode_change(change, &session, new, attempt);
    drop(session);
    drop(marker);
    if !action_is_current(action) {
        return Err(MultiWalletError::StaleSelection);
    }
    result
}
