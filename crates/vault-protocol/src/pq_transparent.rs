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
    MAX_ENVELOPE_BYTES, MAX_UR_FRAGMENT_BYTES, NetworkId, PoolId, ReassemblyLifetime,
    RequestDigest, RequestId, STANDARD_UR_ADMISSION, UrFragmentEncoder, UrMessageType, domain_hash,
    map_cbor::{Schema, fields},
    map_codec::{
        array_values, bytes, digest, fixed, key, read_signatures, signatures as write_signatures,
        small, start, uint,
    },
    sensitive::{CountingWriter, SensitiveWriter},
};

/// Post-quantum inputs in one request, and so signatures in one response. One
/// signature is about 7.8 KB; two exceed the response display limit.
pub const MAX_PQ_INPUTS: usize = 1;
/// Ordinary transparent inputs in one request, and so signatures in one response.
pub const MAX_PQ_TRANSPARENT_INPUTS: usize = 20;
/// Each post-quantum input is funded by one transaction.
pub const MAX_PQ_FUNDING_TRANSACTIONS: usize = MAX_PQ_INPUTS;
pub const MAX_PQ_PCZT_BYTES: usize = 8 * 1024;
pub const MAX_PQ_FUNDING_BYTES: usize = 56 * 1024;
/// Exact length of one Bonsai signature.
pub const PQ_SIGNATURE_BYTES: usize = 7_812;

const REQUEST_DOMAIN: &[u8] = b"zcash-offline-signer/pq-transparent-request/v1";

pub(crate) fn encode_exact(
    body: impl Fn(&mut Encoder<&mut dyn Write<Error = ()>>) -> Result<(), Error>,
) -> Result<Zeroizing<Vec<u8>>, Error> {
    let mut counter = CountingWriter::default();
    let writer: &mut dyn Write<Error = ()> = &mut counter;
    body(&mut Encoder::new(writer))?;
    let length = counter.len();
    if length > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(length));
    }
    let mut output = SensitiveWriter::with_capacity(length);
    let writer: &mut dyn Write<Error = ()> = &mut output;
    body(&mut Encoder::new(writer))?;
    output.finish().map_err(|_| Error::CborEncode)
}

/// One request: an unsigned version 4 PCZT and the transaction that created the
/// post-quantum coin it spends, if it spends one. The bytes are immutable for the
/// lifetime of the value.
#[derive(Clone, PartialEq, Eq)]
pub struct PqTransparentRequest {
    request_id: RequestId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    pczt: Vec<u8>,
    funding: Vec<Vec<u8>>,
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

impl PqTransparentRequest {
    pub fn new(
        request_id: RequestId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        pczt: &[u8],
        funding: &[&[u8]],
    ) -> Result<Self, Error> {
        if pczt.is_empty() {
            return Err(Error::EmptyPczt);
        }
        if pczt.len() > MAX_PQ_PCZT_BYTES {
            return Err(Error::PcztTooLarge(pczt.len()));
        }
        if funding.iter().any(|tx| tx.is_empty()) {
            return Err(Error::CborShape);
        }
        if funding.len() > MAX_PQ_FUNDING_TRANSACTIONS
            || funding.iter().any(|tx| tx.len() > MAX_PQ_FUNDING_BYTES)
        {
            return Err(Error::ResourceLimit);
        }
        // Built once so that the digest covers exactly the retained bytes.
        let mut request = Self {
            request_id,
            network,
            account_commitment,
            pczt: pczt.to_vec(),
            funding: funding.iter().map(|tx| tx.to_vec()).collect(),
            request_digest: RequestDigest::new([0; 32]),
        };
        request.request_digest = request.compute_digest()?;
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

    fn compute_digest(&self) -> Result<RequestDigest, Error> {
        let preimage = encode_exact(|e| {
            (|| {
                e.array(5)?
                    .bytes(self.request_id.as_bytes())?
                    .u8(self.network as u8)?
                    .bytes(self.account_commitment.as_bytes())?
                    .bytes(&self.pczt)?
                    .array(self.funding.len() as u64)?;
                for tx in &self.funding {
                    e.bytes(tx)?;
                }
                Ok(())
            })()
            .map_err(|_: minicbor::encode::Error<()>| Error::CborEncode)
        })?;
        Ok(RequestDigest::new(domain_hash(REQUEST_DOMAIN, &preimage)))
    }

    pub fn encode(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        encode_exact(|e| {
            start(e, 5)?;
            digest(e, 2, self.request_id.as_bytes())?;
            uint(e, 3, self.network as u64)?;
            digest(e, 4, self.account_commitment.as_bytes())?;
            digest(e, 5, &self.pczt)?;
            key(e, 6)?;
            e.array(self.funding.len() as u64)
                .map_err(|_| Error::CborEncode)?;
            for tx in &self.funding {
                e.bytes(tx).map_err(|_| Error::CborEncode)?;
            }
            Ok(())
        })
    }

    pub fn decode(body: &[u8]) -> Result<Self, Error> {
        check_envelope(body)?;
        let f = fields(body, Schema::PqRequest)?;
        let mut funding = Vec::new();
        for raw in array_values(f.require(6)?, MAX_PQ_FUNDING_TRANSACTIONS)? {
            funding.push(Decoder::new(raw).bytes().map_err(|_| Error::CborDecode)?);
        }
        Self::new(
            RequestId::new(fixed(&f, 2)?),
            NetworkId::try_from(small(&f, 3)?)?,
            AccountCommitment::new(fixed(&f, 4)?),
            bytes(&f, 5)?,
            &funding,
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
        if input_index as usize >= MAX_PQ_INPUTS {
            return Err(Error::ResourceLimit);
        }
        if signature.len() != PQ_SIGNATURE_BYTES {
            return Err(Error::InvalidFixedLength {
                expected: PQ_SIGNATURE_BYTES,
            });
        }
        Ok(Self {
            input_index,
            signature: signature.to_vec(),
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
    fn validate(&self) -> Result<(), Error> {
        match self {
            Self::Pq(values) => {
                if values.is_empty() || values.len() > MAX_PQ_INPUTS {
                    return Err(Error::ActionSignatureCount(values.len()));
                }
                if values
                    .windows(2)
                    .any(|pair| pair[0].input_index >= pair[1].input_index)
                {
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
                    // Every input is signed, so each entry is for the input at its place.
                    if value.action_index as usize != index {
                        return Err(Error::NonCanonicalActionOrder);
                    }
                }
            }
        }
        Ok(())
    }
}

/// Signatures only. The receiver verifies them against its own retained request.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PqTransparentResponse {
    request_id: RequestId,
    request_digest: RequestDigest,
    signatures: Signatures,
}

impl PqTransparentResponse {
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

    /// The signatures of ordinary inputs; none if the request spends a post-quantum coin.
    pub fn transparent_signatures(&self) -> &[ActionSignature] {
        match &self.signatures {
            Signatures::Pq(_) => &[],
            Signatures::Transparent(values) => values,
        }
    }

    pub fn verify_binding(&self, request: &PqTransparentRequest) -> Result<(), Error> {
        if self.request_id != request.request_id || self.request_digest != request.request_digest {
            return Err(Error::RequestBindingMismatch);
        }
        Ok(())
    }

    pub fn encode(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        encode_exact(|e| {
            start(e, 3)?;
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
            .map_err(|_: minicbor::encode::Error<()>| Error::CborEncode)
        })
    }

    pub fn decode(body: &[u8]) -> Result<Self, Error> {
        check_envelope(body)?;
        let f = fields(body, Schema::PqResponse)?;
        let signatures = match (f.get(4), f.get(5)) {
            (Some(raw), None) => Signatures::Pq(read_pq_signatures(raw)?),
            (None, Some(raw)) => Signatures::Transparent(read_signatures(raw)?),
            _ => return Err(Error::CborShape),
        };
        Self::from_parts(
            RequestId::new(fixed(&f, 2)?),
            RequestDigest::new(fixed(&f, 3)?),
            signatures,
        )
    }
}

fn read_pq_signatures(bytes: &[u8]) -> Result<Vec<PqInputSignature>, Error> {
    let mut signatures = Vec::new();
    for raw in array_values(bytes, MAX_PQ_INPUTS)? {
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

pub(crate) fn check_envelope(body: &[u8]) -> Result<(), Error> {
    if body.is_empty() || body.len() > MAX_ENVELOPE_BYTES {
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
            STANDARD_UR_ADMISSION,
            UrMessageType::PqRequest.as_str(),
        )
    }

    /// Emits exactly one primary cycle from zeroizing buffers, as for a signing round.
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
    uppercase: bool,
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
    pub(crate) fn new(
        lifetime: ReassemblyLifetime,
        family: UrMessageType,
        decode: fn(&[u8]) -> Result<T, Error>,
    ) -> Self {
        Self {
            inner: BoundedUrReassembler::new(lifetime, STANDARD_UR_ADMISSION).with_family(family),
            uppercase: family.is_uppercase(),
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
        // A longer fragment is refused without a copy.
        let lowercase = (self.uppercase
            && fragment.starts_with("UR:")
            && fragment.len() <= MAX_UR_FRAGMENT_BYTES)
            .then(|| Zeroizing::new(fragment.to_ascii_lowercase()));
        let fragment = lowercase.as_ref().map_or(fragment, |text| text.as_str());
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
