//! One round owns its review, approval lease and completed response.
use super::*;
use vizor_vault_store::native_operation::PreparedHwksRound;
use vizor_vault_store::native_vault::{VaultMaterial, VaultSigningRoundFinishError};
use zeroize::Zeroize as _;

pub(super) type RoundRequest = Box<SigningRoundRequest>;
pub(super) type RoundReceived = SigningRoundRequestReceiveStatus;
pub(super) struct RoundReassembler(Box<SigningRoundRequestReassembler>);
impl RoundReassembler {
    pub(super) fn new() -> Self {
        Self(Box::new(SigningRoundRequestReassembler::new_untimed()))
    }
    pub(super) fn receive(
        &mut self,
        fragment: &[u8],
        now: Duration,
    ) -> Result<RoundReceived, VaultNativeStatus> {
        self.0
            .receive(fragment, now)
            .map_err(|error| intake::map_receive(fragment, error))
    }
}
pub type RoundReviewBinding = SigningRoundReviewBinding;
/// The one-use lease an approval grants. It is generated or copied straight into
/// this owner and erased on every exit; on the heap, a move copies no lease bytes.
pub(super) struct ApprovalLease(Box<[u8; HANDLE_BYTES]>);

impl ApprovalLease {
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
    Pczt(Box<PreparedSigningRound>),
    Hwks(Box<PreparedHwksRound>),
}
impl RoundPrepared {
    /// Returns the approved operation and its fresh one-use lease, already owned.
    pub(super) fn approve(
        self,
        observed: RoundReviewBinding,
    ) -> Result<(RoundOperation, ApprovalLease), VaultNativeStatus> {
        use vizor_vault_store::native_operation::SigningRoundApprovalError;

        let approval = match self {
            Self::Hwks(prepared) => prepared
                .approve(observed)
                .map(|op| RoundOperation::Hwks(Box::new(op))),
            Self::Pczt(prepared) => {
                #[cfg(not(test))]
                let approval = prepared.approve(observed);
                #[cfg(test)]
                let approval = if crate::one_time_policy::POLICY.enabled()
                    && prepared.requires_one_time_address_verification()
                {
                    prepared.approve_one_time_fixture(observed)
                } else {
                    prepared.approve(observed)
                };
                approval.map(|op| RoundOperation::Pczt(Box::new(op)))
            }
        };
        let operation = approval.map_err(|error| match error {
            SigningRoundApprovalError::OneTimeAddressVerificationDisabled => {
                VaultNativeStatus::OneTimeAddressVerificationDisabled
            }
            SigningRoundApprovalError::BindingMismatch => VaultNativeStatus::BindingMismatch,
            SigningRoundApprovalError::EntropyUnavailable => VaultNativeStatus::Unavailable,
        })?;
        let lease = ApprovalLease::copy_of(match &operation {
            RoundOperation::Pczt(op) => op.lease_bytes(),
            RoundOperation::Hwks(op) => op.lease_bytes(),
        });
        Ok((operation, lease))
    }
}
pub(super) enum RoundOperation {
    Pczt(Box<NativeSigningRoundOperation>),
    Hwks(Box<NativeSigningRoundOperation<PreparedHwksRound>>),
}
/// A signed response, before it is published.
pub(super) struct RoundCompleted {
    pub(super) response: RoundResponse,
}

impl RoundOperation {
    pub(super) fn into_prepared(self) -> RoundPrepared {
        match self {
            Self::Pczt(op) => RoundPrepared::Pczt(Box::new(op.into_prepared())),
            Self::Hwks(op) => RoundPrepared::Hwks(Box::new(op.into_prepared())),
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

        let completed = match self {
            Self::Hwks(op) => material.finish_hwks_authorized(
                *op,
                lease,
                authorization.passphrase(),
                &identity,
                crate::zeroizing_allocator::Scope::enter,
            ),
            Self::Pczt(op) => match authorization.passphrase() {
                Some(passphrase) => material.finish_signing_round_with_passphrase_authorized(
                    *op, lease, passphrase, &identity,
                ),
                None => material.finish_signing_round_authorized(*op, lease, &identity),
            },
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
        let response = completed.into_response();
        Ok(RoundCompleted {
            response: RoundResponse {
                completed: response,
                encoder: Mutex::new(None),
            },
        })
    }
}

pub(super) struct RoundResponse {
    completed: CompletedSigningRoundResponse,
    encoder: Mutex<Option<display::ResponseEncoder>>,
}
impl RoundResponse {
    pub(super) fn canonical_response(&self) -> &[u8] {
        self.completed.canonical_response()
    }
    pub(super) fn geometry(
        &self,
    ) -> Result<display::SigningRoundResponseGeometry, crate::StableError> {
        let size = self.canonical_response().len();
        let encoder = display::ResponseEncoder::new(
            self.response(),
            size,
            display::SPEND_RESPONSE_FRAGMENT_BYTES,
        )?;
        let geometry = encoder.geometry(size, self.response().limit())?;
        *self
            .encoder
            .lock()
            .map_err(|_| crate::StableError::TransportLimit)? = Some(encoder);
        Ok(geometry)
    }
    pub(super) fn metadata(
        &self,
        geometry: display::SigningRoundResponseGeometry,
    ) -> Result<Zeroizing<Vec<u8>>, crate::StableError> {
        display::signing_round_response_display(self.completed.response(), geometry)
    }
    pub(super) fn frame(
        &self,
        expected: display::SigningRoundResponseGeometry,
        index: usize,
    ) -> Result<display::QrFrame, crate::StableError> {
        display::ResponseEncoder::frame(&self.encoder, self.response(), expected, index)
    }
    pub(super) fn response(&self) -> &vizor_vault_protocol::signing_round::SigningRoundResponse {
        self.completed.response()
    }
}
