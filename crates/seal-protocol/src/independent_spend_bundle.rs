//! Canonical protocol wrapper for a bounded group of independent schema-2 spends.
//!
//! This module deliberately has its own codec. The global [`crate::Message`]
//! decoder does not admit kinds 17/18 until the complete signer pipeline is
//! connected.

use std::collections::HashSet;

use minicbor::{Decoder, Encoder};
use sha2::{Digest as _, Sha256};

use crate::{
    AccountCommitment, ContextSigningRequest, ContextSigningResponse, Error, MAX_ACTION_SIGNATURES,
    MAX_ENVELOPE_BYTES, MAX_PCZT_BYTES, Message, NetworkId, PROTOCOL_VERSION, RequestDigest,
    RequestId, SigningRequest, SigningResponse, read_fixed,
};

pub const INDEPENDENT_SPEND_BUNDLE_REQUEST_KIND: u8 = 17;
pub const INDEPENDENT_SPEND_BUNDLE_RESPONSE_KIND: u8 = 18;
pub const MIN_INDEPENDENT_SPEND_BUNDLE_ITEMS: usize = 2;
pub const MAX_INDEPENDENT_SPEND_BUNDLE_ITEMS: usize = 4;

const REQUEST_DOMAIN: &[u8] = b"zcash-offline-signer/independent-spend-bundle/request/v1\0";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct IndependentSpendBundleId(pub [u8; 32]);

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct IndependentSpendBundleDigest(pub [u8; 32]);

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum IndependentSpendRequest {
    Signing(SigningRequest),
    Context(ContextSigningRequest),
}

impl IndependentSpendRequest {
    fn encode(&self) -> Result<Vec<u8>, Error> {
        match self {
            Self::Signing(value) => Message::SigningRequest(value.clone()).encode(),
            Self::Context(value) => Message::ContextSigningRequest(value.clone()).encode(),
        }
    }

    fn network(&self) -> NetworkId {
        match self {
            Self::Signing(value) => value.network,
            Self::Context(value) => value.network,
        }
    }

    fn account_commitment(&self) -> AccountCommitment {
        match self {
            Self::Signing(value) => value.account_commitment,
            Self::Context(value) => value.account_commitment,
        }
    }

    fn request_id(&self) -> RequestId {
        match self {
            Self::Signing(value) => value.request_id,
            Self::Context(value) => value.request_id,
        }
    }

    fn request_digest(&self) -> RequestDigest {
        match self {
            Self::Signing(value) => value.request_digest,
            Self::Context(value) => value.request_digest,
        }
    }

    fn pczt_len(&self) -> usize {
        match self {
            Self::Signing(value) => value.pczt().len(),
            Self::Context(value) => value.pczt().len(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndependentSpendBundleRequestItem {
    pub ordinal: u32,
    pub request: IndependentSpendRequest,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndependentSpendBundleRequest {
    pub bundle_id: IndependentSpendBundleId,
    pub network: NetworkId,
    pub account_commitment: AccountCommitment,
    pub items: Vec<IndependentSpendBundleRequestItem>,
    pub bundle_digest: IndependentSpendBundleDigest,
}

impl IndependentSpendBundleRequest {
    pub fn new(
        bundle_id: IndependentSpendBundleId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        items: Vec<IndependentSpendBundleRequestItem>,
    ) -> Result<Self, Error> {
        validate_request_items(network, account_commitment, &items)?;
        let bundle_digest = compute_request_digest(bundle_id, network, account_commitment, &items)?;
        let value = Self {
            bundle_id,
            network,
            account_commitment,
            items,
            bundle_digest,
        };
        value.ensure_envelope_bound()?;
        Ok(value)
    }

    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        validate_request_items(self.network, self.account_commitment, &self.items)?;
        if compute_request_digest(
            self.bundle_id,
            self.network,
            self.account_commitment,
            &self.items,
        )? != self.bundle_digest
        {
            return Err(invalid("request digest"));
        }
        let bytes = encode_request(self)?;
        check_envelope(bytes)
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        check_input_envelope(bytes)?;
        let mut decoder = Decoder::new(bytes);
        if decoder.array().map_err(|_| Error::CborDecode)? != Some(7) {
            return Err(Error::CborShape);
        }
        let version = decoder.u8().map_err(|_| Error::CborDecode)?;
        if version != PROTOCOL_VERSION {
            return Err(Error::UnsupportedVersion(version));
        }
        let kind = decoder.u8().map_err(|_| Error::CborDecode)?;
        if kind != INDEPENDENT_SPEND_BUNDLE_REQUEST_KIND {
            return Err(Error::UnsupportedMessageKind(kind));
        }
        let bundle_id = IndependentSpendBundleId(read_fixed::<32>(&mut decoder)?);
        let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
        let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);
        let count = read_item_count(&mut decoder)?;
        let mut encoded_items = Vec::with_capacity(count);
        let mut total_pczt_bytes = 0usize;
        let mut request_ids = HashSet::with_capacity(count);
        let mut request_digests = HashSet::with_capacity(count);
        for expected in 0..count {
            if decoder.array().map_err(|_| Error::CborDecode)? != Some(2) {
                return Err(Error::CborShape);
            }
            let ordinal = decoder.u32().map_err(|_| Error::CborDecode)?;
            if ordinal != expected as u32 {
                return Err(invalid("item order"));
            }
            let child_bytes = decoder.bytes().map_err(|_| Error::CborDecode)?;
            if child_bytes.len() > MAX_ENVELOPE_BYTES {
                return Err(Error::EnvelopeTooLarge(child_bytes.len()));
            }
            let inspected = inspect_request_child(child_bytes)?;
            if inspected.network != network || inspected.account_commitment != account_commitment {
                return Err(invalid("child request binding"));
            }
            total_pczt_bytes = total_pczt_bytes
                .checked_add(inspected.pczt_len)
                .ok_or(invalid("PCZT bytes"))?;
            if total_pczt_bytes > MAX_PCZT_BYTES {
                return Err(invalid("combined PCZT bytes"));
            }
            if !request_ids.insert(inspected.request_id)
                || !request_digests.insert(inspected.request_digest)
            {
                return Err(invalid("duplicate child request"));
            }
            encoded_items.push((ordinal, child_bytes));
        }
        let claimed = IndependentSpendBundleDigest(read_fixed::<32>(&mut decoder)?);
        if decoder.position() != bytes.len() {
            return Err(Error::TrailingCbor);
        }
        let mut items = Vec::with_capacity(count);
        for (ordinal, child_bytes) in encoded_items {
            let request = match Message::decode(child_bytes)? {
                Message::SigningRequest(value) => IndependentSpendRequest::Signing(value),
                Message::ContextSigningRequest(value) => IndependentSpendRequest::Context(value),
                _ => return Err(invalid("child request kind")),
            };
            items.push(IndependentSpendBundleRequestItem { ordinal, request });
        }
        let value = Self::new(bundle_id, network, account_commitment, items)?;
        if value.bundle_digest != claimed {
            return Err(invalid("request digest"));
        }
        if value.encode()?.as_slice() != bytes {
            return Err(Error::NonCanonicalCbor);
        }
        Ok(value)
    }

    fn ensure_envelope_bound(&self) -> Result<(), Error> {
        check_envelope(encode_request(self)?).map(|_| ())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum IndependentSpendResponse {
    Signing(SigningResponse),
    Context(ContextSigningResponse),
}

impl IndependentSpendResponse {
    fn encode(&self) -> Result<Vec<u8>, Error> {
        match self {
            Self::Signing(value) => Message::SigningResponse(value.clone()).encode(),
            Self::Context(value) => Message::ContextSigningResponse(value.clone()).encode(),
        }
    }

    fn request_id(&self) -> RequestId {
        match self {
            Self::Signing(value) => value.request_id,
            Self::Context(value) => value.request_id,
        }
    }

    fn account_commitment(&self) -> AccountCommitment {
        match self {
            Self::Signing(value) => value.account_commitment,
            Self::Context(value) => value.account_commitment,
        }
    }

    fn request_digest(&self) -> RequestDigest {
        match self {
            Self::Signing(value) => value.request_digest,
            Self::Context(value) => value.request_digest,
        }
    }

    fn signature_count(&self) -> usize {
        match self {
            Self::Signing(value) => value.signatures.len(),
            Self::Context(value) => value.signatures.len(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndependentSpendBundleResponseItem {
    pub ordinal: u32,
    pub response: IndependentSpendResponse,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndependentSpendBundleResponse {
    pub bundle_id: IndependentSpendBundleId,
    pub network: NetworkId,
    pub account_commitment: AccountCommitment,
    pub bundle_digest: IndependentSpendBundleDigest,
    pub items: Vec<IndependentSpendBundleResponseItem>,
}

impl IndependentSpendBundleResponse {
    pub fn new(
        bundle_id: IndependentSpendBundleId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        bundle_digest: IndependentSpendBundleDigest,
        items: Vec<IndependentSpendBundleResponseItem>,
    ) -> Result<Self, Error> {
        validate_response_items(account_commitment, &items)?;
        let value = Self {
            bundle_id,
            network,
            account_commitment,
            bundle_digest,
            items,
        };
        value.ensure_envelope_bound()?;
        Ok(value)
    }

    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        validate_response_items(self.account_commitment, &self.items)?;
        check_envelope(encode_response(self)?)
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        check_input_envelope(bytes)?;
        let mut decoder = Decoder::new(bytes);
        if decoder.array().map_err(|_| Error::CborDecode)? != Some(7) {
            return Err(Error::CborShape);
        }
        let version = decoder.u8().map_err(|_| Error::CborDecode)?;
        if version != PROTOCOL_VERSION {
            return Err(Error::UnsupportedVersion(version));
        }
        let kind = decoder.u8().map_err(|_| Error::CborDecode)?;
        if kind != INDEPENDENT_SPEND_BUNDLE_RESPONSE_KIND {
            return Err(Error::UnsupportedMessageKind(kind));
        }
        let bundle_id = IndependentSpendBundleId(read_fixed::<32>(&mut decoder)?);
        let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
        let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);
        let bundle_digest = IndependentSpendBundleDigest(read_fixed::<32>(&mut decoder)?);
        let count = read_item_count(&mut decoder)?;
        let mut encoded_items = Vec::with_capacity(count);
        let mut signature_count = 0usize;
        let mut request_ids = HashSet::with_capacity(count);
        let mut request_digests = HashSet::with_capacity(count);
        for expected in 0..count {
            if decoder.array().map_err(|_| Error::CborDecode)? != Some(2) {
                return Err(Error::CborShape);
            }
            let ordinal = decoder.u32().map_err(|_| Error::CborDecode)?;
            if ordinal != expected as u32 {
                return Err(invalid("item order"));
            }
            let child_bytes = decoder.bytes().map_err(|_| Error::CborDecode)?;
            if child_bytes.len() > MAX_ENVELOPE_BYTES {
                return Err(Error::EnvelopeTooLarge(child_bytes.len()));
            }
            let inspected = inspect_response_child(child_bytes)?;
            if inspected.account_commitment != account_commitment {
                return Err(invalid("child response binding"));
            }
            signature_count = signature_count
                .checked_add(inspected.signature_count)
                .ok_or(Error::ActionSignatureCount(usize::MAX))?;
            if signature_count > MAX_ACTION_SIGNATURES {
                return Err(Error::ActionSignatureCount(signature_count));
            }
            if !request_ids.insert(inspected.request_id)
                || !request_digests.insert(inspected.request_digest)
            {
                return Err(invalid("duplicate child response"));
            }
            encoded_items.push((ordinal, child_bytes));
        }
        if decoder.position() != bytes.len() {
            return Err(Error::TrailingCbor);
        }
        let mut items = Vec::with_capacity(count);
        for (ordinal, child_bytes) in encoded_items {
            let response = match Message::decode(child_bytes)? {
                Message::SigningResponse(value) => IndependentSpendResponse::Signing(value),
                Message::ContextSigningResponse(value) => IndependentSpendResponse::Context(value),
                _ => return Err(invalid("child response kind")),
            };
            items.push(IndependentSpendBundleResponseItem { ordinal, response });
        }
        let value = Self::new(bundle_id, network, account_commitment, bundle_digest, items)?;
        if value.encode()?.as_slice() != bytes {
            return Err(Error::NonCanonicalCbor);
        }
        Ok(value)
    }

    pub fn verify_binding(&self, request: &IndependentSpendBundleRequest) -> Result<(), Error> {
        if self.bundle_id != request.bundle_id
            || self.network != request.network
            || self.account_commitment != request.account_commitment
            || self.bundle_digest != request.bundle_digest
            || self.items.len() != request.items.len()
        {
            return Err(invalid("response binding"));
        }
        for (request_item, response_item) in request.items.iter().zip(&self.items) {
            if request_item.ordinal != response_item.ordinal {
                return Err(invalid("response order"));
            }
            let matches = match (&request_item.request, &response_item.response) {
                (
                    IndependentSpendRequest::Signing(request),
                    IndependentSpendResponse::Signing(response),
                ) => {
                    response.request_id == request.request_id
                        && response.account_commitment == request.account_commitment
                        && response.request_digest == request.request_digest
                }
                (
                    IndependentSpendRequest::Context(request),
                    IndependentSpendResponse::Context(response),
                ) => {
                    response.request_id == request.request_id
                        && response.account_commitment == request.account_commitment
                        && response.review_context_commitment == request.review_context_commitment
                        && response.request_digest == request.request_digest
                }
                _ => false,
            };
            if !matches {
                return Err(invalid("child response binding"));
            }
        }
        Ok(())
    }

    fn ensure_envelope_bound(&self) -> Result<(), Error> {
        check_envelope(encode_response(self)?).map(|_| ())
    }
}

fn read_item_count(decoder: &mut Decoder<'_>) -> Result<usize, Error> {
    let count = decoder
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)?;
    if !(MIN_INDEPENDENT_SPEND_BUNDLE_ITEMS as u64..=MAX_INDEPENDENT_SPEND_BUNDLE_ITEMS as u64)
        .contains(&count)
    {
        return Err(invalid("item count"));
    }
    Ok(count as usize)
}

struct InspectedRequestChild {
    network: NetworkId,
    account_commitment: AccountCommitment,
    request_id: RequestId,
    request_digest: RequestDigest,
    pczt_len: usize,
}

fn inspect_request_child(bytes: &[u8]) -> Result<InspectedRequestChild, Error> {
    let mut decoder = Decoder::new(bytes);
    let length = decoder
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)?;
    let version = decoder.u8().map_err(|_| Error::CborDecode)?;
    if version != PROTOCOL_VERSION {
        return Err(Error::UnsupportedVersion(version));
    }
    let kind = decoder.u8().map_err(|_| Error::CborDecode)?;
    if !matches!((kind, length), (2, 7) | (10, 8)) {
        return if kind == INDEPENDENT_SPEND_BUNDLE_REQUEST_KIND {
            Err(Error::UnsupportedMessageKind(kind))
        } else {
            Err(invalid("child request kind"))
        };
    }
    let request_id = RequestId(read_fixed::<32>(&mut decoder)?);
    let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
    let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);
    if kind == 10 {
        let _ = read_fixed::<32>(&mut decoder)?;
    }
    let pczt_len = decoder.bytes().map_err(|_| Error::CborDecode)?.len();
    if pczt_len == 0 {
        return Err(Error::EmptyPczt);
    }
    if pczt_len > MAX_PCZT_BYTES {
        return Err(Error::PcztTooLarge(pczt_len));
    }
    let request_digest = RequestDigest(read_fixed::<32>(&mut decoder)?);
    if decoder.position() != bytes.len() {
        return Err(Error::TrailingCbor);
    }
    Ok(InspectedRequestChild {
        network,
        account_commitment,
        request_id,
        request_digest,
        pczt_len,
    })
}

struct InspectedResponseChild {
    account_commitment: AccountCommitment,
    request_id: RequestId,
    request_digest: RequestDigest,
    signature_count: usize,
}

fn inspect_response_child(bytes: &[u8]) -> Result<InspectedResponseChild, Error> {
    let mut decoder = Decoder::new(bytes);
    let length = decoder
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)?;
    let version = decoder.u8().map_err(|_| Error::CborDecode)?;
    if version != PROTOCOL_VERSION {
        return Err(Error::UnsupportedVersion(version));
    }
    let kind = decoder.u8().map_err(|_| Error::CborDecode)?;
    if !matches!((kind, length), (3, 7) | (11, 8)) {
        return if kind == INDEPENDENT_SPEND_BUNDLE_RESPONSE_KIND {
            Err(Error::UnsupportedMessageKind(kind))
        } else {
            Err(invalid("child response kind"))
        };
    }
    let request_id = RequestId(read_fixed::<32>(&mut decoder)?);
    let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);
    if kind == 11 {
        let _ = read_fixed::<32>(&mut decoder)?;
    }
    let request_digest = RequestDigest(read_fixed::<32>(&mut decoder)?);
    let _ = read_fixed::<32>(&mut decoder)?;
    let signature_count = decoder
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)? as usize;
    if signature_count == 0 || signature_count > MAX_ACTION_SIGNATURES {
        return Err(Error::ActionSignatureCount(signature_count));
    }
    for _ in 0..signature_count {
        decoder.skip().map_err(|_| Error::CborDecode)?;
    }
    if decoder.position() != bytes.len() {
        return Err(Error::TrailingCbor);
    }
    Ok(InspectedResponseChild {
        account_commitment,
        request_id,
        request_digest,
        signature_count,
    })
}

fn validate_request_items(
    network: NetworkId,
    account_commitment: AccountCommitment,
    items: &[IndependentSpendBundleRequestItem],
) -> Result<(), Error> {
    if !(MIN_INDEPENDENT_SPEND_BUNDLE_ITEMS..=MAX_INDEPENDENT_SPEND_BUNDLE_ITEMS)
        .contains(&items.len())
    {
        return Err(invalid("item count"));
    }
    let mut total_pczt_bytes = 0usize;
    let mut request_ids = HashSet::with_capacity(items.len());
    let mut request_digests = HashSet::with_capacity(items.len());
    for (index, item) in items.iter().enumerate() {
        if item.ordinal != index as u32 {
            return Err(invalid("item order"));
        }
        if item.request.network() != network
            || item.request.account_commitment() != account_commitment
        {
            return Err(invalid("child request binding"));
        }
        item.request.encode()?;
        total_pczt_bytes = total_pczt_bytes
            .checked_add(item.request.pczt_len())
            .ok_or(invalid("PCZT bytes"))?;
        if total_pczt_bytes > MAX_PCZT_BYTES {
            return Err(invalid("combined PCZT bytes"));
        }
        if !request_ids.insert(item.request.request_id())
            || !request_digests.insert(item.request.request_digest())
        {
            return Err(invalid("duplicate child request"));
        }
    }
    Ok(())
}

fn validate_response_items(
    account_commitment: AccountCommitment,
    items: &[IndependentSpendBundleResponseItem],
) -> Result<(), Error> {
    if !(MIN_INDEPENDENT_SPEND_BUNDLE_ITEMS..=MAX_INDEPENDENT_SPEND_BUNDLE_ITEMS)
        .contains(&items.len())
    {
        return Err(invalid("item count"));
    }
    let mut signature_count = 0usize;
    let mut request_ids = HashSet::with_capacity(items.len());
    let mut request_digests = HashSet::with_capacity(items.len());
    for (index, item) in items.iter().enumerate() {
        if item.ordinal != index as u32 {
            return Err(invalid("item order"));
        }
        if item.response.account_commitment() != account_commitment {
            return Err(invalid("child response binding"));
        }
        item.response.encode()?;
        signature_count = signature_count
            .checked_add(item.response.signature_count())
            .ok_or(Error::ActionSignatureCount(usize::MAX))?;
        if signature_count > MAX_ACTION_SIGNATURES {
            return Err(Error::ActionSignatureCount(signature_count));
        }
        if !request_ids.insert(item.response.request_id())
            || !request_digests.insert(item.response.request_digest())
        {
            return Err(invalid("duplicate child response"));
        }
    }
    Ok(())
}

fn compute_request_digest(
    bundle_id: IndependentSpendBundleId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    items: &[IndependentSpendBundleRequestItem],
) -> Result<IndependentSpendBundleDigest, Error> {
    let mut encoder = Encoder::new(Vec::new());
    encode_request_prefix(&mut encoder, bundle_id, network, account_commitment, items)?;
    let mut hash = Sha256::new();
    hash.update(REQUEST_DOMAIN);
    hash.update(encoder.into_writer());
    Ok(IndependentSpendBundleDigest(hash.finalize().into()))
}

fn encode_request_prefix(
    encoder: &mut Encoder<Vec<u8>>,
    bundle_id: IndependentSpendBundleId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    items: &[IndependentSpendBundleRequestItem],
) -> Result<(), Error> {
    encoder
        .array(6)
        .and_then(|e| e.u8(PROTOCOL_VERSION))
        .and_then(|e| e.u8(INDEPENDENT_SPEND_BUNDLE_REQUEST_KIND))
        .and_then(|e| e.bytes(&bundle_id.0))
        .and_then(|e| e.u8(network as u8))
        .and_then(|e| e.bytes(account_commitment.as_bytes()))
        .and_then(|e| e.array(items.len() as u64))
        .map_err(|_| Error::CborEncode)?;
    for item in items {
        let child = item.request.encode()?;
        encoder
            .array(2)
            .and_then(|e| e.u32(item.ordinal))
            .and_then(|e| e.bytes(&child))
            .map_err(|_| Error::CborEncode)?;
    }
    Ok(())
}

fn encode_request(value: &IndependentSpendBundleRequest) -> Result<Vec<u8>, Error> {
    let mut encoder = Encoder::new(Vec::new());
    encoder
        .array(7)
        .and_then(|e| e.u8(PROTOCOL_VERSION))
        .and_then(|e| e.u8(INDEPENDENT_SPEND_BUNDLE_REQUEST_KIND))
        .and_then(|e| e.bytes(&value.bundle_id.0))
        .and_then(|e| e.u8(value.network as u8))
        .and_then(|e| e.bytes(value.account_commitment.as_bytes()))
        .and_then(|e| e.array(value.items.len() as u64))
        .map_err(|_| Error::CborEncode)?;
    for item in &value.items {
        let child = item.request.encode()?;
        encoder
            .array(2)
            .and_then(|e| e.u32(item.ordinal))
            .and_then(|e| e.bytes(&child))
            .map_err(|_| Error::CborEncode)?;
    }
    encoder
        .bytes(&value.bundle_digest.0)
        .map_err(|_| Error::CborEncode)?;
    Ok(encoder.into_writer())
}

fn encode_response(value: &IndependentSpendBundleResponse) -> Result<Vec<u8>, Error> {
    let mut encoder = Encoder::new(Vec::new());
    encoder
        .array(7)
        .and_then(|e| e.u8(PROTOCOL_VERSION))
        .and_then(|e| e.u8(INDEPENDENT_SPEND_BUNDLE_RESPONSE_KIND))
        .and_then(|e| e.bytes(&value.bundle_id.0))
        .and_then(|e| e.u8(value.network as u8))
        .and_then(|e| e.bytes(value.account_commitment.as_bytes()))
        .and_then(|e| e.bytes(&value.bundle_digest.0))
        .and_then(|e| e.array(value.items.len() as u64))
        .map_err(|_| Error::CborEncode)?;
    for item in &value.items {
        let child = item.response.encode()?;
        encoder
            .array(2)
            .and_then(|e| e.u32(item.ordinal))
            .and_then(|e| e.bytes(&child))
            .map_err(|_| Error::CborEncode)?;
    }
    Ok(encoder.into_writer())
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
    Error::InvalidIndependentSpendBundle(reason)
}
