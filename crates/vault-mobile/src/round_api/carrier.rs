//! The kinds of request one round owner can carry.
//!
//! A request is an ordinary signing round or one experimental post-quantum
//! payment. The owner's scan, session, lease, lifetime, replay and cleanup are the
//! same for both and never ask which one they hold. To native code a post-quantum
//! request is a complete operation of one round with one member, a payment.

use super::*;
use crate::pq_transparent_api::{self, PqPrepared, PqSigned};
use vault_protocol::{
    ReassemblyLifetime, RequestDigest, RequestId, ReviewHash, UrMessageType,
    pq_transparent::{PqTransparentReassembler, PqTransparentReceiveStatus, PqTransparentRequest},
};
use vault_store::native_vault::{VaultMaterial, VaultSigningRoundFinishError};
use zeroize::Zeroize as _;

pub(super) enum RoundRequest {
    Round(Box<SigningRoundRequest>),
    Pq(PqTransparentRequest),
}

/// A post-quantum request as the only round of its own operation.
fn single_round(
    id: RequestId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    digest: RequestDigest,
) -> RoundRequestIdentity {
    RoundRequestIdentity {
        operation_id: LogicalOperationId::new(*id.as_bytes()),
        network,
        account_commitment,
        manifest_digest: LogicalManifestDigest::new(*digest.as_bytes()),
        round_index: 0,
        expected_prefix: None,
        round_digest: SigningRoundDigest::new(*digest.as_bytes()),
        first_ordinal: 0,
        end_ordinal: 1,
    }
}

impl RoundRequest {
    pub(super) fn identity(&self) -> Result<RoundRequestIdentity, VaultNativeStatus> {
        match self {
            Self::Round(request) => RoundRequestIdentity::from_request(request),
            Self::Pq(request) => Ok(single_round(
                request.request_id(),
                request.network(),
                request.account_commitment(),
                request.request_digest(),
            )),
        }
    }
}

pub(super) enum RoundReceived {
    Pending {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Duplicate {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Complete(RoundRequest),
}

/// The first fragment's type selects one kind for the rest of the scan.
pub(super) struct RoundReassembler {
    lifetime: ReassemblyLifetime,
    selected: Option<SelectedReassembler>,
}

enum SelectedReassembler {
    Round(Box<SigningRoundRequestReassembler>),
    Pq(Box<PqTransparentReassembler<PqTransparentRequest>>),
}

fn pq_received<T>(
    status: PqTransparentReceiveStatus<T>,
    request: fn(T) -> RoundRequest,
) -> RoundReceived {
    match status {
        PqTransparentReceiveStatus::Pending {
            unique_fragments,
            expected_fragments,
        } => RoundReceived::Pending {
            unique_fragments,
            expected_fragments,
        },
        PqTransparentReceiveStatus::Duplicate {
            unique_fragments,
            expected_fragments,
        } => RoundReceived::Duplicate {
            unique_fragments,
            expected_fragments,
        },
        PqTransparentReceiveStatus::Complete(value) => RoundReceived::Complete(request(value)),
    }
}

impl RoundReassembler {
    pub(super) fn new(lifetime: qr_lifetime::QrLifetime) -> Self {
        Self {
            lifetime: if lifetime.deadline().is_some() {
                ReassemblyLifetime::Timed
            } else {
                ReassemblyLifetime::Untimed
            },
            selected: None,
        }
    }

    pub(super) fn receive(
        &mut self,
        fragment: &str,
        now: Duration,
    ) -> Result<RoundReceived, VaultNativeStatus> {
        let kind = vault_protocol::ur_message_type(fragment);
        if kind == UrMessageType::PqRequest {
            pq_transparent_api::admit_scan()?;
        }
        let lifetime = self.lifetime;
        let received = match self.selected.get_or_insert_with(|| match kind {
            UrMessageType::PqRequest => {
                SelectedReassembler::Pq(Box::new(PqTransparentReassembler::requests(lifetime)))
            }
            _ => SelectedReassembler::Round(Box::new(match lifetime {
                ReassemblyLifetime::Timed => SigningRoundRequestReassembler::new(),
                ReassemblyLifetime::Untimed => SigningRoundRequestReassembler::new_untimed(),
            })),
        }) {
            SelectedReassembler::Round(reassembler) => {
                reassembler
                    .receive(fragment, now)
                    .map(|status| match status {
                        SigningRoundRequestReceiveStatus::Pending {
                            unique_fragments,
                            expected_fragments,
                        } => RoundReceived::Pending {
                            unique_fragments,
                            expected_fragments,
                        },
                        SigningRoundRequestReceiveStatus::Duplicate {
                            unique_fragments,
                            expected_fragments,
                        } => RoundReceived::Duplicate {
                            unique_fragments,
                            expected_fragments,
                        },
                        SigningRoundRequestReceiveStatus::Complete(request) => {
                            RoundReceived::Complete(RoundRequest::Round(request))
                        }
                    })
            }
            SelectedReassembler::Pq(reassembler) => reassembler
                .receive(fragment, now)
                .map(|status| pq_received(status, RoundRequest::Pq)),
        };
        received.map_err(|error| intake::map_receive(fragment, error))
    }
}

/// The review hash that the user's approval must name.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RoundReviewBinding {
    Round(SigningRoundReviewBinding),
    Pq(ReviewHash),
}

impl RoundReviewBinding {
    pub const fn as_bytes(&self) -> &[u8; 32] {
        match self {
            Self::Round(binding) => binding.as_bytes(),
            Self::Pq(hash) => hash.as_bytes(),
        }
    }
}

/// The one-use lease an approval grants. It is generated or copied straight into
/// this owner and erased on every exit; on the heap, a move copies no lease bytes.
pub(super) struct ApprovalLease(Box<[u8; HANDLE_BYTES]>);

impl ApprovalLease {
    fn fresh() -> Result<Self, VaultNativeStatus> {
        let mut lease = Self(Box::new([0; HANDLE_BYTES]));
        crate::fill_random_handle(&mut lease.0).map_err(|_| VaultNativeStatus::Unavailable)?;
        Ok(lease)
    }

    fn copy_of(bytes: &[u8; HANDLE_BYTES]) -> Self {
        let mut lease = Self(Box::new([0; HANDLE_BYTES]));
        lease.0.copy_from_slice(bytes);
        lease
    }

    /// Copies the lease into an erasing destination.
    pub(super) fn copy_into(&self, destination: &mut [u8; HANDLE_BYTES]) {
        destination.copy_from_slice(self.0.as_slice());
    }
}

impl Drop for ApprovalLease {
    fn drop(&mut self) {
        self.0.zeroize();
        #[cfg(test)]
        APPROVAL_LEASES_ERASED.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
    }
}

/// How many approval leases have been erased, for tests.
#[cfg(test)]
pub(super) static APPROVAL_LEASES_ERASED: std::sync::atomic::AtomicUsize =
    std::sync::atomic::AtomicUsize::new(0);

pub(super) enum RoundPrepared {
    Round(Box<PreparedSigningRound>),
    Pq(Box<PqPrepared>),
}

impl RoundPrepared {
    /// Returns the approved operation and its fresh one-use lease, already owned.
    pub(super) fn approve(
        self,
        observed: RoundReviewBinding,
    ) -> Result<(RoundOperation, ApprovalLease), VaultNativeStatus> {
        use vault_store::native_operation::SigningRoundApprovalError;
        match (self, observed) {
            (Self::Round(prepared), RoundReviewBinding::Round(observed)) => {
                let operation = prepared.approve(observed).map_err(|error| match error {
                    SigningRoundApprovalError::BindingMismatch => {
                        VaultNativeStatus::BindingMismatch
                    }
                    SigningRoundApprovalError::EntropyUnavailable => VaultNativeStatus::Unavailable,
                })?;
                let lease = ApprovalLease::copy_of(operation.lease_bytes());
                Ok((RoundOperation::Round(Box::new(operation)), lease))
            }
            (Self::Pq(prepared), RoundReviewBinding::Pq(observed))
                if observed == prepared.review().hash() =>
            {
                let lease = ApprovalLease::fresh()?;
                Ok((RoundOperation::Pq(prepared), lease))
            }
            _ => Err(VaultNativeStatus::BindingMismatch),
        }
    }
}

pub(super) enum RoundOperation {
    Round(Box<NativeSigningRoundOperation>),
    Pq(Box<PqPrepared>),
}

/// A signed response, before it is published.
pub(super) struct RoundCompleted {
    pub(super) response: RoundResponse,
    pub(super) prefix: RoundPrefix,
}

impl RoundOperation {
    pub(super) fn into_prepared(self) -> RoundPrepared {
        match self {
            Self::Round(operation) => RoundPrepared::Round(Box::new(operation.into_prepared())),
            Self::Pq(prepared) => RoundPrepared::Pq(prepared),
        }
    }

    /// The caller has already matched `lease` and the current authorization.
    pub(super) fn finish(
        self,
        material: VaultMaterial,
        lease: &[u8; HANDLE_BYTES],
        authorization: &viewing_api::SelectedAuthorizationClaim,
    ) -> Result<RoundCompleted, VaultNativeStatus> {
        let identity = authorization.identity_arc();
        let operation = match self {
            Self::Round(operation) => *operation,
            Self::Pq(prepared) => {
                let digest = *prepared.request().request_digest().as_bytes();
                return Ok(RoundCompleted {
                    response: RoundResponse::Pq(prepared.sign(
                        material,
                        authorization.passphrase(),
                        &identity,
                    )?),
                    prefix: RoundPrefix::Pq(digest),
                });
            }
        };
        let completed = match authorization.passphrase() {
            Some(passphrase) => material.finish_signing_round_with_passphrase_authorized(
                operation, lease, passphrase, &identity,
            ),
            None => material.finish_signing_round_authorized(operation, lease, &identity),
        }
        .map_err(|error| match error {
            VaultSigningRoundFinishError::Material(_) => VaultNativeStatus::SigningFailed,
            VaultSigningRoundFinishError::Round(error) => map_finish(error),
        })?;
        #[cfg(test)]
        let completed = match COMPLETED_RESPONSE_OVERRIDE.with(|value| value.take()) {
            Some(response) => completed
                .replace_response_for_test(response)
                .map_err(|_| VaultNativeStatus::ResponseLimit)?,
            None => completed,
        };
        let canonical = completed
            .response()
            .encode_sensitive()
            .map_err(|_| VaultNativeStatus::ResponseLimit)?;
        if canonical.as_slice() != completed.canonical_response() {
            return Err(VaultNativeStatus::ResponseLimit);
        }
        drop(canonical);
        let (response, prefix) = completed.into_publication_parts();
        Ok(RoundCompleted {
            response: RoundResponse::Round(response),
            prefix: RoundPrefix::Round(Arc::new(prefix)),
        })
    }
}

pub(super) enum RoundResponse {
    Round(CompletedSigningRoundResponse),
    Pq(PqSigned),
}

impl RoundResponse {
    pub(super) fn canonical_response(&self) -> &[u8] {
        match self {
            Self::Round(response) => response.canonical_response(),
            Self::Pq(signed) => signed.canonical(),
        }
    }

    pub(super) fn geometry(
        &self,
    ) -> Result<display::SigningRoundResponseGeometry, crate::StableError> {
        match self {
            Self::Round(response) => display::signing_round_response_geometry(response.response()),
            Self::Pq(signed) => display::pq_transparent_response_geometry(signed.response()),
        }
    }

    pub(super) fn metadata(
        &self,
        geometry: display::SigningRoundResponseGeometry,
    ) -> Result<Zeroizing<Vec<u8>>, crate::StableError> {
        match self {
            Self::Round(response) => {
                display::signing_round_response_display(response.response(), geometry)
            }
            Self::Pq(signed) => display::pq_response_display(
                signed.response().request_id(),
                signed.response().request_digest(),
                signed.review(),
                geometry,
            ),
        }
    }

    pub(super) fn frame(
        &self,
        expected: display::SigningRoundResponseGeometry,
        index: usize,
    ) -> Result<display::SigningRoundQrFrame, crate::StableError> {
        match self {
            Self::Round(response) => {
                display::signing_round_response_frame(response.response(), expected, index)
            }
            Self::Pq(signed) => {
                display::pq_transparent_response_frame(signed.response(), expected, index)
            }
        }
    }

    #[cfg(test)]
    pub(super) fn response(&self) -> &SigningRoundResponse {
        match self {
            Self::Round(response) => response.response(),
            Self::Pq(_) => panic!("ordinary round response"),
        }
    }
}

/// What a later round would have to continue from. Nothing continues a
/// post-quantum request; its digest only identifies it.
pub(super) enum RoundPrefix {
    Round(Arc<ComputedSigningPrefix>),
    Pq([u8; 32]),
}

impl RoundPrefix {
    pub(super) fn digest(&self) -> [u8; 32] {
        match self {
            Self::Round(prefix) => prefix.digest(),
            Self::Pq(digest) => *digest,
        }
    }

    pub(super) fn continuation(&self) -> Option<Arc<ComputedSigningPrefix>> {
        match self {
            Self::Round(prefix) => Some(Arc::clone(prefix)),
            Self::Pq(_) => None,
        }
    }
}
