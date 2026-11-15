//! Process-lived base and ephemeral passphrase viewing identities.

use super::*;
use std::sync::Arc;
use vault_core::{
    native_vault::{PAYLOAD_BYTES, VaultError, VaultProcessViewingIdentity},
    passphrase::{MAX_RAW_PASSPHRASE_BYTES, NativePassphrase},
};

pub(super) mod network;

const INSTALL_TIMEOUT: Duration = Duration::from_secs(120);
static VIEWING: OnceLock<Mutex<ViewingOwner>> = OnceLock::new();

#[repr(C)]
pub struct VaultViewingInstallResult {
    pub status: VaultNativeStatus,
    pub install: VaultNativeToken,
}

#[repr(C)]
pub struct VaultPassphraseContextBeginResult {
    pub status: VaultNativeStatus,
    pub context: VaultNativeToken,
}

#[repr(C)]
pub struct VaultPassphraseContextCloseResult {
    pub status: VaultNativeStatus,
    pub close: VaultNativeToken,
}

#[repr(C)]
pub struct VaultPassphraseContextStateResult {
    pub status: VaultNativeStatus,
    /// Zero unavailable, one base, two passphrase-derived.
    pub kind: u32,
}

fn zero_token() -> VaultNativeToken {
    VaultNativeToken {
        bytes: [0; HANDLE_BYTES],
    }
}

impl VaultViewingInstallResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            install: zero_token(),
        }
    }
}

impl VaultPassphraseContextBeginResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            context: zero_token(),
        }
    }
}

impl VaultPassphraseContextCloseResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            close: zero_token(),
        }
    }
}

impl VaultPassphraseContextStateResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self { status, kind: 0 }
    }
}

struct PendingInstall {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Instant,
    target_generation: u64,
    staged: Option<Arc<VaultProcessViewingIdentity>>,
}

pub(super) struct HiddenAuthorization {
    passphrase: NativePassphrase,
}

struct PendingHiddenContext {
    opened_at: Instant,
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    target_generation: u64,
    authorization: Option<Arc<HiddenAuthorization>>,
    staged: Option<Arc<VaultProcessViewingIdentity>>,
    other_staged: Option<Arc<VaultProcessViewingIdentity>>,
}

struct ActiveHiddenContext {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    identity: Arc<VaultProcessViewingIdentity>,
    other_identity: Option<Arc<VaultProcessViewingIdentity>>,
    authorization: Arc<HiddenAuthorization>,
}

struct ClosingHiddenContext {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    authorization: Option<Arc<HiddenAuthorization>>,
    identity: Option<Arc<VaultProcessViewingIdentity>>,
    kind: ClosingKind,
    round_closing: Option<round_api::ClosingRoundIdentity>,
}

impl ClosingHiddenContext {
    fn has_claims(&self) -> bool {
        self.authorization
            .as_ref()
            .is_some_and(|value| Arc::strong_count(value) != 1)
            || self
                .identity
                .as_ref()
                .is_some_and(|value| Arc::strong_count(value) != 1)
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ClosingKind {
    ContextCancel,
    ContextClose,
    FullInvalidation,
}

#[derive(Default)]
pub(super) struct ViewingOwner {
    wallet: Option<Arc<vault_core::multi_wallet::SelectedWallet>>,
    /// The full identity published with `wallet`; unlike `base_ready`, legacy
    /// install calls cannot replace this selected-wallet binding.
    wallet_identity: Option<Arc<VaultProcessViewingIdentity>>,
    wallet_epoch: u64,
    wallet_transition: bool,
    wallet_addition: Option<wallet_selection::AdditionSetup>,
    wallet_worker: std::sync::Weak<()>,
    network: network::ViewingNetworkState,
    pub(super) generation: u64,
    pending: Option<PendingInstall>,
    base_ready: Option<Arc<VaultProcessViewingIdentity>>,
    pending_hidden: Option<PendingHiddenContext>,
    active_hidden: Option<ActiveHiddenContext>,
    closing_hidden: Option<ClosingHiddenContext>,
    export_worker_claims: usize,
    pub(super) accepted_round: Option<round_api::AcceptedPrefixOwner>,
    pub(super) closing_round: Option<round_api::ClosingRoundMarker>,
    pub(super) round_worker_claims: usize,
    pub(super) round_worker_fault: bool,
}

#[derive(Clone)]
pub(super) struct ViewingSnapshot {
    pub(super) generation: u64,
    pub(super) identity: Arc<VaultProcessViewingIdentity>,
    network: NetworkId,
    activation_epoch: u64,
    origin: SelectedOrigin,
}

impl ViewingSnapshot {
    fn is_current(&self, owner: &ViewingOwner) -> bool {
        !selection_mutation_pending(owner)
            && owner.generation == self.generation
            && crate::selected_network() == self.network
            && network::activation_epoch() == self.activation_epoch
            && selected_origin(owner) == Some(self.origin)
            && selected_identity(owner)
                .is_some_and(|identity| Arc::ptr_eq(&identity, &self.identity))
    }
}

pub(super) enum SelectedAuthorizationClaim {
    Base {
        generation: u64,
        identity: Arc<VaultProcessViewingIdentity>,
    },
    Passphrase {
        generation: u64,
        base_identity: Arc<VaultProcessViewingIdentity>,
        identity: Arc<VaultProcessViewingIdentity>,
        authorization: Arc<HiddenAuthorization>,
    },
    #[cfg(test)]
    LegacyTest,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum SelectedOrigin {
    Base,
    Passphrase,
    #[cfg(test)]
    LegacyTest,
}

/// A disclosure holds viewing data only, including for a hidden context.
/// It cannot keep a passphrase or acquire spending authorization.
pub(super) struct SelectedDisclosureClaim {
    wallet_start_height: Option<u32>,
    snapshot: ViewingSnapshot,
    network: NetworkId,
    activation_epoch: u64,
}

impl SelectedDisclosureClaim {
    pub(super) fn wallet_start_height(&self) -> Option<u32> {
        self.wallet_start_height
    }
    pub(super) fn generation(&self) -> u64 {
        self.snapshot.generation
    }
    pub(super) fn identity(&self) -> &VaultProcessViewingIdentity {
        &self.snapshot.identity
    }
    fn is_current(&self, owner: &ViewingOwner) -> bool {
        !selection_mutation_pending(owner)
            && owner.generation == self.snapshot.generation
            && crate::selected_network() == self.network
            && network::activation_epoch() == self.activation_epoch
            && selected_identity(owner)
                .is_some_and(|identity| Arc::ptr_eq(&identity, &self.snapshot.identity))
    }
}

pub(super) struct SelectedExportClaim {
    viewing: Option<SelectedDisclosureClaim>,
}

impl Drop for SelectedExportClaim {
    fn drop(&mut self) {
        drop(self.viewing.take());
        let mut owner = cleanup_lock();
        owner.export_worker_claims = owner.export_worker_claims.saturating_sub(1);
    }
}

impl SelectedExportClaim {
    pub(super) fn viewing(&self) -> &SelectedDisclosureClaim {
        self.viewing
            .as_ref()
            .expect("selected export claim is live until drop")
    }
}

impl SelectedAuthorizationClaim {
    pub(super) const fn origin(&self) -> SelectedOrigin {
        match self {
            Self::Base { .. } => SelectedOrigin::Base,
            Self::Passphrase { .. } => SelectedOrigin::Passphrase,
            #[cfg(test)]
            Self::LegacyTest => SelectedOrigin::LegacyTest,
        }
    }

    pub(super) fn passphrase(&self) -> Option<&NativePassphrase> {
        match self {
            Self::Base { .. } => None,
            Self::Passphrase { authorization, .. } => Some(&authorization.passphrase),
            #[cfg(test)]
            Self::LegacyTest => None,
        }
    }

    pub(super) fn matches_identity(&self, identity: &VaultProcessViewingIdentity) -> bool {
        match self {
            Self::Base {
                identity: selected, ..
            }
            | Self::Passphrase {
                identity: selected, ..
            } => selected.matches(identity),
            #[cfg(test)]
            Self::LegacyTest => true,
        }
    }

    pub(super) fn identity_arc(&self) -> Arc<VaultProcessViewingIdentity> {
        match self {
            Self::Base { identity, .. } | Self::Passphrase { identity, .. } => Arc::clone(identity),
            #[cfg(test)]
            Self::LegacyTest => panic!("legacy test authorization has no selected identity"),
        }
    }

    pub(super) fn is_current(&self, owner: &ViewingOwner) -> bool {
        if network::mutation_pending(owner) {
            return false;
        }
        match self {
            Self::Base {
                generation,
                identity,
            } => {
                owner.generation == *generation
                    && owner.active_hidden.is_none()
                    && owner.closing_hidden.is_none()
                    && owner
                        .base_ready
                        .as_ref()
                        .is_some_and(|current| Arc::ptr_eq(current, identity))
            }
            Self::Passphrase {
                generation,
                base_identity,
                identity,
                authorization,
            } => {
                owner.generation == *generation
                    && owner.closing_hidden.is_none()
                    && owner
                        .base_ready
                        .as_ref()
                        .is_some_and(|current| Arc::ptr_eq(current, base_identity))
                    && owner.active_hidden.as_ref().is_some_and(|current| {
                        Arc::ptr_eq(&current.identity, identity)
                            && Arc::ptr_eq(&current.authorization, authorization)
                    })
            }
            #[cfg(test)]
            Self::LegacyTest => true,
        }
    }
}

pub(super) fn selected_origin(owner: &ViewingOwner) -> Option<SelectedOrigin> {
    if owner.active_hidden.is_some() {
        Some(SelectedOrigin::Passphrase)
    } else if owner.base_ready.is_some() {
        Some(SelectedOrigin::Base)
    } else {
        None
    }
}

pub(super) fn owner() -> &'static Mutex<ViewingOwner> {
    VIEWING.get_or_init(|| Mutex::new(ViewingOwner::default()))
}

pub(super) fn healthy_lock()
-> Result<std::sync::MutexGuard<'static, ViewingOwner>, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let mut guard = owner().lock().map_err(|_| VaultNativeStatus::Internal)?;
    if guard
        .pending_hidden
        .as_ref()
        .is_some_and(|pending| pending.opened_at.elapsed() >= INSTALL_TIMEOUT)
    {
        // Revoke the authorization as well as read admission. In-flight workers
        // keep their own bounded claim but cannot publish through a retired token.
        guard.pending_hidden = None;
        guard.generation = guard.generation.wrapping_add(1);
    }
    network::expire_pending(&mut guard);
    Ok(guard)
}

pub(super) fn is_poisoned() -> bool {
    VIEWING.get().is_some_and(Mutex::is_poisoned)
}

/// Used only by worker destructors after dropping their payload/authorization.
/// Recovering this guard permits drain accounting, never resuming work.
pub(super) fn cleanup_lock() -> std::sync::MutexGuard<'static, ViewingOwner> {
    owner()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Terminal erasure for a process with a poisoned custody owner. The status
/// remains Internal even after erasure: native cleanup must report uncertainty,
/// not infer that this process is safe to resume. In-flight workers retain only
/// their already-owned claims and erase them on drop; publication stays blocked.
pub(super) fn cleanup_if_poisoned() -> bool {
    if crate::ensure_custody_healthy().is_ok() {
        return false;
    }
    let session_owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    // The sole nested order remains Viewing -> Session. Never invoke a method
    // on the uncertain contents; detach all secret-bearing owners instead.
    let mut viewing = cleanup_lock();
    let mut session = session_owner
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let retired_session = std::mem::take(&mut session.state);
    let retired_viewing = std::mem::take(&mut *viewing);
    viewing.generation = retired_viewing.generation.wrapping_add(1);
    // Worker drops release payloads before these counts. Keep them to avoid
    // underflow or a false drain claim while poisoned workers are unwinding.
    viewing.export_worker_claims = retired_viewing.export_worker_claims;
    viewing.round_worker_claims = retired_viewing.round_worker_claims;
    viewing.round_worker_fault = retired_viewing.round_worker_fault;
    drop(session);
    drop(viewing);
    // Round/authorization destructors may reenter the viewing owner.
    drop(retired_session);
    drop(retired_viewing);
    vault_api::reset_draft();
    true
}

fn expire_base(owner: &mut ViewingOwner, now: Instant) -> bool {
    if owner
        .pending
        .as_ref()
        .is_some_and(|value| now.saturating_duration_since(value.opened_at) >= INSTALL_TIMEOUT)
    {
        owner.pending = None;
        true
    } else {
        false
    }
}

pub(super) fn selected_identity(owner: &ViewingOwner) -> Option<Arc<VaultProcessViewingIdentity>> {
    if owner.wallet_transition {
        return None;
    }
    owner
        .active_hidden
        .as_ref()
        .map(|value| Arc::clone(&value.identity))
        .or_else(|| owner.base_ready.as_ref().map(Arc::clone))
}

pub(super) fn selection_mutation_pending(owner: &ViewingOwner) -> bool {
    selection_transition_pending(owner) || network::mutation_pending(owner)
}

pub(super) fn selection_transition_pending(owner: &ViewingOwner) -> bool {
    owner.wallet_transition
        || owner.pending.is_some()
        || owner.pending_hidden.is_some()
        || owner.closing_hidden.is_some()
}

pub(super) fn snapshot() -> Result<ViewingSnapshot, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let owner = healthy_lock()?;
    if selection_mutation_pending(&owner) {
        return Err(VaultNativeStatus::Pending);
    }
    Ok(ViewingSnapshot {
        generation: owner.generation,
        identity: selected_identity(&owner).ok_or(VaultNativeStatus::ViewingUnavailable)?,
        network: crate::selected_network(),
        activation_epoch: network::activation_epoch(),
        origin: selected_origin(&owner).ok_or(VaultNativeStatus::ViewingStale)?,
    })
}

pub(super) fn selected_authorization_claim(
    owner: &ViewingOwner,
    generation: u64,
) -> Result<SelectedAuthorizationClaim, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    if network::mutation_pending(owner) {
        return Err(VaultNativeStatus::Pending);
    }
    #[cfg(test)]
    if generation == 0 {
        return Ok(SelectedAuthorizationClaim::LegacyTest);
    }
    if owner.generation != generation {
        return Err(VaultNativeStatus::ViewingStale);
    }
    Ok(match owner.active_hidden.as_ref() {
        Some(hidden) => SelectedAuthorizationClaim::Passphrase {
            generation,
            base_identity: owner
                .base_ready
                .as_ref()
                .cloned()
                .ok_or(VaultNativeStatus::ViewingUnavailable)?,
            identity: Arc::clone(&hidden.identity),
            authorization: Arc::clone(&hidden.authorization),
        },
        None => SelectedAuthorizationClaim::Base {
            generation,
            identity: owner
                .base_ready
                .as_ref()
                .cloned()
                .ok_or(VaultNativeStatus::ViewingUnavailable)?,
        },
    })
}

#[cfg(test)]
fn authorization_claim(generation: u64) -> Result<SelectedAuthorizationClaim, VaultNativeStatus> {
    let owner = healthy_lock()?;
    selected_authorization_claim(&owner, generation)
}

/// Uses the established viewing-then-session lock order, without seed access.
pub(super) fn with_one_time_policy_update(
    update: impl FnOnce() -> Result<(), VaultNativeStatus>,
) -> VaultNativeStatus {
    let viewing = match healthy_lock() {
        Ok(value) => value,
        Err(_) => return VaultNativeStatus::Internal,
    };
    if viewing.round_worker_fault {
        return VaultNativeStatus::Internal;
    }
    if selection_mutation_pending(&viewing)
        || viewing.closing_round.is_some()
        || viewing.accepted_round.is_some()
        || viewing.export_worker_claims != 0
        || viewing.round_worker_claims != 0
    {
        return VaultNativeStatus::Pending;
    }
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let session = match session.lock() {
        Ok(value) => value,
        Err(_) => return VaultNativeStatus::Internal,
    };
    if !session.is_idle() || vault_api::has_draft(Instant::now()) {
        return VaultNativeStatus::Pending;
    }
    match update() {
        Ok(()) => VaultNativeStatus::Ok,
        Err(status) => status,
    }
}

/// Only the exact base/Mainnet public selection can supply this hint. Hidden
/// contexts never inherit the base slot's origin, month, or explicit height.
fn selected_wallet_start_height(owner: &ViewingOwner) -> Option<u32> {
    if crate::selected_network() != NetworkId::Mainnet
        || selected_origin(owner) != Some(SelectedOrigin::Base)
    {
        return None;
    }
    let identity = selected_identity(owner)?;
    if !owner
        .wallet_identity
        .as_ref()
        .is_some_and(|selected| selected.matches(&identity))
    {
        return None;
    }
    owner.wallet.as_ref()?.wallet_start_height()
}

/// Captures the selected public identity without borrowing hidden credentials.
pub(super) fn begin_selected_disclosure<T>(
    begin: impl FnOnce(&mut SessionOwner, SelectedDisclosureClaim) -> T,
) -> Result<T, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let viewing = healthy_lock()?;
    if selection_mutation_pending(&viewing) {
        return Err(VaultNativeStatus::Pending);
    }
    let identity = selected_identity(&viewing).ok_or(VaultNativeStatus::ViewingUnavailable)?;
    let claim = SelectedDisclosureClaim {
        wallet_start_height: selected_wallet_start_height(&viewing),
        snapshot: ViewingSnapshot {
            generation: viewing.generation,
            identity,
            network: crate::selected_network(),
            activation_epoch: network::activation_epoch(),
            origin: selected_origin(&viewing).ok_or(VaultNativeStatus::ViewingStale)?,
        },
        network: crate::selected_network(),
        activation_epoch: network::activation_epoch(),
    };
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
    Ok(begin(&mut session, claim))
}

/// Atomically transfers the disclosure into a counted worker. Full invalidation
/// and hidden closure wait until its public viewing data has drained.
pub(super) fn take_selected_export_viewing<T>(
    take: impl FnOnce(&mut SessionOwner) -> Result<(SelectedDisclosureClaim, T), VaultNativeStatus>,
) -> Result<(SelectedExportClaim, T), VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let mut viewing = healthy_lock()?;
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
    if viewing.export_worker_claims == usize::MAX {
        return Err(VaultNativeStatus::ResourceLimit);
    }
    let (claim, value) = take(&mut session)?;
    if !claim.is_current(&viewing) {
        session.state = SessionState::Idle;
        return Err(VaultNativeStatus::ViewingStale);
    }
    viewing.export_worker_claims += 1;
    Ok((
        SelectedExportClaim {
            viewing: Some(claim),
        },
        value,
    ))
}

pub(super) fn publish_selected_disclosure<T>(
    claim: &SelectedDisclosureClaim,
    publish: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let viewing = healthy_lock()?;
    let current = claim.is_current(&viewing);
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
    Ok(publish(&mut session, current))
}

/// The only nested lock order is ViewingOwner then SessionOwner. Validation
/// and signing happen outside this short fence.
pub(super) fn with_publication_fence<T>(
    generation: u64,
    f: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, VaultNativeStatus> {
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    with_publication_fence_for(session, generation, f)
}

pub(super) fn with_publication_fence_for<T>(
    session: &Mutex<SessionOwner>,
    generation: u64,
    f: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let viewing = healthy_lock()?;
    let current = (selected_identity(&viewing).is_some()
        && viewing.generation == generation
        && viewing.accepted_round.is_none()
        && viewing.closing_round.is_none())
        || cfg!(test) && generation == 0;
    let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
    Ok(f(&mut session, current))
}

/// Address verification is read-only and carries no signing authority. It
/// retains the selected-generation fence without inheriting the active
/// logical signing owner's admission exclusion.
pub(super) fn with_address_publication_fence<T>(
    generation: u64,
    f: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let viewing = healthy_lock()?;
    let current = (selected_identity(&viewing).is_some() && viewing.generation == generation)
        || cfg!(test) && generation == 0;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    Ok(f(&mut session, current))
}

/// Cooperative address-work check. It follows the sole permitted nested lock
/// order and verifies both selected viewing context and the exact Verifying
/// handle without holding either mutex during derivation.
pub(super) fn address_compute_is_current(
    snapshot: &ViewingSnapshot,
    handle: VaultNativeToken,
) -> bool {
    if crate::ensure_custody_healthy().is_err() {
        return false;
    }
    let Ok(viewing) = healthy_lock() else {
        return false;
    };
    if !snapshot.is_current(&viewing) {
        return false;
    }
    let Ok(session) = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
    else {
        return false;
    };
    matches!(
        &session.state,
        SessionState::Address(current)
            if current.handle == handle.bytes
                && current.stage == address_api::AddressStage::Verifying
    )
}

/// Acquires the exact selected authorization and moves the matching request
/// phase while holding the one permitted `ViewingOwner -> SessionOwner` lock
/// order. The returned claim keeps a hidden passphrase alive until its caller
/// has completed the final publication attempt.
pub(super) fn take_selected_authorization<T>(
    generation: u64,
    take: impl FnOnce(&mut SessionOwner) -> T,
) -> Result<(SelectedAuthorizationClaim, T), VaultNativeStatus> {
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    take_selected_authorization_for(session, generation, take)
}

pub(super) fn take_selected_authorization_for<T>(
    session: &Mutex<SessionOwner>,
    generation: u64,
    take: impl FnOnce(&mut SessionOwner) -> T,
) -> Result<(SelectedAuthorizationClaim, T), VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let viewing = healthy_lock()?;
    if viewing.accepted_round.is_some() || viewing.closing_round.is_some() {
        return Err(VaultNativeStatus::Pending);
    }
    let claim = selected_authorization_claim(&viewing, generation)?;
    let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
    let value = take(&mut session);
    Ok((claim, value))
}

/// Checks the exact selected generation, full identity, and hidden
/// authorization before crypto begins. Signing still happens outside locks;
/// the publication fence repeats the same check afterwards.
pub(super) fn selected_authorization_is_current(
    claim: &SelectedAuthorizationClaim,
) -> Result<bool, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let owner = healthy_lock()?;
    Ok(claim.is_current(&owner))
}

pub(super) fn publish_selected_authorization<T>(
    claim: &SelectedAuthorizationClaim,
    publish: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, VaultNativeStatus> {
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    publish_selected_authorization_for(session, claim, publish)
}

pub(super) fn publish_selected_authorization_for<T>(
    session: &Mutex<SessionOwner>,
    claim: &SelectedAuthorizationClaim,
    publish: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let viewing = healthy_lock()?;
    let current = claim.is_current(&viewing);
    let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
    Ok(publish(&mut session, current))
}

fn stage_base_identity(
    install: VaultNativeToken,
    identity: Arc<VaultProcessViewingIdentity>,
    now: Instant,
) -> VaultNativeStatus {
    let mut owner = match healthy_lock() {
        Ok(value) => value,
        Err(_) => return VaultNativeStatus::Internal,
    };
    if expire_base(&mut owner, now) {
        return VaultNativeStatus::Expired;
    }
    let expected = owner.generation.wrapping_add(1);
    let Some(pending) = owner.pending.as_ref() else {
        return VaultNativeStatus::ViewingStale;
    };
    if *pending.token != install.bytes {
        return VaultNativeStatus::ViewingStale;
    }
    if pending.target_generation != expected {
        owner.pending = None;
        return VaultNativeStatus::ViewingStale;
    }
    if owner.wallet.is_some()
        && !owner
            .wallet_identity
            .as_ref()
            .is_some_and(|selected| selected.matches(&identity))
    {
        owner.pending = None;
        return VaultNativeStatus::BindingMismatch;
    }
    owner
        .pending
        .as_mut()
        .expect("validated pending install")
        .staged = Some(identity);
    VaultNativeStatus::Ok
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_viewing_install_begin() -> VaultViewingInstallResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(|| {
        let now = Instant::now();
        let mut owner = healthy_lock()?;
        expire_base(&mut owner, now);
        if owner.pending.is_some()
            || owner.pending_hidden.is_some()
            || owner.active_hidden.is_some()
            || owner.closing_hidden.is_some()
            || network::mutation_pending(&owner)
        {
            return Err(VaultNativeStatus::Pending);
        }
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        let target_generation = owner.generation.wrapping_add(1);
        owner.pending = Some(PendingInstall {
            token: Zeroizing::new(token),
            opened_at: now,
            target_generation,
            staged: None,
        });
        Ok(VaultNativeToken { bytes: token })
    })
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(install) => VaultViewingInstallResult {
            status: VaultNativeStatus::Ok,
            install,
        },
        Err(status) => VaultViewingInstallResult::failure(status),
    }
}

/// # Safety
/// The protected payload must remain valid, readable, and unchanged for exactly
/// `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_viewing_install_prepare(
    install: VaultNativeToken,
    payload: *const u8,
    len: usize,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return VaultNativeStatus::InvalidInput;
        }
        {
            let now = Instant::now();
            let mut owner = match healthy_lock() {
                Ok(value) => value,
                Err(_) => return VaultNativeStatus::Internal,
            };
            if expire_base(&mut owner, now) {
                return VaultNativeStatus::Expired;
            }
            let Some(pending) = owner.pending.as_ref() else {
                return VaultNativeStatus::ViewingStale;
            };
            if *pending.token != install.bytes {
                return VaultNativeStatus::InvalidHandle;
            }
            if pending.staged.is_some() {
                return VaultNativeStatus::Pending;
            }
        }
        // SAFETY: The exact length was checked above, and the caller contract
        // keeps this payload valid and unchanged without concurrent mutation.
        let material =
            match vault_api::selected_material(unsafe { std::slice::from_raw_parts(payload, len) })
            {
                Ok(value) => value,
                Err(status) => return status,
            };
        let identity = match material.into_process_viewing_identity() {
            Ok(value) => Arc::new(value),
            Err(_) => return VaultNativeStatus::Internal,
        };
        stage_base_identity(install, identity, Instant::now())
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_viewing_install_commit(install: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let now = Instant::now();
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = healthy_lock()?;
        if expire_base(&mut owner, now) {
            return Err(VaultNativeStatus::Expired);
        }
        let Some(pending) = owner.pending.as_ref() else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if *pending.token != install.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if pending.target_generation != owner.generation.wrapping_add(1) {
            owner.pending = None;
            return Err(VaultNativeStatus::ViewingStale);
        }
        if pending.staged.is_none() {
            return Err(VaultNativeStatus::Pending);
        }
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        if matches!(session.state, SessionState::Round(_))
            || owner.accepted_round.is_some()
            || owner.closing_round.is_some()
        {
            return Err(VaultNativeStatus::Pending);
        }
        let pending = owner
            .pending
            .take()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        owner.generation = pending.target_generation;
        owner.base_ready = pending.staged;
        network::cache_installed(&mut owner);
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_viewing_install_cancel(install: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        let now = Instant::now();
        let mut owner = healthy_lock()?;
        if expire_base(&mut owner, now) {
            return Err(VaultNativeStatus::Expired);
        }
        match owner.pending.as_ref() {
            Some(value) if *value.token == install.bytes => {
                owner.pending = None;
                Ok(VaultNativeStatus::Ok)
            }
            Some(_) => Err(VaultNativeStatus::InvalidHandle),
            None => Err(VaultNativeStatus::ViewingStale),
        }
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_context_begin() -> VaultPassphraseContextBeginResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(|| {
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = healthy_lock()?;
        if owner.base_ready.is_none() {
            return Err(VaultNativeStatus::ViewingUnavailable);
        }
        if owner.pending.is_some()
            || owner.pending_hidden.is_some()
            || owner.active_hidden.is_some()
            || owner.closing_hidden.is_some()
        {
            return Err(VaultNativeStatus::Pending);
        }
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        if !session.is_idle() || owner.accepted_round.is_some() || owner.closing_round.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let target_generation = owner.generation.wrapping_add(1);
        owner.pending_hidden = Some(PendingHiddenContext {
            opened_at: Instant::now(),
            token: Zeroizing::new(token),
            target_generation,
            authorization: None,
            staged: None,
            other_staged: None,
        });
        Ok(VaultNativeToken { bytes: token })
    })
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(context) => VaultPassphraseContextBeginResult {
            status: VaultNativeStatus::Ok,
            context,
        },
        Err(status) => VaultPassphraseContextBeginResult::failure(status),
    }
}

fn parse_passphrase(bytes: Zeroizing<Vec<u8>>) -> Result<NativePassphrase, VaultNativeStatus> {
    NativePassphrase::from_utf8(bytes).map_err(|error| match error {
        VaultError::PassphraseLimit => VaultNativeStatus::ResourceLimit,
        VaultError::InvalidPassphraseEncoding => VaultNativeStatus::InvalidInput,
        _ => VaultNativeStatus::Internal,
    })
}

/// # Safety
/// Each nonempty input must remain valid, readable, and unchanged for its exact
/// length during this call, with no concurrent mutation. A zero-length input
/// may use a null pointer. The platform clears its mutable source buffers on
/// return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_passphrase_context_submit(
    context: VaultNativeToken,
    first: *const u8,
    first_len: usize,
    confirmation: *const u8,
    confirmation_len: usize,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if first_len > MAX_RAW_PASSPHRASE_BYTES || confirmation_len > MAX_RAW_PASSPHRASE_BYTES {
            return VaultNativeStatus::ResourceLimit;
        }
        if (first_len != 0 && first.is_null()) || (confirmation_len != 0 && confirmation.is_null())
        {
            return VaultNativeStatus::InvalidInput;
        }
        {
            let owner = match healthy_lock() {
                Ok(value) => value,
                Err(_) => return VaultNativeStatus::Internal,
            };
            let Some(pending) = owner.pending_hidden.as_ref() else {
                return VaultNativeStatus::ViewingStale;
            };
            if *pending.token != context.bytes {
                return VaultNativeStatus::InvalidHandle;
            }
            if pending.authorization.is_some() || pending.staged.is_some() {
                return VaultNativeStatus::Pending;
            }
        }
        let first = if first_len == 0 {
            Zeroizing::new(Vec::new())
        } else {
            // SAFETY: The nonzero length and non-null pointer were checked, and
            // the caller contract keeps this region valid and unchanged without
            // concurrent mutation.
            Zeroizing::new(unsafe { std::slice::from_raw_parts(first, first_len) }.to_vec())
        };
        let confirmation = if confirmation_len == 0 {
            Zeroizing::new(Vec::new())
        } else {
            // SAFETY: The nonzero length and non-null pointer were checked, and
            // the caller contract keeps this region valid and unchanged without
            // concurrent mutation.
            Zeroizing::new(
                unsafe { std::slice::from_raw_parts(confirmation, confirmation_len) }.to_vec(),
            )
        };
        let first = match parse_passphrase(first) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let confirmation = match parse_passphrase(confirmation) {
            Ok(value) => value,
            Err(status) => return status,
        };
        if !first.equivalent(&confirmation) {
            return VaultNativeStatus::PassphraseMismatch;
        }
        drop(confirmation);
        let authorization = Arc::new(HiddenAuthorization { passphrase: first });
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(_) => return VaultNativeStatus::Internal,
        };
        let Some(pending) = owner.pending_hidden.as_mut() else {
            return VaultNativeStatus::ViewingStale;
        };
        if *pending.token != context.bytes {
            return VaultNativeStatus::ViewingStale;
        }
        if pending.authorization.is_some() || pending.staged.is_some() {
            return VaultNativeStatus::Pending;
        }
        pending.authorization = Some(authorization);
        VaultNativeStatus::Ok
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

/// Consumes custody material before staging only its derived viewing identity.
/// # Safety
/// The protected payload must remain valid, readable, and unchanged for exactly
/// `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_passphrase_context_prepare(
    context: VaultNativeToken,
    payload: *const u8,
    len: usize,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return VaultNativeStatus::InvalidInput;
        }
        let (authorization, retained_base, target_generation, other_base) = {
            let owner = match healthy_lock() {
                Ok(value) => value,
                Err(_) => return VaultNativeStatus::Internal,
            };
            let Some(pending) = owner.pending_hidden.as_ref() else {
                return VaultNativeStatus::ViewingStale;
            };
            if *pending.token != context.bytes {
                return VaultNativeStatus::InvalidHandle;
            }
            if pending.staged.is_some() {
                return VaultNativeStatus::Pending;
            }
            let Some(authorization) = pending.authorization.as_ref() else {
                return VaultNativeStatus::Pending;
            };
            let Some(base) = owner.base_ready.as_ref() else {
                return VaultNativeStatus::ViewingUnavailable;
            };
            (
                Arc::clone(authorization),
                Arc::clone(base),
                pending.target_generation,
                network::other_cached_base(&owner),
            )
        };
        let identities = {
            // SAFETY: The exact length was checked above, and the caller
            // contract keeps this payload valid and unchanged without concurrent
            // mutation throughout both borrows in this call.
            let material = match vault_api::selected_material(unsafe {
                std::slice::from_raw_parts(payload, len)
            }) {
                Ok(value) => value,
                Err(status) => return status,
            };
            let fresh_base = match material.process_viewing_identity() {
                Ok(value) => value,
                Err(_) => return VaultNativeStatus::Internal,
            };
            if !fresh_base.matches(&retained_base) {
                return VaultNativeStatus::BindingMismatch;
            }
            let identity = match material
                .into_process_viewing_identity_with_passphrase(&authorization.passphrase)
            {
                Ok(value) => Arc::new(value),
                Err(_) => return VaultNativeStatus::Internal,
            };
            let other = if let Some((network, retained)) = other_base {
                // SAFETY: The same caller-owned payload remains valid and
                // unchanged without concurrent mutation for this second borrow.
                let material = match vault_api::material_for_network(
                    unsafe { std::slice::from_raw_parts(payload, len) },
                    network,
                ) {
                    Ok(value) => value,
                    Err(status) => return status,
                };
                let base = match material.process_viewing_identity() {
                    Ok(value) => value,
                    Err(_) => return VaultNativeStatus::Internal,
                };
                if !base.matches(&retained) {
                    return VaultNativeStatus::BindingMismatch;
                }
                match material
                    .into_process_viewing_identity_with_passphrase(&authorization.passphrase)
                {
                    Ok(value) => Some(Arc::new(value)),
                    Err(_) => return VaultNativeStatus::Internal,
                }
            } else {
                None
            };
            (identity, other)
        };
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(_) => return VaultNativeStatus::Internal,
        };
        let expected = owner.generation.wrapping_add(1);
        let Some(pending) = owner.pending_hidden.as_ref() else {
            return VaultNativeStatus::ViewingStale;
        };
        if *pending.token != context.bytes
            || pending.target_generation != expected
            || pending.target_generation != target_generation
            || pending
                .authorization
                .as_ref()
                .is_none_or(|current| !Arc::ptr_eq(current, &authorization))
        {
            return VaultNativeStatus::ViewingStale;
        }
        if owner
            .base_ready
            .as_ref()
            .is_none_or(|current| !Arc::ptr_eq(current, &retained_base))
        {
            return VaultNativeStatus::ViewingStale;
        }
        if pending.staged.is_some() {
            return VaultNativeStatus::Pending;
        }
        let pending = owner.pending_hidden.as_mut().expect("validated above");
        pending.staged = Some(identities.0);
        pending.other_staged = identities.1;
        VaultNativeStatus::Ok
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_context_commit(context: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = healthy_lock()?;
        let Some(pending) = owner.pending_hidden.as_ref() else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if *pending.token != context.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if pending.target_generation != owner.generation.wrapping_add(1) {
            owner.pending_hidden = None;
            return Err(VaultNativeStatus::ViewingStale);
        }
        if pending.authorization.is_none() || pending.staged.is_none() {
            return Err(VaultNativeStatus::Pending);
        }
        // Each prepare claim spans its protected material and derived seed.
        // Ready cannot be published until every prepare caller has retired.
        if pending
            .authorization
            .as_ref()
            .is_some_and(|authorization| Arc::strong_count(authorization) != 1)
        {
            return Err(VaultNativeStatus::Pending);
        }
        if owner.export_worker_claims != 0 {
            return Err(VaultNativeStatus::Pending);
        }
        if owner.base_ready.is_none() {
            owner.pending_hidden = None;
            return Err(VaultNativeStatus::ViewingUnavailable);
        }
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        if !session.is_idle() || owner.accepted_round.is_some() || owner.closing_round.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let pending = owner
            .pending_hidden
            .take()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        owner.generation = pending.target_generation;
        owner.active_hidden = Some(ActiveHiddenContext {
            token: pending.token,
            identity: pending.staged.ok_or(VaultNativeStatus::Pending)?,
            other_identity: pending.other_staged,
            authorization: pending.authorization.ok_or(VaultNativeStatus::Pending)?,
        });
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_context_cancel(context: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        let mut owner = healthy_lock()?;
        if let Some(closing) = owner.closing_hidden.as_ref() {
            if closing.kind != ClosingKind::ContextCancel || *closing.token != context.bytes {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            if closing.has_claims() {
                return Err(VaultNativeStatus::Pending);
            }
            owner.closing_hidden = None;
            return Ok(VaultNativeStatus::Ok);
        }
        match owner.pending_hidden.as_ref() {
            Some(value) if *value.token == context.bytes => {
                let pending = owner
                    .pending_hidden
                    .take()
                    .ok_or(VaultNativeStatus::ViewingStale)?;
                if pending
                    .authorization
                    .as_ref()
                    .is_some_and(|value| Arc::strong_count(value) != 1)
                {
                    owner.closing_hidden = Some(ClosingHiddenContext {
                        token: pending.token,
                        authorization: pending.authorization,
                        identity: pending.staged,
                        kind: ClosingKind::ContextCancel,
                        round_closing: None,
                    });
                    Err(VaultNativeStatus::Pending)
                } else {
                    Ok(VaultNativeStatus::Ok)
                }
            }
            Some(_) => Err(VaultNativeStatus::InvalidHandle),
            None => Err(VaultNativeStatus::ViewingStale),
        }
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_context_close_begin() -> VaultPassphraseContextCloseResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultPassphraseContextCloseResult::failure(VaultNativeStatus::Internal);
    }
    let result = catch_unwind(|| {
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = healthy_lock()?;
        let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        round_api::preflight_lifecycle_retirement(&owner, &session)?;
        if owner.closing_hidden.is_some() {
            let closing = owner.closing_hidden.as_mut().expect("checked above");
            if closing.kind != ClosingKind::ContextCancel {
                return Err(VaultNativeStatus::Pending);
            }
            let token = *closing.token;
            closing.kind = ClosingKind::ContextClose;
            let retirement = round_api::retire_for_lifecycle(&mut owner, &mut session)?;
            let expected = round_api::closing_identity(&owner);
            if let Some(closing) = owner.closing_hidden.as_mut() {
                closing.round_closing = expected;
            }
            if retirement.is_none() {
                session.state = SessionState::Idle;
            }
            drop(session);
            drop(owner);
            #[cfg(test)]
            round_api::pause_before_lifecycle_retirement_drop_for_test();
            drop(retirement);
            return Ok(VaultNativeToken { bytes: token });
        }
        let (token, authorization, identity, selected_changed) =
            if let Some(active) = owner.active_hidden.take() {
                (
                    active.token,
                    Some(active.authorization),
                    Some(active.identity),
                    true,
                )
            } else if let Some(pending) = owner.pending_hidden.take() {
                (pending.token, pending.authorization, pending.staged, false)
            } else {
                return Err(VaultNativeStatus::ViewingStale);
            };
        if selected_changed {
            owner.generation = owner.generation.wrapping_add(1);
        }
        let retirement = round_api::retire_for_lifecycle(&mut owner, &mut session)?;
        if retirement.is_none() {
            session.state = SessionState::Idle;
        }
        owner.closing_hidden = Some(ClosingHiddenContext {
            token,
            authorization,
            identity,
            kind: ClosingKind::ContextClose,
            round_closing: round_api::closing_identity(&owner),
        });
        let result = VaultNativeToken {
            bytes: *owner
                .closing_hidden
                .as_ref()
                .expect("installed above")
                .token,
        };
        drop(session);
        drop(owner);
        #[cfg(test)]
        round_api::pause_before_lifecycle_retirement_drop_for_test();
        drop(retirement);
        Ok(result)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(close) => VaultPassphraseContextCloseResult {
            status: VaultNativeStatus::Ok,
            close,
        },
        Err(status) => VaultPassphraseContextCloseResult::failure(status),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_context_close_commit(
    close: VaultNativeToken,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        let mut owner = healthy_lock()?;
        let Some(closing) = owner.closing_hidden.as_ref() else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if *closing.token != close.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if closing.kind != ClosingKind::ContextClose {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let expected = closing.round_closing;
        let scan_pending = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?
            .scan_worker
            .strong_count()
            != 0;
        if closing.has_claims()
            || scan_pending
            || owner.round_worker_claims != 0
            || !round_api::finish_lifecycle_retirement(&mut owner, expected)
        {
            return Err(VaultNativeStatus::Pending);
        }
        owner.closing_hidden = None;
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_viewing_invalidate() -> VaultNativeStatus {
    crate::wallet_api::invalidate_pending();
    invalidate_viewing(None)
}

fn invalidate_viewing(switch_epoch: Option<u64>) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = healthy_lock()?;
        let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        if let Some(epoch) = switch_epoch {
            if !owner.wallet_transition || owner.wallet_epoch != epoch {
                return Err(VaultNativeStatus::ViewingStale);
            }
        } else {
            owner.wallet_addition = None;
            owner.wallet = None;
            owner.wallet_identity = None;
            owner.wallet_epoch = owner
                .wallet_epoch
                .checked_add(1)
                .ok_or(VaultNativeStatus::Internal)?;
            owner.wallet_transition = false;
        }
        round_api::preflight_lifecycle_retirement(&owner, &session)?;
        network::invalidate_active(&mut owner);
        let changed = owner.pending.is_some()
            || owner.base_ready.is_some()
            || owner.pending_hidden.is_some()
            || owner.active_hidden.is_some();
        owner.pending = None;
        owner.base_ready = None;
        owner.wallet_identity = None;
        if let Some(pending) = owner.pending_hidden.take()
            && pending
                .authorization
                .as_ref()
                .is_some_and(|value| Arc::strong_count(value) != 1)
        {
            owner.closing_hidden = Some(ClosingHiddenContext {
                token: Zeroizing::new([0; HANDLE_BYTES]),
                authorization: pending.authorization,
                identity: pending.staged,
                kind: ClosingKind::FullInvalidation,
                round_closing: None,
            });
        }
        if let Some(active) = owner.active_hidden.take() {
            owner.closing_hidden = Some(ClosingHiddenContext {
                token: Zeroizing::new([0; HANDLE_BYTES]),
                authorization: Some(active.authorization),
                identity: Some(active.identity),
                kind: ClosingKind::FullInvalidation,
                round_closing: None,
            });
        }
        if let Some(closing) = owner.closing_hidden.as_mut() {
            closing.token.zeroize();
            closing.kind = ClosingKind::FullInvalidation;
        }
        if changed {
            owner.generation = owner.generation.wrapping_add(1);
        }
        let retirement = round_api::retire_for_lifecycle(&mut owner, &mut session)?;
        let expected = round_api::closing_identity(&owner);
        if let Some(closing) = owner.closing_hidden.as_mut() {
            closing.round_closing = expected;
        }
        if retirement.is_none() {
            session.state = SessionState::Idle;
        }
        let detached_round_payload = retirement.is_some();
        drop(session);
        drop(owner);
        #[cfg(test)]
        round_api::pause_before_lifecycle_retirement_drop_for_test();
        drop(retirement);
        #[cfg(test)]
        round_api::pause_before_lifecycle_final_fence_for_test();
        let mut owner = healthy_lock()?;
        let scan_pending = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?
            .scan_worker
            .strong_count()
            != 0;
        let pending = detached_round_payload
            || scan_pending
            || if switch_epoch.is_some() {
                // This exact switch may contain its own new-wallet ACK material;
                // only other workers belong to the outgoing drain.
                crate::wallet_api::other_workers_pending_for_switch()
            } else {
                crate::wallet_api::workers_pending()
            }
            || owner.wallet_worker.strong_count() != 0
            || owner.export_worker_claims != 0
            || owner.round_worker_claims != 0
            || !round_api::finish_lifecycle_retirement(&mut owner, expected);
        if pending {
            return Ok(VaultNativeStatus::Pending);
        }
        if owner
            .closing_hidden
            .as_ref()
            .is_some_and(ClosingHiddenContext::has_claims)
        {
            return Ok(VaultNativeStatus::Pending);
        }
        owner.closing_hidden = None;
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

pub mod wallet_selection;

#[unsafe(no_mangle)]
pub extern "C" fn vault_viewing_status() -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| match healthy_lock() {
        Ok(mut owner) => {
            expire_base(&mut owner, Instant::now());
            if selected_identity(&owner).is_some() {
                VaultNativeStatus::Ok
            } else if owner.pending.is_some() {
                VaultNativeStatus::Pending
            } else {
                VaultNativeStatus::ViewingUnavailable
            }
        }
        Err(_) => VaultNativeStatus::Internal,
    })
    .unwrap_or(VaultNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_context_status() -> VaultPassphraseContextStateResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| match healthy_lock() {
        Ok(owner) => {
            if owner.active_hidden.is_some() {
                VaultPassphraseContextStateResult {
                    status: VaultNativeStatus::Ok,
                    kind: 2,
                }
            } else if owner.pending_hidden.is_some() || owner.closing_hidden.is_some() {
                VaultPassphraseContextStateResult {
                    status: VaultNativeStatus::Pending,
                    kind: u32::from(owner.base_ready.is_some()),
                }
            } else if owner.base_ready.is_some() {
                VaultPassphraseContextStateResult {
                    status: VaultNativeStatus::Ok,
                    kind: 1,
                }
            } else {
                VaultPassphraseContextStateResult::failure(VaultNativeStatus::ViewingUnavailable)
            }
        }
        Err(_) => VaultPassphraseContextStateResult::failure(VaultNativeStatus::Internal),
    })
    .unwrap_or_else(|_| VaultPassphraseContextStateResult::failure(VaultNativeStatus::Internal))
}

#[cfg(test)]
pub(super) fn reset_for_test() {
    network::reset_network_for_test();
    let mut viewing = cleanup_lock();
    let retired = std::mem::take(&mut *viewing);
    drop(viewing);
    drop(retired);
    owner().clear_poison();
}

#[cfg(test)]
pub(super) fn inject_wallet_identity_for_test(identity: Arc<VaultProcessViewingIdentity>) {
    owner().lock().unwrap().wallet_identity = Some(identity);
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_core::native_vault::{BackupConfirmation, VaultDraft, WORD_COUNT};

    fn payload() -> Zeroizing<Vec<u8>> {
        let mut words = Zeroizing::new([0u16; WORD_COUNT]);
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet).unwrap();
        let answers = Zeroizing::new(draft.confirmation_positions().map(|i| words[i as usize]));
        Zeroizing::new(
            draft
                .confirm(answers.as_slice())
                .unwrap()
                .protected_payload()
                .unwrap()
                .to_vec(),
        )
    }

    #[test]
    fn poisoned_viewing_cleanup_releases_hidden_and_base_owners_and_keeps_poison() {
        for poisoned in ["viewing", "session", "draft"] {
            let _global = crate::global_c_abi_test_guard();
            let payload = payload();
            crate::install_viewing_for_test(&payload);
            open_hidden(
                &payload,
                b"public test passphrase",
                b"public test passphrase",
            );
            let (base, identity, authorization) = {
                let viewing = owner().lock().unwrap();
                let hidden = viewing.active_hidden.as_ref().unwrap();
                (
                    Arc::downgrade(viewing.base_ready.as_ref().unwrap()),
                    Arc::downgrade(&hidden.identity),
                    Arc::downgrade(&hidden.authorization),
                )
            };
            let draft = if poisoned == "draft" {
                vault_api::poison_with_draft_for_test()
            } else {
                let result = vault_api::vault_custody_create();
                assert_eq!(result.status, VaultNativeStatus::Ok);
                let panic = catch_unwind(|| {
                    if poisoned == "viewing" {
                        let _owner = owner().lock().unwrap();
                        panic!("test-only viewing poison");
                    } else {
                        let _owner = OWNER.get().unwrap().lock().unwrap();
                        panic!("test-only session poison");
                    }
                });
                assert!(panic.is_err());
                result.lease
            };
            // These are terminal cleanup entry points, not normal recovery.
            let status = match poisoned {
                "viewing" => vault_viewing_invalidate(),
                "session" => vault_passphrase_context_close_begin().status,
                _ => vault_api::vault_custody_abort(draft),
            };
            assert_eq!(status, VaultNativeStatus::Internal);
            assert_eq!(base.strong_count(), 0);
            assert_eq!(identity.strong_count(), 0);
            assert_eq!(authorization.strong_count(), 0);
            vault_api::assert_draft_empty_for_test();
            assert!(crate::ensure_custody_healthy().is_err());
            assert_eq!(
                crate::vault_spend_scan_begin().status,
                VaultNativeStatus::Internal
            );
            assert_eq!(
                crate::vault_custody_begin_review_scan().status,
                VaultNativeStatus::Internal
            );
            assert_eq!(
                crate::vault_native_begin(crate::VaultNativeBinding {
                    handle: draft,
                    request_digest: [0; 32],
                    review_hash: [0; 32],
                    effect_hash: [0; 32]
                })
                .status,
                VaultNativeStatus::Internal
            );
            assert_eq!(
                crate::vault_native_status(draft),
                VaultNativeStatus::Internal
            );
        }
    }

    #[test]
    fn poisoned_worker_drops_release_claims_before_drain_accounting() {
        let _global = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(&payload);
        open_hidden(
            &payload,
            b"public test passphrase",
            b"public test passphrase",
        );
        let (claim, authorization, identity) = {
            let mut viewing = owner().lock().unwrap();
            let hidden = viewing.active_hidden.as_ref().unwrap();
            let weak_auth = Arc::downgrade(&hidden.authorization);
            let weak_identity = Arc::downgrade(&hidden.identity);
            let claim = selected_authorization_claim(&viewing, viewing.generation).unwrap();
            let worker =
                round_api::arm_worker_for_test(&mut viewing, claim.identity_arc(), Some(claim));
            (worker, weak_auth, weak_identity)
        };
        assert!(
            catch_unwind(|| {
                let _owner = owner().lock().unwrap();
                panic!("test-only worker drain poison");
            })
            .is_err()
        );
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Internal);
        assert_eq!(cleanup_lock().round_worker_claims, 1);
        assert!(authorization.strong_count() > 0);
        drop(claim);
        assert_eq!(cleanup_lock().round_worker_claims, 0);
        assert_eq!(authorization.strong_count(), 0);
        assert_eq!(identity.strong_count(), 0);
        assert!(is_poisoned());
    }

    #[test]
    fn poisoned_export_drop_releases_identity_before_accounting() {
        let _global = crate::global_c_abi_test_guard();
        crate::install_viewing_for_test(&payload());
        let snapshot = snapshot().unwrap();
        let identity = Arc::downgrade(&snapshot.identity);
        let claim = SelectedExportClaim {
            viewing: Some(SelectedDisclosureClaim {
                wallet_start_height: None,
                snapshot,
                network: selected_network(),
                activation_epoch: network::activation_epoch(),
            }),
        };
        owner().lock().unwrap().export_worker_claims = 1;
        assert!(
            catch_unwind(|| {
                let _owner = owner().lock().unwrap();
                panic!("test-only export drain poison");
            })
            .is_err()
        );
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Internal);
        assert_eq!(cleanup_lock().export_worker_claims, 1);
        assert_eq!(identity.strong_count(), 1);
        drop(claim);
        assert_eq!(cleanup_lock().export_worker_claims, 0);
        assert_eq!(identity.strong_count(), 0);
        assert!(is_poisoned());
    }

    #[test]
    fn poisoned_draft_refuses_new_hidden_identity_before_cleanup() {
        let _global = crate::global_c_abi_test_guard();
        crate::install_viewing_for_test(&payload());
        vault_api::poison_with_draft_for_test();
        assert_eq!(
            vault_passphrase_context_begin().status,
            VaultNativeStatus::Internal
        );
    }

    #[test]
    fn poisoned_draft_refuses_base_identity_reinstallation_after_cleanup() {
        let _global = crate::global_c_abi_test_guard();
        crate::install_viewing_for_test(&payload());
        let draft = vault_api::poison_with_draft_for_test();
        assert_eq!(
            vault_api::vault_custody_abort(draft),
            VaultNativeStatus::Internal
        );
        assert_eq!(
            vault_viewing_install_begin().status,
            VaultNativeStatus::Internal
        );
    }

    #[test]
    fn poisoned_spend_abort_erases_attached_hidden_identity_and_draft() {
        let _global = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(&payload);
        open_hidden(
            &payload,
            b"public test passphrase",
            b"public test passphrase",
        );
        let (identity, authorization) = {
            let viewing = owner().lock().unwrap();
            let hidden = viewing.active_hidden.as_ref().unwrap();
            (
                Arc::downgrade(&hidden.identity),
                Arc::downgrade(&hidden.authorization),
            )
        };
        let token = vault_api::poison_with_draft_for_test();
        assert_eq!(crate::vault_spend_abort(token), VaultNativeStatus::Internal);
        assert_eq!(identity.strong_count(), 0);
        assert_eq!(authorization.strong_count(), 0);
        vault_api::assert_draft_empty_for_test();
    }

    fn random_payload() -> Zeroizing<Vec<u8>> {
        let mut draft = VaultDraft::generate_for_network(NetworkId::Mainnet).unwrap();
        let words = draft.word_indices().unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .iter()
                .map(|position| words[*position as usize])
                .collect::<Vec<_>>(),
        );
        assert_eq!(
            draft.check_confirmation(answers.as_slice()).unwrap(),
            BackupConfirmation::Matched {
                attempts_remaining: 2,
            }
        );
        Zeroizing::new(
            draft
                .confirm(answers.as_slice())
                .unwrap()
                .protected_payload()
                .unwrap()
                .to_vec(),
        )
    }

    fn submit(context: VaultNativeToken, first: &[u8], second: &[u8]) -> VaultNativeStatus {
        // SAFETY: Test slices remain readable for this call.
        unsafe {
            vault_passphrase_context_submit(
                context,
                first.as_ptr(),
                first.len(),
                second.as_ptr(),
                second.len(),
            )
        }
    }

    #[test]
    fn expired_passphrase_scope_retires_authorization_before_a_protected_read() {
        let _serial = crate::global_c_abi_test_guard();
        reset_for_test();
        let payload = payload();
        crate::install_viewing_for_test(&payload);
        let begun = vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(
            submit(begun.context, b"public fixture", b"public fixture"),
            VaultNativeStatus::Ok
        );
        {
            let mut owner = healthy_lock().unwrap();
            owner.pending_hidden.as_mut().unwrap().opened_at = Instant::now() - INSTALL_TIMEOUT;
        }
        let owner = healthy_lock().unwrap();
        assert!(owner.pending_hidden.is_none());
        assert!(owner.base_ready.is_some());
        drop(owner);
        assert_eq!(
            submit(begun.context, b"a", b"a"),
            VaultNativeStatus::ViewingStale
        );
        reset_for_test();
    }

    fn open_hidden(payload: &[u8], first: &[u8], second: &[u8]) -> VaultNativeToken {
        let begun = vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(submit(begun.context, first, second), VaultNativeStatus::Ok);
        // SAFETY: Test payload remains readable for this call.
        assert_eq!(
            unsafe {
                vault_custody_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Ok
        );
        begun.context
    }

    // Observe selection under the mutex without constructing an admitted snapshot.
    fn assert_pending_base_selection(base: &ViewingSnapshot) -> u64 {
        assert_eq!(snapshot().err(), Some(VaultNativeStatus::Pending));
        let owner = owner().lock().unwrap();
        assert_eq!(selected_origin(&owner), Some(SelectedOrigin::Base));
        assert!(owner.base_ready.as_deref().unwrap().matches(&base.identity));
        owner.generation
    }

    #[test]
    fn base_prepare_cancel_commit_and_invalidate_never_publish_stale_data() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        let first = vault_viewing_install_begin();
        assert_eq!(first.status, VaultNativeStatus::Ok);
        assert_eq!(snapshot().err(), Some(VaultNativeStatus::Pending));
        {
            let owner = owner().lock().unwrap();
            assert!(owner.base_ready.is_none());
            assert!(owner.active_hidden.is_none());
        }
        assert_eq!(
            unsafe {
                vault_custody_viewing_install_prepare(
                    first.install,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(snapshot().err(), Some(VaultNativeStatus::Pending));
        {
            let owner = owner().lock().unwrap();
            assert!(owner.base_ready.is_none());
            assert!(owner.active_hidden.is_none());
        }
        assert_eq!(
            vault_viewing_install_cancel(first.install),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_viewing_install_commit(first.install),
            VaultNativeStatus::ViewingStale
        );
        crate::install_viewing_for_test(payload.as_slice());
        let ready = snapshot().unwrap();
        assert_ne!(ready.generation, 0);
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
        assert_eq!(
            vault_viewing_status(),
            VaultNativeStatus::ViewingUnavailable
        );
        assert!(!with_publication_fence(ready.generation, |_owner, current| current).unwrap());
    }

    #[test]
    fn late_base_prepare_cannot_clear_or_stage_a_replacement_install() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        let first = vault_viewing_install_begin();
        assert_eq!(first.status, VaultNativeStatus::Ok);
        let stale_identity = Arc::new(
            vault_api::selected_material(payload.as_slice())
                .unwrap()
                .into_process_viewing_identity()
                .unwrap(),
        );
        assert_eq!(
            vault_viewing_install_cancel(first.install),
            VaultNativeStatus::Ok
        );
        let replacement = vault_viewing_install_begin();
        assert_eq!(replacement.status, VaultNativeStatus::Ok);

        assert_eq!(
            stage_base_identity(first.install, stale_identity, Instant::now()),
            VaultNativeStatus::ViewingStale
        );
        {
            let owner = owner().lock().unwrap();
            let pending = owner.pending.as_ref().unwrap();
            assert_eq!(*pending.token, replacement.install.bytes);
            assert!(pending.staged.is_none());
        }
        assert_eq!(
            unsafe {
                vault_custody_viewing_install_prepare(
                    replacement.install,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_viewing_install_commit(replacement.install),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn account_disclosure_does_not_borrow_hidden_spending_authorization() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(&payload);
        open_hidden(&payload, b"hidden", b"hidden");
        let owners = || {
            let viewing = owner().lock().unwrap();
            Arc::strong_count(&viewing.active_hidden.as_ref().unwrap().authorization)
        };
        assert_eq!(owners(), 1);
        let intent = [0x79; 32];
        let begun = unsafe { crate::vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(owners(), 1);
        let result = crate::vault_custody_export_finish(begun.lease);
        assert_eq!(result.status, VaultNativeStatus::Ok);
        unsafe { crate::vault_mobile_free(result.response) };
        assert_eq!(owners(), 1);
    }

    #[test]
    fn hidden_failure_results_zero_every_field() {
        let _guard = crate::global_c_abi_test_guard();
        let begun = vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::ViewingUnavailable);
        assert_eq!(begun.context.bytes, [0; HANDLE_BYTES]);
        let close = vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::ViewingStale);
        assert_eq!(close.close.bytes, [0; HANDLE_BYTES]);
        let status = vault_passphrase_context_status();
        assert_eq!(status.status, VaultNativeStatus::ViewingUnavailable);
        assert_eq!(status.kind, 0);
    }

    #[test]
    fn hidden_normalizes_retries_and_publishes_only_after_commit() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let base = snapshot().unwrap();
        let begun = vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let original_context = begun.context.bytes;
        assert_eq!(assert_pending_base_selection(&base), base.generation);
        assert_eq!(
            submit(begun.context, b"Cafe\xcc\x81", b"typo"),
            VaultNativeStatus::PassphraseMismatch
        );
        assert_eq!(
            *owner()
                .lock()
                .unwrap()
                .pending_hidden
                .as_ref()
                .unwrap()
                .token,
            original_context
        );
        assert_eq!(
            submit(begun.context, "Café".as_bytes(), b"Cafe\xcc\x81"),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            *owner()
                .lock()
                .unwrap()
                .pending_hidden
                .as_ref()
                .unwrap()
                .token,
            original_context
        );
        assert_eq!(
            unsafe {
                vault_custody_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(assert_pending_base_selection(&base), base.generation);
        assert_eq!(
            vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Ok
        );
        let hidden = snapshot().unwrap();
        assert_ne!(hidden.generation, base.generation);
        assert!(!hidden.identity.matches(&base.identity));
        let state = vault_passphrase_context_status();
        assert_eq!((state.status, state.kind), (VaultNativeStatus::Ok, 2));
    }

    #[test]
    fn hidden_input_failures_are_atomic_and_tokens_are_exact() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let begun = vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(
            submit(begun.context, &[0xff], &[0xff]),
            VaultNativeStatus::InvalidInput
        );
        assert_eq!(
            submit(begun.context, &vec![b'a'; 257], &vec![b'a'; 257]),
            VaultNativeStatus::ResourceLimit
        );
        let raw_exact = vec![b'a'; 256];
        assert_eq!(
            submit(begun.context, &raw_exact, &raw_exact),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_cancel(begun.context),
            VaultNativeStatus::Ok
        );

        let begun = vault_passphrase_context_begin();
        let over = format!("{}ab", "\u{fdfa}".repeat(31));
        assert_eq!(
            submit(begun.context, over.as_bytes(), over.as_bytes()),
            VaultNativeStatus::ResourceLimit
        );
        let exact = format!("{}a", "\u{fdfa}".repeat(31));
        assert_eq!(
            submit(begun.context, exact.as_bytes(), exact.as_bytes()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_cancel(VaultNativeToken { bytes: [7; 32] }),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_passphrase_context_cancel(begun.context),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::ViewingStale
        );
    }

    #[test]
    fn hidden_prepare_rejects_a_different_valid_base_record() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let base = snapshot().unwrap();
        let begun = vault_passphrase_context_begin();
        assert_eq!(
            submit(begun.context, b"hidden", b"hidden"),
            VaultNativeStatus::Ok
        );
        let other = random_payload();
        assert_eq!(
            unsafe {
                vault_custody_passphrase_context_prepare(begun.context, other.as_ptr(), other.len())
            },
            VaultNativeStatus::BindingMismatch
        );
        assert_eq!(assert_pending_base_selection(&base), base.generation);
        assert_eq!(
            vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Pending
        );
        assert_eq!(
            vault_passphrase_context_cancel(begun.context),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn hidden_ready_waits_for_every_prepare_claim_to_retire() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let base = snapshot().unwrap();
        assert_ne!(base.generation, 0);
        let begun = vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(
            submit(begun.context, b"hidden", b"hidden"),
            VaultNativeStatus::Ok
        );
        // Model a second accepted prepare holding its claim outside the lock.
        // This is deterministic state/Arc coverage, not a thread-barrier test.
        let second_prepare_claim = {
            let owner = owner().lock().unwrap();
            Arc::clone(
                owner
                    .pending_hidden
                    .as_ref()
                    .unwrap()
                    .authorization
                    .as_ref()
                    .unwrap(),
            )
        };
        assert_eq!(
            unsafe {
                vault_custody_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Pending
        );
        assert_eq!(assert_pending_base_selection(&base), base.generation);
        {
            let owner = owner().lock().unwrap();
            let pending = owner.pending_hidden.as_ref().unwrap();
            assert_eq!(*pending.token, begun.context.bytes);
            assert!(pending.staged.is_some());
        }
        drop(second_prepare_claim);
        assert_eq!(
            vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Ok
        );
        let ready = snapshot().unwrap();
        assert_ne!(ready.generation, base.generation);
        assert!(!ready.identity.matches(&base.identity));
        assert_eq!(vault_passphrase_context_status().kind, 2);
        drop(ready);
        let close = vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn ordinary_hidden_snapshot_must_drain_before_close_or_invalidation() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let base = snapshot().unwrap();
        open_hidden(payload.as_slice(), b"hidden", b"hidden");
        let held_snapshot = snapshot().unwrap();
        assert_ne!(held_snapshot.generation, 0);
        let close = vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_pending_base_selection(&base);
        assert!(
            !with_publication_fence(held_snapshot.generation, |_owner, current| current).unwrap()
        );
        assert_eq!(
            vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Pending
        );
        drop(held_snapshot);
        assert_eq!(
            vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );

        open_hidden(payload.as_slice(), b"hidden", b"hidden");
        let held_snapshot = snapshot().unwrap();
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Pending);
        assert_eq!(
            vault_viewing_status(),
            VaultNativeStatus::ViewingUnavailable
        );
        assert!(
            !with_publication_fence(held_snapshot.generation, |_owner, current| current).unwrap()
        );
        drop(held_snapshot);
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
    }

    #[test]
    fn pending_cancel_preserves_base_request_but_global_close_cancels_it() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let pending = vault_passphrase_context_begin();
        assert_eq!(pending.status, VaultNativeStatus::Ok);
        let address = crate::vault_address_scan_begin();
        assert_eq!(address.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_cancel(pending.context),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_native_cancel_handle(address.lease),
            VaultNativeStatus::Ok
        );

        let pending = vault_passphrase_context_begin();
        assert_eq!(pending.status, VaultNativeStatus::Ok);
        let address = crate::vault_address_scan_begin();
        assert_eq!(address.status, VaultNativeStatus::Ok);
        let close = vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_native_cancel_handle(address.lease),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_viewing_status(), VaultNativeStatus::Ok);
    }

    #[test]
    fn base_request_may_start_while_opening_but_hidden_commit_keeps_its_token() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let begun = vault_passphrase_context_begin();
        assert_eq!(
            submit(begun.context, b"hidden", b"hidden"),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                vault_custody_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        let address = crate::vault_address_scan_begin();
        assert_eq!(address.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Pending
        );
        assert_eq!(
            crate::vault_native_cancel_handle(address.lease),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn pending_prepare_claim_must_drain_before_explicit_cancel_or_invalidation_complete() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());

        let begun = vault_passphrase_context_begin();
        assert_eq!(
            submit(begun.context, b"hidden", b"hidden"),
            VaultNativeStatus::Ok
        );
        let prepare_claim = {
            let owner = owner().lock().unwrap();
            Arc::clone(
                owner
                    .pending_hidden
                    .as_ref()
                    .unwrap()
                    .authorization
                    .as_ref()
                    .unwrap(),
            )
        };
        assert_eq!(
            vault_passphrase_context_cancel(begun.context),
            VaultNativeStatus::Pending
        );
        assert_eq!(
            unsafe {
                vault_custody_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::ViewingStale
        );
        drop(prepare_claim);
        assert_eq!(
            vault_passphrase_context_cancel(begun.context),
            VaultNativeStatus::Ok
        );

        let closing = vault_passphrase_context_begin();
        assert_eq!(
            submit(closing.context, b"hidden", b"hidden"),
            VaultNativeStatus::Ok
        );
        let prepare_claim = {
            let owner = owner().lock().unwrap();
            let pending = owner.pending_hidden.as_ref().unwrap();
            Arc::clone(pending.authorization.as_ref().unwrap())
        };
        assert_eq!(
            vault_passphrase_context_cancel(closing.context),
            VaultNativeStatus::Pending
        );
        let close = vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_cancel(closing.context),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Pending
        );
        drop(prepare_claim);
        assert_eq!(
            vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
        assert_eq!(vault_passphrase_context_status().kind, 1);

        let invalidated = vault_passphrase_context_begin();
        assert_eq!(
            submit(invalidated.context, b"hidden", b"hidden"),
            VaultNativeStatus::Ok
        );
        let prepare_claim = {
            let owner = owner().lock().unwrap();
            Arc::clone(
                owner
                    .pending_hidden
                    .as_ref()
                    .unwrap()
                    .authorization
                    .as_ref()
                    .unwrap(),
            )
        };
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Pending);
        drop(prepare_claim);
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
    }

    #[test]
    fn close_restores_base_before_claim_drain_and_fences_stale_publication() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let base = snapshot().unwrap();
        let context = open_hidden(payload.as_slice(), b"hidden", b"hidden");
        let hidden = snapshot().unwrap();
        let claim = authorization_claim(hidden.generation).unwrap();
        assert!(claim.passphrase().is_some());
        assert!(claim.matches_identity(&hidden.identity));
        let address = crate::vault_address_scan_begin();
        assert_eq!(address.status, VaultNativeStatus::Ok);
        let closing = vault_passphrase_context_close_begin();
        assert_eq!(closing.status, VaultNativeStatus::Ok);
        assert_eq!(closing.close.bytes, context.bytes);
        assert_eq!(
            crate::vault_native_cancel_handle(address.lease),
            VaultNativeStatus::InvalidHandle
        );
        assert_ne!(assert_pending_base_selection(&base), hidden.generation);
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Pending
        );
        assert!(!with_publication_fence(hidden.generation, |_owner, current| current).unwrap());
        drop(claim);
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Pending
        );
        drop(hidden);
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Ok
        );
        let state = vault_passphrase_context_status();
        assert_eq!((state.status, state.kind), (VaultNativeStatus::Ok, 1));

        let replacement = vault_passphrase_context_begin();
        assert_eq!(replacement.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::ViewingStale
        );
        assert_eq!(
            vault_passphrase_context_cancel(context),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_passphrase_context_commit(context),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(
            vault_passphrase_context_cancel(replacement.context),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn full_invalidation_waits_for_claim_drain() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        open_hidden(payload.as_slice(), b"hidden", b"hidden");
        let claim = authorization_claim(snapshot().unwrap().generation).unwrap();
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Pending);
        assert_eq!(
            vault_viewing_status(),
            VaultNativeStatus::ViewingUnavailable
        );
        drop(claim);
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
    }
}
