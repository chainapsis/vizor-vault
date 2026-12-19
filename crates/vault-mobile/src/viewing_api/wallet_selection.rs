//! Native Rust selection and one-use wallet-setup admission boundary.

use super::*;
use vault_store::multi_wallet::{
    CommittedDocument, CredentialMethod, MultiWalletError, SelectedWallet, VaultDocument,
    WalletSelection,
};

mod mutation;
mod read;
mod setup;
mod switch;

pub use mutation::{
    CommittedRemoval, PreparedRemoval, commit_passcode_change, commit_remove,
    finish_passcode_change, prepare_remove,
};
pub use read::{WalletRead, read_selected};
pub(crate) use read::{read_selected_authorized, read_selected_for_protected_intent};
#[cfg(test)]
pub(crate) use read::{read_selected_for_network, reopen_attempts_on_this_thread};
pub(crate) use setup::{
    begin_addition, begin_setup, claim_addition, commit_setup_switch, renew_addition_setup,
    return_addition_setup, setup_is_current, take_addition_setup,
};
pub(crate) use switch::cancel_switch;
use switch::start_switch;
pub use switch::{begin_switch, commit_switch, poll_switch};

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

pub fn lock() -> VaultNativeStatus {
    super::session::lock_once()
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
#[cfg_attr(not(test), allow(dead_code))]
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
#[cfg_attr(not(test), allow(dead_code))]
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
#[cfg_attr(not(test), allow(dead_code))]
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
#[cfg_attr(not(test), allow(dead_code))]
pub(crate) fn hidden_activity_binding(expected: &[u8]) -> Result<[u8; 8], MultiWalletError> {
    let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    let generation = owner.generation.to_le_bytes();
    hidden_activity(&mut owner, expected, &generation)?;
    Ok(generation)
}

#[cfg_attr(not(test), allow(dead_code))]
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

#[cfg_attr(not(test), allow(dead_code))]
pub(crate) fn hidden_activity_read(
    expected: &[u8],
    generation: &[u8],
    day: u32,
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    let log = hidden_activity(&mut owner, expected, generation)?;
    vault_store::multi_wallet::activity_visible(log.as_ref().map(|plain| plain.as_slice()), day)
}

/// Snapshot of the currently open vault for Rust's security log owner.
pub(crate) enum ActivityTarget {
    Standard {
        session: u64,
        wallet_id: Zeroizing<[u8; 16]>,
    },
    Hidden {
        session: u64,
        generation: u64,
    },
}

fn foreground_activity_admitted(owner: &ViewingOwner) -> bool {
    owner.auto_lock.is_foreground()
        && owner.auto_lock.admitted()
        && !owner.session_control.cleanup_faulted()
}

/// Captures the active base or hidden security-log target atomically under the
/// viewing lock. Requires foreground admission, no cleanup fault, no selection
/// mutation and an open wallet; when `expected_session` is set, the open
/// selection epoch must match it exactly.
pub(crate) fn current_activity_target(expected_session: Option<u64>) -> Option<ActivityTarget> {
    let owner = healthy_lock().ok()?;
    if !foreground_activity_admitted(&owner) || selection_mutation_pending(&owner) {
        return None;
    }
    let wallet = owner.wallet.as_ref()?;
    if owner.wallet_epoch == 0 {
        return None;
    }
    if let Some(expected) = expected_session
        && owner.wallet_epoch != expected
    {
        return None;
    }
    if owner.active_hidden.is_some() {
        Some(ActivityTarget::Hidden {
            session: owner.wallet_epoch,
            generation: owner.generation,
        })
    } else {
        Some(ActivityTarget::Standard {
            session: owner.wallet_epoch,
            wallet_id: Zeroizing::new(wallet.selection().wallet_id()),
        })
    }
}

pub(crate) fn activity_is_current_foreground(
    expected: &[u8],
    wallet_id: &[u8],
) -> Result<(), MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if !foreground_activity_admitted(&owner) {
        return Err(MultiWalletError::StaleSelection);
    }
    activity_wallet(&owner, expected, wallet_id)?;
    Ok(())
}

pub(crate) fn activity_append_foreground(
    expected: &[u8],
    wallet_id: &[u8],
    sealed: &[u8],
    event: ActivityEvent,
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if !foreground_activity_admitted(&owner) {
        return Err(MultiWalletError::StaleSelection);
    }
    let wallet = activity_wallet(&owner, expected, wallet_id)?;
    wallet.append_activity(
        (!sealed.is_empty()).then_some(sealed),
        event.kind,
        event.day,
        event.count,
    )
}

pub(crate) fn activity_read_foreground(
    expected: &[u8],
    wallet_id: &[u8],
    sealed: &[u8],
    day: u32,
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    let owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if !foreground_activity_admitted(&owner) {
        return Err(MultiWalletError::StaleSelection);
    }
    let wallet = activity_wallet(&owner, expected, wallet_id)?;
    wallet.read_activity((!sealed.is_empty()).then_some(sealed), day)
}

pub(crate) fn hidden_activity_append_foreground(
    expected: &[u8],
    generation: &[u8],
    event: ActivityEvent,
) -> Result<(), MultiWalletError> {
    let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if !foreground_activity_admitted(&owner) {
        return Err(MultiWalletError::StaleSelection);
    }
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

pub(crate) fn hidden_activity_read_foreground(
    expected: &[u8],
    generation: &[u8],
    day: u32,
) -> Result<Zeroizing<Vec<u8>>, MultiWalletError> {
    let mut owner = healthy_lock().map_err(|_| MultiWalletError::StaleSelection)?;
    if !foreground_activity_admitted(&owner) {
        return Err(MultiWalletError::StaleSelection);
    }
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
pub(crate) fn request_lock_for_test() {
    let mut owner = healthy_lock().unwrap();
    owner.session_control.request_lock();
}

#[cfg(test)]
mod tests;
