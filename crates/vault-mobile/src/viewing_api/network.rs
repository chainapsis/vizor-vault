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
mod tests;
