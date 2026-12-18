//! One experimental post-quantum transparent request inside the round owner; and
//! the account QR with public keys, outside it.
//!
//! [`crate::round_api`] owns the scan, session, lease, lifetime and cleanup of
//! this request, as it does for a signing round. This module supplies only what
//! differs: admission, the review, and the signature.
//!
//! The account QR with keys takes no request. One protected read of the selected
//! vault, made for that reveal, yields it once. Receive display uses only the
//! prepared viewing identity through the separate export owner.

use crate::{
    MAX_OUTPUT_BYTES, VaultNativeFinishResult, VaultNativeStatus, display,
    experimental_policy::Claim,
    into_buffer, selected_network, vault_api, viewing_api,
    viewing_api::wallet_selection::{self, WalletAction},
};
use sha2::{Digest as _, Sha256};
use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    sync::Mutex,
    time::Instant,
};
use vault_core::bonsai::{PqError, PqReview, PqSpend};
use vault_protocol::{
    ActionSignature, Message, PoolId, ReviewHash,
    pq_transparent::{
        PQ_SIGNATURE_BYTES, PqInputSignature, PqTransparentRequest, PqTransparentResponse,
    },
};
use vault_store::{
    native_operation::{NativePqOperation, PreparedPqOperation, SigningRoundApprovalError},
    native_vault::{
        PAYLOAD_BYTES, VaultMaterial, VaultProcessViewingIdentity, pq_transparent::VaultPqError,
    },
    passphrase::NativePassphrase,
};
use zeroize::Zeroizing;

#[cfg(test)]
thread_local! {
    /// Runs once on this thread between derivation and the final checks.
    pub(crate) static AFTER_PQ_DERIVATION: std::cell::Cell<Option<fn()>> =
        const { std::cell::Cell::new(None) };
}

/// The protected read purpose for account disclosure with Quantum storage keys.
const ACCOUNT_QR_READ: u8 = 6;

/// What a protected read made for a reveal hands on to it: its purpose and deadline,
/// the wallet action that its PIN authorized, and the read's token.
pub(crate) struct RevealRead {
    purpose: u8,
    deadline: Instant,
    action: WalletAction,
    token: Zeroizing<[u8; 32]>,
}

impl RevealRead {
    pub(crate) fn new(
        purpose: u8,
        deadline: Instant,
        action: WalletAction,
        token: Zeroizing<[u8; 32]>,
    ) -> Self {
        Self {
            purpose,
            deadline,
            action,
            token,
        }
    }
}

/// The one reveal that the last protected read allows: the purpose it was read for,
/// a digest of the record it released, the read's deadline, the wallet action the
/// read was authorized for and the read's token. The reveal needs that action still
/// current: Lock, another vault or vault session, a network change or any rewrite of
/// the selected wallet ends it. Releasing the read's token withdraws the grant.
struct RevealGrant {
    purpose: u8,
    record: Zeroizing<[u8; 32]>,
    deadline: Instant,
    action: WalletAction,
    token: Zeroizing<[u8; 32]>,
}

static REVEAL_GRANT: Mutex<Option<RevealGrant>> = Mutex::new(None);

fn record_digest(record: &[u8]) -> Zeroizing<[u8; 32]> {
    Zeroizing::new(Sha256::digest(record).into())
}

/// Called with every protected read of the selected vault. A read made for a reveal,
/// with its one-use grant, allows that reveal of that record once, before the read's
/// deadline and while the read's wallet action is current. Any other read withdraws it.
/// The grant is published under the viewing lock, only if the action is still current
/// there, so nothing that ends the action falls between the check and the grant.
/// `REVEAL_GRANT` is always the innermost lock.
pub(crate) fn note_protected_read(
    granted: Option<RevealRead>,
    record: &[u8],
) -> Result<(), VaultNativeStatus> {
    let deadline = granted.as_ref().map(|read| read.deadline);
    let Some(read) = granted.filter(|read| read.purpose == ACCOUNT_QR_READ) else {
        withdraw_reveal_grant();
        return check_release_deadline(deadline);
    };
    let viewing = viewing_api::healthy_lock().inspect_err(|_| withdraw_reveal_grant())?;
    let grant =
        wallet_selection::action_is_current_in(&viewing, &read.action).then(|| RevealGrant {
            purpose: read.purpose,
            record: record_digest(record),
            deadline: read.deadline,
            action: read.action,
            token: read.token,
        });
    let mut slot = REVEAL_GRANT
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    // Include time spent reopening the record, deriving its digest and waiting for locks.
    *slot = None;
    check_release_deadline(deadline)?;
    *slot = grant;
    Ok(())
}

fn check_release_deadline(deadline: Option<Instant>) -> Result<(), VaultNativeStatus> {
    if deadline.is_some_and(crate::release_expired) {
        return Err(VaultNativeStatus::Expired);
    }
    Ok(())
}

/// Withdraws the reveal grant and the digest it keeps. Lock and every other gate
/// invalidation call it with the gate's read token.
pub(crate) fn withdraw_reveal_grant() {
    *REVEAL_GRANT
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
}

/// Withdraws the grant of the read with this token, as cancelling or releasing that
/// read does after it returned its record.
pub(crate) fn withdraw_reveal_grant_for(token: &[u8]) {
    let mut grant = REVEAL_GRANT
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if grant
        .as_ref()
        .is_some_and(|grant| grant.token.as_slice() == token)
    {
        *grant = None;
    }
}

/// A read for `purpose` by the selected wallet's current action, as in a test. It
/// selects the public test wallet first if the test installed viewing without one.
#[cfg(test)]
pub(crate) fn reveal_read_for_test(purpose: u8, deadline: Instant) -> RevealRead {
    wallet_selection::select_public_wallet_for_test();
    RevealRead::new(
        purpose,
        deadline,
        wallet_selection::current_read_action_for_test(),
        Zeroizing::new([0x77; 32]),
    )
}

/// What an unused protected read for `purpose` of `record` grants, as in a test.
#[cfg(test)]
pub(crate) fn grant_reveal_for_test(purpose: u8, record: &[u8]) {
    note_protected_read(
        Some(reveal_read_for_test(
            purpose,
            Instant::now() + std::time::Duration::from_secs(60),
        )),
        record,
    )
    .unwrap();
}

/// Takes the reveal grant out, so that no later call can use it whatever this one returns.
fn take_reveal_grant() -> Result<Option<RevealGrant>, VaultNativeStatus> {
    Ok(REVEAL_GRANT
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?
        .take())
}

/// Requires the grant of the read made for this reveal, by a wallet action that is
/// still current. A record copied from another read, or kept after its reveal, reveals
/// nothing.
fn check_reveal_grant(
    grant: Option<RevealGrant>,
    purpose: u8,
    record: &[u8],
    viewing: &viewing_api::ViewingOwner,
) -> Result<(), VaultNativeStatus> {
    let grant = grant.ok_or(VaultNativeStatus::BindingMismatch)?;
    if grant.purpose != purpose
        || grant.deadline <= Instant::now()
        || !wallet_selection::action_is_current_in(viewing, &grant.action)
        || *grant.record != *record_digest(record)
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    Ok(())
}

/// The selected authorization and the protected record of the selected vault,
/// for the account QR. The record must come from an unused
/// protected read made for this reveal in this session. The entry point takes that
/// read's grant before argument checks, so a refused call uses it up too. Check it
/// against the current wallet action and selection before deriving any keys.
fn authorized_read(
    payload: &[u8],
    purpose: u8,
    grant: Option<RevealGrant>,
) -> Result<(viewing_api::SelectedAuthorizationClaim, VaultMaterial), VaultNativeStatus> {
    let authorization = {
        let viewing = viewing_api::healthy_lock()?;
        let authorization =
            viewing_api::selected_authorization_claim(&viewing, viewing.generation)?;
        check_reveal_grant(grant, purpose, payload, &viewing)?;
        authorization
    };
    let material = vault_api::selected_material(payload)?;
    if !viewing_api::selected_authorization_is_current(&authorization)? {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    Ok((authorization, material))
}

/// Lock or another selected vault during derivation refuses the result, as it
/// refuses a signature.
fn still_authorized(
    authorization: &viewing_api::SelectedAuthorizationClaim,
) -> Result<(), VaultNativeStatus> {
    #[cfg(test)]
    if let Some(hook) = AFTER_PQ_DERIVATION.take() {
        hook();
    }
    if !viewing_api::selected_authorization_is_current(authorization)? {
        return Err(VaultNativeStatus::ViewingStale);
    }
    Ok(())
}

/// Derives the selected vault's account QR with its Quantum storage keys and its
/// QR display. The selected authorization must hold until the display returns.
fn account_qr(
    payload: &[u8],
    grant: Option<RevealGrant>,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    // Lock and selection changes drain this worker, so they wait for the seed to go.
    let _worker = crate::wallet_api::Worker::begin();
    let (authorization, material) = authorized_read(payload, ACCOUNT_QR_READ, grant)?;
    let identity = authorization.identity_arc();
    // A hidden vault uses the passphrase of its native context, never one from the caller.
    let keys = material
        .pq_account_keys(authorization.passphrase(), &identity)
        .map_err(map_signing)?;
    still_authorized(&authorization)?;
    // The account export of the account QR without keys, from the same viewing
    // identity, with the keys as its information key 23.
    let account = authorization.account_export()?.with_pq_keys(Some(keys));
    let canonical = Message::AccountExport(account)
        .encode_sensitive()
        .map_err(|_| VaultNativeStatus::ResponseLimit)?;
    display::account_bytes_display(&canonical)
        .map(Zeroizing::new)
        .map_err(|_| VaultNativeStatus::ResponseLimit)
}

/// Returns the selected vault's account QR with Quantum storage keys 0 and 1
/// for the selected network.
/// The caller passes the protected record from a fresh read with purpose 6.
/// Nothing is stored.
///
/// # Safety
/// `payload` must remain readable and unchanged for `len` bytes during this call,
/// with no concurrent mutation, and the native caller must clear it after the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_pq_account_qr(
    payload: *const u8,
    len: usize,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        let grant = take_reveal_grant()?;
        let deadline = grant.as_ref().map(|grant| grant.deadline);
        if payload.is_null() || len != PAYLOAD_BYTES {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The exact length was checked above, and the caller contract
        // keeps this region valid and unchanged without concurrent mutation.
        let mut encoded = account_qr(unsafe { std::slice::from_raw_parts(payload, len) }, grant)?;
        if encoded.is_empty() || encoded.len() > MAX_OUTPUT_BYTES {
            return Err(VaultNativeStatus::ResponseLimit);
        }
        // The one-use grant was consumed before derivation. Its time budget
        // still applies to the completed display at the native handoff.
        check_release_deadline(deadline)?;
        Ok(VaultNativeFinishResult {
            status: VaultNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *encoded)),
        })
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(VaultNativeFinishResult::failure)
}

/// The store binds the request to this identity at both review and finish.
fn require_selected_network(
    identity: &VaultProcessViewingIdentity,
) -> Result<(), VaultNativeStatus> {
    if identity.signing_account().account_context().network() != selected_network() {
        return Err(VaultNativeStatus::NetworkMismatch);
    }
    Ok(())
}

/// One reviewed request. Only approved finish proves its ownership claims.
pub(crate) struct PqPrepared {
    operation: PreparedPqOperation,
}

impl PqPrepared {
    /// Reviews a request without the seed or a signing-setting gate.
    pub(crate) fn new(
        identity: &VaultProcessViewingIdentity,
        request: PqTransparentRequest,
    ) -> Result<(Self, Claim), VaultNativeStatus> {
        require_selected_network(identity)?;
        let operation = identity
            .prepare_pq_transparent(request)
            .map_err(map_review)?;
        Ok((Self { operation }, Claim::unrestricted()))
    }

    pub(crate) fn request(&self) -> &PqTransparentRequest {
        self.operation.request()
    }

    pub(crate) fn review(&self) -> &PqReview {
        self.operation.review()
    }

    /// Every response to a request has one size, known from what it spends.
    pub(crate) fn projected_response_bytes(&self) -> Result<usize, VaultNativeStatus> {
        let pq = |inputs: usize| -> Result<Vec<_>, _> {
            (0..)
                .take(inputs)
                .map(|index| PqInputSignature::new(index, &[0; PQ_SIGNATURE_BYTES]))
                .collect()
        };
        let transparent = |inputs: usize| -> Vec<_> {
            (0..)
                .take(inputs)
                .map(|action_index| ActionSignature {
                    pool: PoolId::Transparent,
                    action_index,
                    signature: [0; 64].into(),
                })
                .collect()
        };
        match self.review().spend() {
            PqSpend::PqCoins { inputs } => pq(inputs)
                .and_then(|signatures| PqTransparentResponse::new(self.request(), signatures)),
            PqSpend::LinkedTex { inputs } => pq(inputs).and_then(|parent| {
                PqTransparentResponse::for_linked_tex(self.request(), parent, transparent(1))
            }),
            PqSpend::MoveIn { inputs } => {
                PqTransparentResponse::for_transparent_inputs(self.request(), transparent(inputs))
            }
        }
        .and_then(|response| response.encode())
        .map(|canonical| canonical.len())
        .map_err(|_| VaultNativeStatus::ResponseLimit)
    }

    pub(crate) fn approve(self, observed: ReviewHash) -> Result<PqApproved, VaultNativeStatus> {
        let operation = self
            .operation
            .approve(observed)
            .map_err(|error| match error {
                SigningRoundApprovalError::BindingMismatch => VaultNativeStatus::BindingMismatch,
                SigningRoundApprovalError::EntropyUnavailable => VaultNativeStatus::Unavailable,
            })?;
        Ok(PqApproved { operation })
    }
}

pub(crate) struct PqApproved {
    operation: NativePqOperation,
}

impl PqApproved {
    pub(crate) fn lease_bytes(&self) -> &[u8; 32] {
        self.operation.lease_bytes()
    }

    pub(crate) fn into_prepared(self) -> PqPrepared {
        PqPrepared {
            operation: self.operation.into_prepared(),
        }
    }

    /// Signs the approved review after proving every ownership claim in it.
    pub(crate) fn sign(
        self,
        material: VaultMaterial,
        lease: &[u8; 32],
        passphrase: Option<&NativePassphrase>,
        identity: &VaultProcessViewingIdentity,
    ) -> Result<PqSigned, VaultNativeStatus> {
        require_selected_network(identity)?;
        let review = self.operation.review_hash();
        let response = material
            .finish_pq_transparent_authorized(self.operation, lease, passphrase, identity)
            .map_err(map_signing)?;
        let canonical = response
            .encode()
            .map_err(|_| VaultNativeStatus::ResponseLimit)?;
        Ok(PqSigned {
            response,
            canonical,
            review,
        })
    }
}

/// One signed response and the review it was approved under.
pub(crate) struct PqSigned {
    response: PqTransparentResponse,
    canonical: Zeroizing<Vec<u8>>,
    review: ReviewHash,
}

impl PqSigned {
    pub(crate) fn response(&self) -> &PqTransparentResponse {
        &self.response
    }

    pub(crate) fn canonical(&self) -> &[u8] {
        &self.canonical
    }

    pub(crate) fn review(&self) -> ReviewHash {
        self.review
    }
}

fn map_review(error: PqError) -> VaultNativeStatus {
    match error {
        PqError::WrongNetwork => VaultNativeStatus::NetworkMismatch,
        PqError::WrongAccount
        | PqError::Funding
        | PqError::KeyOrigin
        | PqError::NotOwned
        | PqError::ReviewChanged => VaultNativeStatus::BindingMismatch,
        PqError::MultipleExternalRecipients => VaultNativeStatus::MultipleExternalRecipients,
        PqError::ResourceLimit => VaultNativeStatus::ResourceLimit,
        PqError::Unsupported | PqError::InputCount => VaultNativeStatus::UnsupportedRequest,
        PqError::ExpiryOutOfRange => VaultNativeStatus::ExpiryOutOfRange,
        PqError::ExpiresBeforeActivation => VaultNativeStatus::ConsensusBranchExpiry,
        PqError::Malformed | PqError::Outpoint | PqError::Amounts => {
            VaultNativeStatus::InvalidInput
        }
        PqError::Signing => VaultNativeStatus::SigningFailed,
    }
}

/// After authorization, `BindingMismatch` means that the protected record is not
/// the selected vault. A false claim in the request is not that fault.
///
/// Review already checked ordinary keys against the stored account key, so
/// `NotOwned` here means the seed doesn't own a claimed post-quantum key.
fn map_signing(error: VaultPqError) -> VaultNativeStatus {
    match error {
        VaultPqError::LeaseMismatch => VaultNativeStatus::InvalidLease,
        VaultPqError::IdentityMismatch => VaultNativeStatus::BindingMismatch,
        VaultPqError::Request(PqError::WrongNetwork) => VaultNativeStatus::NetworkMismatch,
        VaultPqError::Request(PqError::NotOwned) => VaultNativeStatus::PqTransparentNotOwned,
        VaultPqError::Request(PqError::MultipleExternalRecipients) => {
            VaultNativeStatus::MultipleExternalRecipients
        }
        VaultPqError::Material(_) | VaultPqError::Request(_) => VaultNativeStatus::SigningFailed,
    }
}

#[cfg(test)]
mod status_tests {
    use super::*;

    #[test]
    fn review_and_signing_keep_the_multiple_recipient_refusal() {
        assert_eq!(
            map_review(PqError::MultipleExternalRecipients),
            VaultNativeStatus::MultipleExternalRecipients
        );
        assert_eq!(
            map_signing(VaultPqError::Request(PqError::MultipleExternalRecipients)),
            VaultNativeStatus::MultipleExternalRecipients
        );
    }
}
