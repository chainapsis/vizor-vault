//! Process-only network activation and bounded wallet viewing caches.

use super::*;
use std::{
    cell::Cell,
    sync::{
        RwLock, RwLockReadGuard,
        atomic::{AtomicU8, AtomicU64, Ordering},
    },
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
    opened_at: Instant,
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
}

pub(super) fn cache_installed(owner: &mut ViewingOwner) {
    if let (Some(custody_generation), Some(identity)) = (
        owner.network.active_custody_generation,
        owner.base_ready.as_ref(),
    ) {
        owner.network.caches[index(selected_network())] = Some(CachedBase {
            custody_generation,
            identity: Arc::clone(identity),
        });
    }
}

pub(super) fn expire_pending(owner: &mut ViewingOwner) {
    if owner
        .network
        .authorization
        .as_ref()
        .is_some_and(|authorization| !authorization_is_current(owner, authorization))
    {
        owner.network.expired = owner.network.authorization.take().map(|value| value.token);
    }
    if let Some(pending) = owner.network.pending.as_mut()
        && pending.opened_at.elapsed() >= INSTALL_TIMEOUT
    {
        pending.cancelled = true;
        if !pending.preparing {
            owner.network.expired = owner.network.pending.take().map(|value| value.token);
        }
    }
}

pub(super) fn mutation_pending(owner: &ViewingOwner) -> bool {
    owner.network.pending.is_some()
}

pub(super) fn invalidate_active(owner: &mut ViewingOwner) {
    owner.network.caches = [None, None];
    owner.network.active_custody_generation = None;
    if let Some(pending) = owner.network.pending.as_mut() {
        pending.cancelled = true;
        if !pending.preparing {
            owner.network.pending = None;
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
    let _entry = entry();
    VaultNetworkStateResult {
        status: VaultNativeStatus::Ok,
        network: selected_network() as u32,
        epoch: ACTIVATION_EPOCH.load(Ordering::Acquire),
    }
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
            .network
            .active_custody_generation
            .is_some_and(|old| old != bytes)
            && owner.base_ready.is_some()
        {
            return VaultNativeStatus::ViewingStale;
        }
        owner.network.active_custody_generation = Some(bytes);
        cache_installed(&mut owner);
        VaultNativeStatus::Ok
    })
    .unwrap_or(VaultNativeStatus::Internal)
}

fn quiescent(owner: &ViewingOwner, session: &SessionOwner) -> Result<(), VaultNativeStatus> {
    if owner.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    if vault_api::has_draft(Instant::now())
        || owner.pending.is_some()
        || owner.pending_hidden.is_some()
        || owner.closing_hidden.is_some()
        || owner.round.closing.is_some()
        || owner.export_worker_claims != 0
        || owner.round.worker_count() != 0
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
    if owner.active_hidden.is_some() {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    Ok(())
}

fn authorization_is_current(owner: &ViewingOwner, authorization: &SwitchAuthorization) -> bool {
    selected_network() == NetworkId::Mainnet
        && authorization.source_epoch == activation_epoch()
        && authorization.source_generation == owner.generation
        && authorization.source_wallet_epoch == owner.wallet_epoch
        && owner.network.active_custody_generation == Some(authorization.custody_generation)
        && authorization.opened_at.elapsed() < INSTALL_TIMEOUT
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
        if mutation_pending(&owner) || owner.network.authorization.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        if owner.wallet.is_none()
            || owner.base_ready.is_none()
            || owner.network.active_custody_generation != Some(generation)
        {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        owner.network.authorization = Some(SwitchAuthorization {
            token: Zeroizing::new(token.bytes),
            opened_at: Instant::now(),
            source_epoch: activation_epoch(),
            source_generation: owner.generation,
            source_wallet_epoch: owner.wallet_epoch,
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
        deadline: authorization.opened_at + INSTALL_TIMEOUT,
    })
}

pub(crate) fn authorize_switch(proof: NetworkSwitchAuthorization) -> Result<(), VaultNativeStatus> {
    let mut owner = healthy_lock()?;
    let authorization = owner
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
    owner
        .network
        .authorization
        .as_mut()
        .expect("checked exact authorization")
        .verified = true;
    Ok(())
}

/// Stages a derived network of the same verified custody generation.
/// No empty-wallet or target-storage namespace exists.
///
/// # Safety
/// `generation` must remain valid, readable, and unchanged for exactly 32 bytes
/// during this call, with no concurrent mutation.
/// A non-null `authorization` must likewise remain readable for exactly
/// `authorization_len` bytes. Mainnet requires a null pointer and zero length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_network_switch_begin(
    target: u32,
    generation: *const u8,
    len: usize,
    authorization: *const u8,
    authorization_len: usize,
) -> VaultNetworkSwitchResult {
    let _entry = entry();
    let result = catch_unwind(|| {
        let target = decode_network(target)?;
        if target == selected_network() || generation.is_null() || len != 32 {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The exact length and non-null pointer were checked, and the
        // caller contract keeps this region valid and unchanged without
        // concurrent mutation.
        let generation: [u8; 32] = unsafe { std::slice::from_raw_parts(generation, len) }
            .try_into()
            .expect("validated custody generation length");
        let mut owner = healthy_lock()?;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        quiescent(&owner, &session)?;
        refuse_hidden(&owner)?;
        if mutation_pending(&owner) {
            return Err(VaultNativeStatus::Pending);
        }
        if owner.base_ready.is_none() {
            return Err(VaultNativeStatus::ViewingUnavailable);
        }
        if owner.network.active_custody_generation != Some(generation) {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let authorization = if authorization_len == 0 && authorization.is_null() {
            None
        } else if authorization_len == HANDLE_BYTES && !authorization.is_null() {
            // SAFETY: The caller owns the fixed-size readable authorization region.
            Some(unsafe { std::slice::from_raw_parts(authorization, authorization_len) })
        } else {
            return Err(VaultNativeStatus::InvalidInput);
        };
        if target == NetworkId::Mainnet && authorization.is_some() {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // Testnet staging continues the verified intent, including time spent
        // authenticating. Mainnet has no preceding authorization.
        let opened_at = if target == NetworkId::Testnet {
            owner
                .network
                .authorization
                .as_ref()
                .filter(|proof| {
                    proof.verified
                        && proof.custody_generation == generation
                        && authorization_is_current(&owner, proof)
                        && authorization == Some(proof.token.as_slice())
                })
                .ok_or(VaultNativeStatus::InvalidLease)?
                .opened_at
        } else {
            Instant::now()
        };
        let identity = owner.network.caches[index(target)]
            .as_ref()
            .and_then(|cache| {
                (cache.custody_generation == generation).then(|| Arc::clone(&cache.identity))
            });
        let requires_read = identity.is_none();
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        // Consume even for a cached target; replay never reaches staging.
        owner.network.authorization = None;
        owner.network.pending = Some(PendingSwitch {
            token: Zeroizing::new(token.bytes),
            opened_at,
            source_epoch: ACTIVATION_EPOCH.load(Ordering::Acquire),
            source_generation: owner.generation,
            source_wallet_epoch: owner.wallet_epoch,
            target,
            custody_generation: generation,
            identity,
            preparing: false,
            cancelled: false,
        });
        Ok(VaultNetworkSwitchResult {
            status: VaultNativeStatus::Ok,
            token,
            requires_read: u32::from(requires_read),
        })
    })
    .unwrap_or(Err(VaultNativeStatus::Internal));
    result.unwrap_or_else(VaultNetworkSwitchResult::failure)
}

fn check_pending<'a>(
    owner: &'a ViewingOwner,
    token: &VaultNativeToken,
) -> Result<&'a PendingSwitch, VaultNativeStatus> {
    let pending = owner
        .network
        .pending
        .as_ref()
        .ok_or(VaultNativeStatus::InvalidLease)?;
    if *pending.token != token.bytes {
        return Err(VaultNativeStatus::InvalidLease);
    }
    if pending.cancelled
        || pending.source_epoch != ACTIVATION_EPOCH.load(Ordering::Acquire)
        || pending.source_generation != owner.generation
        || pending.source_wallet_epoch != owner.wallet_epoch
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    if pending.opened_at.elapsed() >= INSTALL_TIMEOUT {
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

struct PreparationGuard {
    token: VaultNativeToken,
    completed: bool,
}

impl Drop for PreparationGuard {
    fn drop(&mut self) {
        if !self.completed
            && let Ok(mut owner) = healthy_lock()
            && owner
                .network
                .pending
                .as_ref()
                .is_some_and(|p| *p.token == self.token.bytes)
        {
            let target = owner
                .network
                .pending
                .as_ref()
                .expect("checked exact switch")
                .target;
            owner.network.pending = None;
            owner.network.caches[index(target)] = None;
        }
    }
}

/// # Safety
/// The native protected payload must remain valid, readable, and unchanged for
/// exactly `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_network_switch_prepare(
    token: VaultNativeToken,
    payload: *const u8,
    len: usize,
) -> VaultNativeStatus {
    let _entry = entry();
    catch_unwind(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return Err(VaultNativeStatus::InvalidInput);
        }
        let (target, source_base) = {
            let mut owner = healthy_lock()?;
            let pending = check_pending(&owner, &token)?;
            if pending.preparing || pending.identity.is_some() {
                return Err(VaultNativeStatus::Pending);
            }
            // Defense in depth: unreachable by construction (begin refuses hidden).
            refuse_hidden(&owner)?;
            let target = pending.target;
            let base = owner
                .base_ready
                .as_ref()
                .map(Arc::clone)
                .ok_or(VaultNativeStatus::ViewingUnavailable)?;
            owner
                .network
                .pending
                .as_mut()
                .expect("checked exact switch")
                .preparing = true;
            (target, base)
        };
        let mut guard = PreparationGuard {
            token,
            completed: false,
        };
        let identity = (|| {
            // SAFETY: The exact length and non-null pointer were checked, and
            // the caller contract keeps this payload valid and unchanged without
            // concurrent mutation.
            let bytes = unsafe { std::slice::from_raw_parts(payload, len) };
            let source = vault_api::selected_material(bytes)?;
            let verified_source = source
                .process_viewing_identity()
                .map_err(|_| VaultNativeStatus::Internal)?;
            if !verified_source.matches(&source_base) {
                return Err(VaultNativeStatus::BindingMismatch);
            }
            drop(source);
            let material = vault_api::material_for_network(bytes, target)?;
            let base = Arc::new(
                material
                    .into_process_viewing_identity()
                    .map_err(|_| VaultNativeStatus::Internal)?,
            );
            Ok(base)
        })();
        let mut owner = healthy_lock()?;
        let pending = owner
            .network
            .pending
            .as_mut()
            .ok_or(VaultNativeStatus::InvalidLease)?;
        if *pending.token != guard.token.bytes {
            return Err(VaultNativeStatus::InvalidLease);
        }
        pending.preparing = false;
        guard.completed = true;
        if let Err(status) = check_pending(&owner, &guard.token) {
            if owner
                .network
                .pending
                .as_ref()
                .is_some_and(|pending| pending.opened_at.elapsed() >= INSTALL_TIMEOUT)
            {
                owner.network.expired = owner.network.pending.take().map(|value| value.token);
            } else {
                owner.network.pending = None;
            }
            return Err(status);
        }
        let identity = identity?;
        let pending = owner.network.pending.as_mut().expect("checked switch");
        pending.identity = Some(identity);
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_network_switch_cancel(token: VaultNativeToken) -> VaultNativeStatus {
    let _entry = entry();
    if crate::viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        let mut owner = healthy_lock()?;
        if owner
            .network
            .authorization
            .as_ref()
            .is_some_and(|authorization| *authorization.token == token.bytes)
        {
            owner.network.authorization = None;
            return Ok(VaultNativeStatus::Ok);
        }
        if owner
            .network
            .expired
            .as_ref()
            .is_some_and(|old| **old == token.bytes)
        {
            owner.network.expired = None;
            return Ok(VaultNativeStatus::Ok);
        }

        let pending = owner
            .network
            .pending
            .as_mut()
            .ok_or(VaultNativeStatus::InvalidLease)?;
        if *pending.token != token.bytes {
            return Err(VaultNativeStatus::InvalidLease);
        }
        if pending.preparing {
            pending.cancelled = true;
            return Err(VaultNativeStatus::Pending);
        }
        owner.network.pending = None;
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

/// Publishes only a ready target. Platform render/camera/credential lifetime
/// barriers must already be satisfied under the same native admission lease.
#[unsafe(no_mangle)]
pub extern "C" fn vault_network_switch_commit(token: VaultNativeToken) -> VaultNativeStatus {
    if ENTRY_DEPTH.with(|depth| depth.get() != 0) {
        return VaultNativeStatus::Pending;
    }
    let _exclusive = NETWORK_GATE
        .write()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    catch_unwind(|| {
        let mut owner = healthy_lock()?;
        let pending = check_pending(&owner, &token)?;
        if pending.preparing || pending.identity.is_none() {
            return Err(VaultNativeStatus::Pending);
        }
        // Defense in depth: unreachable by construction (begin refuses hidden).
        refuse_hidden(&owner)?;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        quiescent(&owner, &session)?;
        let next_epoch = ACTIVATION_EPOCH
            .load(Ordering::Acquire)
            .checked_add(1)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
        let next_generation = owner
            .generation
            .checked_add(1)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
        round_api::preflight_lifecycle_retirement(&owner, &session)?;
        let retirement = round_api::begin_lifecycle_retirement(&mut owner, &mut session)?;
        drop(session);
        drop(owner);
        let retirement = retirement.release();
        let mut owner = healthy_lock()?;
        if !retirement.finish_lifecycle(&mut owner) {
            return Err(VaultNativeStatus::Internal);
        }
        let pending = owner
            .network
            .pending
            .take()
            .ok_or(VaultNativeStatus::InvalidLease)?;
        owner.base_ready = pending.identity;
        owner.wallet_identity = owner.base_ready.as_ref().map(Arc::clone);
        owner.network.active_custody_generation = Some(pending.custody_generation);
        ACTIVE_NETWORK.store(pending.target as u8, Ordering::Release);
        ACTIVATION_EPOCH.store(next_epoch, Ordering::Release);
        owner.generation = next_generation;
        cache_installed(&mut owner);
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

/// Completes native-confirmed whole-wallet removal after platform storage is
/// absent and every public/private owner has drained. Never call on cancellation
/// or uncertain cleanup. This operation carries no wire or signing authority.
#[unsafe(no_mangle)]
pub extern "C" fn vault_network_wallet_removed() -> VaultNativeStatus {
    if ENTRY_DEPTH.with(|depth| depth.get() != 0) {
        return VaultNativeStatus::Pending;
    }
    let _exclusive = NETWORK_GATE
        .write()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    catch_unwind(|| {
        let mut owner = healthy_lock()?;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        quiescent(&owner, &session)?;
        if owner.base_ready.is_some()
            || owner.active_hidden.is_some()
            || owner.network.pending.is_some()
            || owner.network.caches.iter().any(Option::is_some)
            || owner.network.active_custody_generation.is_some()
            || !session.is_idle()
            || owner.round.accepted.is_some()
            || owner.round.closing.is_some()
        {
            return Err(VaultNativeStatus::Pending);
        }
        let epoch = ACTIVATION_EPOCH
            .load(Ordering::Acquire)
            .checked_add(1)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
        owner.generation = owner
            .generation
            .checked_add(1)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
        ACTIVE_NETWORK.store(NetworkId::Mainnet as u8, Ordering::Release);
        ACTIVATION_EPOCH.store(epoch, Ordering::Release);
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
        owner.network.authorization = Some(SwitchAuthorization {
            token: Zeroizing::new(token.bytes),
            opened_at,
            source_epoch: activation_epoch(),
            source_generation: owner.generation,
            source_wallet_epoch: owner.wallet_epoch,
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
mod tests {
    use super::*;
    use vault_store::native_vault::{VaultDraft, WORD_COUNT};

    fn payload(network: NetworkId) -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let mut words = Zeroizing::new([0; WORD_COUNT]);
        words[23] = 102;
        VaultDraft::restore_for_network(words.as_slice(), network)
            .unwrap()
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
    }

    fn bind(generation: &[u8; 32]) {
        // SAFETY: The test array remains readable for the exact call.
        assert_eq!(
            unsafe { vault_network_bind_current(generation.as_ptr(), generation.len()) },
            VaultNativeStatus::Ok
        );
    }

    fn install_mainnet() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let bytes = payload(NetworkId::Mainnet);
        bind(&[1; 32]);
        crate::install_viewing_for_test(bytes.as_slice());
        bytes
    }

    fn begin(target: NetworkId, generation: &[u8; 32]) -> VaultNetworkSwitchResult {
        begin_with_verified_fixture(target as u32, generation)
    }

    fn prepare(token: VaultNativeToken, payload: &[u8]) -> VaultNativeStatus {
        // SAFETY: The owned public fixture remains readable for the call.
        unsafe { vault_network_switch_prepare(token, payload.as_ptr(), payload.len()) }
    }

    #[test]
    fn network_empty_wallet_cannot_activate_or_prewarm_testnet() {
        let _guard = crate::global_c_abi_test_guard();
        let before = vault_network_state();
        assert_eq!(
            begin(NetworkId::Testnet, &[1; 32]).status,
            VaultNativeStatus::ViewingUnavailable
        );
        assert_eq!(vault_network_state().network, before.network);
        assert_eq!(vault_network_state().epoch, before.epoch);
    }

    #[test]
    fn network_target_is_unpublished_until_protected_prepare_and_commit() {
        let _guard = crate::global_c_abi_test_guard();
        let _mainnet = install_mainnet();
        let old = snapshot().unwrap();
        let begin = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(begin.status, VaultNativeStatus::Ok);
        assert_eq!(begin.requires_read, 1);
        assert_eq!(
            vault_network_switch_commit(begin.token.clone()),
            VaultNativeStatus::Pending
        );
        assert_eq!(vault_network_state().network, 1);
        assert_eq!(snapshot().err(), Some(VaultNativeStatus::Pending));
        let testnet = payload(NetworkId::Mainnet);
        assert_eq!(
            prepare(begin.token.clone(), testnet.as_slice()),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_network_state().network, 1);
        assert_eq!(
            vault_network_switch_commit(begin.token),
            VaultNativeStatus::Ok
        );
        let selected = snapshot().unwrap();
        assert_eq!(
            selected
                .identity
                .signing_account()
                .account_context()
                .network(),
            NetworkId::Testnet
        );
        assert_ne!(selected.generation, old.generation);
    }

    #[test]
    fn testnet_staging_preserves_the_authorization_start_with_and_without_cache() {
        let _guard = crate::global_c_abi_test_guard();
        let mainnet = install_mainnet();
        let stage = |age| {
            let opened_at = Instant::now() - age;
            let result =
                begin_with_verified_fixture_at(NetworkId::Testnet as u32, &[1; 32], opened_at);
            assert_eq!(result.status, VaultNativeStatus::Ok);
            let owner = healthy_lock().unwrap();
            assert_eq!(owner.network.pending.as_ref().unwrap().opened_at, opened_at);
            result
        };
        let fresh = stage(INSTALL_TIMEOUT / 2);
        assert_eq!(fresh.requires_read, 1);
        assert_eq!(
            prepare(fresh.token.clone(), mainnet.as_slice()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_network_switch_commit(fresh.token),
            VaultNativeStatus::Ok
        );
        let back = begin(NetworkId::Mainnet, &[1; 32]);
        assert_eq!(back.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_network_switch_commit(back.token),
            VaultNativeStatus::Ok
        );
        let cached = stage(INSTALL_TIMEOUT / 2);
        assert_eq!(cached.requires_read, 0);
        assert_eq!(
            vault_network_switch_cancel(cached.token),
            VaultNativeStatus::Ok
        );
        let expired = begin_with_verified_fixture_at(
            NetworkId::Testnet as u32,
            &[1; 32],
            Instant::now() - INSTALL_TIMEOUT,
        );
        assert_eq!(expired.status, VaultNativeStatus::InvalidLease);
        assert!(healthy_lock().unwrap().network.pending.is_none());
        assert_eq!(selected_network(), NetworkId::Mainnet);
    }

    #[test]
    fn network_return_uses_the_same_wallet_cache_without_another_read() {
        let _guard = crate::global_c_abi_test_guard();
        let _mainnet = install_mainnet();
        let original = snapshot().unwrap();
        let testnet = payload(NetworkId::Mainnet);
        let first = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(
            prepare(first.token.clone(), testnet.as_slice()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_network_switch_commit(first.token),
            VaultNativeStatus::Ok
        );
        let back = begin(NetworkId::Mainnet, &[1; 32]);
        assert_eq!(back.status, VaultNativeStatus::Ok);
        assert_eq!(back.requires_read, 0);
        assert_eq!(
            vault_network_switch_commit(back.token),
            VaultNativeStatus::Ok
        );
        assert!(Arc::ptr_eq(
            &snapshot().unwrap().identity,
            &original.identity
        ));
        let cached = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(cached.requires_read, 0);
        assert_eq!(
            vault_network_switch_cancel(cached.token),
            VaultNativeStatus::Ok
        );
        let replaced = begin(NetworkId::Testnet, &[3; 32]);
        assert_eq!(replaced.status, VaultNativeStatus::BindingMismatch);
    }

    #[test]
    fn network_cancel_after_target_prepare_preserves_original_selection_and_epoch() {
        let _guard = crate::global_c_abi_test_guard();
        let _mainnet = install_mainnet();
        let original = snapshot().unwrap();
        let epoch = vault_network_state().epoch;
        let target = begin(NetworkId::Testnet, &[1; 32]);
        let bytes = payload(NetworkId::Mainnet);
        assert_eq!(
            prepare(target.token.clone(), bytes.as_slice()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_network_switch_cancel(target.token.clone()),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_network_state().network, 1);
        assert_eq!(vault_network_state().epoch, epoch);
        let restored = snapshot().unwrap();
        assert_eq!(restored.generation, original.generation);
        assert!(Arc::ptr_eq(&restored.identity, &original.identity));
        assert_eq!(
            vault_network_switch_commit(target.token),
            VaultNativeStatus::InvalidLease
        );
    }

    #[test]
    fn network_target_failure_never_invalidates_the_selected_context() {
        let _guard = crate::global_c_abi_test_guard();
        let mainnet = install_mainnet();
        let mut corrupt = Zeroizing::new(*mainnet);
        corrupt[48] ^= 1;
        let original = snapshot().unwrap();
        let epoch = vault_network_state().epoch;
        let target = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(
            prepare(target.token.clone(), corrupt.as_slice()),
            VaultNativeStatus::InvalidInput
        );
        assert_eq!(
            vault_network_switch_cancel(target.token),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_network_state().epoch, epoch);
        assert!(Arc::ptr_eq(
            &snapshot().unwrap().identity,
            &original.identity
        ));
    }

    #[test]
    fn pending_network_binding_rejects_a_replaced_wallet_session() {
        let _guard = crate::global_c_abi_test_guard();
        let _mainnet = install_mainnet();
        let target = begin(NetworkId::Testnet, &[1; 32]);
        {
            let mut owner = owner().lock().unwrap();
            owner.wallet_epoch += 1;
        }
        let owner = healthy_lock().unwrap();
        assert_eq!(
            check_pending(&owner, &target.token).err(),
            Some(VaultNativeStatus::ViewingStale)
        );
        assert!(!permits_selected_binding(&owner, &target.token));
        drop(owner);
        assert_eq!(
            vault_network_switch_cancel(target.token),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn expired_cleanup_cannot_cancel_a_successor_switch() {
        let _guard = crate::global_c_abi_test_guard();
        let _mainnet = install_mainnet();
        let old = begin(NetworkId::Testnet, &[1; 32]);
        owner()
            .lock()
            .unwrap()
            .network
            .pending
            .as_mut()
            .unwrap()
            .opened_at = Instant::now() - INSTALL_TIMEOUT;
        let next = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(next.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_network_switch_cancel(old.token),
            VaultNativeStatus::Ok
        );
        assert!(check_pending(&healthy_lock().unwrap(), &next.token).is_ok());
        assert_eq!(
            vault_network_switch_cancel(next.token),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn network_expired_staging_does_not_change_the_prior_context() {
        let _guard = crate::global_c_abi_test_guard();
        let _mainnet = install_mainnet();
        let epoch = vault_network_state().epoch;
        let target = begin(NetworkId::Testnet, &[1; 32]);
        owner()
            .lock()
            .unwrap()
            .network
            .pending
            .as_mut()
            .unwrap()
            .opened_at = Instant::now() - INSTALL_TIMEOUT;
        assert_eq!(
            vault_network_switch_commit(target.token.clone()),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            vault_network_switch_cancel(target.token),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_network_state().epoch, epoch);
        assert_eq!(vault_viewing_status(), VaultNativeStatus::Ok);
        assert!(owner().lock().unwrap().network.pending.is_none());
        let fresh = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(fresh.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_network_switch_cancel(fresh.token),
            VaultNativeStatus::Ok
        );
    }

    fn open_hidden(bytes: &[u8]) {
        let hidden = vault_passphrase_context_begin();
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let phrase = b"public test passphrase";
        assert_eq!(
            unsafe {
                vault_passphrase_context_submit(
                    hidden.context.clone(),
                    phrase.as_ptr(),
                    phrase.len(),
                    phrase.as_ptr(),
                    phrase.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                vault_custody_passphrase_context_prepare(
                    hidden.context.clone(),
                    bytes.as_ptr(),
                    bytes.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_commit(hidden.context),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_passphrase_context_status().kind, 2);
    }

    fn close_hidden() {
        let close = vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_passphrase_context_status().kind, 1);
    }

    #[test]
    fn hidden_vault_and_network_switch_never_overlap() {
        let _guard = crate::global_c_abi_test_guard();
        let bytes = install_mainnet();
        let base = snapshot().unwrap().identity;
        open_hidden(bytes.as_slice());
        let before = vault_network_state();
        let generation = [1; 32];
        assert_eq!(
            unsafe { vault_network_authorization_begin(generation.as_ptr(), generation.len()) }
                .status,
            VaultNativeStatus::BindingMismatch
        );
        assert_eq!(
            begin(NetworkId::Testnet, &generation).status,
            VaultNativeStatus::BindingMismatch
        );
        assert_eq!(vault_network_state().network, before.network);
        assert_eq!(vault_network_state().epoch, before.epoch);
        assert_eq!(vault_passphrase_context_status().kind, 2);
        close_hidden();

        let pending = begin(NetworkId::Testnet, &generation);
        assert_eq!(pending.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_begin().status,
            VaultNativeStatus::Pending
        );
        assert_eq!(
            prepare(pending.token.clone(), bytes.as_slice()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_network_switch_commit(pending.token),
            VaultNativeStatus::Ok
        );
        assert_eq!(selected_network(), NetworkId::Testnet);

        open_hidden(bytes.as_slice());
        assert_eq!(
            begin(NetworkId::Mainnet, &generation).status,
            VaultNativeStatus::BindingMismatch
        );
        assert_eq!(selected_network(), NetworkId::Testnet);
        close_hidden();
        let back = begin(NetworkId::Mainnet, &generation);
        assert_eq!(back.requires_read, 0);
        assert_eq!(
            vault_network_switch_commit(back.token),
            VaultNativeStatus::Ok
        );
        assert!(Arc::ptr_eq(&snapshot().unwrap().identity, &base));
    }

    #[test]
    fn hidden_open_derives_only_the_current_network() {
        let _guard = crate::global_c_abi_test_guard();
        let bytes = install_mainnet();
        let target = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(
            prepare(target.token.clone(), bytes.as_slice()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_network_switch_commit(target.token),
            VaultNativeStatus::Ok
        );
        let back = begin(NetworkId::Mainnet, &[1; 32]);
        assert_eq!(back.requires_read, 0);
        assert_eq!(
            vault_network_switch_commit(back.token),
            VaultNativeStatus::Ok
        );
        assert!(
            owner()
                .lock()
                .unwrap()
                .network
                .caches
                .iter()
                .all(Option::is_some)
        );

        let before = vault_store::native_vault::seed_derivations_on_this_thread();
        open_hidden(bytes.as_slice());
        // Custody record verification, the base binding check and the hidden
        // identity, all for the selected network only.
        assert_eq!(
            vault_store::native_vault::seed_derivations_on_this_thread() - before,
            3
        );
        let network = owner()
            .lock()
            .unwrap()
            .active_hidden
            .as_ref()
            .unwrap()
            .identity
            .signing_account()
            .account_context()
            .network();
        assert_eq!(network, NetworkId::Mainnet);
        close_hidden();
    }

    #[test]
    fn switch_prepare_and_commit_refuse_an_injected_hidden_vault() {
        let _guard = crate::global_c_abi_test_guard();
        let bytes = install_mainnet();
        let epoch = vault_network_state().epoch;
        let inject = || {
            let mut owner = owner().lock().unwrap();
            let identity = Arc::clone(owner.base_ready.as_ref().unwrap());
            let passphrase = NativePassphrase::from_utf8(Zeroizing::new(b"x".to_vec())).unwrap();
            owner.active_hidden = Some(ActiveHiddenContext {
                token: Zeroizing::new([7; HANDLE_BYTES]),
                identity,
                authorization: Arc::new(HiddenAuthorization { passphrase }),
                activity: None,
            });
        };
        let staged = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(
            prepare(staged.token.clone(), bytes.as_slice()),
            VaultNativeStatus::Ok
        );
        inject();
        assert_eq!(
            vault_network_switch_commit(staged.token.clone()),
            VaultNativeStatus::BindingMismatch
        );
        owner().lock().unwrap().active_hidden = None;
        assert_eq!(
            vault_network_switch_cancel(staged.token),
            VaultNativeStatus::Ok
        );
        let unstaged = begin(NetworkId::Testnet, &[1; 32]);
        inject();
        assert_eq!(
            prepare(unstaged.token.clone(), bytes.as_slice()),
            VaultNativeStatus::BindingMismatch
        );
        owner().lock().unwrap().active_hidden = None;
        assert_eq!(
            vault_network_switch_cancel(unstaged.token),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_network_state().network, 1);
        assert_eq!(vault_network_state().epoch, epoch);
    }

    #[test]
    fn network_activation_waits_for_the_complete_abi_read_lease() {
        let _guard = crate::global_c_abi_test_guard();
        let bytes = install_mainnet();
        let pending = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(pending.status, VaultNativeStatus::Ok);
        assert_eq!(
            prepare(pending.token.clone(), bytes.as_slice()),
            VaultNativeStatus::Ok
        );
        let lease = entry();
        assert_eq!(
            vault_network_switch_commit(pending.token.clone()),
            VaultNativeStatus::Pending
        );
        let (started, ready) = std::sync::mpsc::channel();
        let (done, completed) = std::sync::mpsc::channel();
        let worker = std::thread::spawn(move || {
            started.send(()).unwrap();
            let result = vault_network_switch_commit(pending.token);
            done.send(result).unwrap();
        });
        ready.recv().unwrap();
        let premature = completed.recv_timeout(Duration::from_millis(20));
        let before = selected_network();
        drop(lease);
        let result = completed.recv_timeout(Duration::from_secs(5));
        worker.join().unwrap();
        assert!(matches!(
            premature,
            Err(std::sync::mpsc::RecvTimeoutError::Timeout)
        ));
        assert_eq!(before, NetworkId::Mainnet);
        assert_eq!(result.unwrap(), VaultNativeStatus::Ok);
        assert_eq!(vault_network_state().network, 2);
    }

    #[test]
    fn confirmed_removal_resets_only_a_drained_empty_wallet_and_next_setup_does_not_prewarm_testnet()
     {
        let _guard = crate::global_c_abi_test_guard();
        let bytes = install_mainnet();
        let target = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(target.requires_read, 1);
        assert_eq!(
            prepare(target.token.clone(), bytes.as_slice()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_network_switch_commit(target.token.clone()),
            VaultNativeStatus::Ok
        );
        let epoch = vault_network_state().epoch;
        assert_eq!(vault_network_wallet_removed(), VaultNativeStatus::Pending);
        assert_eq!(vault_network_state().network, 2);
        assert_eq!(vault_network_state().epoch, epoch);
        let cancelled = begin(NetworkId::Mainnet, &[1; 32]);
        assert_eq!(
            vault_network_switch_cancel(cancelled.token),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_network_state().network, 2);
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
        assert!(
            owner()
                .lock()
                .unwrap()
                .network
                .caches
                .iter()
                .all(Option::is_none)
        );
        assert_eq!(vault_network_wallet_removed(), VaultNativeStatus::Ok);
        assert_eq!(vault_network_state().network, 1);
        assert!(vault_network_state().epoch > epoch);
        assert_eq!(
            vault_viewing_status(),
            VaultNativeStatus::ViewingUnavailable
        );
        assert_eq!(
            vault_network_switch_commit(target.token),
            VaultNativeStatus::InvalidLease
        );
        crate::install_viewing_for_test(bytes.as_slice());
        let first = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(first.requires_read, 1);
        assert_eq!(
            prepare(first.token.clone(), bytes.as_slice()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_network_switch_commit(first.token),
            VaultNativeStatus::Ok
        );
        let back = begin(NetworkId::Mainnet, &[1; 32]);
        assert_eq!(back.requires_read, 0);
        assert_eq!(
            vault_network_switch_commit(back.token),
            VaultNativeStatus::Ok
        );
        let cached = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(cached.requires_read, 0);
        assert_eq!(
            vault_network_switch_cancel(cached.token),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn hidden_open_with_both_networks_cached_close_drops_its_only_view() {
        let _guard = crate::global_c_abi_test_guard();
        let bytes = install_mainnet();
        let target = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(
            prepare(target.token.clone(), bytes.as_slice()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_network_switch_commit(target.token),
            VaultNativeStatus::Ok
        );
        let back = begin(NetworkId::Mainnet, &[1; 32]);
        assert_eq!(
            vault_network_switch_commit(back.token),
            VaultNativeStatus::Ok
        );
        let hidden = vault_passphrase_context_begin();
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let passphrase = b"public hidden fixture";
        assert_eq!(
            unsafe {
                vault_passphrase_context_submit(
                    hidden.context.clone(),
                    passphrase.as_ptr(),
                    passphrase.len(),
                    passphrase.as_ptr(),
                    passphrase.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                vault_custody_passphrase_context_prepare(
                    hidden.context.clone(),
                    bytes.as_ptr(),
                    bytes.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_commit(hidden.context),
            VaultNativeStatus::Ok
        );
        let (authorization, identity) = {
            let guard = owner().lock().unwrap();
            let hidden = guard.active_hidden.as_ref().unwrap();
            (
                Arc::downgrade(&hidden.authorization),
                Arc::downgrade(&hidden.identity),
            )
        };
        assert_eq!(
            begin(NetworkId::Testnet, &[1; 32]).status,
            VaultNativeStatus::BindingMismatch
        );
        assert_eq!(selected_network(), NetworkId::Mainnet);
        assert_eq!(vault_passphrase_context_status().kind, 2);
        let close = vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
        assert!(authorization.upgrade().is_none());
        assert!(identity.upgrade().is_none());
        assert_eq!(vault_passphrase_context_status().kind, 1);
        let target = begin(NetworkId::Testnet, &[1; 32]);
        assert_eq!(target.requires_read, 0);
        assert_eq!(
            vault_network_switch_commit(target.token),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn network_bad_targets_and_generation_shapes_never_reserve_a_switch() {
        let _guard = crate::global_c_abi_test_guard();
        for target in [0, 1, 3, u32::MAX] {
            // SAFETY: This empty custody_generation supplies no buffer.
            let result =
                unsafe { vault_network_switch_begin(target, ptr::null(), 0, std::ptr::null(), 0) };
            assert_eq!(result.status, VaultNativeStatus::InvalidInput);
            assert_eq!(result.token.bytes, [0; HANDLE_BYTES]);
        }
        // SAFETY: A missing nonempty custody_generation is deliberately rejected.
        assert_eq!(
            unsafe { vault_network_switch_begin(2, ptr::null(), 0, std::ptr::null(), 0) }.status,
            VaultNativeStatus::InvalidInput
        );
        assert!(!mutation_pending(&owner().lock().unwrap()));
    }
}
