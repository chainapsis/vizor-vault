//! Neutral native QR admission and exact transfer into an existing owner.

use super::*;
use crate::viewing_api::address_flow;
use std::sync::Arc;
use vault_core::{NetworkId, address_check::MAX_SCANNED_ADDRESS_BYTES};
use vault_store::native_vault::VaultProcessViewingIdentity;

#[derive(Clone)]
pub(super) struct UnifiedSelection {
    pub(super) network: NetworkId,
    pub(super) activation_epoch: u64,
    pub(super) generation: u64,
    pub(super) origin: viewing_api::SelectedOrigin,
    pub(super) identity: Arc<VaultProcessViewingIdentity>,
}

impl UnifiedSelection {
    pub(super) fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        !viewing_api::selection_mutation_pending(viewing)
            && viewing.round.accepted.is_none()
            && viewing.round.closing.is_none()
            && selected_network() == self.network
            && network_api::activation_epoch() == self.activation_epoch
            && viewing.generation == self.generation
            && viewing_api::selected_origin(viewing) == Some(self.origin)
            && viewing_api::selected_identity(viewing)
                .is_some_and(|identity| Arc::ptr_eq(&identity, &self.identity))
    }
}

pub(super) struct UnifiedScanSession {
    pub(super) token: Zeroizing<[u8; HANDLE_BYTES]>,
    pub(super) opened_at: Instant,
    pub(super) selection: UnifiedSelection,
}

pub(super) fn fresh_handle_distinct_from(
    forbidden: &[&VaultNativeToken],
) -> Result<VaultNativeToken, VaultNativeStatus> {
    for _ in 0..2 {
        let candidate = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        if forbidden.iter().all(|value| *value != &candidate) {
            return Ok(candidate);
        }
    }
    Err(VaultNativeStatus::Unavailable)
}

pub(super) fn validate_transfer_locked(
    viewing: &viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    neutral: &VaultNativeToken,
) -> Result<(), VaultNativeStatus> {
    let SessionState::UnifiedScan(current) = &session.state else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    if *current.token != neutral.bytes {
        return Err(VaultNativeStatus::InvalidHandle);
    }
    if selected_network() != current.selection.network
        || network_api::activation_epoch() != current.selection.activation_epoch
    {
        session.state = SessionState::Idle;
        return Err(VaultNativeStatus::NetworkMismatch);
    }
    if !current.selection.is_current(viewing) {
        session.state = SessionState::Idle;
        return Err(VaultNativeStatus::ViewingStale);
    }
    Ok(())
}

pub(super) fn take_transfer_locked(
    session: &mut SessionOwner,
    neutral: VaultNativeToken,
) -> UnifiedScanSession {
    let state = std::mem::replace(&mut session.state, SessionState::Idle);
    let SessionState::UnifiedScan(current) = state else {
        unreachable!("validated unified scan owner")
    };
    debug_assert_eq!(*current.token, neutral.bytes);
    current
}

pub(super) fn with_address_publication_fence<T>(
    selection: &UnifiedSelection,
    publish: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, VaultNativeStatus> {
    let viewing = viewing_api::healthy_lock()?;
    let current = selection.is_current(&viewing);
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    Ok(publish(&mut session, current))
}

/// Cooperative address-work check under the existing viewing-before-session
/// lock order. No lock is retained across a derivation leaf.
pub(super) fn address_compute_is_current(
    selection: &UnifiedSelection,
    handle: &VaultNativeToken,
) -> bool {
    let Ok(viewing) = viewing_api::healthy_lock() else {
        return false;
    };
    if !selection.is_current(&viewing) {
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

fn begin() -> Result<VaultNativeToken, VaultNativeStatus> {
    let now = Instant::now();
    let token = fresh_handle_distinct_from(&[])?;
    let viewing = viewing_api::healthy_lock()?;
    if viewing_api::selection_mutation_pending(&viewing)
        || viewing.round.accepted.is_some()
        || viewing.round.closing.is_some()
    {
        return Err(VaultNativeStatus::Pending);
    }
    if viewing.round.worker_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    let identity =
        viewing_api::selected_identity(&viewing).ok_or(VaultNativeStatus::ViewingUnavailable)?;
    let origin = viewing_api::selected_origin(&viewing).ok_or(VaultNativeStatus::ViewingStale)?;
    let selection = UnifiedSelection {
        network: selected_network(),
        activation_epoch: network_api::activation_epoch(),
        generation: viewing.generation,
        origin,
        identity,
    };
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    session.clear_expired(now);
    if !session.is_idle() || vault_api::has_draft(now) {
        return Err(VaultNativeStatus::Pending);
    }
    session.state = SessionState::UnifiedScan(UnifiedScanSession {
        token: Zeroizing::new(token.bytes),
        opened_at: now,
        selection,
    });
    Ok(token)
}

/// Moves the neutral owner into an address session that keeps `address`.
fn adopt_address_locked(
    viewing: &mut viewing_api::ViewingOwner,
    neutral: VaultNativeToken,
    address: Zeroizing<Vec<u8>>,
) -> Result<VaultNativeToken, VaultNativeStatus> {
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    validate_transfer_locked(viewing, &mut session, &neutral)?;
    let handle = fresh_handle_distinct_from(&[&neutral])?;
    address_api::adopt_unified_locked(viewing, &mut session, neutral, handle, address)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_scan_begin() -> VaultNativeLeaseResult {
    let _network_entry = network_api::entry();
    match catch_unwind(begin).unwrap_or(Err(VaultNativeStatus::Internal)) {
        Ok(lease) => VaultNativeLeaseResult::success(lease),
        Err(status) => VaultNativeLeaseResult::failure(status),
    }
}

/// Transfers an exact neutral owner into an address flow that already has its
/// candidate. The flow takes the unified scan's own live work `ticket`.
/// Invalid candidate input is rejected before the neutral owner is consumed.
/// # Safety
/// `address` must remain readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_unified_scan_adopt_address(
    neutral: VaultNativeToken,
    ticket: u64,
    address: *const u8,
    len: usize,
) -> VaultNativeStatus {
    let _network_entry = network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if len > MAX_SCANNED_ADDRESS_BYTES {
            return Err(VaultNativeStatus::ResourceLimit);
        }
        if address.is_null() || len == 0 {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The bounded caller-owned bytes satisfy this function's contract.
        let address = Zeroizing::new(unsafe { std::slice::from_raw_parts(address, len) }.to_vec());
        address_api::candidate(&address)?;
        let mut viewing = viewing_api::healthy_lock()?;
        if !address_flow::admits(&viewing, ticket, VAULT_WORK_UNIFIED_SCAN) {
            return Err(VaultNativeStatus::Pending);
        }
        let handle = adopt_address_locked(&mut viewing, neutral, address)?;
        address_flow::install(&mut viewing, ticket, handle, address_flow::FLOW_CANDIDATE);
        Ok(())
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .err()
    .unwrap_or(VaultNativeStatus::Ok)
}

#[cfg(test)]
mod tests;
