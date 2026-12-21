//! One round owns its review, approval lease and completed response.
use super::*;
use vault_store::native_vault::{VaultMaterial, VaultSigningRoundFinishError};
use zeroize::Zeroize as _;

pub(super) type RoundRequest = Box<SigningRoundRequest>;
pub(super) type RoundReceived = SigningRoundRequestReceiveStatus;

enum ReassemblerKind {
    Unset,
    Ur(Box<SigningRoundRequestReassembler>),
    Binary(Box<vault_protocol::BinaryQrReassembler>),
}

pub(super) struct RoundReassembler(ReassemblerKind);

impl RoundReassembler {
    pub(super) fn new() -> Self {
        Self(ReassemblerKind::Unset)
    }

    pub(super) fn receive_bytes(
        &mut self,
        bytes: &[u8],
        now: Duration,
    ) -> Result<RoundReceived, VaultNativeStatus> {
        let is_binary = vault_protocol::is_binary_qr_frame_prefix(bytes);
        if matches!(self.0, ReassemblerKind::Unset) {
            self.0 = if is_binary {
                ReassemblerKind::Binary(Box::new(vault_protocol::BinaryQrReassembler::for_family(
                    vault_protocol::UrMessageType::RoundRequest,
                    false,
                    false,
                )))
            } else {
                ReassemblerKind::Ur(Box::new(SigningRoundRequestReassembler::new_untimed()))
            };
        }
        match &mut self.0 {
            ReassemblerKind::Ur(ur_rx) => {
                let Ok(fragment) = std::str::from_utf8(bytes) else {
                    return Err(VaultNativeStatus::InvalidInput);
                };
                ur_rx
                    .receive(fragment, now)
                    .map_err(|error| intake::map_receive(fragment, error))
            }
            ReassemblerKind::Binary(bin_rx) => {
                if !is_binary {
                    return Err(VaultNativeStatus::InvalidInput);
                }
                match bin_rx.receive_bytes(bytes, now) {
                    Ok(vault_protocol::BinaryQrReceiveStatus::Incomplete {
                        unique_fragments,
                        expected_fragments,
                    }) => Ok(SigningRoundRequestReceiveStatus::Pending {
                        unique_fragments,
                        expected_fragments,
                    }),
                    Ok(vault_protocol::BinaryQrReceiveStatus::Duplicate {
                        unique_fragments,
                        expected_fragments,
                    }) => Ok(SigningRoundRequestReceiveStatus::Duplicate {
                        unique_fragments,
                        expected_fragments,
                    }),
                    Ok(vault_protocol::BinaryQrReceiveStatus::Complete(
                        vault_protocol::Message::SigningRoundRequest(req),
                    )) => Ok(SigningRoundRequestReceiveStatus::Complete(req)),
                    Ok(vault_protocol::BinaryQrReceiveStatus::Complete(_)) => {
                        Err(VaultNativeStatus::UnsupportedRequest)
                    }
                    Err(error) => Err(intake::map_receive_bytes(bytes, error)),
                }
            }
            ReassemblerKind::Unset => unreachable!("initialized above"),
        }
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

pub(super) struct RoundPrepared(pub(super) Box<PreparedSigningRound>);
impl RoundPrepared {
    /// Returns the approved operation and its fresh one-use lease, already owned.
    pub(super) fn approve(
        self,
        observed: RoundReviewBinding,
    ) -> Result<(RoundOperation, ApprovalLease), VaultNativeStatus> {
        use vault_store::native_operation::SigningRoundApprovalError;

        let prepared = self.0;
        let operation = prepared.approve(observed).map_err(|error| match error {
            SigningRoundApprovalError::BindingMismatch => VaultNativeStatus::BindingMismatch,
            SigningRoundApprovalError::EntropyUnavailable => VaultNativeStatus::Unavailable,
        })?;
        let lease = ApprovalLease::copy_of(operation.lease_bytes());
        Ok((RoundOperation(Box::new(operation)), lease))
    }
}
pub(super) struct RoundOperation(Box<NativeSigningRoundOperation>);
/// A signed response, before it is published.
pub(super) struct RoundCompleted {
    pub(super) response: RoundResponse,
}

impl RoundOperation {
    pub(super) fn into_prepared(self) -> RoundPrepared {
        RoundPrepared(Box::new(self.0.into_prepared()))
    }
    /// The caller has already matched `lease` and the current authorization.
    pub(super) fn finish(
        self,
        material: VaultMaterial,
        lease: &[u8; HANDLE_BYTES],
        authorization: &viewing_api::SelectedAuthorizationClaim,
    ) -> Result<RoundCompleted, VaultNativeStatus> {
        let identity = authorization.identity_arc();

        let operation = *self.0;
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
    ) -> Result<display::SigningRoundQrFrame, crate::StableError> {
        display::ResponseEncoder::frame(&self.encoder, self.response(), expected, index)
    }
    pub(super) fn response(&self) -> &vault_protocol::signing_round::SigningRoundResponse {
        self.completed.response()
    }
}
