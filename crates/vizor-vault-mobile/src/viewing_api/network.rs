//! Process-only network activation and bounded wallet viewing caches.

use super::*;
use std::{
    cell::Cell,
    sync::{
        RwLock, RwLockReadGuard,
        atomic::{AtomicU8, AtomicU64, Ordering},
    },
};

pub(crate) mod protected_switch;
mod switch;

pub use protected_switch::{
    VaultSwitchSnapshot, vault_protected_switch_ack, vault_protected_switch_begin,
    vault_protected_switch_cancel, vault_protected_switch_snapshot, vault_protected_switch_step,
};
#[cfg(test)]
pub(crate) use switch::arm_commit_window_hook_for_test;
pub use switch::{
    vault_network_switch_begin, vault_network_switch_cancel, vault_network_switch_commit,
    vault_network_switch_prepare,
};

static ACTIVE_NETWORK: AtomicU8 = AtomicU8::new(NetworkId::Mainnet as u8);
static ACTIVATION_EPOCH: AtomicU64 = AtomicU64::new(1);
static NETWORK_GATE: RwLock<()> = RwLock::new(());

thread_local! {
    static ENTRY_DEPTH: Cell<usize> = const { Cell::new(0) };
}

/// Holds the network stable throughout a C ABI call, including derivation
/// outside the session mutex. Nested ABI helpers share the outer read lease.
pub(crate) struct NetworkEntry {
    _read: Option<RwLockReadGuard<'static, ()>>,
}

pub(crate) fn entry() -> NetworkEntry {
    let nested = ENTRY_DEPTH.with(|depth| depth.get() != 0);
    let read = (!nested).then(|| {
        NETWORK_GATE
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    });
    ENTRY_DEPTH.with(|depth| depth.set(depth.get() + 1));
    NetworkEntry { _read: read }
}

impl Drop for NetworkEntry {
    fn drop(&mut self) {
        ENTRY_DEPTH.with(|depth| depth.set(depth.get() - 1));
    }
}

pub(crate) fn selected_network() -> NetworkId {
    match ACTIVE_NETWORK.load(Ordering::Acquire) {
        1 => NetworkId::Mainnet,
        2 => NetworkId::Testnet,
        _ => unreachable!("only validated protocol networks are activated"),
    }
}

pub(crate) fn activation_epoch() -> u64 {
    ACTIVATION_EPOCH.load(Ordering::Acquire)
}

fn index(network: NetworkId) -> usize {
    match network {
        NetworkId::Mainnet => 0,
        NetworkId::Testnet => 1,
    }
}

fn decode_network(value: u32) -> Result<NetworkId, VaultNativeStatus> {
    match value {
        1 => Ok(NetworkId::Mainnet),
        2 => Ok(NetworkId::Testnet),
        _ => Err(VaultNativeStatus::InvalidInput),
    }
}

struct CachedBase {
    custody_generation: [u8; 32],
    identity: Arc<VaultProcessViewingIdentity>,
}

struct PendingSwitch {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Instant,
    source_epoch: u64,
    source_generation: u64,
    source_wallet_epoch: u64,
    target: NetworkId,
    custody_generation: [u8; 32],
    identity: Option<Arc<VaultProcessViewingIdentity>>,
    preparing: bool,
    cancelled: bool,
}

struct SwitchAuthorization {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Option<Instant>,
    source_epoch: u64,
    source_generation: u64,
    source_wallet_epoch: u64,
    custody_generation: [u8; 32],
    verified: bool,
}

/// A selected-wallet credential ACK may verify only this exact Testnet intent.
/// It conveys no selected read or spending authority.
pub(crate) struct NetworkSwitchAuthorization {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    deadline: Instant,
}

impl NetworkSwitchAuthorization {
    pub(crate) fn deadline(&self) -> Instant {
        self.deadline
    }
}

#[derive(Default)]
pub(super) struct ViewingNetworkState {
    active_custody_generation: Option<[u8; 32]>,
    caches: [Option<CachedBase>; 2],
    pending: Option<PendingSwitch>,
    expired: Option<Zeroizing<[u8; HANDLE_BYTES]>>,
    authorization: Option<SwitchAuthorization>,
    pub(super) switch_flow: protected_switch::SwitchFlowState,
}

pub(super) fn cache_installed(owner: &mut ViewingOwner) {
    if let (Some(custody_generation), Some(identity)) = (
        owner.flows.network.active_custody_generation,
        owner.selection.base_ready.as_ref(),
    ) {
        owner.flows.network.caches[index(selected_network())] = Some(CachedBase {
            custody_generation,
            identity: Arc::clone(identity),
        });
    }
}

pub(super) fn expire_pending(owner: &mut ViewingOwner) {
    if owner
        .flows
        .network
        .authorization
        .as_ref()
        .is_some_and(|authorization| !authorization_is_current(owner, authorization))
    {
        owner.flows.network.expired = owner
            .flows
            .network
            .authorization
            .take()
            .map(|value| value.token);
    }
    if let Some(pending) = owner.flows.network.pending.as_mut()
        && pending.opened_at.elapsed() >= crate::SESSION_TIMEOUT
    {
        pending.cancelled = true;
        if !pending.preparing {
            owner.flows.network.expired =
                owner.flows.network.pending.take().map(|value| value.token);
        }
    }
}

pub(super) fn mutation_pending(owner: &ViewingOwner) -> bool {
    owner.flows.network.pending.is_some()
}

pub(super) fn invalidate_active(owner: &mut ViewingOwner) {
    owner.flows.network.caches = [None, None];
    owner.flows.network.active_custody_generation = None;
    if let Some(pending) = owner.flows.network.pending.as_mut() {
        pending.cancelled = true;
        if !pending.preparing {
            owner.flows.network.pending = None;
        }
    }
}

#[repr(C)]
pub struct VaultNetworkStateResult {
    pub status: VaultNativeStatus,
    pub network: u32,
    pub epoch: u64,
}

#[repr(C)]
pub struct VaultNetworkSwitchResult {
    pub status: VaultNativeStatus,
    pub token: VaultNativeToken,
    pub requires_read: u32,
}

#[repr(C)]
pub struct VaultNetworkAuthorizationResult {
    pub status: VaultNativeStatus,
    pub token: VaultNativeToken,
}

impl VaultNetworkSwitchResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            token: zero_token(),
            requires_read: 0,
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_network_state() -> VaultNetworkStateResult {
    crate::ffi_guard(
        || {
            let _entry = entry();
            VaultNetworkStateResult {
                status: VaultNativeStatus::Ok,
                network: selected_network() as u32,
                epoch: ACTIVATION_EPOCH.load(Ordering::Acquire),
            }
        },
        || VaultNetworkStateResult {
            status: crate::VaultNativeStatus::Internal,
            network: 0,
            epoch: 0,
        },
    )
}

/// Binds a native-read presentation generation to the current viewing cache.
/// No generation supplied by Flutter is accepted by the platform adapters.
///
/// # Safety
/// `generation` must remain valid, readable, and unchanged for exactly 32 bytes
/// during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_network_bind_current(
    generation: *const u8,
    len: usize,
) -> VaultNativeStatus {
    let _entry = entry();
    catch_unwind(|| {
        if generation.is_null() || len != 32 {
            return VaultNativeStatus::InvalidInput;
        }
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(_) => return VaultNativeStatus::Internal,
        };
        if mutation_pending(&owner) {
            return VaultNativeStatus::Pending;
        }
        // SAFETY: The exact length and non-null pointer were checked, and the
        // caller contract keeps this region valid and unchanged without
        // concurrent mutation.
        let bytes: [u8; 32] = unsafe { std::slice::from_raw_parts(generation, len) }
            .try_into()
            .expect("validated generation length");
        if owner
            .flows
            .network
            .active_custody_generation
            .is_some_and(|old| old != bytes)
            && owner.selection.base_ready.is_some()
        {
            return VaultNativeStatus::ViewingStale;
        }
        owner.flows.network.active_custody_generation = Some(bytes);
        cache_installed(&mut owner);
        VaultNativeStatus::Ok
    })
    .unwrap_or(VaultNativeStatus::Internal)
}

fn quiescent(owner: &ViewingOwner, session: &SessionOwner) -> Result<(), VaultNativeStatus> {
    if owner.scans.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    if vault_api::has_draft(Instant::now())
        || owner.selection.pending.is_some()
        || owner.selection.pending_hidden.is_some()
        || owner.selection.closing_hidden.is_some()
        || owner.scans.round.closing.is_some()
        || owner.selection.export_worker_claims != 0
        || owner.scans.round.worker_count() != 0
    {
        return Err(VaultNativeStatus::Pending);
    }
    match &session.state {
        SessionState::Idle => Ok(()),
        SessionState::Round(round)
            if matches!(round.as_ref(), round_api::RoundSession::Responded(_)) =>
        {
            Ok(())
        }
        _ => Err(VaultNativeStatus::Pending),
    }
}

/// A hidden vault never spans a network switch: close it first. Passphrase
/// opening refuses while a switch is pending, so the two never overlap.
fn refuse_hidden(owner: &ViewingOwner) -> Result<(), VaultNativeStatus> {
    if owner.selection.active_hidden.is_some() {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    Ok(())
}

fn authorization_is_current(owner: &ViewingOwner, authorization: &SwitchAuthorization) -> bool {
    selected_network() == NetworkId::Mainnet
        && authorization.source_epoch == activation_epoch()
        && authorization.source_generation == owner.selection.generation
        && authorization.source_wallet_epoch == owner.selection.wallet_epoch
        && owner.flows.network.active_custody_generation == Some(authorization.custody_generation)
        && match authorization.opened_at {
            Some(start) => start.elapsed() < crate::SESSION_TIMEOUT,
            None => {
                !authorization.verified && owner.flows.network.switch_flow.waiting_for_credential()
            }
        }
}

/// Creates a bounded Testnet intent without staging or changing either network.
///
/// # Safety
/// `generation` must remain valid, readable and unchanged for exactly `len`
/// bytes during the call, without concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_network_authorization_begin(
    generation: *const u8,
    len: usize,
) -> VaultNetworkAuthorizationResult {
    let _entry = entry();
    let result = catch_unwind(|| {
        if generation.is_null() || len != 32 || selected_network() != NetworkId::Mainnet {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The caller owns the readable region for the validated length.
        let generation: [u8; 32] = unsafe { std::slice::from_raw_parts(generation, len) }
            .try_into()
            .expect("validated custody generation length");
        let mut owner = healthy_lock()?;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        quiescent(&owner, &session)?;
        refuse_hidden(&owner)?;
        if mutation_pending(&owner) || owner.flows.network.authorization.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        if owner.selection.wallet.is_none()
            || owner.selection.base_ready.is_none()
            || owner.flows.network.active_custody_generation != Some(generation)
        {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        owner.flows.network.authorization = Some(SwitchAuthorization {
            token: Zeroizing::new(token.bytes),
            opened_at: (!owner.flows.network.switch_flow.waiting_for_credential())
                .then(Instant::now),
            source_epoch: activation_epoch(),
            source_generation: owner.selection.generation,
            source_wallet_epoch: owner.selection.wallet_epoch,
            custody_generation: generation,
            verified: false,
        });
        Ok(token)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(token) => VaultNetworkAuthorizationResult {
            status: VaultNativeStatus::Ok,
            token,
        },
        Err(status) => VaultNetworkAuthorizationResult {
            status,
            token: zero_token(),
        },
    }
}

pub(crate) fn capture_switch_authorization(
    token: &[u8],
) -> Result<NetworkSwitchAuthorization, VaultNativeStatus> {
    let owner = healthy_lock()?;
    let authorization = owner
        .flows
        .network
        .authorization
        .as_ref()
        .ok_or(VaultNativeStatus::InvalidLease)?;
    if authorization.verified
        || token != authorization.token.as_slice()
        || !authorization_is_current(&owner, authorization)
    {
        return Err(VaultNativeStatus::InvalidLease);
    }
    Ok(NetworkSwitchAuthorization {
        token: Zeroizing::new(*authorization.token),
        deadline: authorization.opened_at.unwrap_or_else(Instant::now) + crate::SESSION_TIMEOUT,
    })
}

pub(crate) fn authorize_switch(proof: NetworkSwitchAuthorization) -> Result<(), VaultNativeStatus> {
    let mut owner = healthy_lock()?;
    let authorization = owner
        .flows
        .network
        .authorization
        .as_ref()
        .ok_or(VaultNativeStatus::InvalidLease)?;
    if authorization.verified
        || *authorization.token != *proof.token
        || Instant::now() >= proof.deadline
        || !authorization_is_current(&owner, authorization)
    {
        return Err(VaultNativeStatus::InvalidLease);
    }
    let authorization = owner
        .flows
        .network
        .authorization
        .as_mut()
        .expect("checked exact authorization");
    authorization.opened_at = Some(proof.deadline - crate::SESSION_TIMEOUT);
    authorization.verified = true;
    Ok(())
}

fn check_pending<'a>(
    owner: &'a ViewingOwner,
    token: &VaultNativeToken,
) -> Result<&'a PendingSwitch, VaultNativeStatus> {
    let pending = owner
        .flows
        .network
        .pending
        .as_ref()
        .ok_or(VaultNativeStatus::InvalidLease)?;
    if *pending.token != token.bytes {
        return Err(VaultNativeStatus::InvalidLease);
    }
    if pending.cancelled
        || owner.lifecycle.session_control.lock_pending()
        || pending.source_epoch != ACTIVATION_EPOCH.load(Ordering::Acquire)
        || pending.source_generation != owner.selection.generation
        || pending.source_wallet_epoch != owner.selection.wallet_epoch
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    if pending.opened_at.elapsed() >= crate::SESSION_TIMEOUT {
        return Err(VaultNativeStatus::Expired);
    }
    Ok(pending)
}

/// Only the exact, live network intent may inspect the selected slot while its
/// activation is pending. Other wallet actions retain the ordinary mutation fence.
pub(super) fn permits_selected_binding(owner: &ViewingOwner, token: &VaultNativeToken) -> bool {
    check_pending(owner, token).is_ok()
}

pub(super) fn permits_selected_read(owner: &ViewingOwner, token: &VaultNativeToken) -> bool {
    check_pending(owner, token)
        .is_ok_and(|pending| !pending.preparing && pending.identity.is_none())
}

/// Completes native-confirmed whole-wallet removal after the last slot is
/// empty and every public/private owner has drained. Never call on cancellation
/// or uncertain cleanup. This operation carries no wire or signing authority.
#[unsafe(no_mangle)]
pub extern "C" fn vault_network_wallet_removed() -> VaultNativeStatus {
    crate::ffi_guard(
        || complete_wallet_removal(None),
        || crate::VaultNativeStatus::Internal,
    )
}

/// Check the exact removal ticket and release its transition under the same
/// exclusive network lease. Setup must never observe the old network in between.
pub(super) fn complete_wallet_removal(transition: Option<u64>) -> VaultNativeStatus {
    if ENTRY_DEPTH.with(|depth| depth.get() != 0) {
        return VaultNativeStatus::Pending;
    }
    let _exclusive = NETWORK_GATE
        .write()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    catch_unwind(|| {
        let mut owner = healthy_lock()?;
        if owner.lifecycle.session_control.lock_or_fault()
            || owner.selection.wallet.is_some()
            || owner.selection.wallet_transition != transition.is_some()
            || transition.is_some_and(|epoch| owner.selection.wallet_epoch != epoch)
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        quiescent(&owner, &session)?;
        if owner.selection.base_ready.is_some()
            || owner.selection.active_hidden.is_some()
            || owner.flows.network.pending.is_some()
            || owner.flows.network.caches.iter().any(Option::is_some)
            || owner.flows.network.active_custody_generation.is_some()
            || !session.is_idle()
            || owner.scans.round.accepted.is_some()
            || owner.scans.round.closing.is_some()
        {
            return Err(VaultNativeStatus::Pending);
        }
        let epoch = ACTIVATION_EPOCH
            .load(Ordering::Acquire)
            .checked_add(1)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
        owner.selection.generation = owner
            .selection
            .generation
            .checked_add(1)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
        ACTIVE_NETWORK.store(NetworkId::Mainnet as u8, Ordering::Release);
        ACTIVATION_EPOCH.store(epoch, Ordering::Release);
        owner.selection.wallet_transition = false;
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[cfg(test)]
pub(crate) fn reset_network_for_test() {
    ACTIVE_NETWORK.store(NetworkId::Mainnet as u8, Ordering::Release);
    ACTIVATION_EPOCH.store(1, Ordering::Release);
}

#[cfg(test)]
pub(crate) fn begin_with_verified_fixture(
    target: u32,
    generation: &[u8; 32],
) -> VaultNetworkSwitchResult {
    begin_with_verified_fixture_at(target, generation, Instant::now())
}

#[cfg(test)]
fn begin_with_verified_fixture_at(
    target: u32,
    generation: &[u8; 32],
    opened_at: Instant,
) -> VaultNetworkSwitchResult {
    // Activation/retirement unit fixtures install viewing owners directly, without
    // a credential store. Model the preceding verified operation in those tests.
    // Real credential/ACK, bypass, cancellation and replay tests use the C ABI.
    let proof = if target == NetworkId::Testnet as u32 {
        let mut owner = owner().lock().unwrap();
        let token = random_handle().unwrap();
        owner.flows.network.authorization = Some(SwitchAuthorization {
            token: Zeroizing::new(token.bytes),
            opened_at: Some(opened_at),
            source_epoch: activation_epoch(),
            source_generation: owner.selection.generation,
            source_wallet_epoch: owner.selection.wallet_epoch,
            custody_generation: *generation,
            verified: true,
        });
        Some(Zeroizing::new(token.bytes))
    } else {
        None
    };
    // SAFETY: Owned fixed-size fixture buffers remain live and immutable.
    unsafe {
        vault_network_switch_begin(
            target,
            generation.as_ptr(),
            generation.len(),
            proof.as_ref().map_or(ptr::null(), |value| value.as_ptr()),
            proof.as_ref().map_or(0, |_| HANDLE_BYTES),
        )
    }
}

#[cfg(test)]
mod tests;
