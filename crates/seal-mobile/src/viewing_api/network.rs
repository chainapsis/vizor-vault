//! Process-only network activation and bounded base viewing caches.

use super::*;
use seal_core::native_vault::VaultMaterial;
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

fn index(network: NetworkId) -> usize {
    match network {
        NetworkId::Mainnet => 0,
        NetworkId::Testnet => 1,
    }
}

fn decode_network(value: u32) -> Result<NetworkId, SealNativeStatus> {
    match value {
        1 => Ok(NetworkId::Mainnet),
        2 => Ok(NetworkId::Testnet),
        _ => Err(SealNativeStatus::InvalidInput),
    }
}

struct CachedBase {
    namespace: [u8; 32],
    identity: Arc<VaultProcessViewingIdentity>,
}

struct PendingSwitch {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Instant,
    source_epoch: u64,
    source_generation: u64,
    target: NetworkId,
    namespace: Option<[u8; 32]>,
    identity: Option<Arc<VaultProcessViewingIdentity>>,
    empty: bool,
    preparing: bool,
    cancelled: bool,
}

#[derive(Default)]
pub(super) struct ViewingNetworkState {
    active_namespace: Option<[u8; 32]>,
    caches: [Option<CachedBase>; 2],
    pending: Option<PendingSwitch>,
}

pub(super) fn cache_installed(owner: &mut ViewingOwner) {
    if let (Some(namespace), Some(identity)) =
        (owner.network.active_namespace, owner.base_ready.as_ref())
    {
        owner.network.caches[index(selected_network())] = Some(CachedBase {
            namespace,
            identity: Arc::clone(identity),
        });
    }
}

pub(super) fn mutation_pending(owner: &ViewingOwner) -> bool {
    owner.network.pending.is_some()
}

pub(super) fn invalidate_active(owner: &mut ViewingOwner) {
    owner.network.caches[index(selected_network())] = None;
    owner.network.active_namespace = None;
    if let Some(pending) = owner.network.pending.as_mut() {
        pending.cancelled = true;
        if !pending.preparing {
            owner.network.pending = None;
        }
    }
}

#[repr(C)]
pub struct SealNetworkStateResult {
    pub status: SealNativeStatus,
    pub network: u32,
    pub epoch: u64,
}

#[repr(C)]
pub struct SealNetworkSwitchResult {
    pub status: SealNativeStatus,
    pub token: SealNativeToken,
    pub requires_read: u32,
}

impl SealNetworkSwitchResult {
    fn failure(status: SealNativeStatus) -> Self {
        Self {
            status,
            token: zero_token(),
            requires_read: 0,
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_network_state() -> SealNetworkStateResult {
    let _entry = entry();
    SealNetworkStateResult {
        status: SealNativeStatus::Ok,
        network: selected_network() as u32,
        epoch: ACTIVATION_EPOCH.load(Ordering::Acquire),
    }
}

/// Binds a native-read presentation generation to the current viewing cache.
/// No generation supplied by Flutter is accepted by the platform adapters.
///
/// # Safety
/// `generation` must be readable for exactly 32 bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_network_bind_current(
    generation: *const u8,
    len: usize,
) -> SealNativeStatus {
    let _entry = entry();
    catch_unwind(|| {
        if generation.is_null() || len != 32 {
            return SealNativeStatus::InvalidInput;
        }
        let mut owner = match owner().lock() {
            Ok(value) => value,
            Err(_) => return SealNativeStatus::Internal,
        };
        if mutation_pending(&owner) {
            return SealNativeStatus::Pending;
        }
        let bytes: [u8; 32] = unsafe { std::slice::from_raw_parts(generation, len) }
            .try_into()
            .expect("validated generation length");
        if owner
            .network
            .active_namespace
            .is_some_and(|old| old != bytes)
            && owner.base_ready.is_some()
        {
            return SealNativeStatus::ViewingStale;
        }
        owner.network.active_namespace = Some(bytes);
        cache_installed(&mut owner);
        SealNativeStatus::Ok
    })
    .unwrap_or(SealNativeStatus::Internal)
}

fn quiescent(owner: &ViewingOwner, session: &SessionOwner) -> Result<(), SealNativeStatus> {
    if owner.round_worker_fault {
        return Err(SealNativeStatus::Internal);
    }
    if vault_api::has_draft(Instant::now())
        || owner.pending.is_some()
        || owner.pending_hidden.is_some()
        || owner.closing_hidden.is_some()
        || owner.closing_round.is_some()
        || owner.export_worker_claims != 0
        || owner.round_worker_claims != 0
    {
        return Err(SealNativeStatus::Pending);
    }
    match &session.state {
        SessionState::Idle => Ok(()),
        SessionState::Round(round)
            if matches!(round.as_ref(), round_api::RoundSession::Responded(_)) =>
        {
            Ok(())
        }
        _ => Err(SealNativeStatus::Pending),
    }
}

/// Begins target staging without retiring any prior context or response.
/// `empty` is the native target-namespace observation, not a host QR field.
///
/// # Safety
/// Nonempty namespaces require exactly 32 readable generation bytes; empty
/// namespaces require a null pointer and zero length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_network_switch_begin(
    target: u32,
    generation: *const u8,
    len: usize,
    empty: u32,
) -> SealNetworkSwitchResult {
    let _entry = entry();
    let result = catch_unwind(|| {
        let target = decode_network(target)?;
        if target == selected_network() || empty > 1 {
            return Err(SealNativeStatus::InvalidInput);
        }
        let namespace = if empty == 1 {
            if !generation.is_null() || len != 0 {
                return Err(SealNativeStatus::InvalidInput);
            }
            None
        } else {
            if generation.is_null() || len != 32 {
                return Err(SealNativeStatus::InvalidInput);
            }
            Some(
                unsafe { std::slice::from_raw_parts(generation, len) }
                    .try_into()
                    .expect("validated namespace generation length"),
            )
        };
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
        quiescent(&owner, &session)?;
        if mutation_pending(&owner) {
            return Err(SealNativeStatus::Pending);
        }
        let identity = owner.network.caches[index(target)]
            .as_ref()
            .and_then(|cache| {
                (Some(cache.namespace) == namespace).then(|| Arc::clone(&cache.identity))
            });
        let requires_read = empty == 0 && identity.is_none();
        let token = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
        owner.network.pending = Some(PendingSwitch {
            token: Zeroizing::new(token),
            opened_at: Instant::now(),
            source_epoch: ACTIVATION_EPOCH.load(Ordering::Acquire),
            source_generation: owner.generation,
            target,
            namespace,
            identity,
            empty: empty == 1,
            preparing: false,
            cancelled: false,
        });
        Ok(SealNetworkSwitchResult {
            status: SealNativeStatus::Ok,
            token: SealNativeToken { bytes: token },
            requires_read: u32::from(requires_read),
        })
    })
    .unwrap_or(Err(SealNativeStatus::Internal));
    result.unwrap_or_else(SealNetworkSwitchResult::failure)
}

fn check_pending(
    owner: &ViewingOwner,
    token: SealNativeToken,
) -> Result<&PendingSwitch, SealNativeStatus> {
    let pending = owner
        .network
        .pending
        .as_ref()
        .ok_or(SealNativeStatus::InvalidLease)?;
    if *pending.token != token.bytes {
        return Err(SealNativeStatus::InvalidLease);
    }
    if pending.cancelled
        || pending.source_epoch != ACTIVATION_EPOCH.load(Ordering::Acquire)
        || pending.source_generation != owner.generation
    {
        return Err(SealNativeStatus::ViewingStale);
    }
    if pending.opened_at.elapsed() >= INSTALL_TIMEOUT {
        return Err(SealNativeStatus::Expired);
    }
    Ok(pending)
}

struct PreparationGuard {
    token: SealNativeToken,
    completed: bool,
}

impl Drop for PreparationGuard {
    fn drop(&mut self) {
        if !self.completed
            && let Ok(mut owner) = owner().lock()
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
/// The native protected payload must be readable for exactly `len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_network_switch_prepare(
    token: SealNativeToken,
    payload: *const u8,
    len: usize,
) -> SealNativeStatus {
    let _entry = entry();
    catch_unwind(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return Err(SealNativeStatus::InvalidInput);
        }
        let target = {
            let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
            let pending = check_pending(&owner, token)?;
            if pending.preparing || pending.empty || pending.identity.is_some() {
                return Err(SealNativeStatus::Pending);
            }
            let pending = owner
                .network
                .pending
                .as_mut()
                .expect("checked exact switch");
            pending.preparing = true;
            pending.target
        };
        let mut guard = PreparationGuard {
            token,
            completed: false,
        };
        let identity = {
            let bytes = unsafe { std::slice::from_raw_parts(payload, len) };
            VaultMaterial::from_protected_payload_for_network(bytes, target)
                .map_err(|error| match error {
                    VaultError::NetworkMismatch => SealNativeStatus::NetworkMismatch,
                    _ => SealNativeStatus::InvalidInput,
                })
                .and_then(|material| {
                    material
                        .into_process_viewing_identity()
                        .map(Arc::new)
                        .map_err(|_| SealNativeStatus::Internal)
                })
        };
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        let pending = owner
            .network
            .pending
            .as_mut()
            .ok_or(SealNativeStatus::InvalidLease)?;
        if *pending.token != token.bytes {
            return Err(SealNativeStatus::InvalidLease);
        }
        pending.preparing = false;
        guard.completed = true;
        if let Err(status) = check_pending(&owner, token) {
            owner.network.pending = None;
            return Err(status);
        }
        match identity {
            Ok(identity) => {
                owner
                    .network
                    .pending
                    .as_mut()
                    .expect("checked switch")
                    .identity = Some(identity)
            }
            Err(status) => {
                owner.network.caches[index(target)] = None;
                return Err(status);
            }
        }
        Ok(SealNativeStatus::Ok)
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_network_switch_cancel(token: SealNativeToken) -> SealNativeStatus {
    let _entry = entry();
    catch_unwind(|| {
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        let pending = owner
            .network
            .pending
            .as_mut()
            .ok_or(SealNativeStatus::InvalidLease)?;
        if *pending.token != token.bytes {
            return Err(SealNativeStatus::InvalidLease);
        }
        if pending.preparing {
            pending.cancelled = true;
            return Err(SealNativeStatus::Pending);
        }
        owner.network.pending = None;
        Ok(SealNativeStatus::Ok)
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

/// Drops only an inactive namespace's viewing cache after a native storage
/// fault. A failed target never invalidates the healthy selected namespace.
#[unsafe(no_mangle)]
pub extern "C" fn seal_network_forget_cached(target: u32) -> SealNativeStatus {
    let _entry = entry();
    catch_unwind(|| {
        let target = decode_network(target)?;
        if target == selected_network() {
            return Err(SealNativeStatus::InvalidInput);
        }
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        owner.network.caches[index(target)] = None;
        if let Some(pending) = owner.network.pending.as_mut()
            && pending.target == target
        {
            pending.cancelled = true;
        }
        Ok(SealNativeStatus::Ok)
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

/// Publishes only a ready target. Platform render/camera/credential lifetime
/// barriers must already be satisfied under the same native admission lease.
#[unsafe(no_mangle)]
pub extern "C" fn seal_network_switch_commit(token: SealNativeToken) -> SealNativeStatus {
    if ENTRY_DEPTH.with(|depth| depth.get() != 0) {
        return SealNativeStatus::Pending;
    }
    let _exclusive = NETWORK_GATE
        .write()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    catch_unwind(|| {
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        let pending = check_pending(&owner, token)?;
        if pending.preparing || (!pending.empty && pending.identity.is_none()) {
            return Err(SealNativeStatus::Pending);
        }
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
        quiescent(&owner, &session)?;
        let next_epoch = ACTIVATION_EPOCH
            .load(Ordering::Acquire)
            .checked_add(1)
            .ok_or(SealNativeStatus::ResourceLimit)?;
        let next_generation = owner
            .generation
            .checked_add(1)
            .ok_or(SealNativeStatus::ResourceLimit)?;
        round_api::preflight_lifecycle_retirement(&owner, &session)?;
        let retirement = round_api::retire_for_lifecycle(&mut owner, &mut session)?;
        let expected = round_api::closing_identity(&owner);
        drop(session);
        drop(owner);
        drop(retirement);
        let mut owner = self::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        if !round_api::finish_lifecycle_retirement(&mut owner, expected) {
            return Err(SealNativeStatus::Internal);
        }
        let pending = owner
            .network
            .pending
            .take()
            .ok_or(SealNativeStatus::InvalidLease)?;
        owner.active_hidden = None;
        owner.base_ready = pending.identity;
        owner.network.active_namespace = pending.namespace;
        if pending.empty {
            owner.network.caches[index(pending.target)] = None;
        }
        ACTIVE_NETWORK.store(pending.target as u8, Ordering::Release);
        ACTIVATION_EPOCH.store(next_epoch, Ordering::Release);
        owner.generation = next_generation;
        cache_installed(&mut owner);
        Ok(SealNativeStatus::Ok)
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[cfg(test)]
pub(crate) fn reset_network_for_test() {
    ACTIVE_NETWORK.store(NetworkId::Mainnet as u8, Ordering::Release);
    ACTIVATION_EPOCH.store(1, Ordering::Release);
}

#[cfg(test)]
mod tests {
    use super::*;
    use seal_core::native_vault::{VaultDraft, WORD_COUNT};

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
            unsafe { seal_network_bind_current(generation.as_ptr(), generation.len()) },
            SealNativeStatus::Ok
        );
    }

    fn install_mainnet() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let bytes = payload(NetworkId::Mainnet);
        bind(&[1; 32]);
        crate::install_viewing_for_test(bytes.as_slice());
        bytes
    }

    fn begin(target: NetworkId, generation: &[u8; 32]) -> SealNetworkSwitchResult {
        // SAFETY: The test generation remains readable for the exact call.
        unsafe {
            seal_network_switch_begin(target as u32, generation.as_ptr(), generation.len(), 0)
        }
    }

    fn prepare(token: SealNativeToken, payload: &[u8]) -> SealNativeStatus {
        // SAFETY: The owned public fixture remains readable for the call.
        unsafe { seal_network_switch_prepare(token, payload.as_ptr(), payload.len()) }
    }

    #[test]
    fn network_empty_target_needs_no_read_and_advances_only_on_commit() {
        let _guard = crate::global_c_abi_test_guard();
        let before = seal_network_state();
        // SAFETY: Empty namespaces take no generation buffer.
        let begin = unsafe { seal_network_switch_begin(2, ptr::null(), 0, 1) };
        assert_eq!(begin.status, SealNativeStatus::Ok);
        assert_eq!(begin.requires_read, 0);
        assert_eq!(seal_network_state().network, before.network);
        assert_eq!(seal_network_state().epoch, before.epoch);
        assert_eq!(
            seal_network_switch_commit(begin.token),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_network_state().network, 2);
        assert!(seal_network_state().epoch > before.epoch);
        assert_eq!(seal_viewing_status(), SealNativeStatus::ViewingUnavailable);
        assert_eq!(
            seal_network_switch_commit(begin.token),
            SealNativeStatus::InvalidLease
        );
    }

    #[test]
    fn network_target_is_unpublished_until_protected_prepare_and_commit() {
        let _guard = crate::global_c_abi_test_guard();
        let _mainnet = install_mainnet();
        let old = snapshot().unwrap();
        let begin = begin(NetworkId::Testnet, &[2; 32]);
        assert_eq!(begin.status, SealNativeStatus::Ok);
        assert_eq!(begin.requires_read, 1);
        assert_eq!(
            seal_network_switch_commit(begin.token),
            SealNativeStatus::Pending
        );
        assert_eq!(seal_network_state().network, 1);
        assert_eq!(snapshot().err(), Some(SealNativeStatus::Pending));
        let testnet = payload(NetworkId::Testnet);
        assert_eq!(
            prepare(begin.token, testnet.as_slice()),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_network_state().network, 1);
        assert_eq!(
            seal_network_switch_commit(begin.token),
            SealNativeStatus::Ok
        );
        let selected = snapshot().unwrap();
        assert_eq!(
            selected.identity.paired_account().network(),
            NetworkId::Testnet
        );
        assert_ne!(selected.generation, old.generation);
    }

    #[test]
    fn network_return_uses_only_the_matching_base_namespace_cache() {
        let _guard = crate::global_c_abi_test_guard();
        let _mainnet = install_mainnet();
        let original = snapshot().unwrap();
        let testnet = payload(NetworkId::Testnet);
        let first = begin(NetworkId::Testnet, &[2; 32]);
        assert_eq!(
            prepare(first.token, testnet.as_slice()),
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_network_switch_commit(first.token),
            SealNativeStatus::Ok
        );
        let back = begin(NetworkId::Mainnet, &[1; 32]);
        assert_eq!(back.status, SealNativeStatus::Ok);
        assert_eq!(back.requires_read, 0);
        assert_eq!(seal_network_switch_commit(back.token), SealNativeStatus::Ok);
        assert!(Arc::ptr_eq(
            &snapshot().unwrap().identity,
            &original.identity
        ));
        let cached = begin(NetworkId::Testnet, &[2; 32]);
        assert_eq!(cached.requires_read, 0);
        assert_eq!(
            seal_network_switch_cancel(cached.token),
            SealNativeStatus::Ok
        );
        let replaced = begin(NetworkId::Testnet, &[3; 32]);
        assert_eq!(replaced.requires_read, 1);
        assert_eq!(
            seal_network_switch_cancel(replaced.token),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn network_cancel_after_target_prepare_preserves_original_selection_and_epoch() {
        let _guard = crate::global_c_abi_test_guard();
        let _mainnet = install_mainnet();
        let original = snapshot().unwrap();
        let epoch = seal_network_state().epoch;
        let target = begin(NetworkId::Testnet, &[2; 32]);
        let bytes = payload(NetworkId::Testnet);
        assert_eq!(
            prepare(target.token, bytes.as_slice()),
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_network_switch_cancel(target.token),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_network_state().network, 1);
        assert_eq!(seal_network_state().epoch, epoch);
        let restored = snapshot().unwrap();
        assert_eq!(restored.generation, original.generation);
        assert!(Arc::ptr_eq(&restored.identity, &original.identity));
        assert_eq!(
            seal_network_switch_commit(target.token),
            SealNativeStatus::InvalidLease
        );
    }

    #[test]
    fn network_target_failure_never_invalidates_the_selected_context() {
        let _guard = crate::global_c_abi_test_guard();
        let mainnet = install_mainnet();
        let original = snapshot().unwrap();
        let epoch = seal_network_state().epoch;
        let target = begin(NetworkId::Testnet, &[2; 32]);
        assert_eq!(
            prepare(target.token, mainnet.as_slice()),
            SealNativeStatus::NetworkMismatch
        );
        assert_eq!(seal_network_forget_cached(2), SealNativeStatus::Ok);
        assert_eq!(
            seal_network_switch_cancel(target.token),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_network_state().epoch, epoch);
        assert!(Arc::ptr_eq(
            &snapshot().unwrap().identity,
            &original.identity
        ));
        assert_eq!(
            seal_network_forget_cached(1),
            SealNativeStatus::InvalidInput
        );
    }

    #[test]
    fn network_expired_staging_does_not_change_the_prior_context() {
        let _guard = crate::global_c_abi_test_guard();
        let _mainnet = install_mainnet();
        let epoch = seal_network_state().epoch;
        let target = begin(NetworkId::Testnet, &[2; 32]);
        owner()
            .lock()
            .unwrap()
            .network
            .pending
            .as_mut()
            .unwrap()
            .opened_at = Instant::now() - INSTALL_TIMEOUT;
        assert_eq!(
            seal_network_switch_commit(target.token),
            SealNativeStatus::Expired
        );
        assert_eq!(
            seal_network_switch_cancel(target.token),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_network_state().epoch, epoch);
        assert_eq!(seal_viewing_status(), SealNativeStatus::Ok);
    }

    #[test]
    fn network_cancel_preserves_hidden_context_but_success_caches_only_base() {
        let _guard = crate::global_c_abi_test_guard();
        let bytes = install_mainnet();
        let base = snapshot().unwrap().identity;
        let hidden = seal_passphrase_context_begin();
        assert_eq!(hidden.status, SealNativeStatus::Ok);
        let phrase = b"public test passphrase";
        assert_eq!(
            unsafe {
                seal_passphrase_context_submit(
                    hidden.context,
                    phrase.as_ptr(),
                    phrase.len(),
                    phrase.as_ptr(),
                    phrase.len(),
                )
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                seal_vault_passphrase_context_prepare(hidden.context, bytes.as_ptr(), bytes.len())
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_passphrase_context_commit(hidden.context),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_passphrase_context_status().kind, 2);
        let cancelled = unsafe { seal_network_switch_begin(2, ptr::null(), 0, 1) };
        assert_eq!(cancelled.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_network_switch_cancel(cancelled.token),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_passphrase_context_status().kind, 2);
        let accepted = unsafe { seal_network_switch_begin(2, ptr::null(), 0, 1) };
        assert_eq!(
            seal_network_switch_commit(accepted.token),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_passphrase_context_status().kind, 0);
        let back = begin(NetworkId::Mainnet, &[1; 32]);
        assert_eq!(back.requires_read, 0);
        assert_eq!(seal_network_switch_commit(back.token), SealNativeStatus::Ok);
        assert_eq!(seal_passphrase_context_status().kind, 1);
        assert!(Arc::ptr_eq(&snapshot().unwrap().identity, &base));
    }

    #[test]
    fn network_activation_waits_for_the_complete_abi_read_lease() {
        let _guard = crate::global_c_abi_test_guard();
        let pending = unsafe { seal_network_switch_begin(2, ptr::null(), 0, 1) };
        assert_eq!(pending.status, SealNativeStatus::Ok);
        let lease = entry();
        assert_eq!(
            seal_network_switch_commit(pending.token),
            SealNativeStatus::Pending
        );
        let (started, ready) = std::sync::mpsc::channel();
        let (done, completed) = std::sync::mpsc::channel();
        let worker = std::thread::spawn(move || {
            started.send(()).unwrap();
            let result = seal_network_switch_commit(pending.token);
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
        assert_eq!(result.unwrap(), SealNativeStatus::Ok);
        assert_eq!(seal_network_state().network, 2);
    }

    #[test]
    fn network_bad_targets_and_generation_shapes_never_reserve_a_switch() {
        let _guard = crate::global_c_abi_test_guard();
        for target in [0, 1, 3, u32::MAX] {
            // SAFETY: This empty namespace supplies no buffer.
            let result = unsafe { seal_network_switch_begin(target, ptr::null(), 0, 1) };
            assert_eq!(result.status, SealNativeStatus::InvalidInput);
            assert_eq!(result.token.bytes, [0; HANDLE_BYTES]);
        }
        // SAFETY: A missing nonempty namespace is deliberately rejected.
        assert_eq!(
            unsafe { seal_network_switch_begin(2, ptr::null(), 0, 0) }.status,
            SealNativeStatus::InvalidInput
        );
        assert!(!mutation_pending(&owner().lock().unwrap()));
    }
}
