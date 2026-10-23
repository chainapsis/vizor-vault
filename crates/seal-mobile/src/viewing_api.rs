//! Process-lived base and ephemeral passphrase viewing identities.

use super::*;
use seal_core::{
    native_vault::{PAYLOAD_BYTES, VaultError, VaultProcessViewingIdentity},
    passphrase::{MAX_RAW_PASSPHRASE_BYTES, NativePassphrase},
};
use std::sync::Arc;

pub(super) mod network;

const INSTALL_TIMEOUT: Duration = Duration::from_secs(120);
static VIEWING: OnceLock<Mutex<ViewingOwner>> = OnceLock::new();

#[repr(C)]
pub struct SealViewingInstallResult {
    pub status: SealNativeStatus,
    pub install: SealNativeToken,
}

#[repr(C)]
pub struct SealPassphraseContextBeginResult {
    pub status: SealNativeStatus,
    pub context: SealNativeToken,
}

#[repr(C)]
pub struct SealPassphraseContextCloseResult {
    pub status: SealNativeStatus,
    pub close: SealNativeToken,
}

#[repr(C)]
pub struct SealPassphraseContextStateResult {
    pub status: SealNativeStatus,
    /// Zero unavailable, one base, two passphrase-derived.
    pub kind: u32,
}

fn zero_token() -> SealNativeToken {
    SealNativeToken {
        bytes: [0; HANDLE_BYTES],
    }
}

impl SealViewingInstallResult {
    fn failure(status: SealNativeStatus) -> Self {
        Self {
            status,
            install: zero_token(),
        }
    }
}

impl SealPassphraseContextBeginResult {
    fn failure(status: SealNativeStatus) -> Self {
        Self {
            status,
            context: zero_token(),
        }
    }
}

impl SealPassphraseContextCloseResult {
    fn failure(status: SealNativeStatus) -> Self {
        Self {
            status,
            close: zero_token(),
        }
    }
}

impl SealPassphraseContextStateResult {
    fn failure(status: SealNativeStatus) -> Self {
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
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Instant,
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
    snapshot: ViewingSnapshot,
    network: NetworkId,
    activation_epoch: u64,
}

impl SelectedDisclosureClaim {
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
        if let Ok(mut owner) = owner().lock() {
            owner.export_worker_claims = owner.export_worker_claims.saturating_sub(1);
        }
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

fn expire_hidden(owner: &mut ViewingOwner, now: Instant) -> bool {
    if owner
        .pending_hidden
        .as_ref()
        .is_some_and(|value| now.saturating_duration_since(value.opened_at) >= INSTALL_TIMEOUT)
    {
        let pending = owner.pending_hidden.take().expect("checked above");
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
        }
        true
    } else {
        false
    }
}

pub(super) fn selected_identity(owner: &ViewingOwner) -> Option<Arc<VaultProcessViewingIdentity>> {
    owner
        .active_hidden
        .as_ref()
        .map(|value| Arc::clone(&value.identity))
        .or_else(|| owner.base_ready.as_ref().map(Arc::clone))
}

pub(super) fn selection_mutation_pending(owner: &ViewingOwner) -> bool {
    owner.pending.is_some()
        || owner.pending_hidden.is_some()
        || owner.closing_hidden.is_some()
        || network::mutation_pending(owner)
}

pub(super) fn snapshot() -> Result<ViewingSnapshot, SealNativeStatus> {
    let owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    if network::mutation_pending(&owner) {
        return Err(SealNativeStatus::Pending);
    }
    Ok(ViewingSnapshot {
        generation: owner.generation,
        identity: selected_identity(&owner).ok_or(SealNativeStatus::ViewingUnavailable)?,
    })
}

pub(super) fn selected_authorization_claim(
    owner: &ViewingOwner,
    generation: u64,
) -> Result<SelectedAuthorizationClaim, SealNativeStatus> {
    if network::mutation_pending(owner) {
        return Err(SealNativeStatus::Pending);
    }
    #[cfg(test)]
    if generation == 0 {
        return Ok(SelectedAuthorizationClaim::LegacyTest);
    }
    if owner.generation != generation {
        return Err(SealNativeStatus::ViewingStale);
    }
    Ok(match owner.active_hidden.as_ref() {
        Some(hidden) => SelectedAuthorizationClaim::Passphrase {
            generation,
            base_identity: owner
                .base_ready
                .as_ref()
                .cloned()
                .ok_or(SealNativeStatus::ViewingUnavailable)?,
            identity: Arc::clone(&hidden.identity),
            authorization: Arc::clone(&hidden.authorization),
        },
        None => SelectedAuthorizationClaim::Base {
            generation,
            identity: owner
                .base_ready
                .as_ref()
                .cloned()
                .ok_or(SealNativeStatus::ViewingUnavailable)?,
        },
    })
}

#[cfg(test)]
fn authorization_claim(generation: u64) -> Result<SelectedAuthorizationClaim, SealNativeStatus> {
    let owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    selected_authorization_claim(&owner, generation)
}

/// Captures the selected public identity without borrowing hidden credentials.
pub(super) fn begin_selected_disclosure<T>(
    begin: impl FnOnce(&mut SessionOwner, SelectedDisclosureClaim) -> T,
) -> Result<T, SealNativeStatus> {
    let viewing = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    if selection_mutation_pending(&viewing) {
        return Err(SealNativeStatus::Pending);
    }
    let identity = selected_identity(&viewing).ok_or(SealNativeStatus::ViewingUnavailable)?;
    let claim = SelectedDisclosureClaim {
        snapshot: ViewingSnapshot {
            generation: viewing.generation,
            identity,
        },
        network: crate::selected_network(),
        activation_epoch: network::activation_epoch(),
    };
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let mut session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
    Ok(begin(&mut session, claim))
}

/// Atomically transfers the disclosure into a counted worker. Full invalidation
/// and hidden closure wait until its public viewing data has drained.
pub(super) fn take_selected_export_viewing<T>(
    take: impl FnOnce(&mut SessionOwner) -> Result<(SelectedDisclosureClaim, T), SealNativeStatus>,
) -> Result<(SelectedExportClaim, T), SealNativeStatus> {
    let mut viewing = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let mut session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
    if viewing.export_worker_claims == usize::MAX {
        return Err(SealNativeStatus::ResourceLimit);
    }
    let (claim, value) = take(&mut session)?;
    if !claim.is_current(&viewing) {
        session.state = SessionState::Idle;
        return Err(SealNativeStatus::ViewingStale);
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
) -> Result<T, SealNativeStatus> {
    let viewing = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    let current = claim.is_current(&viewing);
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let mut session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
    Ok(publish(&mut session, current))
}

/// The only nested lock order is ViewingOwner then SessionOwner. Validation
/// and signing happen outside this short fence.
pub(super) fn with_publication_fence<T>(
    generation: u64,
    f: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, SealNativeStatus> {
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    with_publication_fence_for(session, generation, f)
}

pub(super) fn with_publication_fence_for<T>(
    session: &Mutex<SessionOwner>,
    generation: u64,
    f: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, SealNativeStatus> {
    let viewing = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    let current = (selected_identity(&viewing).is_some()
        && viewing.generation == generation
        && viewing.accepted_round.is_none()
        && viewing.closing_round.is_none())
        || cfg!(test) && generation == 0;
    let mut session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
    Ok(f(&mut session, current))
}

/// Address verification is read-only and carries no signing authority. It
/// retains the selected-generation fence without inheriting the active
/// logical signing owner's admission exclusion.
pub(super) fn with_address_publication_fence<T>(
    generation: u64,
    f: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, SealNativeStatus> {
    let viewing = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    let current = (selected_identity(&viewing).is_some() && viewing.generation == generation)
        || cfg!(test) && generation == 0;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
    Ok(f(&mut session, current))
}

/// Acquires the exact selected authorization and moves the matching request
/// phase while holding the one permitted `ViewingOwner -> SessionOwner` lock
/// order. The returned claim keeps a hidden passphrase alive until its caller
/// has completed the final publication attempt.
pub(super) fn take_selected_authorization<T>(
    generation: u64,
    take: impl FnOnce(&mut SessionOwner) -> T,
) -> Result<(SelectedAuthorizationClaim, T), SealNativeStatus> {
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    take_selected_authorization_for(session, generation, take)
}

pub(super) fn take_selected_authorization_for<T>(
    session: &Mutex<SessionOwner>,
    generation: u64,
    take: impl FnOnce(&mut SessionOwner) -> T,
) -> Result<(SelectedAuthorizationClaim, T), SealNativeStatus> {
    let viewing = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    if viewing.accepted_round.is_some() || viewing.closing_round.is_some() {
        return Err(SealNativeStatus::Pending);
    }
    let claim = selected_authorization_claim(&viewing, generation)?;
    let mut session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
    let value = take(&mut session);
    Ok((claim, value))
}

/// Checks the exact selected generation, full identity, and hidden
/// authorization before crypto begins. Signing still happens outside locks;
/// the publication fence repeats the same check afterwards.
pub(super) fn selected_authorization_is_current(
    claim: &SelectedAuthorizationClaim,
) -> Result<bool, SealNativeStatus> {
    let owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    Ok(claim.is_current(&owner))
}

pub(super) fn publish_selected_authorization<T>(
    claim: &SelectedAuthorizationClaim,
    publish: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, SealNativeStatus> {
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    publish_selected_authorization_for(session, claim, publish)
}

pub(super) fn publish_selected_authorization_for<T>(
    session: &Mutex<SessionOwner>,
    claim: &SelectedAuthorizationClaim,
    publish: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, SealNativeStatus> {
    let viewing = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    let current = claim.is_current(&viewing);
    let mut session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
    Ok(publish(&mut session, current))
}

fn stage_base_identity(
    install: SealNativeToken,
    identity: Arc<VaultProcessViewingIdentity>,
    now: Instant,
) -> SealNativeStatus {
    let mut owner = match owner().lock() {
        Ok(value) => value,
        Err(_) => return SealNativeStatus::Internal,
    };
    if expire_base(&mut owner, now) {
        return SealNativeStatus::Expired;
    }
    let expected = owner.generation.wrapping_add(1);
    let Some(pending) = owner.pending.as_mut() else {
        return SealNativeStatus::ViewingStale;
    };
    if *pending.token != install.bytes {
        return SealNativeStatus::ViewingStale;
    }
    if pending.target_generation != expected {
        owner.pending = None;
        return SealNativeStatus::ViewingStale;
    }
    pending.staged = Some(identity);
    SealNativeStatus::Ok
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_viewing_install_begin() -> SealViewingInstallResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(|| {
        let now = Instant::now();
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        expire_base(&mut owner, now);
        expire_hidden(&mut owner, now);
        if owner.pending.is_some()
            || owner.pending_hidden.is_some()
            || owner.active_hidden.is_some()
            || owner.closing_hidden.is_some()
            || network::mutation_pending(&owner)
        {
            return Err(SealNativeStatus::Pending);
        }
        let token = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
        let target_generation = owner.generation.wrapping_add(1);
        owner.pending = Some(PendingInstall {
            token: Zeroizing::new(token),
            opened_at: now,
            target_generation,
            staged: None,
        });
        Ok(SealNativeToken { bytes: token })
    })
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(install) => SealViewingInstallResult {
            status: SealNativeStatus::Ok,
            install,
        },
        Err(status) => SealViewingInstallResult::failure(status),
    }
}

/// # Safety
/// The protected payload must remain valid, readable, and unchanged for exactly
/// `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_viewing_install_prepare(
    install: SealNativeToken,
    payload: *const u8,
    len: usize,
) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return SealNativeStatus::InvalidInput;
        }
        {
            let now = Instant::now();
            let mut owner = match owner().lock() {
                Ok(value) => value,
                Err(_) => return SealNativeStatus::Internal,
            };
            if expire_base(&mut owner, now) {
                return SealNativeStatus::Expired;
            }
            let Some(pending) = owner.pending.as_ref() else {
                return SealNativeStatus::ViewingStale;
            };
            if *pending.token != install.bytes {
                return SealNativeStatus::InvalidHandle;
            }
            if pending.staged.is_some() {
                return SealNativeStatus::Pending;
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
            Err(_) => return SealNativeStatus::Internal,
        };
        stage_base_identity(install, identity, Instant::now())
    }))
    .unwrap_or(SealNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_viewing_install_commit(install: SealNativeToken) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let now = Instant::now();
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        if expire_base(&mut owner, now) {
            return Err(SealNativeStatus::Expired);
        }
        let Some(pending) = owner.pending.as_ref() else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if *pending.token != install.bytes {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if pending.target_generation != owner.generation.wrapping_add(1) {
            owner.pending = None;
            return Err(SealNativeStatus::ViewingStale);
        }
        if pending.staged.is_none() {
            return Err(SealNativeStatus::Pending);
        }
        let session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
        if matches!(session.state, SessionState::Round(_))
            || owner.accepted_round.is_some()
            || owner.closing_round.is_some()
        {
            return Err(SealNativeStatus::Pending);
        }
        let pending = owner.pending.take().ok_or(SealNativeStatus::ViewingStale)?;
        owner.generation = pending.target_generation;
        owner.base_ready = pending.staged;
        network::cache_installed(&mut owner);
        Ok(SealNativeStatus::Ok)
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_viewing_install_cancel(install: SealNativeToken) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let now = Instant::now();
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        if expire_base(&mut owner, now) {
            return Err(SealNativeStatus::Expired);
        }
        match owner.pending.as_ref() {
            Some(value) if *value.token == install.bytes => {
                owner.pending = None;
                Ok(SealNativeStatus::Ok)
            }
            Some(_) => Err(SealNativeStatus::InvalidHandle),
            None => Err(SealNativeStatus::ViewingStale),
        }
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_passphrase_context_begin() -> SealPassphraseContextBeginResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(|| {
        let now = Instant::now();
        let token = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        expire_hidden(&mut owner, now);
        if owner.base_ready.is_none() {
            return Err(SealNativeStatus::ViewingUnavailable);
        }
        if owner.pending.is_some()
            || owner.pending_hidden.is_some()
            || owner.active_hidden.is_some()
            || owner.closing_hidden.is_some()
        {
            return Err(SealNativeStatus::Pending);
        }
        let session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
        if !matches!(session.state, SessionState::Idle)
            || owner.accepted_round.is_some()
            || owner.closing_round.is_some()
        {
            return Err(SealNativeStatus::Pending);
        }
        let target_generation = owner.generation.wrapping_add(1);
        owner.pending_hidden = Some(PendingHiddenContext {
            token: Zeroizing::new(token),
            opened_at: now,
            target_generation,
            authorization: None,
            staged: None,
            other_staged: None,
        });
        Ok(SealNativeToken { bytes: token })
    })
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(context) => SealPassphraseContextBeginResult {
            status: SealNativeStatus::Ok,
            context,
        },
        Err(status) => SealPassphraseContextBeginResult::failure(status),
    }
}

fn parse_passphrase(bytes: Zeroizing<Vec<u8>>) -> Result<NativePassphrase, SealNativeStatus> {
    NativePassphrase::from_utf8(bytes).map_err(|error| match error {
        VaultError::PassphraseLimit => SealNativeStatus::ResourceLimit,
        VaultError::InvalidPassphraseEncoding => SealNativeStatus::InvalidInput,
        _ => SealNativeStatus::Internal,
    })
}

/// # Safety
/// Each nonempty input must remain valid, readable, and unchanged for its exact
/// length during this call, with no concurrent mutation. A zero-length input
/// may use a null pointer. The platform clears its mutable source buffers on
/// return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_passphrase_context_submit(
    context: SealNativeToken,
    first: *const u8,
    first_len: usize,
    confirmation: *const u8,
    confirmation_len: usize,
) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if first_len > MAX_RAW_PASSPHRASE_BYTES || confirmation_len > MAX_RAW_PASSPHRASE_BYTES {
            return SealNativeStatus::ResourceLimit;
        }
        if (first_len != 0 && first.is_null()) || (confirmation_len != 0 && confirmation.is_null())
        {
            return SealNativeStatus::InvalidInput;
        }
        {
            let now = Instant::now();
            let mut owner = match owner().lock() {
                Ok(value) => value,
                Err(_) => return SealNativeStatus::Internal,
            };
            if expire_hidden(&mut owner, now) {
                return SealNativeStatus::Expired;
            }
            let Some(pending) = owner.pending_hidden.as_ref() else {
                return SealNativeStatus::ViewingStale;
            };
            if *pending.token != context.bytes {
                return SealNativeStatus::InvalidHandle;
            }
            if pending.authorization.is_some() || pending.staged.is_some() {
                return SealNativeStatus::Pending;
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
            return SealNativeStatus::PassphraseMismatch;
        }
        drop(confirmation);
        let authorization = Arc::new(HiddenAuthorization { passphrase: first });
        let now = Instant::now();
        let mut owner = match owner().lock() {
            Ok(value) => value,
            Err(_) => return SealNativeStatus::Internal,
        };
        if expire_hidden(&mut owner, now) {
            return SealNativeStatus::Expired;
        }
        let Some(pending) = owner.pending_hidden.as_mut() else {
            return SealNativeStatus::ViewingStale;
        };
        if *pending.token != context.bytes {
            return SealNativeStatus::ViewingStale;
        }
        if pending.authorization.is_some() || pending.staged.is_some() {
            return SealNativeStatus::Pending;
        }
        pending.authorization = Some(authorization);
        SealNativeStatus::Ok
    }))
    .unwrap_or(SealNativeStatus::Internal)
}

/// Consumes custody material before staging only its derived viewing identity.
/// # Safety
/// The protected payload must remain valid, readable, and unchanged for exactly
/// `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_passphrase_context_prepare(
    context: SealNativeToken,
    payload: *const u8,
    len: usize,
) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return SealNativeStatus::InvalidInput;
        }
        let (authorization, retained_base, target_generation, other_base) = {
            let now = Instant::now();
            let mut owner = match owner().lock() {
                Ok(value) => value,
                Err(_) => return SealNativeStatus::Internal,
            };
            if expire_hidden(&mut owner, now) {
                return SealNativeStatus::Expired;
            }
            let Some(pending) = owner.pending_hidden.as_ref() else {
                return SealNativeStatus::ViewingStale;
            };
            if *pending.token != context.bytes {
                return SealNativeStatus::InvalidHandle;
            }
            if pending.staged.is_some() {
                return SealNativeStatus::Pending;
            }
            let Some(authorization) = pending.authorization.as_ref() else {
                return SealNativeStatus::Pending;
            };
            let Some(base) = owner.base_ready.as_ref() else {
                return SealNativeStatus::ViewingUnavailable;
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
                Err(_) => return SealNativeStatus::Internal,
            };
            if !fresh_base.matches(&retained_base) {
                return SealNativeStatus::BindingMismatch;
            }
            let identity = match material
                .into_process_viewing_identity_with_passphrase(&authorization.passphrase)
            {
                Ok(value) => Arc::new(value),
                Err(_) => return SealNativeStatus::Internal,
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
                    Err(_) => return SealNativeStatus::Internal,
                };
                if !base.matches(&retained) {
                    return SealNativeStatus::BindingMismatch;
                }
                match material
                    .into_process_viewing_identity_with_passphrase(&authorization.passphrase)
                {
                    Ok(value) => Some(Arc::new(value)),
                    Err(_) => return SealNativeStatus::Internal,
                }
            } else {
                None
            };
            (identity, other)
        };
        let now = Instant::now();
        let mut owner = match owner().lock() {
            Ok(value) => value,
            Err(_) => return SealNativeStatus::Internal,
        };
        if expire_hidden(&mut owner, now) {
            return SealNativeStatus::Expired;
        }
        let expected = owner.generation.wrapping_add(1);
        let Some(pending) = owner.pending_hidden.as_ref() else {
            return SealNativeStatus::ViewingStale;
        };
        if *pending.token != context.bytes
            || pending.target_generation != expected
            || pending.target_generation != target_generation
            || pending
                .authorization
                .as_ref()
                .is_none_or(|current| !Arc::ptr_eq(current, &authorization))
        {
            return SealNativeStatus::ViewingStale;
        }
        if owner
            .base_ready
            .as_ref()
            .is_none_or(|current| !Arc::ptr_eq(current, &retained_base))
        {
            return SealNativeStatus::ViewingStale;
        }
        if pending.staged.is_some() {
            return SealNativeStatus::Pending;
        }
        let pending = owner.pending_hidden.as_mut().expect("validated above");
        pending.staged = Some(identities.0);
        pending.other_staged = identities.1;
        SealNativeStatus::Ok
    }))
    .unwrap_or(SealNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_passphrase_context_commit(context: SealNativeToken) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let now = Instant::now();
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        if expire_hidden(&mut owner, now) {
            return Err(SealNativeStatus::Expired);
        }
        let Some(pending) = owner.pending_hidden.as_ref() else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if *pending.token != context.bytes {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if pending.target_generation != owner.generation.wrapping_add(1) {
            owner.pending_hidden = None;
            return Err(SealNativeStatus::ViewingStale);
        }
        if pending.authorization.is_none() || pending.staged.is_none() {
            return Err(SealNativeStatus::Pending);
        }
        // Each prepare claim spans its protected material and derived seed.
        // Ready cannot be published until every prepare caller has retired.
        if pending
            .authorization
            .as_ref()
            .is_some_and(|authorization| Arc::strong_count(authorization) != 1)
        {
            return Err(SealNativeStatus::Pending);
        }
        if owner.export_worker_claims != 0 {
            return Err(SealNativeStatus::Pending);
        }
        if owner.base_ready.is_none() {
            owner.pending_hidden = None;
            return Err(SealNativeStatus::ViewingUnavailable);
        }
        let session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
        if !matches!(session.state, SessionState::Idle)
            || owner.accepted_round.is_some()
            || owner.closing_round.is_some()
        {
            return Err(SealNativeStatus::Pending);
        }
        let pending = owner
            .pending_hidden
            .take()
            .ok_or(SealNativeStatus::ViewingStale)?;
        owner.generation = pending.target_generation;
        owner.active_hidden = Some(ActiveHiddenContext {
            token: pending.token,
            identity: pending.staged.ok_or(SealNativeStatus::Pending)?,
            other_identity: pending.other_staged,
            authorization: pending.authorization.ok_or(SealNativeStatus::Pending)?,
        });
        Ok(SealNativeStatus::Ok)
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_passphrase_context_cancel(context: SealNativeToken) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let now = Instant::now();
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        if expire_hidden(&mut owner, now) {
            return Err(SealNativeStatus::Expired);
        }
        if let Some(closing) = owner.closing_hidden.as_ref() {
            if closing.kind != ClosingKind::ContextCancel || *closing.token != context.bytes {
                return Err(SealNativeStatus::InvalidHandle);
            }
            if closing.has_claims() {
                return Err(SealNativeStatus::Pending);
            }
            owner.closing_hidden = None;
            return Ok(SealNativeStatus::Ok);
        }
        match owner.pending_hidden.as_ref() {
            Some(value) if *value.token == context.bytes => {
                let pending = owner
                    .pending_hidden
                    .take()
                    .ok_or(SealNativeStatus::ViewingStale)?;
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
                    Err(SealNativeStatus::Pending)
                } else {
                    Ok(SealNativeStatus::Ok)
                }
            }
            Some(_) => Err(SealNativeStatus::InvalidHandle),
            None => Err(SealNativeStatus::ViewingStale),
        }
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_passphrase_context_close_begin() -> SealPassphraseContextCloseResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(|| {
        let now = Instant::now();
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        let mut session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
        round_api::preflight_lifecycle_retirement(&owner, &session)?;
        expire_hidden(&mut owner, now);
        if owner.closing_hidden.is_some() {
            let closing = owner.closing_hidden.as_mut().expect("checked above");
            if closing.kind != ClosingKind::ContextCancel {
                return Err(SealNativeStatus::Pending);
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
            return Ok(SealNativeToken { bytes: token });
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
                return Err(SealNativeStatus::ViewingStale);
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
        let result = SealNativeToken {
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
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(close) => SealPassphraseContextCloseResult {
            status: SealNativeStatus::Ok,
            close,
        },
        Err(status) => SealPassphraseContextCloseResult::failure(status),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_passphrase_context_close_commit(close: SealNativeToken) -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        let Some(closing) = owner.closing_hidden.as_ref() else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if *closing.token != close.bytes {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if closing.kind != ClosingKind::ContextClose {
            return Err(SealNativeStatus::ViewingStale);
        }
        let expected = closing.round_closing;
        if closing.has_claims()
            || owner.round_worker_claims != 0
            || !round_api::finish_lifecycle_retirement(&mut owner, expected)
        {
            return Err(SealNativeStatus::Pending);
        }
        owner.closing_hidden = None;
        Ok(SealNativeStatus::Ok)
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_viewing_invalidate() -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        let mut session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
        round_api::preflight_lifecycle_retirement(&owner, &session)?;
        network::invalidate_active(&mut owner);
        let changed = owner.pending.is_some()
            || owner.base_ready.is_some()
            || owner.pending_hidden.is_some()
            || owner.active_hidden.is_some();
        owner.pending = None;
        owner.base_ready = None;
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
        let mut owner = self::owner()
            .lock()
            .map_err(|_| SealNativeStatus::Internal)?;
        let pending = detached_round_payload
            || owner.export_worker_claims != 0
            || owner.round_worker_claims != 0
            || !round_api::finish_lifecycle_retirement(&mut owner, expected);
        if pending {
            return Ok(SealNativeStatus::Pending);
        }
        if owner
            .closing_hidden
            .as_ref()
            .is_some_and(ClosingHiddenContext::has_claims)
        {
            return Ok(SealNativeStatus::Pending);
        }
        owner.closing_hidden = None;
        Ok(SealNativeStatus::Ok)
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_viewing_status() -> SealNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| match owner().lock() {
        Ok(mut owner) => {
            expire_base(&mut owner, Instant::now());
            expire_hidden(&mut owner, Instant::now());
            if selected_identity(&owner).is_some() {
                SealNativeStatus::Ok
            } else if owner.pending.is_some() {
                SealNativeStatus::Pending
            } else {
                SealNativeStatus::ViewingUnavailable
            }
        }
        Err(_) => SealNativeStatus::Internal,
    })
    .unwrap_or(SealNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_passphrase_context_status() -> SealPassphraseContextStateResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| match owner().lock() {
        Ok(mut owner) => {
            expire_hidden(&mut owner, Instant::now());
            if owner.active_hidden.is_some() {
                SealPassphraseContextStateResult {
                    status: SealNativeStatus::Ok,
                    kind: 2,
                }
            } else if owner.pending_hidden.is_some() || owner.closing_hidden.is_some() {
                SealPassphraseContextStateResult {
                    status: SealNativeStatus::Pending,
                    kind: u32::from(owner.base_ready.is_some()),
                }
            } else if owner.base_ready.is_some() {
                SealPassphraseContextStateResult {
                    status: SealNativeStatus::Ok,
                    kind: 1,
                }
            } else {
                SealPassphraseContextStateResult::failure(SealNativeStatus::ViewingUnavailable)
            }
        }
        Err(_) => SealPassphraseContextStateResult::failure(SealNativeStatus::Internal),
    })
    .unwrap_or_else(|_| SealPassphraseContextStateResult::failure(SealNativeStatus::Internal))
}

#[cfg(test)]
pub(super) fn reset_for_test() {
    network::reset_network_for_test();
    if let Ok(mut owner) = owner().lock() {
        *owner = ViewingOwner::default();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use seal_core::native_vault::{VaultDraft, WORD_COUNT};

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

    fn random_payload() -> Zeroizing<Vec<u8>> {
        let draft = VaultDraft::generate_for_network(NetworkId::Mainnet).unwrap();
        let words = draft.word_indices().unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .iter()
                .map(|position| words[*position as usize])
                .collect::<Vec<_>>(),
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

    fn submit(context: SealNativeToken, first: &[u8], second: &[u8]) -> SealNativeStatus {
        // SAFETY: Test slices remain readable for this call.
        unsafe {
            seal_passphrase_context_submit(
                context,
                first.as_ptr(),
                first.len(),
                second.as_ptr(),
                second.len(),
            )
        }
    }

    fn open_hidden(payload: &[u8], first: &[u8], second: &[u8]) -> SealNativeToken {
        let begun = seal_passphrase_context_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
        assert_eq!(submit(begun.context, first, second), SealNativeStatus::Ok);
        // SAFETY: Test payload remains readable for this call.
        assert_eq!(
            unsafe {
                seal_vault_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_passphrase_context_commit(begun.context),
            SealNativeStatus::Ok
        );
        begun.context
    }

    #[test]
    fn base_prepare_cancel_commit_and_invalidate_never_publish_stale_data() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        let first = seal_viewing_install_begin();
        assert_eq!(first.status, SealNativeStatus::Ok);
        assert_eq!(snapshot().err(), Some(SealNativeStatus::ViewingUnavailable));
        assert_eq!(
            unsafe {
                seal_vault_viewing_install_prepare(first.install, payload.as_ptr(), payload.len())
            },
            SealNativeStatus::Ok
        );
        assert_eq!(snapshot().err(), Some(SealNativeStatus::ViewingUnavailable));
        assert_eq!(
            seal_viewing_install_cancel(first.install),
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_viewing_install_commit(first.install),
            SealNativeStatus::ViewingStale
        );
        crate::install_viewing_for_test(payload.as_slice());
        let ready = snapshot().unwrap();
        assert_ne!(ready.generation, 0);
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Ok);
        assert_eq!(seal_viewing_status(), SealNativeStatus::ViewingUnavailable);
        assert!(!with_publication_fence(ready.generation, |_owner, current| current).unwrap());
    }

    #[test]
    fn late_base_prepare_cannot_clear_or_stage_a_replacement_install() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        let first = seal_viewing_install_begin();
        assert_eq!(first.status, SealNativeStatus::Ok);
        let stale_identity = Arc::new(
            vault_api::selected_material(payload.as_slice())
                .unwrap()
                .into_process_viewing_identity()
                .unwrap(),
        );
        assert_eq!(
            seal_viewing_install_cancel(first.install),
            SealNativeStatus::Ok
        );
        let replacement = seal_viewing_install_begin();
        assert_eq!(replacement.status, SealNativeStatus::Ok);

        assert_eq!(
            stage_base_identity(first.install, stale_identity, Instant::now()),
            SealNativeStatus::ViewingStale
        );
        {
            let owner = owner().lock().unwrap();
            let pending = owner.pending.as_ref().unwrap();
            assert_eq!(*pending.token, replacement.install.bytes);
            assert!(pending.staged.is_none());
        }
        assert_eq!(
            unsafe {
                seal_vault_viewing_install_prepare(
                    replacement.install,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_viewing_install_commit(replacement.install),
            SealNativeStatus::Ok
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
        let begun = unsafe { crate::seal_vault_export_begin(9, intent.as_ptr(), intent.len()) };
        assert_eq!(begun.status, SealNativeStatus::Ok);
        assert_eq!(owners(), 1);
        let result = crate::seal_vault_export_finish(begun.lease);
        assert_eq!(result.status, SealNativeStatus::Ok);
        unsafe { crate::seal_mobile_free(result.response) };
        assert_eq!(owners(), 1);
    }

    #[test]
    fn hidden_failure_results_zero_every_field() {
        let _guard = crate::global_c_abi_test_guard();
        let begun = seal_passphrase_context_begin();
        assert_eq!(begun.status, SealNativeStatus::ViewingUnavailable);
        assert_eq!(begun.context.bytes, [0; HANDLE_BYTES]);
        let close = seal_passphrase_context_close_begin();
        assert_eq!(close.status, SealNativeStatus::ViewingStale);
        assert_eq!(close.close.bytes, [0; HANDLE_BYTES]);
        let status = seal_passphrase_context_status();
        assert_eq!(status.status, SealNativeStatus::ViewingUnavailable);
        assert_eq!(status.kind, 0);
    }

    #[test]
    fn hidden_normalizes_retries_and_publishes_only_after_commit() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let base = snapshot().unwrap();
        let begun = seal_passphrase_context_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
        let opened_at = owner()
            .lock()
            .unwrap()
            .pending_hidden
            .as_ref()
            .unwrap()
            .opened_at;
        assert_eq!(snapshot().unwrap().generation, base.generation);
        assert_eq!(
            submit(begun.context, b"Cafe\xcc\x81", b"typo"),
            SealNativeStatus::PassphraseMismatch
        );
        assert_eq!(
            owner()
                .lock()
                .unwrap()
                .pending_hidden
                .as_ref()
                .unwrap()
                .opened_at,
            opened_at
        );
        assert_eq!(
            submit(begun.context, "Café".as_bytes(), b"Cafe\xcc\x81"),
            SealNativeStatus::Ok
        );
        assert_eq!(
            owner()
                .lock()
                .unwrap()
                .pending_hidden
                .as_ref()
                .unwrap()
                .opened_at,
            opened_at
        );
        assert_eq!(
            unsafe {
                seal_vault_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            SealNativeStatus::Ok
        );
        assert_eq!(snapshot().unwrap().generation, base.generation);
        assert_eq!(
            seal_passphrase_context_commit(begun.context),
            SealNativeStatus::Ok
        );
        let hidden = snapshot().unwrap();
        assert_ne!(hidden.generation, base.generation);
        assert!(!hidden.identity.matches(&base.identity));
        let state = seal_passphrase_context_status();
        assert_eq!((state.status, state.kind), (SealNativeStatus::Ok, 2));
    }

    #[test]
    fn hidden_input_failures_are_atomic_and_tokens_are_exact() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let begun = seal_passphrase_context_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
        assert_eq!(
            submit(begun.context, &[0xff], &[0xff]),
            SealNativeStatus::InvalidInput
        );
        assert_eq!(
            submit(begun.context, &vec![b'a'; 257], &vec![b'a'; 257]),
            SealNativeStatus::ResourceLimit
        );
        let raw_exact = vec![b'a'; 256];
        assert_eq!(
            submit(begun.context, &raw_exact, &raw_exact),
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_passphrase_context_cancel(begun.context),
            SealNativeStatus::Ok
        );

        let begun = seal_passphrase_context_begin();
        let over = format!("{}ab", "\u{fdfa}".repeat(31));
        assert_eq!(
            submit(begun.context, over.as_bytes(), over.as_bytes()),
            SealNativeStatus::ResourceLimit
        );
        let exact = format!("{}a", "\u{fdfa}".repeat(31));
        assert_eq!(
            submit(begun.context, exact.as_bytes(), exact.as_bytes()),
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_passphrase_context_cancel(SealNativeToken { bytes: [7; 32] }),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(
            seal_passphrase_context_cancel(begun.context),
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_passphrase_context_commit(begun.context),
            SealNativeStatus::ViewingStale
        );
    }

    #[test]
    fn hidden_prepare_rejects_a_different_valid_base_record() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let base = snapshot().unwrap();
        let begun = seal_passphrase_context_begin();
        assert_eq!(
            submit(begun.context, b"hidden", b"hidden"),
            SealNativeStatus::Ok
        );
        let other = random_payload();
        assert_eq!(
            unsafe {
                seal_vault_passphrase_context_prepare(begun.context, other.as_ptr(), other.len())
            },
            SealNativeStatus::BindingMismatch
        );
        assert!(snapshot().unwrap().identity.matches(&base.identity));
        assert_eq!(
            seal_passphrase_context_commit(begun.context),
            SealNativeStatus::Pending
        );
        assert_eq!(
            seal_passphrase_context_cancel(begun.context),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn hidden_ready_waits_for_every_prepare_claim_to_retire() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let base = snapshot().unwrap();
        assert_ne!(base.generation, 0);
        let begun = seal_passphrase_context_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
        assert_eq!(
            submit(begun.context, b"hidden", b"hidden"),
            SealNativeStatus::Ok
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
                seal_vault_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_passphrase_context_commit(begun.context),
            SealNativeStatus::Pending
        );
        let still_base = snapshot().unwrap();
        assert_eq!(still_base.generation, base.generation);
        assert!(still_base.identity.matches(&base.identity));
        {
            let owner = owner().lock().unwrap();
            let pending = owner.pending_hidden.as_ref().unwrap();
            assert_eq!(*pending.token, begun.context.bytes);
            assert!(pending.staged.is_some());
        }
        drop(second_prepare_claim);
        assert_eq!(
            seal_passphrase_context_commit(begun.context),
            SealNativeStatus::Ok
        );
        let ready = snapshot().unwrap();
        assert_ne!(ready.generation, base.generation);
        assert!(!ready.identity.matches(&base.identity));
        assert_eq!(seal_passphrase_context_status().kind, 2);
        drop(ready);
        let close = seal_passphrase_context_close_begin();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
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
        let close = seal_passphrase_context_close_begin();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert!(snapshot().unwrap().identity.matches(&base.identity));
        assert!(
            !with_publication_fence(held_snapshot.generation, |_owner, current| current).unwrap()
        );
        assert_eq!(
            seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Pending
        );
        drop(held_snapshot);
        assert_eq!(
            seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
        );

        open_hidden(payload.as_slice(), b"hidden", b"hidden");
        let held_snapshot = snapshot().unwrap();
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Pending);
        assert_eq!(seal_viewing_status(), SealNativeStatus::ViewingUnavailable);
        assert!(
            !with_publication_fence(held_snapshot.generation, |_owner, current| current).unwrap()
        );
        drop(held_snapshot);
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Ok);
    }

    #[test]
    fn pending_cancel_preserves_base_request_but_global_close_cancels_it() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let pending = seal_passphrase_context_begin();
        assert_eq!(pending.status, SealNativeStatus::Ok);
        let address = crate::seal_address_scan_begin();
        assert_eq!(address.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_passphrase_context_cancel(pending.context),
            SealNativeStatus::Ok
        );
        assert_eq!(
            crate::seal_native_cancel_handle(address.lease),
            SealNativeStatus::Ok
        );

        let pending = seal_passphrase_context_begin();
        assert_eq!(pending.status, SealNativeStatus::Ok);
        let address = crate::seal_address_scan_begin();
        assert_eq!(address.status, SealNativeStatus::Ok);
        let close = seal_passphrase_context_close_begin();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert_eq!(
            crate::seal_native_cancel_handle(address.lease),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(
            seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_viewing_status(), SealNativeStatus::Ok);
    }

    #[test]
    fn base_request_may_start_while_opening_but_hidden_commit_keeps_its_token() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        let begun = seal_passphrase_context_begin();
        assert_eq!(
            submit(begun.context, b"hidden", b"hidden"),
            SealNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                seal_vault_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            SealNativeStatus::Ok
        );
        let address = crate::seal_address_scan_begin();
        assert_eq!(address.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_passphrase_context_commit(begun.context),
            SealNativeStatus::Pending
        );
        assert_eq!(
            crate::seal_native_cancel_handle(address.lease),
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_passphrase_context_commit(begun.context),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn pending_prepare_claim_must_drain_before_cancel_expiry_or_invalidation_complete() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());

        let begun = seal_passphrase_context_begin();
        assert_eq!(
            submit(begun.context, b"hidden", b"hidden"),
            SealNativeStatus::Ok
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
            seal_passphrase_context_cancel(begun.context),
            SealNativeStatus::Pending
        );
        assert_eq!(
            unsafe {
                seal_vault_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            SealNativeStatus::ViewingStale
        );
        drop(prepare_claim);
        assert_eq!(
            seal_passphrase_context_cancel(begun.context),
            SealNativeStatus::Ok
        );

        let expired = seal_passphrase_context_begin();
        assert_eq!(
            submit(expired.context, b"hidden", b"hidden"),
            SealNativeStatus::Ok
        );
        let prepare_claim = {
            let mut owner = owner().lock().unwrap();
            let pending = owner.pending_hidden.as_mut().unwrap();
            pending.opened_at = Instant::now() - INSTALL_TIMEOUT;
            Arc::clone(pending.authorization.as_ref().unwrap())
        };
        assert_eq!(
            seal_passphrase_context_cancel(expired.context),
            SealNativeStatus::Expired
        );
        let close = seal_passphrase_context_close_begin();
        assert_eq!(close.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_passphrase_context_cancel(expired.context),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(
            seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Pending
        );
        drop(prepare_claim);
        assert_eq!(
            seal_passphrase_context_close_commit(close.close),
            SealNativeStatus::Ok
        );
        assert_eq!(seal_passphrase_context_status().kind, 1);

        let invalidated = seal_passphrase_context_begin();
        assert_eq!(
            submit(invalidated.context, b"hidden", b"hidden"),
            SealNativeStatus::Ok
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
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Pending);
        drop(prepare_claim);
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Ok);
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
        let address = crate::seal_address_scan_begin();
        assert_eq!(address.status, SealNativeStatus::Ok);
        let closing = seal_passphrase_context_close_begin();
        assert_eq!(closing.status, SealNativeStatus::Ok);
        assert_eq!(closing.close.bytes, context.bytes);
        assert_eq!(
            crate::seal_native_cancel_handle(address.lease),
            SealNativeStatus::InvalidHandle
        );
        let selected = snapshot().unwrap();
        assert!(selected.identity.matches(&base.identity));
        assert_ne!(selected.generation, hidden.generation);
        assert_eq!(
            seal_passphrase_context_close_commit(closing.close),
            SealNativeStatus::Pending
        );
        assert!(!with_publication_fence(hidden.generation, |_owner, current| current).unwrap());
        drop(claim);
        assert_eq!(
            seal_passphrase_context_close_commit(closing.close),
            SealNativeStatus::Pending
        );
        drop(hidden);
        assert_eq!(
            seal_passphrase_context_close_commit(closing.close),
            SealNativeStatus::Ok
        );
        let state = seal_passphrase_context_status();
        assert_eq!((state.status, state.kind), (SealNativeStatus::Ok, 1));

        let replacement = seal_passphrase_context_begin();
        assert_eq!(replacement.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_passphrase_context_close_commit(closing.close),
            SealNativeStatus::ViewingStale
        );
        assert_eq!(
            seal_passphrase_context_cancel(context),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(
            seal_passphrase_context_commit(context),
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(
            seal_passphrase_context_cancel(replacement.context),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn full_invalidation_waits_for_claim_drain() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        crate::install_viewing_for_test(payload.as_slice());
        open_hidden(payload.as_slice(), b"hidden", b"hidden");
        let claim = authorization_claim(snapshot().unwrap().generation).unwrap();
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Pending);
        assert_eq!(seal_viewing_status(), SealNativeStatus::ViewingUnavailable);
        drop(claim);
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Ok);
    }
}
