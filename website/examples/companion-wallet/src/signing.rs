//! Build a signing request, then verify and apply Vault's response.

use std::time::Instant;

use pczt::{
    Pczt,
    roles::signer::{Signer, SpendAuthSignature},
};
use vizor_vault_core::{
    MAX_PCZT_BYTES, SupportedConsensusBranch,
    signing_round_verification::{
        PreparedCustodyFreeRound, SigningRoundLimits, SigningRoundPrepareError,
        VerifiedCustodyFreeRound, prepare_request,
    },
    spend::SpendPolicy,
};
use vizor_vault_protocol::{
    ActionSignature, PoolId, RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus,
    },
};

use crate::{Error, RequestRefusal, pairing::PairedAccount};

// ANCHOR: build_request
/// One transaction to sign: a fresh random identifier and its compact PCZT.
pub struct Transaction {
    pub request_id: [u8; 32],
    pub compact_pczt: Vec<u8>,
}

pub fn build_request(
    account: &PairedAccount,
    operation_id: [u8; 32],
    transactions: Vec<Transaction>,
) -> Result<SigningRoundRequest, Error> {
    let network = account.network();
    let commitment = account.context().account_export().account_commitment;
    let children = transactions
        .into_iter()
        .zip(0..)
        .map(|(tx, ordinal)| {
            let id = RequestId::new(tx.request_id);
            let request = SigningRequest::new(id, network, commitment, tx.compact_pczt)?;
            Ok(SigningRoundRequestChild::new(ordinal, request))
        })
        .collect::<Result<Vec<_>, Error>>()?;
    SigningRoundRequest::new(
        LogicalOperationId::new(operation_id),
        network,
        commitment,
        children,
    )
    .map_err(|error| match error {
        // Too much for one request. Use more requests with fewer transactions.
        vizor_vault_protocol::Error::ResourceLimit => Error::Request(RequestRefusal::TooLarge),
        error => error.into(),
    })
}
// ANCHOR_END: build_request

// ANCHOR: prepare
/// Runs Vault's own validation before showing anything to the user. Keep the
/// result: it is the only thing that can verify the response.
pub fn prepare(
    account: &PairedAccount,
    request: SigningRoundRequest,
) -> Result<PreparedCustodyFreeRound, Error> {
    let first = request.children()[0].request();
    let branch = SupportedConsensusBranch::from_pczt(first.pczt(), MAX_PCZT_BYTES)
        .map_err(|error| Error::Request(unreadable(error)))?;
    let policy = SpendPolicy::provisional_exact(request.network(), branch);
    let limits = SigningRoundLimits::for_signing_request()
        .map_err(|_| Error::Request(RequestRefusal::Invalid))?;
    prepare_request(account.context(), policy, request, limits)
        .map_err(|error| Error::Request(refusal(error)))
}
// ANCHOR_END: prepare

/// An oversized transaction fails here, before `prepare_request` can name the limit.
fn unreadable(error: vizor_vault_core::Error) -> RequestRefusal {
    use vizor_vault_core::Error as E;
    match error {
        E::PcztTooLarge | E::CollectionTooLarge => RequestRefusal::TooLarge,
        _ => RequestRefusal::Unsupported,
    }
}

fn refusal(error: SigningRoundPrepareError) -> RequestRefusal {
    use SigningRoundPrepareError as E;
    match error {
        E::ResourceLimit => RequestRefusal::TooLarge,
        E::NetworkMismatch => RequestRefusal::Network,
        E::ConsensusBranchExpiry | E::ExpiryOutOfRange => RequestRefusal::Expiry,
        E::UnsupportedConsensusBranch | E::UnsupportedSapling | E::MixedPurpose => {
            RequestRefusal::Unsupported
        }
        E::ExternalSaplingRecipient | E::SaplingNewFunds | E::OrchardInflow => {
            RequestRefusal::PoolPolicy
        }
        _ => RequestRefusal::Invalid,
    }
}

// ANCHOR: response_scanner
pub struct ResponseScanner {
    reassembler: SigningRoundResponseReassembler,
    started: Instant,
}

impl ResponseScanner {
    /// The size limit comes from the prepared request, never from the QR code.
    pub fn new(prepared: &PreparedCustodyFreeRound) -> Self {
        Self {
            reassembler: SigningRoundResponseReassembler::for_pending_untimed(
                prepared.requires_bonsai(),
            ),
            started: Instant::now(),
        }
    }

    pub fn receive(&mut self, frame: &[u8]) -> Result<Option<Box<SigningRoundResponse>>, Error> {
        match self.reassembler.receive(frame, self.started.elapsed())? {
            SigningRoundResponseReceiveStatus::Complete(response) => Ok(Some(response)),
            _ => Ok(None),
        }
    }
}
// ANCHOR_END: response_scanner

// ANCHOR: verify
/// A complete scan is not proof. This checks that the response belongs to the
/// exact request and that every signature is valid.
pub fn verify(
    prepared: PreparedCustodyFreeRound,
    response: &SigningRoundResponse,
) -> Result<VerifiedCustodyFreeRound, Error> {
    let bytes = response.encode_sensitive()?;
    prepared
        .verify_response(&bytes)
        .map_err(|_| Error::InvalidResponse)
}
// ANCHOR_END: verify

// ANCHOR: apply
/// Adds verified Orchard and Ironwood signatures to the original PCZT, the one
/// your wallet kept. `sighash` comes from the review of the same transaction.
pub fn apply_shielded_signatures(
    original_pczt: &[u8],
    sighash: [u8; 32],
    signatures: &[ActionSignature],
) -> Result<Vec<u8>, Error> {
    let mut original = Pczt::parse(original_pczt).map_err(|_| Error::OriginalMismatch)?;
    original
        .resolve_fields()
        .map_err(|_| Error::OriginalMismatch)?;
    let mut signer = Signer::new(original).map_err(|_| Error::OriginalMismatch)?;
    if signer.shielded_sighash() != sighash {
        return Err(Error::OriginalMismatch);
    }
    for signature in signatures {
        let pool = match signature.pool {
            PoolId::Orchard => orchard::ValuePool::Orchard,
            PoolId::Ironwood => orchard::ValuePool::Ironwood,
            // Each needs its own signer call.
            PoolId::Transparent | PoolId::Sapling | PoolId::QuantumSafe => {
                return Err(Error::Request(RequestRefusal::Unsupported));
            }
        };
        signer
            .apply_orchard_spend_auth_signature(&SpendAuthSignature::from_parts(
                pool,
                signature.action_index as usize,
                signature.compact()?,
            ))
            .map_err(|_| Error::InvalidResponse)?;
    }
    signer
        .finish()
        .serialize()
        .map_err(|_| Error::OriginalMismatch)
}
// ANCHOR_END: apply
