//! Canonical closed-codec request and response for one logical signing round.
//!
//! These kind-2/kind-3 eleven-field envelopes are deliberately not admitted by
//! [`crate::Message`]. The current seven-field kind-2/kind-3 messages remain the
//! canonical child primitives until the complete unified pipeline is ported.
//!
//! This codec binds public metadata. It does not authenticate declared graph
//! edges, reconstruct native prefix state, validate PCZT facts, verify
//! signatures, or authorize signing. In particular, a later-round prefix digest
//! is only a comparison value for already-owned native state.

use std::{collections::HashSet, time::Duration};

use minicbor::{Decoder, Encoder, data::Type};
use sha2::{Digest as _, Sha256};
use zeroize::{Zeroize, Zeroizing};

use crate::{
    AccountCommitment, ActionSignature, BoundedReceiveStatus, BoundedUrReassembler, Error,
    MAX_ACTION_SIGNATURES, MAX_ENVELOPE_BYTES, MAX_PCZT_BYTES,
    MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, MAX_SIGNING_ROUND_MEMBERS, NetworkId, PROTOCOL_VERSION,
    PoolId, RequestDigest, RequestId, ReviewHash, SIGNING_ROUND_REQUEST_UR_ADMISSION,
    STANDARD_UR_ADMISSION, SigningRequest, SigningResponse, decode_internal_signing_request,
    encode_internal_signing_request, encode_signing_response,
    logical_manifest::{LogicalManifestDigest, LogicalOperationId, LogicalSigningManifest},
    read_fixed,
    sensitive::{CountingWriter, SensitiveWriter},
    validate_action_signatures,
};

pub const UNIFIED_SIGNING_ROUND_REQUEST_KIND: u8 = 2;
pub const UNIFIED_SIGNING_ROUND_RESPONSE_KIND: u8 = 3;

const ROUND_REQUEST_DOMAIN: &[u8] = b"zcash-offline-signer/unified-spend-round/request/v1\0";
const REQUEST_CHILD_MIN_ENCODED_BYTES: usize = 112;
const RESPONSE_CHILD_MIN_ENCODED_BYTES: usize = 212;

/// Bounded transport progress for one closed-codec signing-round request.
#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundRequestReceiveStatus {
    Pending {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Duplicate {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Complete(Box<SigningRoundRequest>),
}

/// Reassembles only closed-codec [`SigningRoundRequest`] values.
///
/// This uses the closed signing-round request admission profile without
/// admitting the eleven-field envelope to
/// [`crate::Message`]. Any error clears the pending session.
pub struct SigningRoundRequestReassembler {
    inner: BoundedUrReassembler,
}

impl Default for SigningRoundRequestReassembler {
    fn default() -> Self {
        Self::new()
    }
}

impl SigningRoundRequestReassembler {
    /// Creates a reassembler with the canonical 120-second timeout.
    pub fn new() -> Self {
        Self {
            inner: BoundedUrReassembler::new(
                crate::ReassemblyLifetime::Timed,
                SIGNING_ROUND_REQUEST_UR_ADMISSION,
            ),
        }
    }

    /// Creates a reassembler whose session does not expire with elapsed time.
    ///
    /// Clock-regression and resource-limit checks remain active.
    pub fn new_untimed() -> Self {
        Self {
            inner: BoundedUrReassembler::new(
                crate::ReassemblyLifetime::Untimed,
                SIGNING_ROUND_REQUEST_UR_ADMISSION,
            ),
        }
    }

    pub fn reset(&mut self) {
        self.inner.reset();
    }

    /// Cancels the pending session and discards all accumulated state.
    pub fn cancel(&mut self) {
        self.reset();
    }

    pub fn receive(
        &mut self,
        fragment: &str,
        now: Duration,
    ) -> Result<SigningRoundRequestReceiveStatus, Error> {
        self.inner
            .receive(fragment, now, SigningRoundRequest::decode)
            .map(|status| match status {
                BoundedReceiveStatus::Incomplete {
                    unique_fragments,
                    expected_fragments,
                } => SigningRoundRequestReceiveStatus::Pending {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                } => SigningRoundRequestReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Complete(request) => {
                    SigningRoundRequestReceiveStatus::Complete(Box::new(request))
                }
            })
    }
}

/// Bounded transport progress for one closed-codec signing-round response.
#[derive(Debug, PartialEq, Eq)]
pub enum SigningRoundResponseReceiveStatus {
    Pending {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Duplicate {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Complete(Box<SigningRoundResponse>),
}

/// Reassembles only closed-codec [`SigningRoundResponse`] values.
///
/// This shares the global transport's byte, fragment, attempt, duplicate and
/// timeout limits without admitting the eleven-field envelope to
/// [`crate::Message`]. Any error clears the pending session. Callers must pass
/// nondecreasing elapsed time measured from one monotonic epoch for the
/// lifetime of a pending session. The inherited guard rejects any receive time
/// before the preceding receive time.
///
/// Completion proves only canonical structural decoding. It does not verify
/// signatures, PCZT facts, request or prefix bindings, or checkpoints. It also
/// does not prove erasure of the inherited receive decoder, allocator, camera,
/// or operating-system copies.
pub struct SigningRoundResponseReassembler {
    inner: BoundedUrReassembler,
}

impl Default for SigningRoundResponseReassembler {
    fn default() -> Self {
        Self::new()
    }
}

impl SigningRoundResponseReassembler {
    /// Creates a reassembler with the canonical 120-second timeout.
    pub fn new() -> Self {
        Self {
            inner: BoundedUrReassembler::new(
                crate::ReassemblyLifetime::Timed,
                STANDARD_UR_ADMISSION,
            ),
        }
    }

    /// Creates a reassembler whose session does not expire with elapsed time.
    ///
    /// Clock-regression and resource-limit checks remain active.
    pub fn new_untimed() -> Self {
        Self {
            inner: BoundedUrReassembler::new(
                crate::ReassemblyLifetime::Untimed,
                STANDARD_UR_ADMISSION,
            ),
        }
    }

    pub fn reset(&mut self) {
        self.inner.reset();
    }

    /// Cancels the pending session and discards all accumulated state.
    pub fn cancel(&mut self) {
        self.reset();
    }

    pub fn receive(
        &mut self,
        fragment: &str,
        now: Duration,
    ) -> Result<SigningRoundResponseReceiveStatus, Error> {
        self.inner
            .receive(fragment, now, SigningRoundResponse::decode)
            .map(|status| match status {
                BoundedReceiveStatus::Incomplete {
                    unique_fragments,
                    expected_fragments,
                } => SigningRoundResponseReceiveStatus::Pending {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                } => SigningRoundResponseReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Complete(response) => {
                    SigningRoundResponseReceiveStatus::Complete(Box::new(response))
                }
            })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct SigningRoundDigest([u8; 32]);

impl SigningRoundDigest {
    pub const fn new(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct AcceptedPrefixDigest([u8; 32]);

impl AcceptedPrefixDigest {
    pub const fn new(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SigningRoundRequestChild {
    global_ordinal: u32,
    request: SigningRequest,
}

impl SigningRoundRequestChild {
    pub const fn new(global_ordinal: u32, request: SigningRequest) -> Self {
        Self {
            global_ordinal,
            request,
        }
    }

    pub const fn global_ordinal(&self) -> u32 {
        self.global_ordinal
    }

    pub const fn request(&self) -> &SigningRequest {
        &self.request
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SigningRoundRequest {
    operation_id: LogicalOperationId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    manifest_digest: LogicalManifestDigest,
    manifest: Option<LogicalSigningManifest>,
    round_index: u32,
    expected_prefix_digest: Option<AcceptedPrefixDigest>,
    children: Vec<SigningRoundRequestChild>,
    round_digest: SigningRoundDigest,
}

impl SigningRoundRequest {
    /// Constructs round zero, which carries the complete logical manifest.
    pub fn round_zero(
        manifest: LogicalSigningManifest,
        children: Vec<SigningRoundRequestChild>,
    ) -> Result<Self, Error> {
        let value = Self::from_parts(
            manifest.operation_id(),
            manifest.network(),
            manifest.account_commitment(),
            manifest.digest(),
            Some(manifest),
            0,
            None,
            children,
        )?;
        value.validate_against_embedded_manifest()?;
        value.ensure_envelope_bound()?;
        Ok(value)
    }

    /// Constructs a later-round wire value.
    ///
    /// The result is structural only. Call [`Self::validate_against_manifest`]
    /// against the native-owned complete manifest before treating it as an
    /// admissible round. The prefix digest never recreates that native state.
    #[allow(clippy::too_many_arguments)]
    pub fn later(
        operation_id: LogicalOperationId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        manifest_digest: LogicalManifestDigest,
        round_index: u32,
        expected_prefix_digest: AcceptedPrefixDigest,
        children: Vec<SigningRoundRequestChild>,
    ) -> Result<Self, Error> {
        if round_index == 0 {
            return Err(invalid("later round index"));
        }
        let value = Self::from_parts(
            operation_id,
            network,
            account_commitment,
            manifest_digest,
            None,
            round_index,
            Some(expected_prefix_digest),
            children,
        )?;
        value.ensure_envelope_bound()?;
        Ok(value)
    }

    #[allow(clippy::too_many_arguments)]
    fn from_parts(
        operation_id: LogicalOperationId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        manifest_digest: LogicalManifestDigest,
        manifest: Option<LogicalSigningManifest>,
        round_index: u32,
        expected_prefix_digest: Option<AcceptedPrefixDigest>,
        children: Vec<SigningRoundRequestChild>,
    ) -> Result<Self, Error> {
        validate_request_shape(
            network,
            account_commitment,
            round_index,
            manifest.as_ref(),
            expected_prefix_digest,
            &children,
        )?;
        let round_digest = compute_round_digest(RequestParts {
            operation_id,
            network,
            account_commitment,
            manifest_digest,
            manifest: manifest.as_ref(),
            round_index,
            expected_prefix_digest,
            children: &children,
        })?;
        Ok(Self {
            operation_id,
            network,
            account_commitment,
            manifest_digest,
            manifest,
            round_index,
            expected_prefix_digest,
            children,
            round_digest,
        })
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        check_input_envelope(bytes)?;
        let mut decoder = Decoder::new(bytes);
        if decoder.array().map_err(|_| Error::CborDecode)? != Some(11) {
            return Err(Error::CborShape);
        }
        let version = decoder.u8().map_err(|_| Error::CborDecode)?;
        if version != PROTOCOL_VERSION {
            return Err(Error::UnsupportedVersion(version));
        }
        let kind = decoder.u8().map_err(|_| Error::CborDecode)?;
        if kind != UNIFIED_SIGNING_ROUND_REQUEST_KIND {
            return Err(Error::UnsupportedMessageKind(kind));
        }
        let operation_id = LogicalOperationId::new(read_fixed::<32>(&mut decoder)?);
        let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
        let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);
        let manifest_digest = LogicalManifestDigest::new(read_fixed::<32>(&mut decoder)?);
        let manifest = decode_optional_manifest(&mut decoder)?;
        let round_index = decoder.u32().map_err(|_| Error::CborDecode)?;
        let expected_prefix_digest = decode_optional_prefix(&mut decoder)?;
        let count = read_count(&mut decoder, bytes.len(), REQUEST_CHILD_MIN_ENCODED_BYTES)?;
        if count > MAX_SIGNING_ROUND_MEMBERS {
            return Err(invalid("too many round members"));
        }
        let mut children = Vec::with_capacity(count);
        for _ in 0..count {
            if decoder.array().map_err(|_| Error::CborDecode)? != Some(2) {
                return Err(Error::CborShape);
            }
            let global_ordinal = decoder.u32().map_err(|_| Error::CborDecode)?;
            let child_bytes = decoder.bytes().map_err(|_| Error::CborDecode)?;
            if child_bytes.len() > MAX_ENVELOPE_BYTES {
                return Err(Error::EnvelopeTooLarge(child_bytes.len()));
            }
            let request = decode_internal_signing_request(child_bytes)?;
            children.push(SigningRoundRequestChild::new(global_ordinal, request));
        }
        let claimed_digest = SigningRoundDigest(read_fixed::<32>(&mut decoder)?);
        if decoder.position() != bytes.len() {
            return Err(Error::TrailingCbor);
        }
        let mut value = Self::from_parts(
            operation_id,
            network,
            account_commitment,
            manifest_digest,
            manifest,
            round_index,
            expected_prefix_digest,
            children,
        )?;
        if value.round_digest != claimed_digest {
            return Err(invalid("round digest"));
        }
        value.validate_against_embedded_manifest()?;
        if Zeroizing::new(value.encode()?).as_slice() != bytes {
            return Err(Error::NonCanonicalCbor);
        }
        value.round_digest = claimed_digest;
        Ok(value)
    }

    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        validate_request_shape(
            self.network,
            self.account_commitment,
            self.round_index,
            self.manifest.as_ref(),
            self.expected_prefix_digest,
            &self.children,
        )?;
        self.validate_against_embedded_manifest()?;
        let parts = RequestParts::from(self);
        if compute_round_digest(parts)? != self.round_digest {
            return Err(invalid("round digest"));
        }
        check_envelope(encode_request(parts)?)
    }

    /// Validates public round metadata against the complete native-owned manifest.
    ///
    /// This does not validate PCZT facts or declared dependency edges.
    pub fn validate_against_manifest(
        &self,
        manifest: &LogicalSigningManifest,
    ) -> Result<(), Error> {
        if self.operation_id != manifest.operation_id()
            || self.network != manifest.network()
            || self.account_commitment != manifest.account_commitment()
            || self.manifest_digest != manifest.digest()
        {
            return Err(invalid("manifest binding"));
        }
        let round_index = usize::try_from(self.round_index).map_err(|_| invalid("round index"))?;
        let round = manifest
            .rounds()
            .get(round_index)
            .ok_or(invalid("round index"))?;
        if round.round_index() != self.round_index {
            return Err(invalid("round index"));
        }
        let start = usize::try_from(round.start_ordinal()).map_err(|_| invalid("round range"))?;
        let end =
            usize::try_from(round.end_ordinal_exclusive()).map_err(|_| invalid("round range"))?;
        let expected = manifest
            .children()
            .get(start..end)
            .ok_or(invalid("round range"))?;
        if expected.len() != self.children.len() {
            return Err(invalid("round children"));
        }
        for (declared, actual) in expected.iter().zip(&self.children) {
            if declared.ordinal() != actual.global_ordinal
                || declared.request_id() != actual.request.request_id
                || declared.request_digest() != actual.request.request_digest
            {
                return Err(invalid("round children"));
            }
        }
        if self.round_index == 0 {
            let embedded = self
                .manifest
                .as_ref()
                .ok_or(invalid("round zero manifest"))?;
            if embedded != manifest {
                return Err(invalid("embedded manifest"));
            }
        }
        Ok(())
    }

    fn validate_against_embedded_manifest(&self) -> Result<(), Error> {
        if let Some(manifest) = &self.manifest {
            self.validate_against_manifest(manifest)?;
        }
        Ok(())
    }

    fn ensure_envelope_bound(&self) -> Result<(), Error> {
        self.encode().map(|bytes| drop(Zeroizing::new(bytes)))
    }

    pub const fn operation_id(&self) -> LogicalOperationId {
        self.operation_id
    }

    pub const fn network(&self) -> NetworkId {
        self.network
    }

    pub const fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    pub const fn manifest_digest(&self) -> LogicalManifestDigest {
        self.manifest_digest
    }

    pub const fn manifest(&self) -> Option<&LogicalSigningManifest> {
        self.manifest.as_ref()
    }

    pub const fn round_index(&self) -> u32 {
        self.round_index
    }

    pub const fn expected_prefix_digest(&self) -> Option<AcceptedPrefixDigest> {
        self.expected_prefix_digest
    }

    pub fn children(&self) -> &[SigningRoundRequestChild] {
        &self.children
    }

    pub const fn round_digest(&self) -> SigningRoundDigest {
        self.round_digest
    }

    /// Consumes a canonical round-zero request and returns its exact typed
    /// manifest allocation.
    ///
    /// The manifest remains data supplied by the request. Moving it does not
    /// grant prefix acceptance, publication, or continuation authority.
    pub fn into_round_zero_manifest(mut self) -> Result<LogicalSigningManifest, Error> {
        if self.round_index != 0 || self.expected_prefix_digest.is_some() {
            return Err(invalid("round zero manifest"));
        }
        self.validate_against_embedded_manifest()?;
        self.encode()?;
        self.manifest.take().ok_or(invalid("round zero manifest"))
    }
}

#[derive(Clone, Copy)]
struct RequestParts<'a> {
    operation_id: LogicalOperationId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    manifest_digest: LogicalManifestDigest,
    manifest: Option<&'a LogicalSigningManifest>,
    round_index: u32,
    expected_prefix_digest: Option<AcceptedPrefixDigest>,
    children: &'a [SigningRoundRequestChild],
}

impl<'a> From<&'a SigningRoundRequest> for RequestParts<'a> {
    fn from(value: &'a SigningRoundRequest) -> Self {
        Self {
            operation_id: value.operation_id,
            network: value.network,
            account_commitment: value.account_commitment,
            manifest_digest: value.manifest_digest,
            manifest: value.manifest.as_ref(),
            round_index: value.round_index,
            expected_prefix_digest: value.expected_prefix_digest,
            children: &value.children,
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct SigningRoundResponseItem {
    global_ordinal: u32,
    response: SigningResponse,
}

impl SigningRoundResponseItem {
    pub const fn new(global_ordinal: u32, response: SigningResponse) -> Self {
        Self {
            global_ordinal,
            response,
        }
    }

    pub const fn global_ordinal(&self) -> u32 {
        self.global_ordinal
    }

    pub const fn response(&self) -> &SigningResponse {
        &self.response
    }
}

impl Drop for SigningRoundResponseItem {
    fn drop(&mut self) {
        for signature in &mut self.response.signatures {
            signature.signature.zeroize();
        }
        #[cfg(test)]
        RESPONSE_ITEM_DROPS.with(|count| count.set(count.get() + 1));
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct SigningRoundResponse {
    operation_id: LogicalOperationId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    manifest_digest: LogicalManifestDigest,
    round_index: u32,
    round_digest: SigningRoundDigest,
    aggregate_review_hash: ReviewHash,
    accepted_prefix_digest: AcceptedPrefixDigest,
    children: Vec<SigningRoundResponseItem>,
}

impl SigningRoundResponse {
    pub fn new(
        request: &SigningRoundRequest,
        aggregate_review_hash: ReviewHash,
        accepted_prefix_digest: AcceptedPrefixDigest,
        children: Vec<SigningRoundResponseItem>,
    ) -> Result<Self, Error> {
        let value = Self {
            operation_id: request.operation_id,
            network: request.network,
            account_commitment: request.account_commitment,
            manifest_digest: request.manifest_digest,
            round_index: request.round_index,
            round_digest: request.round_digest,
            aggregate_review_hash,
            accepted_prefix_digest,
            children,
        };
        validate_response_shape(&value)?;
        value.validate_request_metadata(request)?;
        encode_response_sensitive(&value)?;
        Ok(value)
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        check_input_envelope(bytes)?;
        let mut decoder = Decoder::new(bytes);
        if decoder.array().map_err(|_| Error::CborDecode)? != Some(11) {
            return Err(Error::CborShape);
        }
        let version = decoder.u8().map_err(|_| Error::CborDecode)?;
        if version != PROTOCOL_VERSION {
            return Err(Error::UnsupportedVersion(version));
        }
        let kind = decoder.u8().map_err(|_| Error::CborDecode)?;
        if kind != UNIFIED_SIGNING_ROUND_RESPONSE_KIND {
            return Err(Error::UnsupportedMessageKind(kind));
        }
        let operation_id = LogicalOperationId::new(read_fixed::<32>(&mut decoder)?);
        let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
        let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);
        let manifest_digest = LogicalManifestDigest::new(read_fixed::<32>(&mut decoder)?);
        let round_index = decoder.u32().map_err(|_| Error::CborDecode)?;
        let round_digest = SigningRoundDigest(read_fixed::<32>(&mut decoder)?);
        let aggregate_review_hash = ReviewHash(read_fixed::<32>(&mut decoder)?);
        let accepted_prefix_digest = AcceptedPrefixDigest(read_fixed::<32>(&mut decoder)?);
        let count = read_count(&mut decoder, bytes.len(), RESPONSE_CHILD_MIN_ENCODED_BYTES)?;
        if count > MAX_SIGNING_ROUND_MEMBERS {
            return Err(invalid("too many round members"));
        }
        let mut children = Vec::with_capacity(count);
        for _ in 0..count {
            if decoder.array().map_err(|_| Error::CborDecode)? != Some(2) {
                return Err(Error::CborShape);
            }
            let global_ordinal = decoder.u32().map_err(|_| Error::CborDecode)?;
            let child_bytes = decoder.bytes().map_err(|_| Error::CborDecode)?;
            if child_bytes.len() > MAX_ENVELOPE_BYTES {
                return Err(Error::EnvelopeTooLarge(child_bytes.len()));
            }
            let response = decode_child_response_sensitive(child_bytes)?;
            children.push(SigningRoundResponseItem::new(
                global_ordinal,
                response.take(),
            ));
        }
        if decoder.position() != bytes.len() {
            return Err(Error::TrailingCbor);
        }
        let value = Self {
            operation_id,
            network,
            account_commitment,
            manifest_digest,
            round_index,
            round_digest,
            aggregate_review_hash,
            accepted_prefix_digest,
            children,
        };
        validate_response_shape(&value)?;
        if encode_response_sensitive(&value)?.as_slice() != bytes {
            return Err(Error::NonCanonicalCbor);
        }
        Ok(value)
    }

    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        let mut bytes = encode_response_sensitive(self)?;
        Ok(std::mem::take(&mut *bytes))
    }

    /// Encodes the response without ever exposing the canonical bytes through
    /// an ordinary, non-zeroizing allocation.
    pub fn encode_sensitive(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        encode_response_sensitive(self)
    }

    /// Verifies public request, review, and prefix bindings.
    ///
    /// The expected hashes must come from the native validator. This method does
    /// not verify cryptographic signatures, signature coordinates against a
    /// PCZT, graph facts, or the native prefix representation.
    pub fn verify_binding(
        &self,
        request: &SigningRoundRequest,
        expected_aggregate_review_hash: ReviewHash,
        expected_accepted_prefix_digest: AcceptedPrefixDigest,
        expected_child_review_hashes: &[(u32, ReviewHash)],
    ) -> Result<(), Error> {
        self.validate_request_metadata(request)?;
        if self.aggregate_review_hash != expected_aggregate_review_hash
            || self.accepted_prefix_digest != expected_accepted_prefix_digest
            || expected_child_review_hashes.len() != self.children.len()
        {
            return Err(invalid("review binding"));
        }
        for ((ordinal, expected), child) in expected_child_review_hashes.iter().zip(&self.children)
        {
            if *ordinal != child.global_ordinal || *expected != child.response.review_hash {
                return Err(invalid("child review binding"));
            }
        }
        Ok(())
    }

    fn validate_request_metadata(&self, request: &SigningRoundRequest) -> Result<(), Error> {
        if self.operation_id != request.operation_id
            || self.network != request.network
            || self.account_commitment != request.account_commitment
            || self.manifest_digest != request.manifest_digest
            || self.round_index != request.round_index
            || self.round_digest != request.round_digest
            || self.children.len() != request.children.len()
        {
            return Err(invalid("response binding"));
        }
        for (response, request) in self.children.iter().zip(&request.children) {
            if response.global_ordinal != request.global_ordinal
                || response.response.request_id != request.request.request_id
                || response.response.account_commitment != request.request.account_commitment
                || response.response.request_digest != request.request.request_digest
            {
                return Err(invalid("child response binding"));
            }
        }
        Ok(())
    }

    pub const fn operation_id(&self) -> LogicalOperationId {
        self.operation_id
    }

    pub const fn network(&self) -> NetworkId {
        self.network
    }

    pub const fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    pub const fn manifest_digest(&self) -> LogicalManifestDigest {
        self.manifest_digest
    }

    pub const fn round_index(&self) -> u32 {
        self.round_index
    }

    pub const fn round_digest(&self) -> SigningRoundDigest {
        self.round_digest
    }

    pub const fn aggregate_review_hash(&self) -> ReviewHash {
        self.aggregate_review_hash
    }

    pub const fn accepted_prefix_digest(&self) -> AcceptedPrefixDigest {
        self.accepted_prefix_digest
    }

    pub fn children(&self) -> &[SigningRoundResponseItem] {
        &self.children
    }
}

fn validate_request_shape(
    network: NetworkId,
    account_commitment: AccountCommitment,
    round_index: u32,
    manifest: Option<&LogicalSigningManifest>,
    expected_prefix_digest: Option<AcceptedPrefixDigest>,
    children: &[SigningRoundRequestChild],
) -> Result<(), Error> {
    if children.is_empty() {
        return Err(invalid("empty round"));
    }
    if children.len() > MAX_SIGNING_ROUND_MEMBERS {
        return Err(invalid("too many round members"));
    }
    if (round_index == 0) != manifest.is_some()
        || (round_index == 0) == expected_prefix_digest.is_some()
    {
        return Err(invalid("round phase fields"));
    }
    let first = children[0].global_ordinal;
    if round_index == 0 && first != 0 {
        return Err(invalid("round zero ordinal"));
    }
    let mut total_pczt = 0usize;
    let mut request_ids = HashSet::with_capacity(children.len());
    let mut request_digests = HashSet::with_capacity(children.len());
    for (index, child) in children.iter().enumerate() {
        let expected = u32::try_from(index)
            .ok()
            .and_then(|offset| first.checked_add(offset))
            .ok_or(invalid("child ordinal overflow"))?;
        if child.global_ordinal != expected {
            return Err(invalid("child order"));
        }
        if child.request.network != network
            || child.request.account_commitment != account_commitment
        {
            return Err(invalid("child request binding"));
        }
        let encoded = Zeroizing::new(encode_internal_signing_request(&child.request)?);
        if encoded.len() > MAX_ENVELOPE_BYTES {
            return Err(Error::EnvelopeTooLarge(encoded.len()));
        }
        total_pczt = total_pczt
            .checked_add(child.request.pczt().len())
            .ok_or(invalid("PCZT bytes"))?;
        if total_pczt > MAX_PCZT_BYTES {
            return Err(invalid("combined PCZT bytes"));
        }
        if !request_ids.insert(child.request.request_id)
            || !request_digests.insert(child.request.request_digest)
        {
            return Err(invalid("duplicate child request"));
        }
    }
    Ok(())
}

fn validate_response_shape(value: &SigningRoundResponse) -> Result<(), Error> {
    if value.children.is_empty() {
        return Err(invalid("empty round"));
    }
    if value.children.len() > MAX_SIGNING_ROUND_MEMBERS {
        return Err(invalid("too many round members"));
    }
    let first = value.children[0].global_ordinal;
    let mut signature_count = 0usize;
    let mut request_ids = HashSet::with_capacity(value.children.len());
    let mut request_digests = HashSet::with_capacity(value.children.len());
    for (index, child) in value.children.iter().enumerate() {
        let expected = u32::try_from(index)
            .ok()
            .and_then(|offset| first.checked_add(offset))
            .ok_or(invalid("child ordinal overflow"))?;
        if child.global_ordinal != expected {
            return Err(invalid("child order"));
        }
        if child.response.account_commitment != value.account_commitment {
            return Err(invalid("child response binding"));
        }
        validate_action_signatures(&child.response.signatures)?;
        if child
            .response
            .signatures
            .iter()
            .any(|signature| signature.pool == PoolId::Sapling)
        {
            return Err(invalid("Sapling signature"));
        }
        signature_count = signature_count
            .checked_add(child.response.signatures.len())
            .ok_or(Error::ActionSignatureCount(usize::MAX))?;
        if signature_count > MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES {
            return Err(Error::ActionSignatureCount(signature_count));
        }
        if !request_ids.insert(child.response.request_id)
            || !request_digests.insert(child.response.request_digest)
        {
            return Err(invalid("duplicate child response"));
        }
    }
    Ok(())
}

fn compute_round_digest(parts: RequestParts<'_>) -> Result<SigningRoundDigest, Error> {
    let mut counter = Encoder::new(CountingWriter::default());
    encode_request_prefix(&mut counter, parts)?;
    let measured = counter.into_writer().len();
    if measured > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(measured));
    }
    let mut encoder = Encoder::new(SensitiveWriter::with_capacity(measured));
    encode_request_prefix(&mut encoder, parts)?;
    let bytes = encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)?;
    let mut hash = Sha256::new();
    hash.update(ROUND_REQUEST_DOMAIN);
    hash.update(&bytes);
    Ok(SigningRoundDigest(hash.finalize().into()))
}

fn encode_request_prefix<W: minicbor::encode::Write>(
    encoder: &mut Encoder<W>,
    parts: RequestParts<'_>,
) -> Result<(), Error> {
    encoder
        .array(10)
        .and_then(|e| e.u8(PROTOCOL_VERSION))
        .and_then(|e| e.u8(UNIFIED_SIGNING_ROUND_REQUEST_KIND))
        .and_then(|e| e.bytes(parts.operation_id.as_bytes()))
        .and_then(|e| e.u8(parts.network as u8))
        .and_then(|e| e.bytes(parts.account_commitment.as_bytes()))
        .and_then(|e| e.bytes(parts.manifest_digest.as_bytes()))
        .map_err(|_| Error::CborEncode)?;
    encode_optional_manifest(encoder, parts.manifest)?;
    encoder
        .u32(parts.round_index)
        .map_err(|_| Error::CborEncode)?;
    encode_optional_prefix(encoder, parts.expected_prefix_digest)?;
    encode_request_children(encoder, parts.children)
}

fn encode_request(parts: RequestParts<'_>) -> Result<Vec<u8>, Error> {
    let mut counter = Encoder::new(CountingWriter::default());
    encode_request_body(&mut counter, parts)?;
    let measured = counter.into_writer().len();
    if measured > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(measured));
    }
    let mut encoder = Encoder::new(SensitiveWriter::with_capacity(measured));
    encode_request_body(&mut encoder, parts)?;
    let mut bytes = encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)?;
    Ok(std::mem::take(&mut *bytes))
}
fn encode_request_body<W: minicbor::encode::Write>(
    encoder: &mut Encoder<W>,
    parts: RequestParts<'_>,
) -> Result<(), Error> {
    encoder
        .array(11)
        .and_then(|e| e.u8(PROTOCOL_VERSION))
        .and_then(|e| e.u8(UNIFIED_SIGNING_ROUND_REQUEST_KIND))
        .and_then(|e| e.bytes(parts.operation_id.as_bytes()))
        .and_then(|e| e.u8(parts.network as u8))
        .and_then(|e| e.bytes(parts.account_commitment.as_bytes()))
        .and_then(|e| e.bytes(parts.manifest_digest.as_bytes()))
        .map_err(|_| Error::CborEncode)?;
    encode_optional_manifest(encoder, parts.manifest)?;
    encoder
        .u32(parts.round_index)
        .map_err(|_| Error::CborEncode)?;
    encode_optional_prefix(encoder, parts.expected_prefix_digest)?;
    encode_request_children(encoder, parts.children)?;
    encoder
        .bytes(compute_round_digest(parts)?.as_bytes())
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}

fn encode_request_children<W: minicbor::encode::Write>(
    encoder: &mut Encoder<W>,
    children: &[SigningRoundRequestChild],
) -> Result<(), Error> {
    encoder
        .array(children.len() as u64)
        .map_err(|_| Error::CborEncode)?;
    for child in children {
        let encoded = Zeroizing::new(encode_internal_signing_request(&child.request)?);
        encoder
            .array(2)
            .and_then(|e| e.u32(child.global_ordinal))
            .and_then(|e| e.bytes(&encoded))
            .map_err(|_| Error::CborEncode)?;
    }
    Ok(())
}

fn encode_optional_manifest<W: minicbor::encode::Write>(
    encoder: &mut Encoder<W>,
    manifest: Option<&LogicalSigningManifest>,
) -> Result<(), Error> {
    match manifest {
        Some(manifest) => encoder
            .bytes(&manifest.encode()?)
            .map(|_| ())
            .map_err(|_| Error::CborEncode),
        None => encoder.null().map(|_| ()).map_err(|_| Error::CborEncode),
    }
}

fn encode_optional_prefix<W: minicbor::encode::Write>(
    encoder: &mut Encoder<W>,
    prefix: Option<AcceptedPrefixDigest>,
) -> Result<(), Error> {
    match prefix {
        Some(prefix) => encoder
            .bytes(prefix.as_bytes())
            .map(|_| ())
            .map_err(|_| Error::CborEncode),
        None => encoder.null().map(|_| ()).map_err(|_| Error::CborEncode),
    }
}

fn decode_optional_manifest(
    decoder: &mut Decoder<'_>,
) -> Result<Option<LogicalSigningManifest>, Error> {
    match decoder.datatype().map_err(|_| Error::CborDecode)? {
        Type::Null => {
            decoder.null().map_err(|_| Error::CborDecode)?;
            Ok(None)
        }
        Type::Bytes => {
            let bytes = decoder.bytes().map_err(|_| Error::CborDecode)?;
            Ok(Some(LogicalSigningManifest::decode(bytes)?))
        }
        _ => Err(Error::CborShape),
    }
}

fn decode_optional_prefix(
    decoder: &mut Decoder<'_>,
) -> Result<Option<AcceptedPrefixDigest>, Error> {
    match decoder.datatype().map_err(|_| Error::CborDecode)? {
        Type::Null => {
            decoder.null().map_err(|_| Error::CborDecode)?;
            Ok(None)
        }
        Type::Bytes => Ok(Some(AcceptedPrefixDigest(read_fixed::<32>(decoder)?))),
        _ => Err(Error::CborShape),
    }
}

pub(crate) fn encode_response_sensitive(
    value: &SigningRoundResponse,
) -> Result<Zeroizing<Vec<u8>>, Error> {
    validate_response_shape(value)?;
    let mut counter = Encoder::new(CountingWriter::default());
    encode_response_parts(&mut counter, value)?;
    let measured = counter.into_writer().len();
    if measured > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(measured));
    }
    let mut encoder = Encoder::new(SensitiveWriter::with_capacity(measured));
    encode_response_parts(&mut encoder, value)?;
    encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)
}

fn encode_response_parts<W: minicbor::encode::Write>(
    encoder: &mut Encoder<W>,
    value: &SigningRoundResponse,
) -> Result<(), Error> {
    encoder
        .array(11)
        .and_then(|e| e.u8(PROTOCOL_VERSION))
        .and_then(|e| e.u8(UNIFIED_SIGNING_ROUND_RESPONSE_KIND))
        .and_then(|e| e.bytes(value.operation_id.as_bytes()))
        .and_then(|e| e.u8(value.network as u8))
        .and_then(|e| e.bytes(value.account_commitment.as_bytes()))
        .and_then(|e| e.bytes(value.manifest_digest.as_bytes()))
        .and_then(|e| e.u32(value.round_index))
        .and_then(|e| e.bytes(value.round_digest.as_bytes()))
        .and_then(|e| e.bytes(value.aggregate_review_hash.as_bytes()))
        .and_then(|e| e.bytes(value.accepted_prefix_digest.as_bytes()))
        .and_then(|e| e.array(value.children.len() as u64))
        .map_err(|_| Error::CborEncode)?;
    for child in &value.children {
        let encoded = encode_child_response_sensitive(&child.response)?;
        encoder
            .array(2)
            .and_then(|e| e.u32(child.global_ordinal))
            .and_then(|e| e.bytes(&encoded))
            .map_err(|_| Error::CborEncode)?;
    }
    Ok(())
}

fn encode_child_response_sensitive(value: &SigningResponse) -> Result<Zeroizing<Vec<u8>>, Error> {
    let mut counter = Encoder::new(CountingWriter::default());
    encode_signing_response(&mut counter, value)?;
    let measured = counter.into_writer().len();
    let mut encoder = Encoder::new(SensitiveWriter::with_capacity(measured));
    encode_signing_response(&mut encoder, value)?;
    encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)
}

struct SensitiveSigningResponse(Option<SigningResponse>);

impl SensitiveSigningResponse {
    fn take(mut self) -> SigningResponse {
        self.0.take().expect("sensitive response is present")
    }
}

impl Drop for SensitiveSigningResponse {
    fn drop(&mut self) {
        if let Some(response) = &mut self.0 {
            for signature in &mut response.signatures {
                signature.signature.zeroize();
            }
        }
    }
}

fn decode_child_response_sensitive(bytes: &[u8]) -> Result<SensitiveSigningResponse, Error> {
    let mut decoder = Decoder::new(bytes);
    if decoder.array().map_err(|_| Error::CborDecode)? != Some(7) {
        return Err(Error::CborShape);
    }
    let version = decoder.u8().map_err(|_| Error::CborDecode)?;
    if version != PROTOCOL_VERSION {
        return Err(Error::UnsupportedVersion(version));
    }
    let kind = decoder.u8().map_err(|_| Error::CborDecode)?;
    if kind != 3 {
        return Err(invalid("child response kind"));
    }
    let request_id = RequestId(read_fixed::<32>(&mut decoder)?);
    let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);
    let request_digest = RequestDigest(read_fixed::<32>(&mut decoder)?);
    let review_hash = ReviewHash(read_fixed::<32>(&mut decoder)?);
    let count = read_count(&mut decoder, bytes.len(), 69)?;
    if count > MAX_ACTION_SIGNATURES {
        return Err(Error::ActionSignatureCount(count));
    }
    let mut signatures = ZeroizingSignatures::with_capacity(count);
    for _ in 0..count {
        if decoder.array().map_err(|_| Error::CborDecode)? != Some(3) {
            return Err(Error::CborShape);
        }
        signatures.push(ActionSignature {
            pool: PoolId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?,
            action_index: decoder.u32().map_err(|_| Error::CborDecode)?,
            signature: read_fixed::<64>(&mut decoder)?,
        });
    }
    if decoder.position() != bytes.len() {
        return Err(Error::TrailingCbor);
    }
    validate_action_signatures(signatures.as_slice())?;
    if signatures
        .as_slice()
        .iter()
        .any(|signature| signature.pool == PoolId::Sapling)
    {
        return Err(invalid("Sapling signature"));
    }
    let response = SigningResponse {
        request_id,
        account_commitment,
        request_digest,
        review_hash,
        signatures: signatures.take(),
    };
    let response = SensitiveSigningResponse(Some(response));
    if encode_child_response_sensitive(response.0.as_ref().expect("response present"))?.as_slice()
        != bytes
    {
        return Err(Error::NonCanonicalCbor);
    }
    Ok(response)
}

struct ZeroizingSignatures(Option<Vec<ActionSignature>>);

impl ZeroizingSignatures {
    fn with_capacity(capacity: usize) -> Self {
        Self(Some(Vec::with_capacity(capacity)))
    }

    fn push(&mut self, value: ActionSignature) {
        self.0.as_mut().expect("signatures present").push(value);
    }

    fn as_slice(&self) -> &[ActionSignature] {
        self.0.as_deref().expect("signatures present")
    }

    fn take(mut self) -> Vec<ActionSignature> {
        self.0.take().expect("signatures present")
    }
}

impl Drop for ZeroizingSignatures {
    fn drop(&mut self) {
        if let Some(signatures) = &mut self.0 {
            for signature in signatures {
                signature.signature.zeroize();
            }
        }
    }
}

fn read_count(
    decoder: &mut Decoder<'_>,
    input_len: usize,
    minimum_item_bytes: usize,
) -> Result<usize, Error> {
    let raw = decoder
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)?;
    let count = usize::try_from(raw).map_err(|_| invalid("array count"))?;
    if count == 0 {
        return Err(invalid("empty round"));
    }
    let remaining = input_len
        .checked_sub(decoder.position())
        .ok_or(Error::CborDecode)?;
    if count > remaining / minimum_item_bytes {
        return Err(invalid("array count exceeds encoded input"));
    }
    Ok(count)
}

fn check_input_envelope(bytes: &[u8]) -> Result<(), Error> {
    if bytes.len() > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(bytes.len()));
    }
    Ok(())
}

fn check_envelope(bytes: Vec<u8>) -> Result<Vec<u8>, Error> {
    check_input_envelope(&bytes)?;
    Ok(bytes)
}

fn invalid(reason: &'static str) -> Error {
    Error::InvalidSigningRound(reason)
}

#[cfg(test)]
std::thread_local! {
    static RESPONSE_ITEM_DROPS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        Message,
        logical_manifest::{LogicalManifestChild, LogicalManifestEdge, LogicalManifestRound},
    };

    fn request(index: u8, pczt_len: usize) -> SigningRequest {
        SigningRequest::new(
            RequestId([index; 32]),
            NetworkId::Testnet,
            AccountCommitment([9; 32]),
            vec![index; pczt_len],
        )
        .unwrap()
    }

    fn manifest(requests: &[SigningRequest], rounds: &[(u32, u32)]) -> LogicalSigningManifest {
        LogicalSigningManifest::new(
            LogicalOperationId::new([7; 32]),
            NetworkId::Testnet,
            AccountCommitment([9; 32]),
            requests
                .iter()
                .enumerate()
                .map(|(index, request)| {
                    LogicalManifestChild::new(
                        index as u32,
                        request.request_id,
                        request.request_digest,
                    )
                })
                .collect(),
            rounds
                .iter()
                .enumerate()
                .map(|(index, (start, end))| LogicalManifestRound::new(index as u32, *start, *end))
                .collect(),
            if requests.len() > 1 {
                vec![LogicalManifestEdge::new(
                    0,
                    PoolId::Orchard,
                    0,
                    1,
                    PoolId::Orchard,
                    0,
                )]
            } else {
                vec![]
            },
        )
        .unwrap()
    }

    fn children(
        requests: &[SigningRequest],
        start: usize,
        end: usize,
    ) -> Vec<SigningRoundRequestChild> {
        requests[start..end]
            .iter()
            .enumerate()
            .map(|(offset, request)| {
                SigningRoundRequestChild::new((start + offset) as u32, request.clone())
            })
            .collect()
    }

    fn action_signatures(review: u8, count: usize) -> Vec<ActionSignature> {
        (0..count)
            .map(|index| ActionSignature {
                pool: match index % 3 {
                    0 => PoolId::Transparent,
                    1 => PoolId::Orchard,
                    _ => PoolId::Ironwood,
                },
                action_index: (index / 3) as u32,
                signature: [review; 64],
            })
            .collect()
    }

    fn response(request: &SigningRequest, review: u8, signatures: usize) -> SigningResponse {
        SigningResponse::new(
            request.request_id,
            request.account_commitment,
            request.request_digest,
            ReviewHash([review; 32]),
            action_signatures(review, signatures),
        )
        .unwrap()
    }

    fn round_zero(requests: &[SigningRequest], rounds: &[(u32, u32)]) -> SigningRoundRequest {
        SigningRoundRequest::round_zero(
            manifest(requests, rounds),
            children(requests, rounds[0].0 as usize, rounds[0].1 as usize),
        )
        .unwrap()
    }

    #[test]
    fn round_zero_manifest_moves_exactly_and_later_round_cannot_extract_one() {
        let requests = vec![request(1, 3), request(2, 4)];
        let expected = manifest(&requests, &[(0, 1), (1, 2)]);
        let round_zero =
            SigningRoundRequest::round_zero(expected.clone(), children(&requests, 0, 1)).unwrap();
        assert_eq!(round_zero.into_round_zero_manifest().unwrap(), expected);

        let later = SigningRoundRequest::later(
            expected.operation_id(),
            expected.network(),
            expected.account_commitment(),
            expected.digest(),
            1,
            AcceptedPrefixDigest::new([9; 32]),
            children(&requests, 1, 2),
        )
        .unwrap();
        assert_eq!(
            later.into_round_zero_manifest(),
            Err(Error::InvalidSigningRound("round zero manifest"))
        );
    }

    #[test]
    fn internal_child_codec_round_trips_and_matches_current_global_message() {
        let request = request(7, 12);
        let internal = encode_internal_signing_request(&request).unwrap();
        assert_eq!(decode_internal_signing_request(&internal).unwrap(), request);
        assert_eq!(
            Message::SigningRequest(request.clone()).encode().unwrap(),
            internal
        );
        assert_eq!(
            Message::decode(&internal).unwrap(),
            Message::SigningRequest(request)
        );
    }

    #[test]
    fn internal_child_codec_rejects_tamper_and_noncanonical_shapes() {
        let request = request(8, 12);
        let bytes = encode_internal_signing_request(&request).unwrap();

        let mut digest_tamper = bytes.clone();
        *digest_tamper.last_mut().unwrap() ^= 1;
        assert_eq!(
            decode_internal_signing_request(&digest_tamper),
            Err(Error::RequestDigestMismatch)
        );

        let mut trailing = bytes.clone();
        trailing.push(0);
        assert_eq!(
            decode_internal_signing_request(&trailing),
            Err(Error::TrailingCbor)
        );

        let mut indefinite = bytes.clone();
        indefinite[0] = 0x9f;
        assert_eq!(
            decode_internal_signing_request(&indefinite),
            Err(Error::CborShape)
        );

        let mut nonminimal_array = Vec::with_capacity(bytes.len() + 1);
        nonminimal_array.extend_from_slice(&[0x98, 0x07]);
        nonminimal_array.extend_from_slice(&bytes[1..]);
        assert_eq!(
            decode_internal_signing_request(&nonminimal_array),
            Err(Error::NonCanonicalCbor)
        );

        let mut wrong_kind = bytes;
        wrong_kind[2] = 3;
        assert_eq!(
            decode_internal_signing_request(&wrong_kind),
            Err(Error::UnsupportedMessageKind(3))
        );

        let outer = round_zero(&[request], &[(0, 1)]).encode().unwrap();
        assert_eq!(
            decode_internal_signing_request(&outer),
            Err(Error::CborShape)
        );
        assert_eq!(Message::decode(&outer), Err(Error::CborShape));
    }

    #[test]
    fn round_zero_and_later_round_trip_and_global_decoder_rejects() {
        let requests = vec![request(1, 3), request(2, 4), request(3, 5)];
        let manifest = manifest(&requests, &[(0, 1), (1, 3)]);
        let zero =
            SigningRoundRequest::round_zero(manifest.clone(), children(&requests, 0, 1)).unwrap();
        let zero_bytes = zero.encode().unwrap();
        assert_eq!(SigningRoundRequest::decode(&zero_bytes).unwrap(), zero);
        assert_eq!(Message::decode(&zero_bytes), Err(Error::CborShape));

        let later = SigningRoundRequest::later(
            manifest.operation_id(),
            manifest.network(),
            manifest.account_commitment(),
            manifest.digest(),
            1,
            AcceptedPrefixDigest::new([5; 32]),
            children(&requests, 1, 3),
        )
        .unwrap();
        later.validate_against_manifest(&manifest).unwrap();
        let later_bytes = later.encode().unwrap();
        assert_eq!(SigningRoundRequest::decode(&later_bytes).unwrap(), later);
        assert_eq!(Message::decode(&later_bytes), Err(Error::CborShape));

        let child_responses = requests[1..]
            .iter()
            .enumerate()
            .map(|(index, request)| {
                SigningRoundResponseItem::new(
                    (index + 1) as u32,
                    response(request, index as u8 + 1, 3),
                )
            })
            .collect();
        let response = SigningRoundResponse::new(
            &later,
            ReviewHash([8; 32]),
            AcceptedPrefixDigest::new([6; 32]),
            child_responses,
        )
        .unwrap();
        let response_bytes = response.encode().unwrap();
        assert_eq!(
            response.encode_sensitive().unwrap().as_slice(),
            response_bytes
        );
        let request_ur = crate::UrFragmentEncoder::for_signing_round_request(&later, 200).unwrap();
        let response_ur =
            crate::UrFragmentEncoder::for_signing_round_response(&response, 400).unwrap();
        assert!(request_ur.fragment_count() > 0);
        assert!(response_ur.fragment_count() > 0);
        let decoded = SigningRoundResponse::decode(&response_bytes).unwrap();
        decoded
            .verify_binding(
                &later,
                ReviewHash([8; 32]),
                AcceptedPrefixDigest::new([6; 32]),
                &[(1, ReviewHash([1; 32])), (2, ReviewHash([2; 32]))],
            )
            .unwrap();
        assert_eq!(Message::decode(&response_bytes), Err(Error::CborShape));
    }

    #[test]
    fn round_digest_binds_all_ten_request_fields() {
        let requests = vec![request(1, 3), request(2, 4)];
        let manifest = manifest(&requests, &[(0, 1), (1, 2)]);
        let base = SigningRoundRequest::later(
            manifest.operation_id(),
            manifest.network(),
            manifest.account_commitment(),
            manifest.digest(),
            1,
            AcceptedPrefixDigest::new([5; 32]),
            children(&requests, 1, 2),
        )
        .unwrap();
        let variants = [
            SigningRoundRequest::later(
                LogicalOperationId::new([8; 32]),
                base.network,
                base.account_commitment,
                base.manifest_digest,
                1,
                base.expected_prefix_digest.unwrap(),
                base.children.clone(),
            )
            .unwrap(),
            SigningRoundRequest::later(
                base.operation_id,
                NetworkId::Mainnet,
                base.account_commitment,
                base.manifest_digest,
                1,
                base.expected_prefix_digest.unwrap(),
                vec![SigningRoundRequestChild::new(
                    1,
                    SigningRequest::new(
                        RequestId([2; 32]),
                        NetworkId::Mainnet,
                        base.account_commitment,
                        vec![2; 4],
                    )
                    .unwrap(),
                )],
            )
            .unwrap(),
            SigningRoundRequest::later(
                base.operation_id,
                base.network,
                AccountCommitment([4; 32]),
                base.manifest_digest,
                1,
                base.expected_prefix_digest.unwrap(),
                vec![SigningRoundRequestChild::new(
                    1,
                    SigningRequest::new(
                        RequestId([2; 32]),
                        base.network,
                        AccountCommitment([4; 32]),
                        vec![2; 4],
                    )
                    .unwrap(),
                )],
            )
            .unwrap(),
            SigningRoundRequest::later(
                base.operation_id,
                base.network,
                base.account_commitment,
                LogicalManifestDigest::new([3; 32]),
                1,
                base.expected_prefix_digest.unwrap(),
                base.children.clone(),
            )
            .unwrap(),
            SigningRoundRequest::later(
                base.operation_id,
                base.network,
                base.account_commitment,
                base.manifest_digest,
                2,
                base.expected_prefix_digest.unwrap(),
                base.children.clone(),
            )
            .unwrap(),
            SigningRoundRequest::later(
                base.operation_id,
                base.network,
                base.account_commitment,
                base.manifest_digest,
                1,
                AcceptedPrefixDigest::new([6; 32]),
                base.children.clone(),
            )
            .unwrap(),
            SigningRoundRequest::later(
                base.operation_id,
                base.network,
                base.account_commitment,
                base.manifest_digest,
                1,
                base.expected_prefix_digest.unwrap(),
                vec![SigningRoundRequestChild::new(1, request(9, 4))],
            )
            .unwrap(),
        ];
        assert!(
            variants
                .iter()
                .all(|value| value.round_digest != base.round_digest)
        );
        assert_ne!(
            round_zero(&requests, &[(0, 1), (1, 2)]).round_digest,
            base.round_digest
        );
    }

    #[test]
    fn rejects_phase_and_manifest_binding_mismatches() {
        let requests = vec![request(1, 3), request(2, 4)];
        let logical_manifest = manifest(&requests, &[(0, 1), (1, 2)]);
        assert!(
            SigningRoundRequest::later(
                logical_manifest.operation_id(),
                logical_manifest.network(),
                logical_manifest.account_commitment(),
                logical_manifest.digest(),
                0,
                AcceptedPrefixDigest::new([1; 32]),
                children(&requests, 0, 1)
            )
            .is_err()
        );

        let later = SigningRoundRequest::later(
            logical_manifest.operation_id(),
            logical_manifest.network(),
            logical_manifest.account_commitment(),
            logical_manifest.digest(),
            1,
            AcceptedPrefixDigest::new([1; 32]),
            children(&requests, 1, 2),
        )
        .unwrap();
        let wrong = manifest(&requests, &[(0, 2)]);
        assert!(later.validate_against_manifest(&wrong).is_err());
        let wrong_child = SigningRoundRequest::later(
            logical_manifest.operation_id(),
            logical_manifest.network(),
            logical_manifest.account_commitment(),
            logical_manifest.digest(),
            1,
            AcceptedPrefixDigest::new([1; 32]),
            vec![SigningRoundRequestChild::new(1, request(9, 4))],
        )
        .unwrap();
        assert!(
            wrong_child
                .validate_against_manifest(&logical_manifest)
                .is_err()
        );

        let mut reordered = children(&requests, 0, 2);
        reordered.swap(0, 1);
        assert!(SigningRoundRequest::round_zero(logical_manifest.clone(), reordered).is_err());
        assert!(SigningRoundRequest::round_zero(logical_manifest, vec![]).is_err());
    }

    #[test]
    fn rejects_response_binding_signature_and_review_mutations() {
        let requests = vec![request(1, 3), request(2, 4)];
        let request = round_zero(&requests, &[(0, 2)]);
        let valid = || {
            vec![
                SigningRoundResponseItem::new(0, response(&requests[0], 1, 1)),
                SigningRoundResponseItem::new(1, response(&requests[1], 2, 1)),
            ]
        };
        let round_response = SigningRoundResponse::new(
            &request,
            ReviewHash([7; 32]),
            AcceptedPrefixDigest::new([8; 32]),
            valid(),
        )
        .unwrap();
        assert!(
            round_response
                .verify_binding(
                    &request,
                    ReviewHash([6; 32]),
                    AcceptedPrefixDigest::new([8; 32]),
                    &[(0, ReviewHash([1; 32])), (1, ReviewHash([2; 32]))]
                )
                .is_err()
        );
        assert!(
            round_response
                .verify_binding(
                    &request,
                    ReviewHash([7; 32]),
                    AcceptedPrefixDigest::new([9; 32]),
                    &[(0, ReviewHash([1; 32])), (1, ReviewHash([2; 32]))]
                )
                .is_err()
        );
        assert!(
            round_response
                .verify_binding(
                    &request,
                    ReviewHash([7; 32]),
                    AcceptedPrefixDigest::new([8; 32]),
                    &[(0, ReviewHash([1; 32])), (1, ReviewHash([3; 32]))]
                )
                .is_err()
        );

        let mut reordered = valid();
        reordered.swap(0, 1);
        assert!(
            SigningRoundResponse::new(
                &request,
                ReviewHash([7; 32]),
                AcceptedPrefixDigest::new([8; 32]),
                reordered
            )
            .is_err()
        );

        let sapling = SigningResponse::new(
            requests[0].request_id,
            requests[0].account_commitment,
            requests[0].request_digest,
            ReviewHash([1; 32]),
            vec![ActionSignature {
                pool: PoolId::Sapling,
                action_index: 0,
                signature: [1; 64],
            }],
        )
        .unwrap();
        assert!(
            SigningRoundResponse::new(
                &request,
                ReviewHash([7; 32]),
                AcceptedPrefixDigest::new([8; 32]),
                vec![
                    SigningRoundResponseItem::new(0, sapling),
                    SigningRoundResponseItem::new(1, response(&requests[1], 2, 1))
                ]
            )
            .is_err()
        );
    }

    #[test]
    fn enforces_aggregate_signature_and_pczt_budgets() {
        let requests = vec![request(1, 3), request(2, 4)];
        let round_request = round_zero(&requests, &[(0, 2)]);
        assert!(
            SigningRoundResponse::new(
                &round_request,
                ReviewHash([7; 32]),
                AcceptedPrefixDigest::new([8; 32]),
                vec![
                    SigningRoundResponseItem::new(0, response(&requests[0], 1, 48)),
                    SigningRoundResponseItem::new(1, response(&requests[1], 2, 48)),
                ]
            )
            .is_ok()
        );
        assert!(matches!(
            SigningRoundResponse::new(
                &round_request,
                ReviewHash([7; 32]),
                AcceptedPrefixDigest::new([8; 32]),
                vec![
                    SigningRoundResponseItem::new(0, response(&requests[0], 1, 49)),
                    SigningRoundResponseItem::new(1, response(&requests[1], 2, 48)),
                ]
            ),
            Err(Error::ActionSignatureCount(97))
        ));

        assert!(
            SigningResponse::new(
                requests[0].request_id,
                requests[0].account_commitment,
                requests[0].request_digest,
                ReviewHash([1; 32]),
                action_signatures(1, MAX_ACTION_SIGNATURES),
            )
            .is_ok()
        );
        assert!(matches!(
            SigningResponse::new(
                requests[0].request_id,
                requests[0].account_commitment,
                requests[0].request_digest,
                ReviewHash([1; 32]),
                action_signatures(1, MAX_ACTION_SIGNATURES + 1),
            ),
            Err(Error::ActionSignatureCount(65))
        ));
        assert_eq!(crate::MAX_INDEPENDENT_BATCH_ITEMS, 4);

        let oversized = vec![request(3, MAX_PCZT_BYTES), request(4, 1)];
        assert!(
            SigningRoundRequest::round_zero(
                manifest(&oversized, &[(0, 2)]),
                children(&oversized, 0, 2)
            )
            .is_err()
        );
    }

    #[test]
    fn enforces_round_member_budget_before_decode_allocation() {
        let requests = (1..=MAX_SIGNING_ROUND_MEMBERS + 1)
            .map(|index| request(index as u8, 256))
            .collect::<Vec<_>>();
        let allowed_manifest = manifest(
            &requests[..MAX_SIGNING_ROUND_MEMBERS],
            &[(0, MAX_SIGNING_ROUND_MEMBERS as u32)],
        );
        let allowed_request = SigningRoundRequest::round_zero(
            allowed_manifest,
            children(&requests, 0, MAX_SIGNING_ROUND_MEMBERS),
        )
        .unwrap();
        assert_eq!(allowed_request.children().len(), MAX_SIGNING_ROUND_MEMBERS);

        let oversized_manifest =
            manifest(&requests, &[(0, (MAX_SIGNING_ROUND_MEMBERS + 1) as u32)]);
        assert_eq!(
            SigningRoundRequest::round_zero(
                oversized_manifest,
                children(&requests, 0, MAX_SIGNING_ROUND_MEMBERS + 1),
            ),
            Err(Error::InvalidSigningRound("too many round members"))
        );

        let allowed_items = requests[..MAX_SIGNING_ROUND_MEMBERS]
            .iter()
            .enumerate()
            .map(|(index, request)| {
                SigningRoundResponseItem::new(index as u32, response(request, 1, 2))
            })
            .collect::<Vec<_>>();
        let allowed_response = SigningRoundResponse::new(
            &allowed_request,
            ReviewHash([7; 32]),
            AcceptedPrefixDigest::new([8; 32]),
            allowed_items,
        )
        .unwrap();
        assert_eq!(allowed_response.children().len(), MAX_SIGNING_ROUND_MEMBERS);

        let oversized_items = requests
            .iter()
            .enumerate()
            .map(|(index, request)| {
                SigningRoundResponseItem::new(index as u32, response(request, 1, 1))
            })
            .collect();
        assert_eq!(
            SigningRoundResponse::new(
                &allowed_request,
                ReviewHash([7; 32]),
                AcceptedPrefixDigest::new([8; 32]),
                oversized_items,
            ),
            Err(Error::InvalidSigningRound("too many round members"))
        );

        let mut request_bytes = allowed_request.encode().unwrap();
        let request_count_offset = array_field_offset(&request_bytes, 9);
        assert_eq!(
            &request_bytes[request_count_offset..request_count_offset + 2],
            &[0x98, MAX_SIGNING_ROUND_MEMBERS as u8]
        );
        request_bytes[request_count_offset + 1] = (MAX_SIGNING_ROUND_MEMBERS + 1) as u8;
        assert_eq!(
            SigningRoundRequest::decode(&request_bytes),
            Err(Error::InvalidSigningRound("too many round members"))
        );

        let mut response_bytes = allowed_response.encode().unwrap();
        let response_count_offset = array_field_offset(&response_bytes, 10);
        assert_eq!(
            &response_bytes[response_count_offset..response_count_offset + 2],
            &[0x98, MAX_SIGNING_ROUND_MEMBERS as u8]
        );
        response_bytes[response_count_offset + 1] = (MAX_SIGNING_ROUND_MEMBERS + 1) as u8;
        assert_eq!(
            SigningRoundResponse::decode(&response_bytes),
            Err(Error::InvalidSigningRound("too many round members"))
        );
    }

    fn array_field_offset(bytes: &[u8], preceding_fields: usize) -> usize {
        let mut decoder = Decoder::new(bytes);
        assert_eq!(decoder.array().unwrap(), Some(11));
        for _ in 0..preceding_fields {
            decoder.skip().unwrap();
        }
        decoder.position()
    }

    #[test]
    fn rejects_noncanonical_trailing_indefinite_and_allocation_bombs() {
        let requests = vec![request(1, 3)];
        let bytes = round_zero(&requests, &[(0, 1)]).encode().unwrap();
        let mut trailing = bytes.clone();
        trailing.push(0);
        assert_eq!(
            SigningRoundRequest::decode(&trailing),
            Err(Error::TrailingCbor)
        );

        let mut indefinite = bytes.clone();
        indefinite[0] = 0x9f;
        assert_eq!(
            SigningRoundRequest::decode(&indefinite),
            Err(Error::CborShape)
        );

        let mut nonminimal = bytes.clone();
        nonminimal.splice(37..38, [0x18, 0x02]);
        assert_eq!(
            SigningRoundRequest::decode(&nonminimal),
            Err(Error::NonCanonicalCbor)
        );

        let mut encoder = Encoder::new(Vec::new());
        encoder
            .array(11)
            .unwrap()
            .u8(1)
            .unwrap()
            .u8(2)
            .unwrap()
            .bytes(&[1; 32])
            .unwrap()
            .u8(2)
            .unwrap()
            .bytes(&[2; 32])
            .unwrap()
            .bytes(&[3; 32])
            .unwrap()
            .null()
            .unwrap()
            .u32(1)
            .unwrap()
            .bytes(&[4; 32])
            .unwrap()
            .array(u64::MAX)
            .unwrap();
        assert!(matches!(
            SigningRoundRequest::decode(&encoder.into_writer()),
            Err(Error::InvalidSigningRound("array count"))
                | Err(Error::InvalidSigningRound(
                    "array count exceeds encoded input"
                ))
        ));
        assert!(matches!(
            SigningRoundRequest::decode(&vec![0; MAX_ENVELOPE_BYTES + 1]),
            Err(Error::EnvelopeTooLarge(_))
        ));
    }

    #[test]
    fn response_rejects_noncanonical_trailing_indefinite_and_allocation_bombs() {
        let requests = vec![request(1, 3)];
        let request = round_zero(&requests, &[(0, 1)]);
        let round_response = SigningRoundResponse::new(
            &request,
            ReviewHash([7; 32]),
            AcceptedPrefixDigest::new([8; 32]),
            vec![SigningRoundResponseItem::new(
                0,
                response(&requests[0], 1, 1),
            )],
        )
        .unwrap();
        let bytes = round_response.encode().unwrap();

        let mut trailing = bytes.clone();
        trailing.push(0);
        assert_eq!(
            SigningRoundResponse::decode(&trailing),
            Err(Error::TrailingCbor)
        );
        let mut indefinite = bytes.clone();
        indefinite[0] = 0x9f;
        assert_eq!(
            SigningRoundResponse::decode(&indefinite),
            Err(Error::CborShape)
        );
        let mut nonminimal = bytes;
        nonminimal.splice(37..38, [0x18, 0x02]);
        assert_eq!(
            SigningRoundResponse::decode(&nonminimal),
            Err(Error::NonCanonicalCbor)
        );

        let mut encoder = Encoder::new(Vec::new());
        encoder
            .array(11)
            .unwrap()
            .u8(1)
            .unwrap()
            .u8(3)
            .unwrap()
            .bytes(&[1; 32])
            .unwrap()
            .u8(2)
            .unwrap()
            .bytes(&[2; 32])
            .unwrap()
            .bytes(&[3; 32])
            .unwrap()
            .u32(0)
            .unwrap()
            .bytes(&[4; 32])
            .unwrap()
            .bytes(&[5; 32])
            .unwrap()
            .bytes(&[6; 32])
            .unwrap()
            .array(u64::MAX)
            .unwrap();
        assert!(matches!(
            SigningRoundResponse::decode(&encoder.into_writer()),
            Err(Error::InvalidSigningRound("array count"))
                | Err(Error::InvalidSigningRound(
                    "array count exceeds encoded input"
                ))
        ));
    }

    #[test]
    fn response_error_paths_drop_sensitive_items() {
        RESPONSE_ITEM_DROPS.with(|count| count.set(0));
        let requests = vec![request(1, 3), request(2, 4)];
        let request = round_zero(&requests, &[(0, 2)]);
        let items = vec![
            SigningRoundResponseItem::new(0, response(&requests[0], 1, 1)),
            SigningRoundResponseItem::new(0, response(&requests[1], 2, 1)),
        ];
        assert!(
            SigningRoundResponse::new(
                &request,
                ReviewHash([7; 32]),
                AcceptedPrefixDigest::new([8; 32]),
                items
            )
            .is_err()
        );
        RESPONSE_ITEM_DROPS.with(|count| assert_eq!(count.get(), 2));
    }
}
