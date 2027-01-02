//! Selected-context account export authority.

use super::*;
#[cfg(test)]
use vizor_vault_store::native_vault::VaultMaterial;

const EXPORT_INTENT_BYTES: usize = 32;
pub(crate) const ACCOUNT_EXPORT_KIND: u32 = 1;
pub(crate) const RECEIVE_ADDRESS_EXPORT_KIND: u32 = 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ExportKind {
    Account,
    ReceiveAddress,
}

impl TryFrom<u32> for ExportKind {
    type Error = VaultNativeStatus;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            ACCOUNT_EXPORT_KIND => Ok(Self::Account),
            RECEIVE_ADDRESS_EXPORT_KIND => Ok(Self::ReceiveAddress),
            _ => Err(VaultNativeStatus::InvalidInput),
        }
    }
}

pub(super) struct ExportAuthorizingSession {
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    kind: ExportKind,
    intent: Zeroizing<[u8; EXPORT_INTENT_BYTES]>,
    viewing: viewing_api::SelectedDisclosureClaim,
    verified_until: Option<Instant>,
}

pub(super) struct ExportingSession {
    verified_until: Option<Instant>,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    kind: ExportKind,
    intent: Zeroizing<[u8; EXPORT_INTENT_BYTES]>,
    generation: u64,
}

pub(super) fn is_export_state(state: &SessionState) -> bool {
    matches!(
        state,
        SessionState::ExportAuthorizing(_) | SessionState::Exporting(_)
    )
}

pub(super) fn active_handle(state: &SessionState) -> Option<&[u8; HANDLE_BYTES]> {
    match state {
        SessionState::ExportAuthorizing(value) => Some(&value.lease),
        SessionState::Exporting(value) => Some(&value.lease),
        _ => None,
    }
}

/// True while the exact selected viewing identity has a verified account-reveal
/// lease that has not expired. The reveal flow uses this as its own proof
/// check before moving to rendering.
pub(crate) fn account_reveal_proof_valid(owner: &viewing_api::ViewingOwner) -> bool {
    if viewing_api::selection_mutation_pending(owner) {
        return false;
    }
    let session = crate::OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let Ok(session) = session.lock() else {
        return false;
    };
    let SessionState::ExportAuthorizing(value) = &session.state else {
        return false;
    };
    value.kind == ExportKind::Account
        && value
            .verified_until
            .is_some_and(|deadline| Instant::now() < deadline)
        && value.viewing.is_current(owner)
}

fn begin(
    kind: ExportKind,
    intent: Zeroizing<[u8; EXPORT_INTENT_BYTES]>,
    now: Instant,
) -> Result<VaultNativeToken, VaultNativeStatus> {
    viewing_api::begin_selected_disclosure(|owner, viewing| {
        if kind == ExportKind::ReceiveAddress
            && viewing.identity().prepared_pq_receive_address().is_none()
        {
            return Err(VaultNativeStatus::Unavailable);
        }
        if !owner.is_idle() || vault_api::has_draft(now) {
            return Err(VaultNativeStatus::Pending);
        }
        let lease = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        owner.state = SessionState::ExportAuthorizing(ExportAuthorizingSession {
            lease: Zeroizing::new(lease.bytes),
            kind,
            intent,
            viewing,
            verified_until: None,
        });
        Ok(lease)
    })?
}

/// A verification-only claim for the exact already-admitted account export.
/// It contains no credential, secret-read grant or spending authorization.
pub(crate) struct AccountRevealAuthorization {
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    intent: Zeroizing<[u8; EXPORT_INTENT_BYTES]>,
    generation: u64,
    deadline: Instant,
}

impl AccountRevealAuthorization {
    pub(crate) fn deadline(&self) -> Instant {
        self.deadline
    }
}

pub(crate) fn capture_account_authorization(
    lease: &[u8],
) -> Result<AccountRevealAuthorization, VaultNativeStatus> {
    viewing_api::begin_selected_disclosure(|owner, current| {
        let SessionState::ExportAuthorizing(value) = &owner.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if value.kind != ExportKind::Account
            || value.verified_until.is_some()
            || lease != value.lease.as_slice()
            || value.viewing.generation() != current.generation()
            || !std::ptr::eq(value.viewing.identity(), current.identity())
        {
            return Err(VaultNativeStatus::InvalidLease);
        }
        Ok(AccountRevealAuthorization {
            lease: Zeroizing::new(*value.lease),
            intent: Zeroizing::new(*value.intent),
            generation: value.viewing.generation(),
            deadline: protected_action_deadline()?,
        })
    })?
}

pub(crate) fn authorize_account(
    authorization: AccountRevealAuthorization,
) -> Result<(), VaultNativeStatus> {
    viewing_api::begin_selected_disclosure(|owner, current| {
        let SessionState::ExportAuthorizing(value) = &mut owner.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if value.kind != ExportKind::Account
            || value.verified_until.is_some()
            || *value.lease != *authorization.lease
            || *value.intent != *authorization.intent
            || value.viewing.generation() != authorization.generation
            || value.viewing.generation() != current.generation()
            || !std::ptr::eq(value.viewing.identity(), current.identity())
        {
            return Err(VaultNativeStatus::InvalidLease);
        }
        if Instant::now() >= authorization.deadline {
            return Err(VaultNativeStatus::Expired);
        }
        value.verified_until = Some(authorization.deadline);
        Ok(())
    })?
}

#[cfg(test)]
pub(crate) fn authorize_account_for_test(lease: &VaultNativeToken) {
    // Metadata/QR fixture helpers do not exercise credential admission. The
    // wallet API tests separately use the real durable verification protocol.
    authorize_account(capture_account_authorization(&lease.bytes).unwrap()).unwrap();
}

fn take_authorization(
    lease: &VaultNativeToken,
) -> Result<(viewing_api::SelectedExportClaim, ExportKind), VaultNativeStatus> {
    viewing_api::take_selected_export_viewing(|owner| {
        let SessionState::ExportAuthorizing(value) = &owner.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if *value.lease != lease.bytes {
            return Err(VaultNativeStatus::InvalidLease);
        }
        if value.kind == ExportKind::Account {
            let deadline = value
                .verified_until
                .ok_or(VaultNativeStatus::InvalidLease)?;
            if Instant::now() >= deadline {
                owner.state = SessionState::Idle;
                return Err(VaultNativeStatus::Expired);
            }
        }
        let SessionState::ExportAuthorizing(value) =
            std::mem::replace(&mut owner.state, SessionState::Idle)
        else {
            unreachable!("export authorizing state was checked above")
        };
        let generation = value.viewing.generation();
        let kind = value.kind;
        let authorization = value.viewing;
        owner.state = SessionState::Exporting(ExportingSession {
            verified_until: value.verified_until,
            lease: value.lease,
            kind,
            intent: value.intent,
            generation,
        });
        Ok((authorization, kind))
    })
}

fn clear_exact(lease: &VaultNativeToken) {
    let _ = native_api::with_owner(|owner| {
        if matches!(active_handle(&owner.state), Some(current) if current == &lease.bytes) {
            owner.state = SessionState::Idle;
        }
    });
}

fn prepare_disclosure(
    viewing: &viewing_api::SelectedDisclosureClaim,
    kind: ExportKind,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let identity = viewing.identity();
    match kind {
        ExportKind::Account => {
            let message = ZeroizingExportMessage(Message::AccountExport(viewing.account_export()?));
            message
                .0
                .encode_zeroizing()
                .map_err(|_| VaultNativeStatus::ResponseLimit)
        }
        ExportKind::ReceiveAddress => {
            let account = identity.signing_account().account_context();
            let mut index = [0; 11];
            getrandom::fill(&mut index).map_err(|_| VaultNativeStatus::Unavailable)?;
            if index == [0; 11] {
                return Err(VaultNativeStatus::Unavailable);
            }
            // Only the switched key receives; without it there is no address.
            let address = Zeroizing::new(
                account
                    .shielded_receive_address(index)
                    .ok_or(VaultNativeStatus::Unavailable)?,
            );
            let quantum_safe = identity
                .prepared_pq_receive_address()
                .ok_or(VaultNativeStatus::Unavailable)?;
            display::receive_address_display(&address, quantum_safe, account.network())
                .map(Zeroizing::new)
                .map_err(|_| VaultNativeStatus::ResponseLimit)
        }
    }
}

struct ZeroizingExportMessage(Message);

impl Drop for ZeroizingExportMessage {
    fn drop(&mut self) {
        if let Message::AccountExport(export) = &mut self.0 {
            export.canonical_ufvk.zeroize();
        }
    }
}

fn finish(lease: &VaultNativeToken) -> Result<VaultNativeFinishResult, VaultNativeStatus> {
    let (authorization, kind) = take_authorization(lease)?;
    let encoded = prepare_disclosure(authorization.viewing(), kind);
    let mut encoded = match encoded {
        Ok(bytes) if !bytes.is_empty() && bytes.len() <= MAX_OUTPUT_BYTES => bytes,
        Ok(_) => {
            clear_exact(lease);
            return Err(VaultNativeStatus::ResponseLimit);
        }
        Err(status) => {
            clear_exact(lease);
            return Err(status);
        }
    };
    viewing_api::publish_selected_disclosure(authorization.viewing(), |owner, current| {
        if !current {
            if matches!(active_handle(&owner.state), Some(value) if value == &lease.bytes) {
                owner.state = SessionState::Idle;
            }
            return Err(VaultNativeStatus::ViewingStale);
        }
        let SessionState::Exporting(value) = &owner.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if *value.lease != lease.bytes
            || value.kind != kind
            || value.generation != authorization.viewing().generation()
        {
            return Err(VaultNativeStatus::InvalidLease);
        }
        let SessionState::Exporting(value) =
            std::mem::replace(&mut owner.state, SessionState::Idle)
        else {
            unreachable!("exporting state was checked above")
        };
        if value.verified_until.is_some_and(release_expired) {
            return Err(VaultNativeStatus::Expired);
        }
        // Moving the intent through the terminal state proves the original
        // approval binding was retained without exposing it in the response.
        drop(value.intent);
        Ok(VaultNativeFinishResult {
            status: VaultNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *encoded)),
        })
    })?
}

/// Starts one explicit native account disclosure. The exact kind and 32-byte
/// UI intent remain bound to the returned one-use lease until retirement.
///
/// # Safety
/// `intent` must remain valid, readable, and unchanged for `intent_len` bytes
/// during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_export_begin(
    kind: u32,
    intent: *const u8,
    intent_len: usize,
) -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if intent.is_null() || intent_len != EXPORT_INTENT_BYTES {
            return Err(VaultNativeStatus::InvalidInput);
        }
        let mut owned_intent = Zeroizing::new([0; EXPORT_INTENT_BYTES]);
        // SAFETY: The exact length was checked above, and the caller contract
        // keeps this intent valid and unchanged without concurrent mutation.
        owned_intent.copy_from_slice(unsafe { std::slice::from_raw_parts(intent, intent_len) });
        if owned_intent.iter().all(|byte| *byte == 0) {
            return Err(VaultNativeStatus::InvalidInput);
        }
        begin(ExportKind::try_from(kind)?, owned_intent, Instant::now())
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(lease) => VaultNativeLeaseResult::success(lease),
        Err(status) => VaultNativeLeaseResult::failure(status),
    }
}

/// Completes the exact disclosure from its native selected viewing identity.
/// Kind one returns the canonical account map. Kind two returns a plain
/// Orchard-only address and its matching local QR matrix. Kind three returns
/// the prepared key-0 PQ address and its QR without derivation or authorization.
/// No protected record, seed, or passphrase is accepted by this API.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_export_finish(lease: VaultNativeToken) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| finish(&lease))).unwrap_or_else(|_| {
        clear_exact(&lease);
        Err(VaultNativeStatus::Internal)
    });
    result.unwrap_or_else(VaultNativeFinishResult::failure)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_export_cancel(lease: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if crate::viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        native_api::with_owner(|owner| {
            if !matches!(active_handle(&owner.state), Some(value) if value == &lease.bytes) {
                return VaultNativeStatus::InvalidLease;
            }
            owner.state = SessionState::Idle;
            VaultNativeStatus::Ok
        })
        .unwrap_or(VaultNativeStatus::Internal)
    })
    .unwrap_or(VaultNativeStatus::Internal)
}

#[cfg(test)]
pub(crate) fn export_for_test(kind: u32) -> VaultNativeFinishResult {
    let intent = [kind as u8; EXPORT_INTENT_BYTES];
    // SAFETY: The test-owned intent remains readable during this synchronous call.
    let begun = unsafe { vault_custody_export_begin(kind, intent.as_ptr(), intent.len()) };
    if begun.status != VaultNativeStatus::Ok {
        return VaultNativeFinishResult::failure(begun.status);
    }
    if kind == ACCOUNT_EXPORT_KIND {
        authorize_account_for_test(&begun.lease);
    }
    vault_custody_export_finish(begun.lease)
}

#[cfg(test)]
mod tests;
