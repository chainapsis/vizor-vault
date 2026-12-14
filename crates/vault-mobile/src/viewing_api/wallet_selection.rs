//! Native Rust selection and one-use wallet-setup admission boundary.

use super::*;
use vault_store::multi_wallet::{
    Attempt, CommittedDocument, CredentialMethod, MultiWalletError, Passcode, PasscodeChange,
    PendingWrite, RootRecord, SelectedWallet, UnlockedWallet, VaultDocument, WalletPlaintext,
    WalletSelection,
};

pub struct SwitchTicket {
    epoch: u64,
}
pub(crate) struct SetupTicket {
    epoch: u64,
    network: NetworkId,
    activation: u64,
}
pub(super) enum AdditionSetup {
    Draining {
        switch: SwitchTicket,
        network: NetworkId,
        activation: u64,
    },
    Pending(SetupTicket),
    Active(SetupTicket),
    Taken {
        epoch: u64,
        network: NetworkId,
        activation: u64,
    },
}

/// Transfer an exact open selection into keyless setup authority after its drain.
/// `false` means only this transition's old claims are still draining.
pub(crate) fn begin_addition() -> Result<bool, VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let prior = {
        let mut owner = healthy_lock()?;
        match owner.wallet_addition.take() {
            Some(AdditionSetup::Draining {
                switch,
                network,
                activation,
            }) => Some((switch, network, activation)),
            Some(other) => {
                owner.wallet_addition = Some(other);
                return Err(VaultNativeStatus::ViewingStale);
            }
            None => None,
        }
    };
    let (switch, network, activation) = if let Some(prior) = prior {
        prior
    } else {
        let source = begin_action()?;
        let switch = start_switch(Some(&source), true, None)?;
        (switch, source.network, source.activation)
    };
    let status = poll_switch(&switch);
    if !matches!(status, VaultNativeStatus::Ok | VaultNativeStatus::Pending) {
        return Err(status);
    }
    let mut owner = healthy_lock()?;
    if owner.session_control.lock_or_fault()
        || !owner.wallet_transition
        || owner.wallet_epoch != switch.epoch
        || owner.wallet_addition.is_some()
        || crate::selected_network() != network
        || network::activation_epoch() != activation
        || network::mutation_pending(&owner)
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    if status == VaultNativeStatus::Pending {
        owner.wallet_addition = Some(AdditionSetup::Draining {
            switch,
            network,
            activation,
        });
        return Ok(false);
    }
    owner.wallet_transition = false;
    owner.wallet_addition = Some(AdditionSetup::Pending(SetupTicket {
        epoch: owner.wallet_epoch,
        network,
        activation,
    }));
    Ok(true)
}

fn addition_setup_is_current(owner: &ViewingOwner, ticket: &SetupTicket) -> bool {
    owner.wallet.is_none()
        && !owner.session_control.admission_blocked()
        && !owner.wallet_transition
        && owner.wallet_epoch == ticket.epoch
        && crate::selected_network() == ticket.network
        && network::activation_epoch() == ticket.activation
        && !network::mutation_pending(owner)
}

/// A second entry cannot claim an already admitted recovery flow.
pub(crate) fn claim_addition() -> Result<u64, VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    match owner.wallet_addition.take() {
        Some(AdditionSetup::Pending(mut ticket)) if addition_setup_is_current(&owner, &ticket) => {
            let epoch = owner
                .wallet_epoch
                .checked_add(1)
                .ok_or(VaultNativeStatus::Internal)?;
            owner.wallet_epoch = epoch;
            ticket.epoch = epoch;
            owner.wallet_addition = Some(AdditionSetup::Active(ticket));
            Ok(epoch)
        }
        other => {
            owner.wallet_addition = other;
            Err(VaultNativeStatus::ViewingStale)
        }
    }
}

pub(crate) fn take_addition_setup() -> Result<SetupTicket, VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    match owner.wallet_addition.take() {
        Some(AdditionSetup::Active(ticket)) if addition_setup_is_current(&owner, &ticket) => {
            owner.wallet_addition = Some(AdditionSetup::Taken {
                epoch: ticket.epoch,
                network: ticket.network,
                activation: ticket.activation,
            });
            Ok(ticket)
        }
        other => {
            owner.wallet_addition = other;
            Err(VaultNativeStatus::ViewingStale)
        }
    }
}

/// Only the exact, durably acknowledged duplicate-PIN result may retry this flow.
pub(crate) fn return_addition_setup(ticket: SetupTicket) -> Result<(), VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    if !addition_setup_is_current(&owner, &ticket)
        || !matches!(owner.wallet_addition, Some(AdditionSetup::Taken { epoch, network, activation })
            if epoch == ticket.epoch && network == ticket.network && activation == ticket.activation)
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    owner.wallet_addition = Some(AdditionSetup::Active(ticket));
    Ok(())
}

/// The exact drained attempt yields a fresh one-use ticket, never its consumed one.
/// The caller holds the wallet ABI worker fence; issuance excludes draft admission.
pub(crate) fn renew_addition_setup(epoch: u64, capacity: bool) -> Result<(), VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    let (network, activation) = match owner.wallet_addition.as_ref() {
        Some(AdditionSetup::Active(ticket)) if ticket.epoch == epoch => {
            (ticket.network, ticket.activation)
        }
        Some(AdditionSetup::Taken {
            epoch: current,
            network,
            activation,
        }) if *current == epoch => (*network, *activation),
        _ => return Err(VaultNativeStatus::ViewingStale),
    };
    if !addition_setup_is_current(
        &owner,
        &SetupTicket {
            epoch,
            network,
            activation,
        },
    ) {
        return Err(VaultNativeStatus::ViewingStale);
    }
    crate::vault_api::without_draft(|| {
        let next = owner
            .wallet_epoch
            .checked_add(1)
            .ok_or(VaultNativeStatus::Internal)?;
        owner.wallet_epoch = next;
        owner.wallet_addition = capacity.then_some(AdditionSetup::Pending(SetupTicket {
            epoch: next,
            network,
            activation,
        }));
        Ok(())
    })
}

pub(crate) fn begin_setup() -> Result<SetupTicket, VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let owner = healthy_lock()?;
    if owner.wallet.is_some()
        || owner.session_control.admission_blocked()
        || owner.wallet_transition
        || owner.base_ready.is_some()
        || owner.active_hidden.is_some()
        || owner.pending_hidden.is_some()
        || owner.closing_hidden.is_some()
        || network::mutation_pending(&owner)
    {
        return Err(VaultNativeStatus::Pending);
    }
    Ok(SetupTicket {
        epoch: owner.wallet_epoch,
        network: crate::selected_network(),
        activation: network::activation_epoch(),
    })
}
pub(crate) fn setup_is_current(ticket: &SetupTicket) -> bool {
    healthy_lock().is_ok_and(|owner| {
        owner.wallet.is_none()
            && !owner.session_control.admission_blocked()
            && !owner.wallet_transition
            && owner.wallet_epoch == ticket.epoch
            && crate::selected_network() == ticket.network
            && network::activation_epoch() == ticket.activation
    })
}
pub(crate) fn commit_setup_switch(ticket: SetupTicket) -> Result<SwitchTicket, VaultNativeStatus> {
    start_switch(None, false, Some(ticket))
}
#[derive(Clone)]
enum ReadScope {
    Ordinary,
    Reauthorization(u64),
    Network(VaultNativeToken),
    Passphrase(VaultNativeToken),
}
pub struct WalletAction {
    epoch: u64,
    selection: WalletSelection,
    read_scope: ReadScope,
    network: NetworkId,
    activation: u64,
    credential_method: CredentialMethod,
}
impl WalletAction {
    pub(crate) fn selection(&self) -> WalletSelection {
        self.selection
    }
    pub(crate) fn credential_identity(&self) -> [u8; 17] {
        let mut identity = [0; 17];
        identity[0] = self.credential_method as u8;
        identity[1..].copy_from_slice(&self.selection.wallet_id());
        identity
    }
}

/// Erase the selected key before starting the existing full retirement/drain sequence.
pub fn begin_switch() -> Result<SwitchTicket, VaultNativeStatus> {
    start_switch(None, true, None)
}
fn start_switch(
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

pub fn lock() -> VaultNativeStatus {
    super::session::lock_once()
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

pub fn begin_action() -> Result<WalletAction, VaultNativeStatus> {
    begin_scoped_action(None)
}

fn action_scope_is_current(owner: &ViewingOwner, scope: &ReadScope) -> bool {
    match scope {
        ReadScope::Network(token) => {
            !selection_transition_pending(owner) && network::permits_selected_read(owner, token)
        }
        ReadScope::Passphrase(token) => {
            !owner.session_control.admission_blocked()
                && !owner.wallet_transition
                && owner.pending.is_none()
                && owner.closing_hidden.is_none()
                && owner.active_hidden.is_none()
                && !network::mutation_pending(owner)
                && owner.pending_hidden.as_ref().is_some_and(|pending| {
                    *pending.token == token.bytes
                        && pending.authorization.is_some()
                        && pending.opened_at.elapsed() < INSTALL_TIMEOUT
                })
        }
        ReadScope::Ordinary => !selection_mutation_pending(owner),
        ReadScope::Reauthorization(generation) => {
            !selection_mutation_pending(owner) && owner.generation == *generation
        }
    }
}

fn begin_scoped_action(token: Option<VaultNativeToken>) -> Result<WalletAction, VaultNativeStatus> {
    let scope = token.map_or(ReadScope::Ordinary, ReadScope::Network);
    let owner = healthy_lock()?;
    if !action_scope_is_current(&owner, &scope) {
        return Err(VaultNativeStatus::Pending);
    }
    let selected = owner
        .wallet
        .as_ref()
        .ok_or(VaultNativeStatus::ViewingUnavailable)?;
    Ok(WalletAction {
        epoch: owner.wallet_epoch,
        selection: selected.selection(),
        read_scope: scope,
        network: crate::selected_network(),
        activation: network::activation_epoch(),
        credential_method: selected.credential_method(),
    })
}

/// Compare the complete authenticated document, not only one slot's generation.
pub(crate) fn document_is_current(action: &WalletAction, document: &VaultDocument) -> bool {
    healthy_lock().is_ok_and(|owner| {
        matches_action(&owner, action)
            && owner
                .wallet
                .as_ref()
                .is_some_and(|selected| selected.matches_document(document))
    })
}

/// Native must recheck under its file mutation gate immediately before durable publication.
pub fn action_is_current(action: &WalletAction) -> bool {
    healthy_lock().is_ok_and(|owner| matches_action(&owner, action))
}
/// Whether `action` is still current, under the viewing lock its caller holds.
pub(crate) fn action_is_current_in(owner: &ViewingOwner, action: &WalletAction) -> bool {
    matches_action(owner, action)
}
fn matches_action(owner: &ViewingOwner, action: &WalletAction) -> bool {
    action_scope_is_current(owner, &action.read_scope)
        && owner.wallet_epoch == action.epoch
        && crate::selected_network() == action.network
        && network::activation_epoch() == action.activation
        && owner
            .wallet
            .as_ref()
            .is_some_and(|selected| selected.selection() == action.selection)
}

pub struct PreparedRemoval {
    action: WalletAction,
    write: PendingWrite,
}
pub struct CommittedRemoval {
    action: WalletAction,
    drain: Option<SwitchTicket>,
    completed: bool,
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
    owner.wallet_transition = false;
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
        || owner.wallet_epoch != action.epoch
        || crate::selected_network() != action.network
        || network::activation_epoch() != action.activation
        || !owner
            .wallet
            .as_ref()
            .is_some_and(|selected| selected.selection() == action.selection)
    {
        return VaultNativeStatus::ViewingStale;
    }
    let epoch = match owner.wallet_epoch.checked_add(1) {
        Some(value) => value,
        None => return VaultNativeStatus::Internal,
    };
    owner.wallet = Some(Arc::new(replacement));
    owner.wallet_epoch = epoch;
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
        if !matches_action(&owner, action) || owner.wallet_worker.strong_count() != 0 {
            return Err(MultiWalletError::StaleSelection);
        }
        let session = Arc::clone(
            owner
                .wallet
                .as_ref()
                .ok_or(MultiWalletError::StaleSelection)?,
        );
        owner.wallet_worker = Arc::downgrade(&marker);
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

/// Presentation is selected-wallet scoped and never contains entropy. It is cleared with
/// the selected key; callers cannot read another slot or a hidden-wallet alias.
pub(crate) fn binding(token: Option<VaultNativeToken>) -> Result<[u8; 32], MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    let permitted = match token {
        Some(token) => {
            !selection_transition_pending(&owner)
                && network::permits_selected_binding(&owner, &token)
        }
        None => !selection_mutation_pending(&owner),
    };
    if !permitted {
        return Err(MultiWalletError::StaleSelection);
    }
    let selected = owner
        .wallet
        .as_ref()
        .ok_or(MultiWalletError::StaleSelection)?
        .selection();
    let mut bytes = [0; 32];
    bytes[..16].copy_from_slice(&selected.store_id());
    bytes[16..].copy_from_slice(&selected.wallet_id());
    Ok(bytes)
}
pub(crate) fn presentation() -> Result<Zeroizing<[u8; 149]>, MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if selection_mutation_pending(&owner) || owner.active_hidden.is_some() {
        return Err(MultiWalletError::StaleSelection);
    }
    let wallet = owner
        .wallet
        .as_ref()
        .ok_or(MultiWalletError::StaleSelection)?;
    let mut bytes = Zeroizing::new([0; 149]);
    bytes[..141].copy_from_slice(wallet.presentation());
    bytes[141..].copy_from_slice(&owner.wallet_epoch.to_le_bytes());
    Ok(bytes)
}
/// Check base selection under OWNER without consulting a platform UI coordinator.
fn activity_wallet<'a>(
    owner: &'a ViewingOwner,
    expected: &[u8],
    wallet_id: &[u8],
) -> Result<&'a SelectedWallet, MultiWalletError> {
    if expected != owner.wallet_epoch.to_le_bytes()
        || selection_mutation_pending(owner)
        || owner.active_hidden.is_some()
    {
        return Err(MultiWalletError::StaleSelection);
    }
    let wallet = owner
        .wallet
        .as_ref()
        .ok_or(MultiWalletError::StaleSelection)?;
    if wallet_id != wallet.selection().wallet_id() {
        return Err(MultiWalletError::StaleSelection);
    }
    Ok(wallet)
}
pub(crate) fn activity_is_current(
    expected: &[u8],
    wallet_id: &[u8],
) -> Result<(), MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    activity_wallet(&owner, expected, wallet_id)?;
    Ok(())
}
/// Keep this short bounded operation under OWNER so Lock erases its key before returning.
/// Opens the stored log of the selected standard vault (empty for none), applies one
/// event and returns the resealed bytes for the native file owner to replace.
pub(crate) fn activity_append(
    expected: &[u8],
    wallet_id: &[u8],
    sealed: &[u8],
    event: ActivityEvent,
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    let wallet = activity_wallet(&owner, expected, wallet_id)?;
    wallet.append_activity(
        (!sealed.is_empty()).then_some(sealed),
        event.kind,
        event.day,
        event.count,
    )
}

/// Returns the plaintext rows of the selected standard vault's log visible on `day`.
pub(crate) fn activity_read(
    expected: &[u8],
    wallet_id: &[u8],
    sealed: &[u8],
    day: u32,
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    let wallet = activity_wallet(&owner, expected, wallet_id)?;
    wallet.read_activity((!sealed.is_empty()).then_some(sealed), day)
}

#[derive(Clone, Copy)]
pub(crate) struct ActivityEvent {
    pub(crate) kind: u8,
    pub(crate) day: u32,
    pub(crate) count: u8,
}

/// The open extra-word vault keeps its log only in this process, inside the active
/// hidden context, so closing the context, Lock or process exit drops and erases it.
/// Every command presents the context's viewing generation, which changes on each hidden
/// open and close, so work queued for one context cannot reach a later one.
fn hidden_activity<'a>(
    owner: &'a mut ViewingOwner,
    expected: &[u8],
    generation: &[u8],
) -> Result<&'a mut Option<Zeroizing<Vec<u8>>>, MultiWalletError> {
    if expected != owner.wallet_epoch.to_le_bytes()
        || generation != owner.generation.to_le_bytes()
        || selection_mutation_pending(owner)
        || owner.wallet.is_none()
    {
        return Err(MultiWalletError::StaleSelection);
    }
    owner
        .active_hidden
        .as_mut()
        .map(|hidden| &mut hidden.activity)
        .ok_or(MultiWalletError::StaleSelection)
}

/// The generation a native ticket for the open extra-word vault's log must carry.
pub(crate) fn hidden_activity_binding(expected: &[u8]) -> Result<[u8; 8], MultiWalletError> {
    let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    let generation = owner.generation.to_le_bytes();
    hidden_activity(&mut owner, expected, &generation)?;
    Ok(generation)
}

pub(crate) fn hidden_activity_append(
    expected: &[u8],
    generation: &[u8],
    event: ActivityEvent,
) -> Result<(), MultiWalletError> {
    let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    let log = hidden_activity(&mut owner, expected, generation)?;
    let next = vault_store::multi_wallet::activity_append(
        log.as_ref().map(|plain| plain.as_slice()),
        event.kind,
        event.day,
        event.count,
    )?;
    *log = Some(next);
    Ok(())
}

pub(crate) fn hidden_activity_read(
    expected: &[u8],
    generation: &[u8],
    day: u32,
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    let log = hidden_activity(&mut owner, expected, generation)?;
    vault_store::multi_wallet::activity_visible(log.as_ref().map(|plain| plain.as_slice()), day)
}

pub(crate) fn credential_identity() -> Result<[u8; 17], MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if selection_mutation_pending(&owner) {
        return Err(MultiWalletError::StaleSelection);
    }
    let wallet = owner
        .wallet
        .as_ref()
        .ok_or(MultiWalletError::StaleSelection)?;
    let mut identity = [0; 17];
    identity[0] = wallet.credential_method() as u8;
    identity[1..].copy_from_slice(&wallet.selection().wallet_id());
    Ok(identity)
}

/// A process-local selection session, not a wallet identifier. Hidden viewing contexts
/// share the selected slot but never permit presentation mutation.
pub(crate) fn session() -> Result<[u8; 8], MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if selection_mutation_pending(&owner) || owner.wallet.is_none() {
        return Err(MultiWalletError::StaleSelection);
    }
    Ok(owner.wallet_epoch.to_le_bytes())
}
pub(crate) fn selected_wallet_summary(expected: &[u8]) -> Result<[u8; 2], MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if expected != owner.wallet_epoch.to_le_bytes() || selection_mutation_pending(&owner) {
        return Err(MultiWalletError::StaleSelection);
    }
    let wallet = owner
        .wallet
        .as_ref()
        .ok_or(MultiWalletError::StaleSelection)?;
    Ok([wallet.selection().slot() + 1, wallet.occupied_count()])
}

/// Display-only projection of the currently selected viewing account. Neither
/// the commitment nor its digest crosses the ABI. This grants no private work.
pub(crate) fn selected_display_identity(
    expected: &[u8],
    generation: &[u8],
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if expected != owner.wallet_epoch.to_le_bytes()
        || generation != owner.generation.to_le_bytes()
        || selection_mutation_pending(&owner)
        || owner.wallet.is_none()
    {
        return Err(MultiWalletError::StaleSelection);
    }
    let identity = selected_identity(&owner).ok_or(MultiWalletError::StaleSelection)?;
    let mut projection = Zeroizing::new(
        display_identity(
            identity
                .signing_account()
                .account_context()
                .account_commitment()
                .as_bytes(),
        )
        .to_vec(),
    );
    let origin = super::selected_origin(&owner).ok_or(MultiWalletError::StaleSelection)?;
    let wallet = owner
        .wallet
        .as_ref()
        .ok_or(MultiWalletError::StaleSelection)?;
    // The only additional ABI value is a bounded display string. The purpose
    // key, fingerprint and origin remain native; no presentation write occurs.
    let name = if origin == super::SelectedOrigin::Base {
        wallet
            .account_display_name()
            .map(|name| Zeroizing::new(name.to_owned()))
    } else {
        None
    };
    let name = match name {
        Some(name) => name,
        None => super::account_name_for_origin(&identity, origin, Some(wallet))
            .map_err(|_| MultiWalletError::StaleSelection)?,
    };
    projection.extend_from_slice(name.as_bytes());
    Ok(projection)
}

fn display_identity(commitment: &[u8; 32]) -> [u8; 10] {
    use sha2::{Digest, Sha256};
    let digest = Sha256::new()
        .chain_update(b"vizor-vault/display-identity/v1\0")
        .chain_update(commitment)
        .finalize();
    let mut projection = [b' '; 10];
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    for (i, byte) in digest[..4].iter().enumerate() {
        let offset = i * 2 + usize::from(i >= 2);
        projection[offset] = HEX[(byte >> 4) as usize];
        projection[offset + 1] = HEX[(byte & 15) as usize];
    }
    projection[9] = digest[0] % 15 + 1;
    projection
}

pub(crate) fn begin_presentation_action(expected: &[u8]) -> Result<WalletAction, MultiWalletError> {
    let action = begin_action().map_err(|_| MultiWalletError::StaleSelection)?;
    if expected != action.epoch.to_le_bytes() {
        return Err(MultiWalletError::StaleSelection);
    }
    Ok(action)
}

pub(crate) fn begin_read_authorization(expected: &[u8]) -> Result<WalletAction, MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if selection_mutation_pending(&owner) || expected != owner.wallet_epoch.to_le_bytes() {
        return Err(MultiWalletError::StaleSelection);
    }
    let selected = owner
        .wallet
        .as_ref()
        .ok_or(MultiWalletError::StaleSelection)?;
    Ok(WalletAction {
        epoch: owner.wallet_epoch,
        selection: selected.selection(),
        read_scope: ReadScope::Reauthorization(owner.generation),
        network: crate::selected_network(),
        activation: network::activation_epoch(),
        credential_method: selected.credential_method(),
    })
}

pub(crate) fn rewrite_presentation(
    action: &WalletAction,
    document: &mut VaultDocument,
    name: &str,
    avatar: u8,
) -> Result<SelectedWallet, MultiWalletError> {
    let _retirement = RetirementOnDrop;
    let marker = Arc::new(());
    let session = {
        let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
        if !matches_action(&owner, action)
            || owner.wallet_worker.strong_count() != 0
            || owner.active_hidden.is_some()
        {
            return Err(MultiWalletError::StaleSelection);
        }
        let session = Arc::clone(
            owner
                .wallet
                .as_ref()
                .ok_or(MultiWalletError::StaleSelection)?,
        );
        owner.wallet_worker = Arc::downgrade(&marker);
        session
    };
    let result = document.rewrite_presentation(&session, name, avatar);
    drop(session);
    drop(marker);
    if !action_is_current(action) {
        return Err(MultiWalletError::StaleSelection);
    }
    result
}

/// A fresh-root read claim. Its entropy is dropped BEFORE the final drain marker.
pub struct WalletRead {
    plaintext: WalletPlaintext,
    action: WalletAction,
    _marker: Arc<()>,
    _retirement: RetirementOnDrop,
}

pub fn read_selected(document: &VaultDocument) -> Result<WalletRead, MultiWalletError> {
    read_selected_for_network(document, None)
}

pub(crate) fn read_selected_for_network(
    document: &VaultDocument,
    token: Option<VaultNativeToken>,
) -> Result<WalletRead, MultiWalletError> {
    read_selected_scoped(
        document,
        token.map_or(ReadScope::Ordinary, ReadScope::Network),
        None,
    )
}

/// Only payload reads may use the exact submitted hidden-context intent.
/// Binding and mutation actions remain ordinary or network-scoped only.
pub(crate) fn read_selected_for_protected_intent(
    document: &VaultDocument,
    token: Option<VaultNativeToken>,
) -> Result<WalletRead, MultiWalletError> {
    let scope = match token {
        None => ReadScope::Ordinary,
        Some(token) => {
            let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
            if network::permits_selected_read(&owner, &token) {
                ReadScope::Network(token)
            } else {
                ReadScope::Passphrase(token)
            }
        }
    };
    read_selected_scoped(document, scope, None)
}

pub(crate) fn read_selected_authorized(
    document: &VaultDocument,
    action: &WalletAction,
) -> Result<WalletRead, MultiWalletError> {
    read_selected_scoped(document, action.read_scope.clone(), Some(action))
}

// The native selected-document boundary only. Synchronous tests compare
// deltas on their own thread, including attempts that fail to reopen.
#[cfg(test)]
thread_local! {
    static REOPEN_ATTEMPTS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
pub(crate) fn reopen_attempts_on_this_thread() -> usize {
    REOPEN_ATTEMPTS.get()
}

fn read_selected_scoped(
    document: &VaultDocument,
    scope: ReadScope,
    expected: Option<&WalletAction>,
) -> Result<WalletRead, MultiWalletError> {
    let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if !action_scope_is_current(&owner, &scope)
        || expected.is_some_and(|action| !matches_action(&owner, action))
        || owner.wallet_worker.strong_count() != 0
    {
        return Err(MultiWalletError::StaleSelection);
    }
    let selected = owner
        .wallet
        .as_ref()
        .ok_or(MultiWalletError::StaleSelection)?;
    let action = WalletAction {
        epoch: owner.wallet_epoch,
        selection: selected.selection(),
        read_scope: scope,
        network: crate::selected_network(),
        activation: network::activation_epoch(),
        credential_method: selected.credential_method(),
    };
    #[cfg(test)]
    REOPEN_ATTEMPTS.set(REOPEN_ATTEMPTS.get() + 1);
    let plaintext = document.reopen(selected)?;
    let marker = Arc::new(());
    owner.wallet_worker = Arc::downgrade(&marker);
    Ok(WalletRead {
        plaintext,
        action,
        _marker: marker,
        _retirement: RetirementOnDrop,
    })
}

impl WalletRead {
    pub fn is_current(&self) -> bool {
        action_is_current(&self.action)
    }
    pub fn with_material<T>(
        &self,
        body: impl FnOnce(&vault_store::native_vault::VaultMaterial) -> T,
    ) -> Result<T, MultiWalletError> {
        if !self.is_current() {
            return Err(MultiWalletError::StaleSelection);
        }
        let result = self
            .plaintext
            .with_material(crate::selected_network(), body)?;
        if !self.is_current() {
            return Err(MultiWalletError::StaleSelection);
        }
        Ok(result)
    }

    /// Existing signing primitives consume canonical Mainnet custody bytes in native memory
    /// only. This transient record is wallet material, never the protected root record.
    pub(crate) fn canonical_payload(&self) -> Result<Zeroizing<[u8; 80]>, MultiWalletError> {
        if !self.is_current() {
            return Err(MultiWalletError::StaleSelection);
        }
        let payload = self
            .plaintext
            .with_material(NetworkId::Mainnet, |material| material.protected_payload())?
            .map_err(|_| MultiWalletError::InvalidDocument)?;
        if !self.is_current() {
            return Err(MultiWalletError::StaleSelection);
        }
        Ok(payload)
    }
}

/// The action a PIN reauthorization of the selected wallet would grant now.
#[cfg(test)]
pub(crate) fn current_read_action_for_test() -> WalletAction {
    let owner = healthy_lock().unwrap();
    let selected = owner.wallet.as_ref().expect("a selected wallet");
    WalletAction {
        epoch: owner.wallet_epoch,
        selection: selected.selection(),
        read_scope: ReadScope::Reauthorization(owner.generation),
        network: crate::selected_network(),
        activation: network::activation_epoch(),
        credential_method: selected.credential_method(),
    }
}

/// Selects the public test wallet when a test installed viewing without selecting one.
#[cfg(test)]
pub(crate) fn select_public_wallet_for_test() {
    use vault_store::multi_wallet::{
        AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, VaultDocument, WalletPlaintext,
    };
    if healthy_lock().unwrap().wallet.is_some() {
        return;
    }
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let now = Clock {
        boot: [1; 16],
        milliseconds: 0,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), now);
    let reserve = budget.begin(AttemptKind::Duplicate, now, &root).unwrap();
    let readback = reserve.checkpoint().to_vec();
    let mut attempt = budget.acknowledge_reserved(reserve, &readback).unwrap();
    let mut words = [0; 24];
    words[23] = 102;
    let plain = WalletPlaintext::from_material(
        vault_store::native_vault::VaultDraft::restore(&words)
            .unwrap()
            .complete_restore()
            .unwrap(),
        "public fixture",
        1,
    )
    .unwrap();
    let selected = document
        .add_opened(
            &Passcode::from_digits(b"123456").unwrap(),
            plain,
            &mut attempt,
        )
        .unwrap()
        .into_parts()
        .0;
    budget.complete(attempt, now).unwrap();
    healthy_lock().unwrap().wallet = Some(Arc::new(selected));
}

#[cfg(test)]
pub(crate) fn revoke_action_epoch_for_test() {
    let mut owner = healthy_lock().unwrap();
    owner.wallet_epoch += 1;
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_store::multi_wallet::{AttemptBudget, AttemptKind, Clock, RootRecord};

    #[test]
    fn display_identity_is_deterministic_domain_separated_and_bounded() {
        use sha2::{Digest, Sha256};
        let commitment = std::array::from_fn(|i| i as u8);
        let projection = display_identity(&commitment);
        assert_eq!(&projection[..9], b"3BBB E910");
        assert_eq!(projection[9], 15);
        assert_eq!(projection, display_identity(&commitment));
        let plain_hash = Sha256::digest(commitment);
        assert_ne!(&projection[..4], &plain_hash[..4]);
        assert_ne!(projection, display_identity(&[0; 32]));
        assert!(
            projection[..9]
                .iter()
                .enumerate()
                .all(|(i, byte)| if i == 4 {
                    *byte == b' '
                } else {
                    byte.is_ascii_digit() || (b'A'..=b'F').contains(byte)
                })
        );
        assert!((1..=15).contains(&projection[9]));
    }

    fn clock(ms: u64) -> Clock {
        Clock {
            boot: [1; 16],
            milliseconds: ms,
        }
    }
    fn pin(bytes: &[u8]) -> Passcode {
        Passcode::from_digits(bytes).unwrap()
    }
    fn reserve(
        budget: &mut AttemptBudget,
        root: &RootRecord,
        kind: AttemptKind,
        ms: u64,
    ) -> Attempt {
        let reservation = budget.begin(kind, clock(ms), root).unwrap();
        let persisted = reservation.checkpoint().to_vec();
        budget
            .acknowledge_reserved(reservation, &persisted)
            .unwrap()
    }
    fn fixture() -> (RootRecord, VaultDocument, AttemptBudget) {
        let root = RootRecord::generate().unwrap();
        let mut document = VaultDocument::empty(&root).unwrap();
        let mut budget = AttemptBudget::fresh(root.store_id(), clock(0));
        for (i, value) in [b"123456", b"234567"].into_iter().enumerate() {
            let mut words = [0; 24];
            words[23] = 102;
            let material = vault_store::native_vault::VaultDraft::restore(&words)
                .unwrap()
                .complete_restore()
                .unwrap();
            let plaintext = WalletPlaintext::from_material(material, "", 0).unwrap();
            let mut attempt = reserve(&mut budget, &root, AttemptKind::Duplicate, i as u64);
            document.add(&pin(value), plaintext, &mut attempt).unwrap();
            budget.complete(attempt, clock(i as u64)).unwrap();
        }
        (root, document, budget)
    }
    fn receipt(document: &VaultDocument, root: &RootRecord) -> CommittedDocument {
        let pending = document.prepare_write(root).unwrap();
        let persisted = pending.bytes().to_vec(); // Public-fixture, in-memory durable adapter stand-in.
        pending.acknowledge(&persisted).unwrap()
    }
    fn open(
        document: &mut VaultDocument,
        budget: &mut AttemptBudget,
        root: &RootRecord,
        value: &[u8],
        ms: u64,
    ) -> UnlockedWallet {
        let mut attempt = reserve(budget, root, AttemptKind::Unlock, ms);
        let opened = document.unlock(&pin(value), &mut attempt).unwrap();
        budget.complete(attempt, clock(ms)).unwrap();
        opened
    }
    #[test]
    fn selected_wallet_summary_is_bound_to_the_selected_wallet_across_lock() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut doc, mut budget) = fixture();
        let mut select = |digits: &[u8], time: u64| {
            let ticket = begin_switch().unwrap();
            let wallet = open(&mut doc, &mut budget, &root, digits, time);
            assert_eq!(
                commit_switch(ticket, wallet, &receipt(&doc, &root)),
                VaultNativeStatus::Ok
            );
            session().unwrap()
        };
        let first = select(b"123456", 2);
        assert_eq!(selected_wallet_summary(&first), Ok([1, 2]));
        let first_generation = healthy_lock().unwrap().generation.to_le_bytes();
        let first_display = selected_display_identity(&first, &first_generation).unwrap();
        assert_eq!(lock(), VaultNativeStatus::Ok);
        assert!(selected_display_identity(&first, &first_generation).is_err());
        let other = select(b"234567", 3);
        let other_generation = healthy_lock().unwrap().generation.to_le_bytes();
        assert_eq!(selected_wallet_summary(&other), Ok([2, 2]));
        // Both fixture slots restore the same public words: identity follows
        // the key, not a slot, credential or selection generation. The name
        // additionally depends on the device-local selected-slot key.
        assert_eq!(
            &selected_display_identity(&other, &other_generation).unwrap()[..10],
            &first_display[..10]
        );
        assert!(selected_display_identity(&first, &first_generation).is_err());
        assert!(selected_wallet_summary(&first).is_err());
        assert_eq!(lock(), VaultNativeStatus::Ok);
        let reopened = select(b"123456", 4);
        let reopened_generation = healthy_lock().unwrap().generation.to_le_bytes();
        assert_ne!(first, reopened);
        assert_eq!(selected_wallet_summary(&reopened), Ok([1, 2]));
        assert_eq!(
            selected_display_identity(&reopened, &reopened_generation).unwrap(),
            first_display
        );
        assert!(selected_wallet_summary(&other).is_err());
        assert_eq!(lock(), VaultNativeStatus::Ok);
    }

    #[test]
    fn wallet_selection_lock_drains_entropy_and_blocks_stale_delete_after_switch() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut doc, mut budget) = fixture();
        let ticket = begin_switch().unwrap();
        let opened = open(&mut doc, &mut budget, &root, b"123456", 2);
        assert_eq!(
            commit_switch(ticket, opened, &receipt(&doc, &root)),
            VaultNativeStatus::Ok
        );
        let stale = begin_action().unwrap();
        let before = reopen_attempts_on_this_thread();
        let read = read_selected(&doc).unwrap();
        assert_eq!(reopen_attempts_on_this_thread(), before + 1);
        assert_eq!(lock(), VaultNativeStatus::Pending);
        assert!(!read.is_current());
        assert!(read.with_material(|_| ()).is_err());
        let ticket = begin_switch().unwrap();
        assert_eq!(poll_switch(&ticket), VaultNativeStatus::Pending);
        drop(read);
        assert_eq!(poll_switch(&ticket), VaultNativeStatus::Ok);
        let opened = open(&mut doc, &mut budget, &root, b"234567", 3);
        assert_eq!(
            commit_switch(ticket, opened, &receipt(&doc, &root)),
            VaultNativeStatus::Ok
        );
        let mut attempt = reserve(&mut budget, &root, AttemptKind::Delete, 4);
        assert!(matches!(
            prepare_remove(stale, &mut doc, &root, &pin(b"123456"), &mut attempt),
            Err(MultiWalletError::StaleSelection)
        ));
        assert_eq!(doc.occupied(), 2);
        budget.abandon().unwrap();
        assert_eq!(lock(), VaultNativeStatus::Ok);
    }
    #[test]
    fn wallet_selection_late_unlock_cannot_publish_after_lock() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut doc, mut budget) = fixture();
        let ticket = begin_switch().unwrap();
        let opened = open(&mut doc, &mut budget, &root, b"123456", 2);
        assert_eq!(lock(), VaultNativeStatus::Ok);
        assert_eq!(
            commit_switch(ticket, opened, &receipt(&doc, &root)),
            VaultNativeStatus::ViewingStale
        );
        assert!(begin_action().is_err());
    }
    #[test]
    fn wallet_selection_delete_commit_revokes_owner_before_reporting_drain_complete() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut doc, mut budget) = fixture();
        let ticket = begin_switch().unwrap();
        let opened = open(&mut doc, &mut budget, &root, b"123456", 2);
        assert_eq!(
            commit_switch(ticket, opened, &receipt(&doc, &root)),
            VaultNativeStatus::Ok
        );
        let action = begin_action().unwrap();
        let read = read_selected(&doc).unwrap();
        let mut attempt = reserve(&mut budget, &root, AttemptKind::Delete, 3);
        let pending =
            prepare_remove(action, &mut doc, &root, &pin(b"123456"), &mut attempt).unwrap();
        budget.complete(attempt, clock(3)).unwrap();
        assert!(pending.is_current());
        let persisted = pending.bytes().to_vec();
        let mut removal = pending.acknowledge(&persisted).unwrap();
        assert_eq!(commit_remove(&mut removal), VaultNativeStatus::Pending);
        assert!(!read.is_current());
        assert!(begin_action().is_err());
        drop(read);
        assert_eq!(commit_remove(&mut removal), VaultNativeStatus::Ok);
        assert!(begin_action().is_err());
        assert_eq!(doc.occupied(), 1);
        assert_eq!(
            commit_remove(&mut removal),
            VaultNativeStatus::InvalidHandle
        );
    }
    #[test]
    fn wallet_selection_new_key_is_not_live_until_exact_write_ack() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut doc, mut budget) = fixture();
        let ticket = begin_switch().unwrap();
        let opened = open(&mut doc, &mut budget, &root, b"123456", 2);
        let old_commit = receipt(&doc, &root);
        assert_eq!(
            commit_switch(ticket, opened, &old_commit),
            VaultNativeStatus::Ok
        );
        let action = begin_action().unwrap();
        let mut old_attempt = reserve(&mut budget, &root, AttemptKind::Change, 3);
        let mut change = doc
            .begin_passcode_change(action.selection, &pin(b"123456"), &mut old_attempt)
            .unwrap();
        budget.complete(old_attempt, clock(3)).unwrap();
        let mut new_attempt = reserve(&mut budget, &root, AttemptKind::Duplicate, 4);
        let replacement = finish_passcode_change(
            &action,
            &mut doc,
            &mut change,
            &pin(b"345678"),
            &mut new_attempt,
        )
        .unwrap();
        budget.complete(new_attempt, clock(4)).unwrap();
        assert!(!replacement.confirmed_by(&old_commit));
        assert!(matches!(
            read_selected(&doc),
            Err(MultiWalletError::StaleSelection)
        ));
        let committed = receipt(&doc, &root);
        assert_eq!(
            commit_passcode_change(action, replacement, &committed),
            VaultNativeStatus::Ok
        );
        let read = read_selected(&doc).unwrap();
        assert!(read.is_current());
        drop(read);
        assert_eq!(lock(), VaultNativeStatus::Ok);
    }

    #[test]
    fn passcode_change_waiting_for_input_is_revoked_by_lock_and_switch() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut doc, mut budget) = fixture();
        let ticket = begin_switch().unwrap();
        let opened = open(&mut doc, &mut budget, &root, b"123456", 2);
        assert_eq!(
            commit_switch(ticket, opened, &receipt(&doc, &root)),
            VaultNativeStatus::Ok
        );
        let action = begin_action().unwrap();
        let mut attempt = reserve(&mut budget, &root, AttemptKind::Change, 3);
        let mut change = doc
            .begin_passcode_change(action.selection, &pin(b"123456"), &mut attempt)
            .unwrap();
        budget.complete(attempt, clock(3)).unwrap();
        assert_eq!(lock(), VaultNativeStatus::Ok);
        assert!(!action_is_current(&action));
        let ticket = begin_switch().unwrap();
        let opened = open(&mut doc, &mut budget, &root, b"234567", 4);
        assert_eq!(
            commit_switch(ticket, opened, &receipt(&doc, &root)),
            VaultNativeStatus::Ok
        );
        let before = doc.slot_record(0).unwrap().to_vec();
        let mut attempt = reserve(&mut budget, &root, AttemptKind::Duplicate, 5);
        assert!(matches!(
            finish_passcode_change(
                &action,
                &mut doc,
                &mut change,
                &pin(b"345678"),
                &mut attempt
            ),
            Err(MultiWalletError::StaleSelection)
        ));
        assert_eq!(doc.slot_record(0).unwrap(), before);
        budget.abandon().unwrap();
        assert_eq!(lock(), VaultNativeStatus::Ok);
    }
}
