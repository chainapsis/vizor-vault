//! Process-lived base and ephemeral passphrase viewing identities.

use super::*;
use std::sync::Arc;
use vizor_vault_store::{
    native_vault::PAYLOAD_BYTES, native_vault::VaultError,
    native_vault::VaultProcessViewingIdentity, passphrase::MAX_RAW_PASSPHRASE_BYTES,
    passphrase::NativePassphrase,
};

pub(super) mod addition_flow;
pub(super) mod address_flow;
pub(super) mod admission;
pub(crate) mod auto_lock;
pub(super) mod camera;
pub(super) mod camera_permission;
mod cleanup_deadline;
mod installation;
mod invalidation;
pub(super) mod lifecycle;
pub(super) mod network;
pub(super) mod operation;
pub(super) mod passphrase_account;
mod passphrase_context;
pub(super) mod presentation;
pub(super) mod privacy;
pub(super) mod private_work;
pub(super) mod protected;
pub(super) mod recovery_check;
pub(crate) mod reveal_flow;
pub(super) mod session;
pub(super) mod setup_flow;
pub mod unified_flow;
pub(super) mod word_borrow;
pub use addition_flow::{
    VaultAdditionSnapshot, vault_addition_ack, vault_addition_begin, vault_addition_cancel,
    vault_addition_effects_done, vault_addition_snapshot, vault_addition_step,
};
pub use address_flow::{
    VaultFlowSnapshot, vault_address_verify, vault_flow_fragment, vault_flow_snapshot,
};
pub use camera::{
    VaultCameraFrameResult, VaultCameraSnapshot, vault_camera_frame, vault_camera_frame_delivered,
    vault_camera_reserve, vault_camera_snapshot,
};
pub use camera_permission::{VaultPermissionSnapshot, vault_permission_snapshot};
pub use network::{
    VaultSwitchSnapshot, vault_protected_switch_ack, vault_protected_switch_begin,
    vault_protected_switch_cancel, vault_protected_switch_snapshot, vault_protected_switch_step,
};
pub use operation::*;
#[cfg(target_os = "android")]
pub(crate) use passphrase_account::selected_payload_for_native as passphrase_account_selected_payload;
pub use passphrase_account::{
    VaultPassphraseAccountSnapshot, vault_passphrase_account_ack, vault_passphrase_account_begin,
    vault_passphrase_account_cancel, vault_passphrase_account_close,
    vault_passphrase_account_commit, vault_passphrase_account_effects_done,
    vault_passphrase_account_fail, vault_passphrase_account_prepare,
    vault_passphrase_account_prepare_from_root, vault_passphrase_account_snapshot,
    vault_passphrase_account_submit, vault_passphrase_account_token,
};
pub use protected::{
    VaultProtectedSnapshot, vault_protected_ack, vault_protected_begin, vault_protected_begin_work,
    vault_protected_cancel, vault_protected_is_slot_free, vault_protected_snapshot,
    vault_protected_work_done,
};
pub use recovery_check::{
    VAULT_RECOVERY_CHECK_VERDICT_INVALID_WORDS, VAULT_RECOVERY_CHECK_VERDICT_MATCHED,
    VAULT_RECOVERY_CHECK_VERDICT_MISMATCH, VAULT_RECOVERY_CHECK_VERDICT_NONE,
    VaultRecoveryCheckResult, vault_recovery_check_verify,
};
pub use reveal_flow::{
    VaultRevealReadResult, VaultRevealSnapshot, vault_protected_reveal_ack,
    vault_protected_reveal_begin, vault_protected_reveal_cancel, vault_protected_reveal_read,
    vault_protected_reveal_snapshot, vault_protected_reveal_step, vault_protected_reveal_store,
};
pub(crate) use session::pay_retirement_owed;
pub use setup_flow::{
    VaultSetupSnapshot, VaultSetupWork, vault_setup_ack, vault_setup_action, vault_setup_begin,
    vault_setup_effects_done, vault_setup_erased, vault_setup_save, vault_setup_snapshot,
    vault_setup_submit, vault_setup_token, vault_setup_work, vault_setup_work_done,
    vault_setup_work_native,
};

#[cfg(test)]
use installation::stage_base_identity;
pub use installation::{
    vault_custody_viewing_install_prepare, vault_viewing_install_begin,
    vault_viewing_install_cancel, vault_viewing_install_commit, vault_viewing_status,
};
pub use invalidation::vault_viewing_invalidate;
use invalidation::{
    begin_invalidation, finish_invalidation, finish_invalidation_inner, invalidate_viewing,
};
#[cfg(target_os = "android")]
pub(crate) use lifecycle::lifecycle_delivery_failed;
pub use lifecycle::{VaultLifecycleResult, vault_lifecycle_event};
pub use passphrase_context::{
    vault_custody_passphrase_context_prepare, vault_passphrase_context_begin,
    vault_passphrase_context_cancel, vault_passphrase_context_close_begin,
    vault_passphrase_context_close_commit, vault_passphrase_context_commit,
    vault_passphrase_context_status, vault_passphrase_context_submit,
};
pub use presentation::{
    VaultSessionSnapshotResult, VaultWalletContextCheckResult, vault_session_snapshot,
    vault_wallet_context_check,
};
#[cfg(target_os = "android")]
pub(crate) use privacy::delivery_failed as privacy_delivery_failed;
pub use privacy::{VaultPrivacyCoverResult, vault_privacy_transition};
#[cfg(target_os = "android")]
pub(crate) use session::session_delivery_failed;
pub use session::{VaultSessionTransitionResult, vault_session_transition};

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
    /// Process-local viewing generation, never an authorization token.
    pub generation: u64,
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
        Self {
            status,
            kind: 0,
            generation: 0,
        }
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
}

struct ActiveHiddenContext {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    identity: Arc<VaultProcessViewingIdentity>,
    authorization: Arc<HiddenAuthorization>,
    /// Security log plaintext of the passphrase-account vault; never written to storage.
    activity: Option<Zeroizing<Vec<u8>>>,
}

struct ClosingHiddenContext {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    authorization: Option<Arc<HiddenAuthorization>>,
    identity: Option<Arc<VaultProcessViewingIdentity>>,
    kind: ClosingKind,
    round_closing: Option<Box<round_api::ClosingRoundIdentity>>,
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
    WalletLockClose,
}

#[derive(Default)]
pub(super) struct ViewingOwner {
    pub(super) selection: CustodySelection,
    lifecycle: SessionLifecycle,
    pub(super) flows: FlowOwners,
    pub(super) settings: WalletSettingsOwners,
    pub(super) scans: ScanOwners,
}

#[derive(Default)]
pub(super) struct CustodySelection {
    wallet: Option<Arc<vizor_vault_store::multi_wallet::SelectedWallet>>,
    /// The full identity published with `wallet`; unlike `base_ready`, legacy
    /// install calls cannot replace this selected-wallet binding.
    wallet_identity: Option<Arc<VaultProcessViewingIdentity>>,
    wallet_epoch: u64,
    wallet_transition: bool,
    wallet_addition: Option<wallet_selection::AdditionSetup>,
    wallet_worker: std::sync::Weak<()>,
    pub(super) generation: u64,
    pending: Option<PendingInstall>,
    base_ready: Option<Arc<VaultProcessViewingIdentity>>,
    pending_hidden: Option<PendingHiddenContext>,
    active_hidden: Option<ActiveHiddenContext>,
    closing_hidden: Option<ClosingHiddenContext>,
    locked_hidden_close: Option<(u64, Zeroizing<[u8; HANDLE_BYTES]>)>,
    export_worker_claims: usize,
}

#[derive(Default)]
struct SessionLifecycle {
    auto_lock: auto_lock::AutoLock,
    private_work: private_work::Registry,
    session_control: session::SessionControl,
    privacy_cover: privacy::PrivacyCover,
    presentation: presentation::Presentation,
}

#[derive(Default)]
pub(super) struct FlowOwners {
    pub(super) operation: operation::CredentialOperations,
    pub(super) protected: protected::ProtectedSlot,
    pub(super) reveal: reveal_flow::RevealFlowState,
    network: network::ViewingNetworkState,
    words: word_borrow::WordBorrows,
    pub(super) setup: setup_flow::SetupFlows,
    pub(super) passphrase_account: passphrase_account::PassphraseAccountFlows,
    pub(super) addition: addition_flow::AdditionFlows,
}

#[derive(Default)]
pub(super) struct WalletSettingsOwners {
    pub(crate) biometric_settings: crate::wallet_api::biometric_settings::BiometricSettings,
    pub(crate) presentation_write: crate::wallet_api::presentation::PresentationWrite,
    pub(crate) appearance_tickets: crate::wallet_api::presentation::AppearanceTickets,
}

#[derive(Default)]
pub(super) struct ScanOwners {
    pub(super) round: round_api::RoundRuntime,
    camera: camera::CameraOwner,
    camera_permission: camera_permission::CameraPermission,
    address_flows: address_flow::AddressFlows,
    pub(super) unified_flows: unified_flow::UnifiedFlows,
}

impl ViewingOwner {
    /// Share one native high-water mark with signing across the lifetime of
    /// this owner. Recheck under Viewing after any out-of-lock worker step.
    pub(super) fn observe_clock(&mut self, now_ms: u64) -> u64 {
        if crate::round_api::validate_now_ms(now_ms).is_err() {
            // Ignore the invalid report without rewinding elapsed time.
            return self.scans.round.now_ms();
        }
        self.scans.round.observe_clock(now_ms)
    }

    fn blocks_passphrase_account(&self) -> bool {
        self.flows.passphrase_account.active()
            || self.flows.addition.active()
            || self.flows.operation.active()
            || self.settings.biometric_settings.active()
            || self.settings.presentation_write.active()
            || self.flows.protected.slot_busy()
            || self.selection.pending_hidden.is_some()
            || self.selection.active_hidden.is_some()
            || self.selection.closing_hidden.is_some()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct WalletSettingsBinding {
    pub(crate) identity: [u8; 17],
    pub(crate) epoch: u64,
}

fn wallet_identity(selected: &vizor_vault_store::multi_wallet::SelectedWallet) -> [u8; 17] {
    let mut identity = [0u8; 17];
    identity[0] = selected.credential_method() as u8;
    identity[1..].copy_from_slice(&selected.selection().wallet_id());
    identity
}

pub(crate) fn wallet_settings_binding(
    owner: &ViewingOwner,
    session: &[u8],
) -> Option<WalletSettingsBinding> {
    if selection_mutation_pending(owner) || owner.selection.active_hidden.is_some() {
        return None;
    }
    if session != owner.selection.wallet_epoch.to_le_bytes() {
        return None;
    }
    let selected = owner.selection.wallet.as_ref()?;
    Some(WalletSettingsBinding {
        identity: wallet_identity(selected),
        epoch: owner.selection.wallet_epoch,
    })
}

pub(crate) fn wallet_settings_binding_current(
    owner: &ViewingOwner,
    identity: &[u8; 17],
    epoch: u64,
) -> bool {
    if selection_mutation_pending(owner) || owner.selection.active_hidden.is_some() {
        return false;
    }
    owner.selection.wallet_epoch == epoch
        && owner
            .selection
            .wallet
            .as_ref()
            .is_some_and(|selected| wallet_identity(selected) == *identity)
}

pub(crate) fn wallet_settings_identity_current(owner: &ViewingOwner, identity: &[u8; 17]) -> bool {
    if selection_mutation_pending(owner) || owner.selection.active_hidden.is_some() {
        return false;
    }
    !owner.lifecycle.session_control.lock_pending()
        && owner
            .selection
            .wallet
            .as_ref()
            .is_some_and(|selected| wallet_identity(selected) == *identity)
}

pub(crate) fn wallet_settings_current_session(owner: &ViewingOwner) -> Option<[u8; 8]> {
    if selection_mutation_pending(owner)
        || owner.selection.active_hidden.is_some()
        || owner.selection.wallet.is_none()
    {
        return None;
    }
    Some(owner.selection.wallet_epoch.to_le_bytes())
}

pub(crate) fn wallet_settings_work_live(owner: &ViewingOwner, ticket: u64) -> bool {
    owner.lifecycle.private_work.live(ticket)
        && owner.lifecycle.private_work.kinds_of(&[ticket])
            == 1 << crate::viewing_api::private_work::VAULT_WORK_CREDENTIAL
}

pub(crate) fn wallet_settings_facts_known(facts: u32) -> bool {
    facts & !admission::KNOWN_FACTS == 0
}

pub(crate) fn wallet_settings_foreground(owner: &ViewingOwner) -> bool {
    owner.lifecycle.auto_lock.is_foreground()
}

pub(crate) fn wallet_settings_start_admission(owner: &ViewingOwner, facts: u32) -> u32 {
    admission::decide_start(owner, facts)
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
            && owner.selection.generation == self.generation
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
    pub(super) fn account_export(
        &self,
    ) -> Result<vizor_vault_protocol::AccountExport, VaultNativeStatus> {
        let owner = healthy_lock()?;
        if !self.is_current(&owner) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let name = account_name_for_origin(
            self.identity(),
            self.snapshot.origin,
            owner.selection.wallet.as_deref(),
        )?;
        drop(owner);
        finish_named_export(self.identity(), name)
    }
    pub(super) fn is_current(&self, owner: &ViewingOwner) -> bool {
        !selection_mutation_pending(owner)
            && owner.selection.generation == self.snapshot.generation
            && selected_origin(owner) == Some(self.snapshot.origin)
            && crate::selected_network() == self.network
            && network::activation_epoch() == self.activation_epoch
            && selected_identity(owner)
                .is_some_and(|identity| Arc::ptr_eq(&identity, &self.snapshot.identity))
    }
}

pub(super) struct SelectedExportClaim {
    viewing: Option<SelectedDisclosureClaim>,
}

/// Last field/local in a bounded worker: payload and claims drop before retry.
pub(super) struct RetirementOnDrop;

impl Drop for RetirementOnDrop {
    fn drop(&mut self) {
        session::pay_retirement_owed();
    }
}

impl Drop for SelectedExportClaim {
    fn drop(&mut self) {
        drop(self.viewing.take());
        let mut owner = cleanup_lock();
        owner.selection.export_worker_claims =
            owner.selection.export_worker_claims.saturating_sub(1);
        drop(owner);
        session::pay_retirement_owed();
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

    #[cfg(test)]
    pub(super) fn matches_identity(&self, identity: &VaultProcessViewingIdentity) -> bool {
        match self {
            Self::Base {
                identity: selected, ..
            }
            | Self::Passphrase {
                identity: selected, ..
            } => selected.matches(identity),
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

    pub(super) fn account_export(
        &self,
    ) -> Result<vizor_vault_protocol::AccountExport, VaultNativeStatus> {
        let owner = healthy_lock()?;
        if !self.is_current(&owner) || selection_mutation_pending(&owner) {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let identity = self.identity_arc();
        let name =
            account_name_for_origin(&identity, self.origin(), owner.selection.wallet.as_deref())?;
        drop(owner);
        finish_named_export(&identity, name)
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
                owner.selection.generation == *generation
                    && owner.selection.active_hidden.is_none()
                    && owner.selection.closing_hidden.is_none()
                    && owner
                        .selection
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
                owner.selection.generation == *generation
                    && owner.selection.closing_hidden.is_none()
                    && owner
                        .selection
                        .base_ready
                        .as_ref()
                        .is_some_and(|current| Arc::ptr_eq(current, base_identity))
                    && owner
                        .selection
                        .active_hidden
                        .as_ref()
                        .is_some_and(|current| {
                            Arc::ptr_eq(&current.identity, identity)
                                && Arc::ptr_eq(&current.authorization, authorization)
                        })
            }
            #[cfg(test)]
            Self::LegacyTest => true,
        }
    }
}

/// Both producers use native origin and selected-slot metadata, never a Dart
/// label. Only a base name can be reused; hidden and base-empty labels are PRFs
/// of the device-local purpose key and a network-independent seed fingerprint.
fn account_name_for_origin(
    identity: &VaultProcessViewingIdentity,
    origin: SelectedOrigin,
    wallet: Option<&vizor_vault_store::multi_wallet::SelectedWallet>,
) -> Result<Zeroizing<String>, VaultNativeStatus> {
    let wallet = wallet.ok_or(VaultNativeStatus::ViewingUnavailable)?;
    if origin == SelectedOrigin::Base
        && let Some(name) = wallet.account_qr_name()
    {
        return Ok(Zeroizing::new(name.to_owned()));
    }
    let fingerprint = Zeroizing::new(
        identity
            .signing_account()
            .transparent_context()
            .seed_fingerprint(),
    );
    wallet
        .derived_account_qr_name(&fingerprint)
        .map(Zeroizing::new)
        .map_err(|_| VaultNativeStatus::Unavailable)
}

// Reconstruct and encode viewing data outside the owner lock. The detached
// label clears even if identity reconstruction fails; AccountExport takes its
// buffer without another private copy and clears it on every later exit.
fn finish_named_export(
    identity: &VaultProcessViewingIdentity,
    mut name: Zeroizing<String>,
) -> Result<vizor_vault_protocol::AccountExport, VaultNativeStatus> {
    identity
        .account_export()
        .map_err(|_| VaultNativeStatus::BindingMismatch)?
        .with_display_name(Some(std::mem::take(&mut *name)))
        .map_err(|_| VaultNativeStatus::ResponseLimit)
}

pub(super) fn selected_origin(owner: &ViewingOwner) -> Option<SelectedOrigin> {
    if owner.selection.active_hidden.is_some() {
        Some(SelectedOrigin::Passphrase)
    } else if owner.selection.base_ready.is_some() {
        Some(SelectedOrigin::Base)
    } else {
        None
    }
}

pub(super) fn owner() -> &'static Mutex<ViewingOwner> {
    VIEWING.get_or_init(|| Mutex::new(ViewingOwner::default()))
}

#[cfg(test)]
thread_local! {static LOCK_COUNT:std::cell::Cell<usize>=const {std::cell::Cell::new(0)};}

pub(super) fn healthy_lock()
-> Result<std::sync::MutexGuard<'static, ViewingOwner>, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    #[cfg(test)]
    LOCK_COUNT.with(|count| count.set(count.get() + 1));
    let mut guard = owner().lock().map_err(|_| VaultNativeStatus::Internal)?;
    if guard
        .selection
        .pending_hidden
        .as_ref()
        .is_some_and(|pending| pending.opened_at.elapsed() >= crate::SESSION_TIMEOUT)
    {
        // Revoke the authorization as well as read admission. In-flight workers
        // keep their own bounded claim but cannot publish through a retired token.
        guard.selection.pending_hidden = None;
        guard.selection.generation = guard.selection.generation.wrapping_add(1);
    }
    network::expire_pending(&mut guard);
    Ok(guard)
}

pub(super) fn is_poisoned() -> bool {
    VIEWING.get().is_some_and(Mutex::is_poisoned)
}

#[cfg(test)]
pub(crate) fn owner_lock_free_for_test() -> bool {
    std::thread::scope(|scope| {
        scope
            .spawn(|| owner().try_lock().is_ok())
            .join()
            .unwrap_or(false)
    })
}

#[cfg(test)]
pub(crate) fn wallet_locked_for_test() -> bool {
    healthy_lock().ok().is_some_and(|owner| {
        owner.selection.wallet.is_none()
            && owner.selection.wallet_identity.is_none()
            && !owner.lifecycle.session_control.lock_pending()
    })
}

/// Used only by worker destructors after dropping their payload/authorization.
/// Recovering this guard permits drain accounting, never resuming work.
/// A signing cleanup failed. New work stays refused for this process.
pub(super) fn latch_signing_fault(viewing: &mut ViewingOwner) {
    viewing
        .lifecycle
        .session_control
        .report_work_fault(1 << private_work::VAULT_WORK_SIGNING_ROUND);
}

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
    erase_terminal_owned_state();
    true
}

/// Detach terminal owners while preserving exact work accounting and faults.
/// Used only for terminal custody cleanup; retained claims cannot publish.
fn erase_terminal_owned_state() {
    let session_owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    // The sole nested order remains Viewing -> Session. Never invoke a method
    // on the uncertain contents; detach all secret-bearing owners instead.
    let mut viewing = cleanup_lock();
    let mut session = session_owner
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let retired_session = std::mem::take(&mut session.state);
    let mut retired_viewing = std::mem::take(&mut *viewing);
    retired_viewing
        .lifecycle
        .session_control
        .discard_retirement_debt();
    // Cleanup may retire secrets, but cannot erase exact work receipts or faults.
    viewing.lifecycle.private_work = std::mem::take(&mut retired_viewing.lifecycle.private_work);
    viewing.lifecycle.session_control =
        std::mem::take(&mut retired_viewing.lifecycle.session_control);
    viewing.lifecycle.privacy_cover = std::mem::take(&mut retired_viewing.lifecycle.privacy_cover);
    viewing.lifecycle.presentation = std::mem::take(&mut retired_viewing.lifecycle.presentation);
    // A held camera slot survives terminal erase so unhealthy follow paths can
    // still ask native to close that exact capture.
    viewing.scans.camera = std::mem::take(&mut retired_viewing.scans.camera);
    viewing.selection.generation = retired_viewing.selection.generation.wrapping_add(1);
    viewing.selection.wallet_epoch = retired_viewing.selection.wallet_epoch;
    // Worker drops release payloads before these counts. Keep them to avoid
    // underflow or a false drain claim while poisoned workers are unwinding.
    viewing.selection.wallet_worker = std::mem::take(&mut retired_viewing.selection.wallet_worker);
    viewing.selection.export_worker_claims = retired_viewing.selection.export_worker_claims;
    viewing
        .scans
        .round
        .preserve_work_from(&mut retired_viewing.scans.round);
    drop(session);
    drop(viewing);
    // Round/authorization destructors may reenter the viewing owner.
    drop(retired_session);
    drop(retired_viewing);
    crate::storage::security_log::retire_all_hidden();
    vault_api::reset_draft();
}

fn expire_base(owner: &mut ViewingOwner, now: Instant) -> bool {
    if owner
        .selection
        .pending
        .as_ref()
        .is_some_and(|value| now.saturating_duration_since(value.opened_at) >= INSTALL_TIMEOUT)
    {
        owner.selection.pending = None;
        true
    } else {
        false
    }
}

pub(super) fn selected_identity(owner: &ViewingOwner) -> Option<Arc<VaultProcessViewingIdentity>> {
    if owner.selection.wallet_transition || owner.lifecycle.session_control.admission_blocked() {
        return None;
    }
    owner
        .selection
        .active_hidden
        .as_ref()
        .map(|value| Arc::clone(&value.identity))
        .or_else(|| owner.selection.base_ready.as_ref().map(Arc::clone))
}

/// Keep recovery admission serialized with the session fence until its draft
/// is installed. The body acquires Session, then Draft; it performs no derivation.
pub(super) fn with_recovery_admission<T>(
    body: impl FnOnce() -> Result<T, VaultNativeStatus>,
) -> Result<T, VaultNativeStatus> {
    let mut owner = healthy_lock()?;
    if owner.lifecycle.session_control.admission_blocked() {
        return Err(VaultNativeStatus::Pending);
    }
    let result = body();
    if result.is_ok() {
        owner.lifecycle.session_control.recovery_admitted();
    }
    drop(owner);
    result
}

pub(super) fn selection_mutation_pending(owner: &ViewingOwner) -> bool {
    selection_transition_pending(owner) || network::mutation_pending(owner)
}

pub(super) fn selection_transition_pending(owner: &ViewingOwner) -> bool {
    owner.lifecycle.session_control.admission_blocked()
        || owner.selection.wallet_transition
        || owner.selection.pending.is_some()
        || owner.selection.pending_hidden.is_some()
        || owner.selection.closing_hidden.is_some()
}

pub(super) fn snapshot() -> Result<ViewingSnapshot, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let owner = healthy_lock()?;
    if selection_mutation_pending(&owner) {
        return Err(VaultNativeStatus::Pending);
    }
    Ok(ViewingSnapshot {
        generation: owner.selection.generation,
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
    if network::mutation_pending(owner) || owner.lifecycle.session_control.admission_blocked() {
        return Err(VaultNativeStatus::Pending);
    }
    #[cfg(test)]
    if generation == 0 {
        return Ok(SelectedAuthorizationClaim::LegacyTest);
    }
    if owner.selection.generation != generation {
        return Err(VaultNativeStatus::ViewingStale);
    }
    Ok(match owner.selection.active_hidden.as_ref() {
        Some(hidden) => SelectedAuthorizationClaim::Passphrase {
            generation,
            base_identity: owner
                .selection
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
                .selection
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

/// Replaces the process Auto-lock delay after policy storage readback or a
/// fail-closed read or write failure.
pub(super) fn set_auto_lock_delay_seconds(delay: u32) {
    if let Ok(mut owner) = healthy_lock() {
        owner
            .lifecycle
            .auto_lock
            .set_delay_seconds(u64::from(delay));
    }
}

#[cfg(test)]
pub(crate) fn auto_lock_delay_for_test() -> u64 {
    owner()
        .lock()
        .map(|owner| owner.lifecycle.auto_lock.delay_seconds_for_test())
        .unwrap_or(0)
}

/// Uses the established viewing-then-session lock order, without seed access.
/// `facts` adds the native START admission check used before a setting
/// publishes OFF; bootstrap publication passes `None`.
pub(super) fn with_experimental_policy_update(
    facts: Option<u32>,
    update: impl FnOnce() -> Result<(), VaultNativeStatus>,
) -> VaultNativeStatus {
    let viewing = match healthy_lock() {
        Ok(value) => value,
        Err(_) => return VaultNativeStatus::Internal,
    };
    if viewing.scans.round.worker_faulted() {
        return VaultNativeStatus::Internal;
    }
    if let Some(facts) = facts {
        if facts & !admission::KNOWN_FACTS != 0 {
            return VaultNativeStatus::InvalidInput;
        }
        match admission::decide_start(&viewing, facts) {
            admission::VAULT_ADMISSION_OK => {}
            admission::VAULT_ADMISSION_STORAGE => return VaultNativeStatus::Unavailable,
            _ => return VaultNativeStatus::Pending,
        }
    }
    if selection_mutation_pending(&viewing)
        || viewing.scans.round.closing.is_some()
        || viewing.scans.round.accepted.is_some()
        || viewing.selection.export_worker_claims != 0
        || viewing.scans.round.worker_count() != 0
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
        snapshot: ViewingSnapshot {
            generation: viewing.selection.generation,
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
    if viewing.selection.export_worker_claims == usize::MAX {
        return Err(VaultNativeStatus::ResourceLimit);
    }
    let (claim, value) = take(&mut session)?;
    if !claim.is_current(&viewing) {
        session.state = SessionState::Idle;
        return Err(VaultNativeStatus::ViewingStale);
    }
    viewing.selection.export_worker_claims += 1;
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

pub(super) fn with_address_publication_fence<T>(
    generation: u64,
    f: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let viewing = healthy_lock()?;
    let current = (selected_identity(&viewing).is_some()
        && viewing.selection.generation == generation)
        || cfg!(test) && generation == 0;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    Ok(f(&mut session, current))
}

#[cfg(test)]
fn with_publication_fence<T>(
    generation: u64,
    f: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let viewing = healthy_lock()?;
    let current = (selected_identity(&viewing).is_some()
        && viewing.selection.generation == generation
        && viewing.scans.round.accepted.is_none()
        && viewing.scans.round.closing.is_none())
        || generation == 0;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    Ok(f(&mut session, current))
}

/// The only nested lock order is ViewingOwner then SessionOwner. Validation
/// and signing happen outside this short fence.
pub(super) fn address_compute_is_current(
    snapshot: &ViewingSnapshot,
    handle: &VaultNativeToken,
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

pub(super) fn selected_authorization_is_current(
    claim: &SelectedAuthorizationClaim,
) -> Result<bool, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let owner = healthy_lock()?;
    Ok(claim.is_current(&owner))
}

pub mod wallet_selection;

/// XCTest isolation after all native workers and viewing payloads have drained.
/// This symbol is absent from every device and non-testable build.
#[cfg(any(test, feature = "native-test-isolation"))]
#[cfg_attr(feature = "native-test-isolation", unsafe(no_mangle))]
pub extern "C" fn vault_test_reset_session_state() -> VaultNativeStatus {
    crate::ffi_guard(
        || {
            let Ok(_gate) = crate::wallet_api::transition_gate() else {
                return VaultNativeStatus::Internal;
            };
            let Ok(mut viewing) = healthy_lock() else {
                return VaultNativeStatus::Internal;
            };
            if crate::wallet_api::workers_pending()
                || viewing.selection.export_worker_claims != 0
                || viewing.selection.wallet_worker.strong_count() != 0
                || viewing.selection.wallet.is_some()
                || viewing.selection.base_ready.is_some()
                || viewing.selection.pending.is_some()
                || viewing.blocks_passphrase_account()
                || viewing.lifecycle.private_work.kinds() != 0
                || !viewing.scans.round.workers_drained()
                || viewing.scans.round.accepted.is_some()
                || viewing.scans.round.closing.is_some()
                || !viewing
                    .lifecycle
                    .session_control
                    .reset_drained_native_test()
            {
                return VaultNativeStatus::Pending;
            }
            // A fixture may have jumped minutes ahead of the device. Only a
            // drained test boundary starts a new timeline, never a wallet reset.
            viewing.scans.round.reset_clock_for_native_test();
            VaultNativeStatus::Ok
        },
        || crate::VaultNativeStatus::Internal,
    )
}

#[cfg(test)]
pub(crate) fn bump_wallet_session_for_test() -> bool {
    let Ok(mut owner) = healthy_lock() else {
        return false;
    };
    owner.selection.wallet_epoch = owner.selection.wallet_epoch.wrapping_add(1);
    true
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
mod tests;
