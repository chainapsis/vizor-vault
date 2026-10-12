//! Canonical wire messages and bounded UR transport for the Seal proof of concept.
//!
//! The UR layer uses the registered `ur:bytes` type. Product and vendor identity
//! live outside the UR type; the decoded CBOR message carries this protocol's
//! version and semantics.

use sha2::{Digest as _, Sha256};
use std::collections::{HashMap, HashSet};
use std::time::Duration;

pub const PROTOCOL_VERSION: u8 = 1;
pub const UR_TYPE: &str = "bytes";

// Provisional software limits. Physical camera/device testing may lower them.
pub const MAX_PCZT_BYTES: usize = 64 * 1024;
pub const MAX_ENVELOPE_BYTES: usize = 70 * 1024;
pub const MAX_UR_PAYLOAD_BYTES: usize = MAX_ENVELOPE_BYTES + 9;
pub const DEFAULT_FRAGMENT_DATA_BYTES: usize = 800;
pub const MAX_FRAGMENT_DATA_BYTES: usize = 1536;
pub const MAX_UR_FRAGMENT_BYTES: usize = 4096;
pub const MAX_FRAGMENT_COUNT: u32 = 128;
pub const MAX_SEQUENCE_NUMBER: u32 = 1024;
pub const MAX_UNIQUE_FRAGMENTS: usize = 256;
pub const MAX_INGEST_ATTEMPTS: usize = 512;
pub const MAX_CUMULATIVE_UR_BYTES: usize = 512 * 1024;
pub const SESSION_TIMEOUT: Duration = Duration::from_secs(120);
pub const MAX_ACTION_SIGNATURES: usize = 16;
pub const MAX_UFVK_BYTES: usize = 1024;

const ACCOUNT_DOMAIN: &[u8] = b"zcash-offline-signer/account/v1";
const REQUEST_DOMAIN: &[u8] = b"zcash-offline-signer/request/v1";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum NetworkId {
    Mainnet = 1,
    Testnet = 2,
}

impl TryFrom<u8> for NetworkId {
    type Error = Error;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            1 => Ok(Self::Mainnet),
            2 => Ok(Self::Testnet),
            _ => Err(Error::UnsupportedNetwork(value)),
        }
    }
}

macro_rules! digest_type {
    ($name:ident) => {
        #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
        pub struct $name(pub [u8; 32]);

        impl $name {
            pub const fn new(bytes: [u8; 32]) -> Self {
                Self(bytes)
            }

            pub const fn as_bytes(&self) -> &[u8; 32] {
                &self.0
            }
        }
    };
}

digest_type!(RequestId);
digest_type!(AccountCommitment);
digest_type!(RequestDigest);
digest_type!(ReviewHash);
digest_type!(SeedFingerprint);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AccountCapabilities(pub u32);

impl AccountCapabilities {
    pub const VERIFY_ORCHARD_RECEIVE: u32 = 1 << 0;
    pub const SIGN_IRONWOOD: u32 = 1 << 1;
    pub const KNOWN_MASK: u32 = Self::VERIFY_ORCHARD_RECEIVE | Self::SIGN_IRONWOOD;

    pub fn new(bits: u32) -> Result<Self, Error> {
        if bits & !Self::KNOWN_MASK != 0 {
            return Err(Error::UnsupportedCapabilities(bits));
        }
        Ok(Self(bits))
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AccountExport {
    pub network: NetworkId,
    pub account_index: u32,
    pub seed_fingerprint: SeedFingerprint,
    pub canonical_ufvk: String,
    pub capabilities: AccountCapabilities,
    pub account_commitment: AccountCommitment,
}

impl AccountExport {
    pub fn new(
        network: NetworkId,
        account_index: u32,
        seed_fingerprint: SeedFingerprint,
        canonical_ufvk: String,
        capabilities: AccountCapabilities,
    ) -> Result<Self, Error> {
        validate_ufvk(&canonical_ufvk)?;
        AccountCapabilities::new(capabilities.0)?;
        let account_commitment =
            compute_account_commitment(network, account_index, &canonical_ufvk)?;
        Ok(Self {
            network,
            account_index,
            seed_fingerprint,
            canonical_ufvk,
            capabilities,
            account_commitment,
        })
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SigningRequest {
    pub request_id: RequestId,
    pub network: NetworkId,
    pub account_commitment: AccountCommitment,
    pczt: Vec<u8>,
    pub request_digest: RequestDigest,
}

impl SigningRequest {
    pub fn new(
        request_id: RequestId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        pczt: Vec<u8>,
    ) -> Result<Self, Error> {
        validate_pczt(&pczt)?;
        let request_digest =
            compute_request_digest(request_id, network, account_commitment, &pczt)?;
        Ok(Self {
            request_id,
            network,
            account_commitment,
            pczt,
            request_digest,
        })
    }

    pub fn pczt(&self) -> &[u8] {
        &self.pczt
    }

    pub fn into_pczt(self) -> Vec<u8> {
        self.pczt
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum PoolId {
    Transparent = 1,
    Sapling = 2,
    Orchard = 3,
    Ironwood = 4,
}

impl TryFrom<u8> for PoolId {
    type Error = Error;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            1 => Ok(Self::Transparent),
            2 => Ok(Self::Sapling),
            3 => Ok(Self::Orchard),
            4 => Ok(Self::Ironwood),
            _ => Err(Error::UnsupportedPool(value)),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ActionSignature {
    pub pool: PoolId,
    pub action_index: u32,
    pub signature: [u8; 64],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SigningResponse {
    pub request_id: RequestId,
    pub account_commitment: AccountCommitment,
    pub request_digest: RequestDigest,
    pub review_hash: ReviewHash,
    pub signatures: Vec<ActionSignature>,
}

impl SigningResponse {
    pub fn new(
        request_id: RequestId,
        account_commitment: AccountCommitment,
        request_digest: RequestDigest,
        review_hash: ReviewHash,
        mut signatures: Vec<ActionSignature>,
    ) -> Result<Self, Error> {
        if signatures.is_empty() || signatures.len() > MAX_ACTION_SIGNATURES {
            return Err(Error::ActionSignatureCount(signatures.len()));
        }
        signatures.sort_by_key(|signature| (signature.pool as u8, signature.action_index));
        for pair in signatures.windows(2) {
            if (pair[0].pool, pair[0].action_index) == (pair[1].pool, pair[1].action_index) {
                return Err(Error::DuplicateActionSignature {
                    pool: pair[0].pool,
                    action_index: pair[0].action_index,
                });
            }
        }
        Ok(Self {
            request_id,
            account_commitment,
            request_digest,
            review_hash,
            signatures,
        })
    }

    pub fn verify_binding(
        &self,
        request: &SigningRequest,
        review_hash: ReviewHash,
    ) -> Result<(), Error> {
        if self.request_id != request.request_id
            || self.account_commitment != request.account_commitment
            || self.request_digest != request.request_digest
        {
            return Err(Error::RequestBindingMismatch);
        }
        if self.review_hash != review_hash {
            return Err(Error::ReviewBindingMismatch);
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Message {
    AccountExport(AccountExport),
    SigningRequest(SigningRequest),
    SigningResponse(SigningResponse),
}

impl Message {
    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        self.validate_for_encode()?;
        let mut encoder = minicbor::Encoder::new(Vec::new());
        match self {
            Self::AccountExport(value) => {
                encoder
                    .array(8)
                    .map_err(|_| Error::CborEncode)?
                    .u8(PROTOCOL_VERSION)
                    .map_err(|_| Error::CborEncode)?
                    .u8(1)
                    .map_err(|_| Error::CborEncode)?
                    .u8(value.network as u8)
                    .map_err(|_| Error::CborEncode)?
                    .u32(value.account_index)
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.seed_fingerprint.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .str(&value.canonical_ufvk)
                    .map_err(|_| Error::CborEncode)?
                    .u32(value.capabilities.0)
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.account_commitment.as_bytes())
                    .map_err(|_| Error::CborEncode)?;
            }
            Self::SigningRequest(value) => {
                encoder
                    .array(7)
                    .map_err(|_| Error::CborEncode)?
                    .u8(PROTOCOL_VERSION)
                    .map_err(|_| Error::CborEncode)?
                    .u8(2)
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.request_id.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .u8(value.network as u8)
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.account_commitment.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .bytes(&value.pczt)
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.request_digest.as_bytes())
                    .map_err(|_| Error::CborEncode)?;
            }
            Self::SigningResponse(value) => {
                encoder
                    .array(7)
                    .map_err(|_| Error::CborEncode)?
                    .u8(PROTOCOL_VERSION)
                    .map_err(|_| Error::CborEncode)?
                    .u8(3)
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.request_id.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.account_commitment.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.request_digest.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.review_hash.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .array(value.signatures.len() as u64)
                    .map_err(|_| Error::CborEncode)?;
                for signature in &value.signatures {
                    encoder
                        .array(3)
                        .map_err(|_| Error::CborEncode)?
                        .u8(signature.pool as u8)
                        .map_err(|_| Error::CborEncode)?
                        .u32(signature.action_index)
                        .map_err(|_| Error::CborEncode)?
                        .bytes(&signature.signature)
                        .map_err(|_| Error::CborEncode)?;
                }
            }
        }
        let bytes = encoder.into_writer();
        if bytes.len() > MAX_ENVELOPE_BYTES {
            return Err(Error::EnvelopeTooLarge(bytes.len()));
        }
        Ok(bytes)
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        if bytes.len() > MAX_ENVELOPE_BYTES {
            return Err(Error::EnvelopeTooLarge(bytes.len()));
        }
        let mut decoder = minicbor::Decoder::new(bytes);
        let length = decoder
            .array()
            .map_err(|_| Error::CborDecode)?
            .ok_or(Error::IndefiniteCbor)?;
        let version = decoder.u8().map_err(|_| Error::CborDecode)?;
        if version != PROTOCOL_VERSION {
            return Err(Error::UnsupportedVersion(version));
        }
        let kind = decoder.u8().map_err(|_| Error::CborDecode)?;
        let message = match kind {
            1 if length == 8 => {
                let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
                let account_index = decoder.u32().map_err(|_| Error::CborDecode)?;
                let seed_fingerprint = SeedFingerprint(read_fixed::<32>(&mut decoder)?);
                let canonical_ufvk = decoder.str().map_err(|_| Error::CborDecode)?;
                validate_ufvk(canonical_ufvk)?;
                let canonical_ufvk = canonical_ufvk.to_owned();
                let capabilities =
                    AccountCapabilities::new(decoder.u32().map_err(|_| Error::CborDecode)?)?;
                let claimed = AccountCommitment(read_fixed::<32>(&mut decoder)?);
                let account = AccountExport::new(
                    network,
                    account_index,
                    seed_fingerprint,
                    canonical_ufvk,
                    capabilities,
                )?;
                if account.account_commitment != claimed {
                    return Err(Error::AccountCommitmentMismatch);
                }
                Self::AccountExport(account)
            }
            2 if length == 7 => {
                let request_id = RequestId(read_fixed::<32>(&mut decoder)?);
                let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
                let account = AccountCommitment(read_fixed::<32>(&mut decoder)?);
                let pczt = decoder.bytes().map_err(|_| Error::CborDecode)?;
                validate_pczt(pczt)?;
                let pczt = pczt.to_vec();
                let claimed = RequestDigest(read_fixed::<32>(&mut decoder)?);
                let request = SigningRequest::new(request_id, network, account, pczt)?;
                if request.request_digest != claimed {
                    return Err(Error::RequestDigestMismatch);
                }
                Self::SigningRequest(request)
            }
            3 if length == 7 => {
                let request_id = RequestId(read_fixed::<32>(&mut decoder)?);
                let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);
                let request_digest = RequestDigest(read_fixed::<32>(&mut decoder)?);
                let review_hash = ReviewHash(read_fixed::<32>(&mut decoder)?);
                let count = decoder
                    .array()
                    .map_err(|_| Error::CborDecode)?
                    .ok_or(Error::IndefiniteCbor)? as usize;
                if count == 0 || count > MAX_ACTION_SIGNATURES {
                    return Err(Error::ActionSignatureCount(count));
                }
                let mut signatures = Vec::with_capacity(count);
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
                Self::SigningResponse(SigningResponse::new(
                    request_id,
                    account_commitment,
                    request_digest,
                    review_hash,
                    signatures,
                )?)
            }
            1..=3 => return Err(Error::CborShape),
            _ => return Err(Error::UnsupportedMessageKind(kind)),
        };
        if decoder.position() != bytes.len() {
            return Err(Error::TrailingCbor);
        }
        if message.encode()?.as_slice() != bytes {
            return Err(Error::NonCanonicalCbor);
        }
        Ok(message)
    }

    fn validate_for_encode(&self) -> Result<(), Error> {
        match self {
            Self::AccountExport(value) => {
                validate_ufvk(&value.canonical_ufvk)?;
                AccountCapabilities::new(value.capabilities.0)?;
                if compute_account_commitment(
                    value.network,
                    value.account_index,
                    &value.canonical_ufvk,
                )? != value.account_commitment
                {
                    return Err(Error::AccountCommitmentMismatch);
                }
            }
            Self::SigningRequest(value) => {
                validate_pczt(&value.pczt)?;
                if compute_request_digest(
                    value.request_id,
                    value.network,
                    value.account_commitment,
                    &value.pczt,
                )? != value.request_digest
                {
                    return Err(Error::RequestDigestMismatch);
                }
            }
            Self::SigningResponse(value) => {
                if value.signatures.is_empty() || value.signatures.len() > MAX_ACTION_SIGNATURES {
                    return Err(Error::ActionSignatureCount(value.signatures.len()));
                }
                for pair in value.signatures.windows(2) {
                    let left = (pair[0].pool as u8, pair[0].action_index);
                    let right = (pair[1].pool as u8, pair[1].action_index);
                    if left == right {
                        return Err(Error::DuplicateActionSignature {
                            pool: pair[0].pool,
                            action_index: pair[0].action_index,
                        });
                    }
                    if left > right {
                        return Err(Error::NonCanonicalActionOrder);
                    }
                }
            }
        }
        Ok(())
    }
}

pub fn compute_account_commitment(
    network: NetworkId,
    account_index: u32,
    canonical_ufvk: &str,
) -> Result<AccountCommitment, Error> {
    validate_ufvk(canonical_ufvk)?;
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(3)
        .map_err(|_| Error::CborEncode)?
        .u8(network as u8)
        .map_err(|_| Error::CborEncode)?
        .u32(account_index)
        .map_err(|_| Error::CborEncode)?
        .str(canonical_ufvk)
        .map_err(|_| Error::CborEncode)?;
    Ok(AccountCommitment(domain_hash(
        ACCOUNT_DOMAIN,
        &encoder.into_writer(),
    )))
}

pub fn compute_request_digest(
    request_id: RequestId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    exact_pczt: &[u8],
) -> Result<RequestDigest, Error> {
    validate_pczt(exact_pczt)?;
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(5)
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .bytes(request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u8(network as u8)
        .map_err(|_| Error::CborEncode)?
        .bytes(account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(exact_pczt)
        .map_err(|_| Error::CborEncode)?;
    Ok(RequestDigest(domain_hash(
        REQUEST_DOMAIN,
        &encoder.into_writer(),
    )))
}

fn domain_hash(domain: &[u8], canonical_cbor: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(domain);
    hasher.update([0]);
    hasher.update(canonical_cbor);
    hasher.finalize().into()
}

fn validate_pczt(pczt: &[u8]) -> Result<(), Error> {
    if pczt.is_empty() {
        return Err(Error::EmptyPczt);
    }
    if pczt.len() > MAX_PCZT_BYTES {
        return Err(Error::PcztTooLarge(pczt.len()));
    }
    Ok(())
}

fn validate_ufvk(ufvk: &str) -> Result<(), Error> {
    if ufvk.is_empty() || ufvk.len() > MAX_UFVK_BYTES || !ufvk.is_ascii() {
        return Err(Error::InvalidCanonicalUfvk);
    }
    Ok(())
}

fn read_fixed<const N: usize>(decoder: &mut minicbor::Decoder<'_>) -> Result<[u8; N], Error> {
    decoder
        .bytes()
        .map_err(|_| Error::CborDecode)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: N })
}

pub struct UrFragmentEncoder {
    inner: Option<ur::Encoder>,
    single: Option<String>,
    fragment_count: usize,
    emitted: usize,
}

impl UrFragmentEncoder {
    pub fn new(message: &Message, fragment_data_bytes: usize) -> Result<Self, Error> {
        if fragment_data_bytes == 0 || fragment_data_bytes > MAX_FRAGMENT_DATA_BYTES {
            return Err(Error::FragmentDataLimit(fragment_data_bytes));
        }
        let bytes = encode_ur_bytes_payload(&message.encode()?)?;
        if bytes.len() <= fragment_data_bytes {
            return Ok(Self {
                inner: None,
                single: Some(ur::encode(&bytes, UR_TYPE)),
                fragment_count: 1,
                emitted: 0,
            });
        }
        let fragment_count = bytes.len().div_ceil(fragment_data_bytes);
        if fragment_count > MAX_FRAGMENT_COUNT as usize {
            return Err(Error::FragmentCountLimit(fragment_count as u32));
        }
        let inner =
            ur::Encoder::new(&bytes, fragment_data_bytes, UR_TYPE).map_err(|_| Error::UrEncode)?;
        if inner.fragment_count() != fragment_count {
            return Err(Error::UrEncode);
        }
        Ok(Self {
            inner: Some(inner),
            single: None,
            fragment_count,
            emitted: 0,
        })
    }

    pub fn fragment_count(&self) -> usize {
        self.fragment_count
    }

    pub fn next_fragment(&mut self) -> Result<String, Error> {
        if self.emitted >= MAX_SEQUENCE_NUMBER as usize {
            return Err(Error::EncoderExhausted);
        }
        if let Some(single) = self.single.take() {
            self.emitted += 1;
            return Ok(single);
        }
        let fragment = self
            .inner
            .as_mut()
            .ok_or(Error::EncoderExhausted)?
            .next_part()
            .map_err(|_| Error::UrEncode)?;
        if fragment.len() > MAX_UR_FRAGMENT_BYTES {
            return Err(Error::UrFragmentTooLarge(fragment.len()));
        }
        self.emitted += 1;
        Ok(fragment)
    }
}

pub fn encode_ur_fragments(message: &Message) -> Result<Vec<String>, Error> {
    let mut encoder = UrFragmentEncoder::new(message, DEFAULT_FRAGMENT_DATA_BYTES)?;
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment())
        .collect()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct SessionMetadata {
    sequence_count: u32,
    message_length: u32,
    checksum: u32,
    fragment_length: usize,
}

#[derive(Debug, PartialEq, Eq)]
pub enum ReceiveStatus {
    Incomplete {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Duplicate {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Complete(Message),
}

pub struct UrReassembler {
    decoder: ur::Decoder,
    started_at: Option<Duration>,
    metadata: Option<SessionMetadata>,
    attempts: usize,
    cumulative_bytes: usize,
    seen: HashSet<[u8; 32]>,
    simple_parts: HashMap<u32, [u8; 32]>,
}

impl Default for UrReassembler {
    fn default() -> Self {
        Self::new()
    }
}

impl UrReassembler {
    pub fn new() -> Self {
        Self {
            decoder: ur::Decoder::default(),
            started_at: None,
            metadata: None,
            attempts: 0,
            cumulative_bytes: 0,
            seen: HashSet::new(),
            simple_parts: HashMap::new(),
        }
    }

    pub fn reset(&mut self) {
        *self = Self::new();
    }

    /// Cancels the one pending session and discards all accumulated state.
    pub fn cancel(&mut self) {
        self.reset();
    }

    pub fn receive(&mut self, fragment: &str, now: Duration) -> Result<ReceiveStatus, Error> {
        let result = self.receive_inner(fragment, now);
        if result.is_err() {
            self.reset();
        }
        result
    }

    fn receive_inner(&mut self, fragment: &str, now: Duration) -> Result<ReceiveStatus, Error> {
        match self.started_at {
            Some(start) if now < start => return Err(Error::ClockWentBackwards),
            Some(start) if now - start >= SESSION_TIMEOUT => {
                self.reset();
                return Err(Error::SessionTimedOut);
            }
            None => self.started_at = Some(now),
            _ => {}
        }
        if fragment.len() > MAX_UR_FRAGMENT_BYTES {
            return Err(Error::UrFragmentTooLarge(fragment.len()));
        }
        if self.attempts >= MAX_INGEST_ATTEMPTS {
            return Err(Error::IngestAttemptLimit);
        }
        let next_total = self
            .cumulative_bytes
            .checked_add(fragment.len())
            .ok_or(Error::CumulativeByteLimit)?;
        if next_total > MAX_CUMULATIVE_UR_BYTES {
            return Err(Error::CumulativeByteLimit);
        }
        self.attempts += 1;
        self.cumulative_bytes = next_total;

        let parsed = preflight(fragment)?;
        if let Some(bytes) = parsed.single_message {
            if self.metadata.is_some() || !self.seen.is_empty() {
                return Err(Error::MixedSession);
            }
            let message = decode_ur_bytes_payload(&bytes)?;
            self.reset();
            return Ok(ReceiveStatus::Complete(message));
        }
        let metadata = parsed.metadata.ok_or(Error::InvalidUrFraming)?;
        if let Some(current) = self.metadata {
            if current != metadata {
                return Err(Error::MixedSession);
            }
        } else {
            self.metadata = Some(metadata);
        }

        let fragment_hash: [u8; 32] = Sha256::digest(fragment.as_bytes()).into();
        if self.seen.contains(&fragment_hash) {
            return Ok(ReceiveStatus::Duplicate {
                unique_fragments: self.seen.len(),
                expected_fragments: metadata.sequence_count,
            });
        }
        if self.seen.len() >= MAX_UNIQUE_FRAGMENTS {
            return Err(Error::UniqueFragmentLimit);
        }
        if parsed.sequence <= metadata.sequence_count {
            let data_hash: [u8; 32] = Sha256::digest(&parsed.part_data).into();
            if self
                .simple_parts
                .get(&parsed.sequence)
                .is_some_and(|previous| *previous != data_hash)
            {
                return Err(Error::MixedSession);
            }
            self.simple_parts.insert(parsed.sequence, data_hash);
        }
        self.seen.insert(fragment_hash);

        self.decoder
            .receive(fragment)
            .map_err(|_| Error::InvalidUrFraming)?;
        if self.decoder.complete() {
            let bytes = self
                .decoder
                .message()
                .map_err(|_| Error::InvalidUrFraming)?
                .ok_or(Error::InvalidUrFraming)?;
            let result = decode_ur_bytes_payload(&bytes);
            self.reset();
            return result.map(ReceiveStatus::Complete);
        }
        Ok(ReceiveStatus::Incomplete {
            unique_fragments: self.seen.len(),
            expected_fragments: metadata.sequence_count,
        })
    }
}

struct Preflight {
    single_message: Option<Vec<u8>>,
    metadata: Option<SessionMetadata>,
    sequence: u32,
    part_data: Vec<u8>,
}

fn preflight(fragment: &str) -> Result<Preflight, Error> {
    if !fragment.is_ascii() {
        return Err(Error::InvalidUrFraming);
    }
    let rest = fragment
        .strip_prefix("ur:bytes/")
        .ok_or(Error::InvalidUrType)?;
    let pieces: Vec<&str> = rest.split('/').collect();
    if pieces.len() == 1 {
        let (kind, bytes) = ur::decode(fragment).map_err(|_| Error::InvalidUrFraming)?;
        if kind != ur::ur::Kind::SinglePart || bytes.len() > MAX_UR_PAYLOAD_BYTES {
            return Err(Error::InvalidUrFraming);
        }
        return Ok(Preflight {
            single_message: Some(bytes),
            metadata: None,
            sequence: 0,
            part_data: Vec::new(),
        });
    }
    if pieces.len() != 2 {
        return Err(Error::InvalidUrFraming);
    }
    let (sequence_text, count_text) = pieces[0].split_once('-').ok_or(Error::InvalidUrFraming)?;
    let sequence = parse_canonical_u32(sequence_text)?;
    let header_count = parse_canonical_u32(count_text)?;
    if sequence == 0 || sequence > MAX_SEQUENCE_NUMBER {
        return Err(Error::SequenceNumberLimit(sequence));
    }
    if header_count == 0 || header_count > MAX_FRAGMENT_COUNT {
        return Err(Error::FragmentCountLimit(header_count));
    }
    let (kind, part_cbor) = ur::decode(fragment).map_err(|_| Error::InvalidUrFraming)?;
    if kind != ur::ur::Kind::MultiPart {
        return Err(Error::InvalidUrFraming);
    }
    let mut decoder = minicbor::Decoder::new(&part_cbor);
    if decoder.array().map_err(|_| Error::InvalidUrFraming)? != Some(5) {
        return Err(Error::InvalidUrFraming);
    }
    let cbor_sequence = decoder.u32().map_err(|_| Error::InvalidUrFraming)?;
    let sequence_count = decoder.u32().map_err(|_| Error::InvalidUrFraming)?;
    let message_length = decoder.u32().map_err(|_| Error::InvalidUrFraming)?;
    let checksum = decoder.u32().map_err(|_| Error::InvalidUrFraming)?;
    let part_data = decoder.bytes().map_err(|_| Error::InvalidUrFraming)?;
    if decoder.position() != part_cbor.len()
        || cbor_sequence != sequence
        || sequence_count != header_count
        || encode_fountain_part(
            cbor_sequence,
            sequence_count,
            message_length,
            checksum,
            part_data,
        )? != part_cbor
    {
        return Err(Error::InvalidUrFraming);
    }
    if sequence_count == 0 || sequence_count > MAX_FRAGMENT_COUNT {
        return Err(Error::FragmentCountLimit(sequence_count));
    }
    if message_length == 0 || message_length as usize > MAX_UR_PAYLOAD_BYTES {
        return Err(Error::ClaimedMessageLength(message_length));
    }
    if part_data.is_empty() || part_data.len() > MAX_FRAGMENT_DATA_BYTES {
        return Err(Error::FragmentDataLimit(part_data.len()));
    }
    let padded = (sequence_count as usize)
        .checked_mul(part_data.len())
        .ok_or(Error::ClaimedMessageLength(message_length))?;
    let lower = padded.saturating_sub(part_data.len());
    if message_length as usize > padded || message_length as usize <= lower {
        return Err(Error::ClaimedMessageLength(message_length));
    }
    Ok(Preflight {
        single_message: None,
        metadata: Some(SessionMetadata {
            sequence_count,
            message_length,
            checksum,
            fragment_length: part_data.len(),
        }),
        sequence,
        part_data: part_data.to_vec(),
    })
}

fn encode_fountain_part(
    sequence: u32,
    sequence_count: u32,
    message_length: u32,
    checksum: u32,
    data: &[u8],
) -> Result<Vec<u8>, Error> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(5)
        .map_err(|_| Error::CborEncode)?
        .u32(sequence)
        .map_err(|_| Error::CborEncode)?
        .u32(sequence_count)
        .map_err(|_| Error::CborEncode)?
        .u32(message_length)
        .map_err(|_| Error::CborEncode)?
        .u32(checksum)
        .map_err(|_| Error::CborEncode)?
        .bytes(data)
        .map_err(|_| Error::CborEncode)?;
    Ok(encoder.into_writer())
}

fn encode_ur_bytes_payload(envelope: &[u8]) -> Result<Vec<u8>, Error> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder.bytes(envelope).map_err(|_| Error::CborEncode)?;
    let bytes = encoder.into_writer();
    if bytes.len() > MAX_UR_PAYLOAD_BYTES {
        return Err(Error::EnvelopeTooLarge(envelope.len()));
    }
    Ok(bytes)
}

fn decode_ur_bytes_payload(bytes: &[u8]) -> Result<Message, Error> {
    if bytes.len() > MAX_UR_PAYLOAD_BYTES {
        return Err(Error::EnvelopeTooLarge(bytes.len()));
    }
    let mut decoder = minicbor::Decoder::new(bytes);
    let envelope = decoder.bytes().map_err(|_| Error::InvalidUrBytesCbor)?;
    if decoder.position() != bytes.len() || envelope.len() > MAX_ENVELOPE_BYTES {
        return Err(Error::InvalidUrBytesCbor);
    }
    if encode_ur_bytes_payload(envelope)?.as_slice() != bytes {
        return Err(Error::NonCanonicalCbor);
    }
    Message::decode(envelope)
}

fn parse_canonical_u32(value: &str) -> Result<u32, Error> {
    if value.is_empty() || (value.len() > 1 && value.starts_with('0')) {
        return Err(Error::InvalidUrFraming);
    }
    value.parse().map_err(|_| Error::InvalidUrFraming)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Error {
    UnsupportedVersion(u8),
    UnsupportedMessageKind(u8),
    UnsupportedNetwork(u8),
    UnsupportedPool(u8),
    UnsupportedCapabilities(u32),
    CborEncode,
    CborDecode,
    CborShape,
    IndefiniteCbor,
    TrailingCbor,
    NonCanonicalCbor,
    InvalidFixedLength { expected: usize },
    EmptyPczt,
    PcztTooLarge(usize),
    EnvelopeTooLarge(usize),
    InvalidCanonicalUfvk,
    AccountCommitmentMismatch,
    RequestDigestMismatch,
    RequestBindingMismatch,
    ReviewBindingMismatch,
    ActionSignatureCount(usize),
    DuplicateActionSignature { pool: PoolId, action_index: u32 },
    NonCanonicalActionOrder,
    UrEncode,
    EncoderExhausted,
    InvalidUrType,
    InvalidUrFraming,
    InvalidUrBytesCbor,
    UrFragmentTooLarge(usize),
    FragmentDataLimit(usize),
    FragmentCountLimit(u32),
    SequenceNumberLimit(u32),
    ClaimedMessageLength(u32),
    MixedSession,
    UniqueFragmentLimit,
    IngestAttemptLimit,
    CumulativeByteLimit,
    SessionTimedOut,
    ClockWentBackwards,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for Error {}

#[cfg(test)]
mod boundary_tests {
    use super::*;

    fn fragments() -> Vec<String> {
        let request = SigningRequest::new(
            RequestId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([2; 32]),
            vec![3; 3000],
        )
        .unwrap();
        encode_ur_fragments(&Message::SigningRequest(request)).unwrap()
    }

    fn fill_seen(reassembler: &mut UrReassembler, count: usize) {
        for value in 0..count {
            let mut digest = [0_u8; 32];
            digest[..8].copy_from_slice(&(value as u64).to_be_bytes());
            reassembler.seen.insert(digest);
        }
    }

    #[test]
    fn unique_fragment_budget_accepts_max_and_rejects_max_plus_one() {
        let fragments = fragments();
        let mut reassembler = UrReassembler::new();
        fill_seen(&mut reassembler, MAX_UNIQUE_FRAGMENTS - 1);
        assert!(matches!(
            reassembler.receive(&fragments[0], Duration::ZERO).unwrap(),
            ReceiveStatus::Incomplete {
                unique_fragments: MAX_UNIQUE_FRAGMENTS,
                ..
            }
        ));
        assert_eq!(
            reassembler.receive(&fragments[1], Duration::from_secs(1)),
            Err(Error::UniqueFragmentLimit)
        );
        assert!(reassembler.seen.is_empty());
    }
}
