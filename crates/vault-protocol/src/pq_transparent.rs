//! Experimental post-quantum transparent request and response.
//!
//! These two families are separate from [`crate::Message`] and from signing
//! rounds. Structural decoding bounds and binds bytes only: it parses no
//! transaction, proves no ownership and grants no signing authority.

use std::time::Duration;

use minicbor::{Decoder, Encoder, encode::Write};
use zeroize::{Zeroize, Zeroizing};

use crate::{
    AccountCommitment, ActionSignature, BoundedReceiveStatus, BoundedUrReassembler, Error,
    NetworkId, PoolId, ReassemblyLifetime, RequestDigest, RequestId, UrFragmentEncoder,
    UrMessageType, domain_hash,
    map_cbor::{Schema, fields},
    map_codec::{
        array_values, bytes, digest, fixed, key, read_signatures, signatures as write_signatures,
        small, start, uint,
    },
    sensitive::{CountingWriter, SensitiveWriter, copy_bytes},
    signing_limits,
};

/// Post-quantum inputs in one request, and so signatures in one response.
pub const MAX_PQ_INPUTS: usize = crate::PRODUCT_SIGNING.pq_inputs;
/// Ordinary transparent inputs in one request, and so signatures in one response.
pub const MAX_PQ_TRANSPARENT_INPUTS: usize = 20;
/// Each post-quantum input is funded by one transaction, which may fund others too.
pub const MAX_PQ_FUNDING_TRANSACTIONS: usize = MAX_PQ_INPUTS;
pub const MAX_PQ_PCZT_BYTES: usize = 8 * 1024;
pub const MAX_PQ_FUNDING_BYTES: usize = 56 * 1024;
/// Exact length of one Bonsai signature.
pub const PQ_SIGNATURE_BYTES: usize = 7_812;

fn encode_exact(
    body: impl Fn(&mut Encoder<&mut dyn Write<Error = ()>>) -> Result<(), Error>,
) -> Result<Zeroizing<Vec<u8>>, Error> {
    let mut counter = CountingWriter::default();
    let writer: &mut dyn Write<Error = ()> = &mut counter;
    body(&mut Encoder::new(writer))?;
    let length = counter.len();
    if length > signing_limits::PQ_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(length));
    }
    let mut output = SensitiveWriter::try_with_capacity(length)?;
    let writer: &mut dyn Write<Error = ()> = &mut output;
    body(&mut Encoder::new(writer))?;
    output.finish().map_err(|_| Error::CborEncode)
}

/// One request: an unsigned ZIP 374 version 3 PCZT and the transactions that created the
/// post-quantum coins it spends, if it spends any. The bytes are immutable for the
/// lifetime of the value.
#[derive(Clone, PartialEq, Eq)]
pub struct PqTransparentRequest {
    request_id: RequestId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    pczt: Vec<u8>,
    funding: Vec<Vec<u8>>,
    child: Option<Zeroizing<Vec<u8>>>,
    approval: Option<Box<Zeroizing<[u8; 64]>>>,
    request_digest: RequestDigest,
}

// Transaction bytes and correlatable bindings stay out of diagnostic output.
impl std::fmt::Debug for PqTransparentRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PqTransparentRequest")
            .field("network", &self.network)
            .finish_non_exhaustive()
    }
}

impl Drop for PqTransparentRequest {
    fn drop(&mut self) {
        self.pczt.zeroize();
        self.funding.iter_mut().for_each(Zeroize::zeroize);
    }
}

fn write_request<'a, W: Write>(
    e: &mut Encoder<W>,
    id: RequestId,
    network: NetworkId,
    account: AccountCommitment,
    pczt: &[u8],
    funding: impl ExactSizeIterator<Item = &'a [u8]>,
    (child, approval): (Option<&[u8]>, Option<&[u8; 64]>),
) -> Result<(), Error> {
    start(
        e,
        5 + u64::from(child.is_some()) + u64::from(approval.is_some()),
    )?;
    digest(e, 2, id.as_bytes())?;
    uint(e, 3, network as u64)?;
    digest(e, 4, account.as_bytes())?;
    digest(e, 5, pczt)?;
    key(e, 6)?;
    e.array(funding.len() as u64)
        .map_err(|_| Error::CborEncode)?;
    for tx in funding {
        e.bytes(tx).map_err(|_| Error::CborEncode)?;
    }
    if let Some(child) = child {
        digest(e, 7, child)?;
    }
    if let Some(proof) = approval {
        digest(e, 8, proof)?;
    }
    Ok(())
}

impl PqTransparentRequest {
    pub fn new(
        request_id: RequestId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        pczt: &[u8],
        funding: &[&[u8]],
    ) -> Result<Self, Error> {
        Self::build(
            request_id,
            network,
            account_commitment,
            pczt,
            funding,
            None,
            None,
        )
    }

    /// Freeze both transactions. Supply the first response's approval only when signing B.
    pub fn linked_tex(
        id: RequestId,
        network: NetworkId,
        account: AccountCommitment,
        parent: &[u8],
        funding: &[&[u8]],
        child: &[u8],
        approval: Option<&[u8; 64]>,
    ) -> Result<Self, Error> {
        Self::build(id, network, account, parent, funding, Some(child), approval)
    }

    fn build(
        request_id: RequestId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        pczt: &[u8],
        funding: &[&[u8]],
        child: Option<&[u8]>,
        approval: Option<&[u8; 64]>,
    ) -> Result<Self, Error> {
        if approval.is_some() && child.is_none() {
            return Err(Error::CborShape);
        }
        if pczt.is_empty() || child.is_some_and(<[u8]>::is_empty) {
            return Err(Error::EmptyPczt);
        }
        let size = pczt.len().saturating_add(child.map_or(0, <[u8]>::len));
        if size > MAX_PQ_PCZT_BYTES {
            return Err(Error::PcztTooLarge(size));
        }
        if funding.len() > signing_limits().pq_inputs
            || funding.iter().any(|tx| tx.len() > MAX_PQ_FUNDING_BYTES)
        {
            return Err(Error::ResourceLimit);
        }
        if funding.iter().any(|tx| tx.is_empty()) {
            return Err(Error::CborShape);
        }
        // Measure the full map on borrowed slices before retaining any payload.
        // The digest preimage omits the map keys.
        let mut counter = Encoder::new(CountingWriter::default());
        write_request(
            &mut counter,
            request_id,
            network,
            account_commitment,
            pczt,
            funding.iter().copied(),
            // A must leave room for the mandatory receipt on the second scan.
            (child, child.map(|_| approval.unwrap_or(&[0; 64]))),
        )?;
        let length = counter.into_writer().len();
        if length > UrMessageType::PqRequest.admission().envelope_bytes {
            return Err(Error::EnvelopeTooLarge(length));
        }
        // Built once so that the digest covers exactly the retained bytes.
        let mut request = Self {
            request_id,
            network,
            account_commitment,
            pczt: copy_bytes(pczt)?,
            funding: Vec::new(),
            child: child.map(copy_bytes).transpose()?.map(Zeroizing::new),
            approval: approval.copied().map(Zeroizing::new).map(Box::new),
            request_digest: RequestDigest::new([0; 32]),
        };
        request
            .funding
            .try_reserve_exact(funding.len())
            .map_err(|_| Error::ResourceLimit)?;
        for tx in funding {
            request.funding.push(copy_bytes(tx)?);
        }
        request.request_digest = request.compute_digest(approval)?;
        Ok(request)
    }

    pub const fn request_id(&self) -> RequestId {
        self.request_id
    }

    pub const fn network(&self) -> NetworkId {
        self.network
    }

    pub const fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    pub fn pczt(&self) -> &[u8] {
        &self.pczt
    }

    pub fn funding(&self) -> impl ExactSizeIterator<Item = &[u8]> {
        self.funding.iter().map(Vec::as_slice)
    }

    /// Binds every field of this request. Recomputed on decode, never carried.
    pub const fn request_digest(&self) -> RequestDigest {
        self.request_digest
    }

    pub fn tex_child(&self) -> Option<&[u8]> {
        self.child.as_ref().map(|bytes| bytes.as_slice())
    }

    pub fn tex_approval(&self) -> Option<&[u8; 64]> {
        self.approval.as_deref().map(|proof| &**proof)
    }

    /// The second scan authenticates the first scan, excluding only the proof itself.
    pub fn tex_approval_digest(&self) -> Result<[u8; 32], Error> {
        if self.child.is_none() {
            return Err(Error::CborShape);
        }
        Ok(domain_hash(
            crate::hash_domains::PQ_TEX_APPROVAL,
            self.compute_digest(None)?.as_bytes(),
        ))
    }

    fn compute_digest(&self, approval: Option<&[u8; 64]>) -> Result<RequestDigest, Error> {
        let preimage = encode_exact(|e| {
            (|| {
                e.array(5 + u64::from(self.child.is_some()) + u64::from(approval.is_some()))?
                    .bytes(self.request_id.as_bytes())?
                    .u8(self.network as u8)?
                    .bytes(self.account_commitment.as_bytes())?
                    .bytes(&self.pczt)?
                    .array(self.funding.len() as u64)?;
                for tx in &self.funding {
                    e.bytes(tx)?;
                }
                if let Some(child) = self.tex_child() {
                    e.bytes(child)?;
                }
                if let Some(proof) = approval {
                    e.bytes(proof)?;
                }
                Ok(())
            })()
            .map_err(|_: minicbor::encode::Error<()>| Error::CborEncode)
        })?;
        Ok(RequestDigest::new(domain_hash(
            crate::hash_domains::PQ_REQUEST,
            &preimage,
        )))
    }

    pub fn encode(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        encode_exact(|e| {
            write_request(
                e,
                self.request_id,
                self.network,
                self.account_commitment,
                &self.pczt,
                self.funding(),
                (self.tex_child(), self.tex_approval()),
            )
        })
    }

    pub fn decode(body: &[u8]) -> Result<Self, Error> {
        check_envelope(body)?;
        let f = fields(body, Schema::PqRequest)?;
        let mut funding = Vec::new();
        for raw in array_values(f.require(6)?, signing_limits().pq_inputs)? {
            funding.push(Decoder::new(raw).bytes().map_err(|_| Error::CborDecode)?);
        }
        Self::build(
            RequestId::new(fixed(&f, 2)?),
            NetworkId::try_from(small(&f, 3)?)?,
            AccountCommitment::new(fixed(&f, 4)?),
            bytes(&f, 5)?,
            &funding,
            f.get(7).map(|_| bytes(&f, 7)).transpose()?,
            f.get(8)
                .map(|_| fixed(&f, 8).map(Zeroizing::new))
                .transpose()?
                .as_deref(),
        )
    }
}

/// One post-quantum signature and the index of the post-quantum input it authorizes.
#[derive(Clone, PartialEq, Eq)]
pub struct PqInputSignature {
    input_index: u32,
    signature: Vec<u8>,
}

impl PqInputSignature {
    pub fn new(input_index: u32, signature: &[u8]) -> Result<Self, Error> {
        if input_index as usize >= signing_limits().pq_inputs {
            return Err(Error::ResourceLimit);
        }
        if signature.len() != PQ_SIGNATURE_BYTES {
            return Err(Error::InvalidFixedLength {
                expected: PQ_SIGNATURE_BYTES,
            });
        }
        Ok(Self {
            input_index,
            signature: copy_bytes(signature)?,
        })
    }

    pub const fn input_index(&self) -> u32 {
        self.input_index
    }

    pub fn signature(&self) -> &[u8] {
        &self.signature
    }
}

// Signature bytes stay out of diagnostic output.
impl std::fmt::Debug for PqInputSignature {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PqInputSignature")
            .field("input_index", &self.input_index)
            .finish_non_exhaustive()
    }
}

impl Drop for PqInputSignature {
    fn drop(&mut self) {
        self.signature.zeroize();
    }
}

/// A request spends one kind of coin, so its response signs one kind of input.
#[derive(Clone, Debug, PartialEq, Eq)]
enum Signatures {
    Pq(Vec<PqInputSignature>),
    Transparent(Vec<ActionSignature>),
}

impl Signatures {
    /// Every input is signed, so each entry is for the input at its place.
    fn validate(&self) -> Result<(), Error> {
        match self {
            Self::Pq(values) => {
                if values.is_empty() || values.len() > signing_limits().pq_inputs {
                    return Err(Error::ActionSignatureCount(values.len()));
                }
                let indices = values.iter().map(|value| value.input_index as usize);
                if !indices.eq(0..values.len()) {
                    return Err(Error::NonCanonicalActionOrder);
                }
            }
            Self::Transparent(values) => {
                if values.is_empty() || values.len() > MAX_PQ_TRANSPARENT_INPUTS {
                    return Err(Error::ActionSignatureCount(values.len()));
                }
                for (index, value) in values.iter().enumerate() {
                    if value.pool != PoolId::Transparent {
                        return Err(Error::UnsupportedPool(value.pool as u8));
                    }
                    if value.action_index as usize != index {
                        return Err(Error::NonCanonicalActionOrder);
                    }
                }
            }
        }
        Ok(())
    }
}

#[derive(Clone, PartialEq, Eq)]
struct Approval(Zeroizing<[u8; 64]>);
impl std::fmt::Debug for Approval {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Approval(..)")
    }
}

/// Signatures only. The receiver verifies them against its own retained request.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PqTransparentResponse {
    request_id: RequestId,
    request_digest: RequestDigest,
    signatures: Signatures,
    approval: Option<Approval>,
}

impl PqTransparentResponse {
    /// Answers a request that spends post-quantum coins. Entry `n` is for input `n`.
    pub fn new(
        request: &PqTransparentRequest,
        signatures: Vec<PqInputSignature>,
    ) -> Result<Self, Error> {
        Self::from_parts(
            request.request_id,
            request.request_digest,
            Signatures::Pq(signatures),
        )
    }

    /// Answers a request that spends ordinary coins. Entry `n` is for input `n`.
    pub fn for_transparent_inputs(
        request: &PqTransparentRequest,
        signatures: Vec<ActionSignature>,
    ) -> Result<Self, Error> {
        Self::from_parts(
            request.request_id,
            request.request_digest,
            Signatures::Transparent(signatures),
        )
    }

    fn from_parts(
        request_id: RequestId,
        request_digest: RequestDigest,
        signatures: Signatures,
    ) -> Result<Self, Error> {
        signatures.validate()?;
        Ok(Self {
            request_id,
            request_digest,
            signatures,
            approval: None,
        })
    }

    pub const fn request_id(&self) -> RequestId {
        self.request_id
    }

    pub const fn request_digest(&self) -> RequestDigest {
        self.request_digest
    }

    /// The signatures of post-quantum inputs; none if the request spends ordinary coins.
    pub fn signatures(&self) -> &[PqInputSignature] {
        match &self.signatures {
            Signatures::Pq(values) => values,
            Signatures::Transparent(_) => &[],
        }
    }

    /// The signatures of ordinary inputs; none if the request spends post-quantum coins.
    pub fn transparent_signatures(&self) -> &[ActionSignature] {
        match &self.signatures {
            Signatures::Pq(_) => &[],
            Signatures::Transparent(values) => values,
        }
    }

    pub fn with_tex_approval(mut self, proof: [u8; 64]) -> Result<Self, Error> {
        if !matches!(self.signatures, Signatures::Pq(_)) {
            return Err(Error::CborShape);
        }
        self.approval = Some(Approval(Zeroizing::new(proof)));
        Ok(self)
    }

    pub fn tex_approval(&self) -> Option<&[u8; 64]> {
        self.approval.as_ref().map(|a| &*a.0)
    }

    pub fn verify_binding(&self, request: &PqTransparentRequest) -> Result<(), Error> {
        if self.request_id != request.request_id
            || self.request_digest != request.request_digest
            || self.approval.is_some() != (request.child.is_some() && request.approval.is_none())
            || (request.approval.is_some() && self.transparent_signatures().len() != 1)
        {
            return Err(Error::RequestBindingMismatch);
        }
        Ok(())
    }

    pub fn encode(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        encode_exact(|e| {
            start(e, 3 + u64::from(self.approval.is_some()))?;
            digest(e, 2, self.request_id.as_bytes())?;
            digest(e, 3, self.request_digest.as_bytes())?;
            let values = match &self.signatures {
                Signatures::Pq(values) => values,
                Signatures::Transparent(values) => {
                    key(e, 5)?;
                    return write_signatures(e, values);
                }
            };
            key(e, 4)?;
            (|| {
                e.array(values.len() as u64)?;
                for value in values {
                    e.array(2)?
                        .u32(value.input_index)?
                        .bytes(&value.signature)?;
                }
                Ok(())
            })()
            .map_err(|_: minicbor::encode::Error<()>| Error::CborEncode)?;
            if let Some(proof) = self.tex_approval() {
                digest(e, 6, proof)?;
            }
            Ok(())
        })
    }

    pub fn decode(body: &[u8]) -> Result<Self, Error> {
        check_envelope(body)?;
        let f = fields(body, Schema::PqResponse)?;
        let signatures = match (f.get(4), f.get(5)) {
            (Some(raw), None) => Signatures::Pq(read_pq_signatures(raw)?),
            (None, Some(raw)) => {
                crate::map_codec::signature_count(raw, MAX_PQ_TRANSPARENT_INPUTS)?;
                Signatures::Transparent(read_signatures(raw)?)
            }
            _ => return Err(Error::CborShape),
        };
        let response = Self::from_parts(
            RequestId::new(fixed(&f, 2)?),
            RequestDigest::new(fixed(&f, 3)?),
            signatures,
        )?;
        if f.get(6).is_some() {
            response.with_tex_approval(fixed(&f, 6)?)
        } else {
            Ok(response)
        }
    }
}

fn read_pq_signatures(bytes: &[u8]) -> Result<Vec<PqInputSignature>, Error> {
    let mut signatures = Vec::new();
    let items = array_values(bytes, signing_limits().pq_inputs)?;
    signatures
        .try_reserve_exact(items.len())
        .map_err(|_| Error::ResourceLimit)?;
    for raw in items {
        let mut d = Decoder::new(raw);
        if d.array().map_err(|_| Error::CborDecode)? != Some(2) {
            return Err(Error::CborShape);
        }
        let index = d.u32().map_err(|_| Error::CborDecode)?;
        let signature = d.bytes().map_err(|_| Error::CborDecode)?;
        signatures.push(PqInputSignature::new(index, signature)?);
    }
    Ok(signatures)
}

fn check_envelope(body: &[u8]) -> Result<(), Error> {
    if body.is_empty() || body.len() > signing_limits::PQ_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(body.len()));
    }
    Ok(())
}

impl UrFragmentEncoder {
    pub fn for_pq_transparent_request(
        request: &PqTransparentRequest,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        Self::from_public_envelope(
            std::mem::take(&mut *request.encode()?),
            fragment_data_bytes,
            UrMessageType::PqRequest.admission(),
            UrMessageType::PqRequest.as_str(),
        )
    }

    /// Encodes the response from zeroizing buffers as for a signing round: `fragment_count()`
    /// primary frames, then as many repair frames unless there is only one.
    pub fn for_pq_transparent_response(
        response: &PqTransparentResponse,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        Self::from_sensitive_envelope(
            response.encode()?,
            fragment_data_bytes,
            UrMessageType::PqResponse.as_str(),
        )
    }
}

/// Bounded transport progress for one message.
#[derive(Debug, PartialEq, Eq)]
pub enum PqTransparentReceiveStatus<T> {
    Pending {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Duplicate {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Complete(T),
}

/// Reassembles one post-quantum family. Any error clears the pending session.
pub struct PqTransparentReassembler<T> {
    inner: BoundedUrReassembler,
    decode: fn(&[u8]) -> Result<T, Error>,
}

impl PqTransparentReassembler<PqTransparentRequest> {
    pub fn requests(lifetime: ReassemblyLifetime) -> Self {
        Self::new(
            lifetime,
            UrMessageType::PqRequest,
            PqTransparentRequest::decode,
        )
    }
}

impl PqTransparentReassembler<PqTransparentResponse> {
    pub fn responses(lifetime: ReassemblyLifetime) -> Self {
        Self::new(
            lifetime,
            UrMessageType::PqResponse,
            PqTransparentResponse::decode,
        )
    }
}

impl<T> PqTransparentReassembler<T> {
    fn new(
        lifetime: ReassemblyLifetime,
        family: UrMessageType,
        decode: fn(&[u8]) -> Result<T, Error>,
    ) -> Self {
        Self {
            inner: BoundedUrReassembler::new(lifetime, family.admission()).with_family(family),
            decode,
        }
    }

    /// Cancels the pending session and discards all accumulated state.
    pub fn cancel(&mut self) {
        self.inner.reset();
    }

    /// `now` is elapsed time from one monotonic epoch.
    pub fn receive(
        &mut self,
        fragment: &str,
        now: Duration,
    ) -> Result<PqTransparentReceiveStatus<T>, Error> {
        self.inner
            .receive(fragment, now, self.decode)
            .map(|status| match status {
                BoundedReceiveStatus::Incomplete {
                    unique_fragments,
                    expected_fragments,
                } => PqTransparentReceiveStatus::Pending {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                } => PqTransparentReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Complete(message) => {
                    PqTransparentReceiveStatus::Complete(message)
                }
            })
    }
}
