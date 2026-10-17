//! Canonical protocol wrapper for a bounded group of independent schema-2 spends.
//!
//! This module deliberately has its own codec. The global [`crate::Message`]
//! decoder does not admit kinds 17/18 until the complete signer pipeline is
//! connected.

use std::collections::HashSet;

use minicbor::{Decoder, Encoder};
use sha2::{Digest as _, Sha256};
use zeroize::{Zeroize, Zeroizing};

use crate::{
    AccountCommitment, ActionSignature, ContextSigningRequest, ContextSigningResponse, Error,
    MAX_ACTION_SIGNATURES, MAX_ENVELOPE_BYTES, MAX_PCZT_BYTES, Message, NetworkId,
    PROTOCOL_VERSION, PoolId, RequestDigest, RequestId, ReviewContextCommitment, ReviewHash,
    SigningRequest, SigningResponse, encode_signing_response, read_fixed,
    sensitive::{CountingWriter, SensitiveWriter},
    validate_action_signatures,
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

fn zeroize_response(response: &mut IndependentSpendResponse) {
    let signatures = match response {
        IndependentSpendResponse::Signing(value) => &mut value.signatures,
        IndependentSpendResponse::Context(value) => &mut value.signatures,
    };
    for signature in signatures {
        signature.signature.zeroize();
    }
}

struct SensitiveResponse {
    value: Option<IndependentSpendResponse>,
}

impl SensitiveResponse {
    fn new(value: IndependentSpendResponse) -> Self {
        Self { value: Some(value) }
    }

    fn as_ref(&self) -> &IndependentSpendResponse {
        self.value.as_ref().expect("sensitive response is present")
    }

    fn take(mut self) -> IndependentSpendResponse {
        self.value.take().expect("sensitive response is present")
    }
}

impl Drop for SensitiveResponse {
    fn drop(&mut self) {
        if let Some(value) = &mut self.value {
            zeroize_response(value);
        }
    }
}

struct SensitiveResponseItems {
    values: Option<Vec<IndependentSpendBundleResponseItem>>,
}

impl SensitiveResponseItems {
    fn with_capacity(capacity: usize) -> Self {
        Self {
            values: Some(Vec::with_capacity(capacity)),
        }
    }

    fn from_items(items: Vec<IndependentSpendBundleResponseItem>) -> Self {
        Self {
            values: Some(items),
        }
    }

    fn push(&mut self, ordinal: u32, response: SensitiveResponse) {
        self.values
            .as_mut()
            .expect("sensitive response items are present")
            .push(IndependentSpendBundleResponseItem {
                ordinal,
                response: response.take(),
            });
    }

    fn as_slice(&self) -> &[IndependentSpendBundleResponseItem] {
        self.values
            .as_deref()
            .expect("sensitive response items are present")
    }

    fn take(mut self) -> Vec<IndependentSpendBundleResponseItem> {
        self.values
            .take()
            .expect("sensitive response items are present")
    }
}

impl Drop for SensitiveResponseItems {
    fn drop(&mut self) {
        if let Some(values) = &mut self.values {
            for item in values {
                zeroize_response(&mut item.response);
            }
        }
    }
}

struct SensitiveSignatures {
    values: Option<Vec<ActionSignature>>,
}

impl SensitiveSignatures {
    fn with_capacity(capacity: usize) -> Self {
        Self {
            values: Some(Vec::with_capacity(capacity)),
        }
    }

    fn push(&mut self, signature: ActionSignature) {
        self.values
            .as_mut()
            .expect("sensitive signatures are present")
            .push(signature);
    }

    fn as_slice(&self) -> &[ActionSignature] {
        self.values
            .as_deref()
            .expect("sensitive signatures are present")
    }

    fn take(mut self) -> Vec<ActionSignature> {
        self.values
            .take()
            .expect("sensitive signatures are present")
    }
}

impl Drop for SensitiveSignatures {
    fn drop(&mut self) {
        if let Some(values) = &mut self.values {
            for signature in values {
                signature.signature.zeroize();
            }
        }
    }
}

impl IndependentSpendResponse {
    fn encode_sensitive(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        let mut counter = Encoder::new(CountingWriter::default());
        encode_child_response(&mut counter, self)?;
        let measured = counter.into_writer().len();
        let mut encoder = Encoder::new(SensitiveWriter::with_capacity(measured));
        encode_child_response(&mut encoder, self)?;
        encoder
            .into_writer()
            .finish()
            .map_err(|_| Error::CborEncode)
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
        let items = SensitiveResponseItems::from_items(items);
        validate_response_items(account_commitment, items.as_slice())?;
        let parts = ResponseParts {
            bundle_id,
            network,
            account_commitment,
            bundle_digest,
            items: items.as_slice(),
        };
        encode_response_parts_sensitive(parts)?;
        Ok(Self {
            bundle_id,
            network,
            account_commitment,
            bundle_digest,
            items: items.take(),
        })
    }

    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        let mut bytes = encode_response_sensitive(self)?;
        Ok(std::mem::take(&mut *bytes))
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
        let mut items = SensitiveResponseItems::with_capacity(count);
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
            let response = decode_response_child(child_bytes)?;
            if response.as_ref().account_commitment() != account_commitment {
                return Err(invalid("child response binding"));
            }
            signature_count = signature_count
                .checked_add(response.as_ref().signature_count())
                .ok_or(Error::ActionSignatureCount(usize::MAX))?;
            if signature_count > MAX_ACTION_SIGNATURES {
                return Err(Error::ActionSignatureCount(signature_count));
            }
            if !request_ids.insert(response.as_ref().request_id())
                || !request_digests.insert(response.as_ref().request_digest())
            {
                return Err(invalid("duplicate child response"));
            }
            items.push(ordinal, response);
        }
        if decoder.position() != bytes.len() {
            return Err(Error::TrailingCbor);
        }
        validate_response_items(account_commitment, items.as_slice())?;
        let parts = ResponseParts {
            bundle_id,
            network,
            account_commitment,
            bundle_digest,
            items: items.as_slice(),
        };
        if encode_response_parts_sensitive(parts)?.as_slice() != bytes {
            return Err(Error::NonCanonicalCbor);
        }
        Ok(Self {
            bundle_id,
            network,
            account_commitment,
            bundle_digest,
            items: items.take(),
        })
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

fn decode_response_child(bytes: &[u8]) -> Result<SensitiveResponse, Error> {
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
    let response = match (kind, length) {
        (3, 7) => decode_signing_response_sensitive(&mut decoder)?,
        (11, 8) => decode_context_response_sensitive(&mut decoder)?,
        (INDEPENDENT_SPEND_BUNDLE_RESPONSE_KIND, _) => {
            return Err(Error::UnsupportedMessageKind(kind));
        }
        _ => return Err(invalid("child response kind")),
    };
    if decoder.position() != bytes.len() {
        return Err(Error::TrailingCbor);
    }
    if response.as_ref().encode_sensitive()?.as_slice() != bytes {
        return Err(Error::NonCanonicalCbor);
    }
    Ok(response)
}

fn decode_signing_response_sensitive(
    decoder: &mut Decoder<'_>,
) -> Result<SensitiveResponse, Error> {
    let request_id = RequestId(read_fixed::<32>(decoder)?);
    let account_commitment = AccountCommitment(read_fixed::<32>(decoder)?);
    let request_digest = RequestDigest(read_fixed::<32>(decoder)?);
    let review_hash = ReviewHash(read_fixed::<32>(decoder)?);
    let signatures = decode_action_signatures_sensitive(decoder)?;
    validate_action_signatures(signatures.as_slice())?;
    Ok(SensitiveResponse::new(IndependentSpendResponse::Signing(
        SigningResponse {
            request_id,
            account_commitment,
            request_digest,
            review_hash,
            signatures: signatures.take(),
        },
    )))
}

fn decode_context_response_sensitive(
    decoder: &mut Decoder<'_>,
) -> Result<SensitiveResponse, Error> {
    let request_id = RequestId(read_fixed::<32>(decoder)?);
    let account_commitment = AccountCommitment(read_fixed::<32>(decoder)?);
    let review_context_commitment = ReviewContextCommitment::new(read_fixed::<32>(decoder)?);
    let request_digest = RequestDigest(read_fixed::<32>(decoder)?);
    let review_hash = ReviewHash(read_fixed::<32>(decoder)?);
    let signatures = decode_action_signatures_sensitive(decoder)?;
    validate_action_signatures(signatures.as_slice())?;
    Ok(SensitiveResponse::new(IndependentSpendResponse::Context(
        ContextSigningResponse {
            request_id,
            account_commitment,
            review_context_commitment,
            request_digest,
            review_hash,
            signatures: signatures.take(),
        },
    )))
}

fn decode_action_signatures_sensitive(
    decoder: &mut Decoder<'_>,
) -> Result<SensitiveSignatures, Error> {
    let count = decoder
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)? as usize;
    if count == 0 || count > MAX_ACTION_SIGNATURES {
        return Err(Error::ActionSignatureCount(count));
    }
    let mut signatures = SensitiveSignatures::with_capacity(count);
    for _ in 0..count {
        if decoder.array().map_err(|_| Error::CborDecode)? != Some(3) {
            return Err(Error::CborShape);
        }
        signatures.push(ActionSignature {
            pool: PoolId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?,
            action_index: decoder.u32().map_err(|_| Error::CborDecode)?,
            signature: read_fixed::<64>(decoder)?,
        });
    }
    Ok(signatures)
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
        match &item.response {
            IndependentSpendResponse::Signing(value) => {
                validate_action_signatures(&value.signatures)?;
            }
            IndependentSpendResponse::Context(value) => {
                validate_action_signatures(&value.signatures)?;
            }
        }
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

fn encode_child_response<W: minicbor::encode::Write>(
    encoder: &mut Encoder<W>,
    value: &IndependentSpendResponse,
) -> Result<(), Error> {
    match value {
        IndependentSpendResponse::Signing(value) => encode_signing_response(encoder, value),
        IndependentSpendResponse::Context(value) => {
            crate::view_context::encode_response(encoder, value)
        }
    }
}

#[derive(Clone, Copy)]
struct ResponseParts<'a> {
    bundle_id: IndependentSpendBundleId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    bundle_digest: IndependentSpendBundleDigest,
    items: &'a [IndependentSpendBundleResponseItem],
}

impl<'a> From<&'a IndependentSpendBundleResponse> for ResponseParts<'a> {
    fn from(value: &'a IndependentSpendBundleResponse) -> Self {
        Self {
            bundle_id: value.bundle_id,
            network: value.network,
            account_commitment: value.account_commitment,
            bundle_digest: value.bundle_digest,
            items: &value.items,
        }
    }
}

fn encode_response_children(
    items: &[IndependentSpendBundleResponseItem],
) -> Result<Vec<Zeroizing<Vec<u8>>>, Error> {
    items
        .iter()
        .map(|item| item.response.encode_sensitive())
        .collect()
}

fn measure_response(
    parts: ResponseParts<'_>,
    children: &[Zeroizing<Vec<u8>>],
) -> Result<usize, Error> {
    let mut encoder = Encoder::new(CountingWriter::default());
    encode_response_to(&mut encoder, parts, children)?;
    Ok(encoder.into_writer().len())
}

fn encode_response_to<W: minicbor::encode::Write>(
    encoder: &mut Encoder<W>,
    parts: ResponseParts<'_>,
    children: &[Zeroizing<Vec<u8>>],
) -> Result<(), Error> {
    if children.len() != parts.items.len() {
        return Err(Error::CborEncode);
    }
    encoder
        .array(7)
        .and_then(|e| e.u8(PROTOCOL_VERSION))
        .and_then(|e| e.u8(INDEPENDENT_SPEND_BUNDLE_RESPONSE_KIND))
        .and_then(|e| e.bytes(&parts.bundle_id.0))
        .and_then(|e| e.u8(parts.network as u8))
        .and_then(|e| e.bytes(parts.account_commitment.as_bytes()))
        .and_then(|e| e.bytes(&parts.bundle_digest.0))
        .and_then(|e| e.array(parts.items.len() as u64))
        .map_err(|_| Error::CborEncode)?;
    for (item, child) in parts.items.iter().zip(children) {
        encoder
            .array(2)
            .and_then(|e| e.u32(item.ordinal))
            .and_then(|e| e.bytes(child.as_slice()))
            .map_err(|_| Error::CborEncode)?;
    }
    Ok(())
}

pub(crate) fn encode_response_sensitive(
    value: &IndependentSpendBundleResponse,
) -> Result<Zeroizing<Vec<u8>>, Error> {
    validate_response_items(value.account_commitment, &value.items)?;
    encode_response_parts_sensitive(ResponseParts::from(value))
}

fn encode_response_parts_sensitive(parts: ResponseParts<'_>) -> Result<Zeroizing<Vec<u8>>, Error> {
    let children = encode_response_children(parts.items)?;
    let measured = measure_response(parts, &children)?;
    let mut encoder = Encoder::new(SensitiveWriter::with_capacity(measured));
    encode_response_to(&mut encoder, parts, &children)?;
    check_sensitive_envelope(
        encoder
            .into_writer()
            .finish()
            .map_err(|_| Error::CborEncode)?,
    )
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

fn check_sensitive_envelope(bytes: Zeroizing<Vec<u8>>) -> Result<Zeroizing<Vec<u8>>, Error> {
    check_input_envelope(&bytes)?;
    Ok(bytes)
}

fn invalid(reason: &'static str) -> Error {
    Error::InvalidIndependentSpendBundle(reason)
}
