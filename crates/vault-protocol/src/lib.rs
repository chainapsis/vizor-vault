//! Canonical wire messages and bounded UR transport for Vizor Vault.
//!
//! The UR layer uses the registered `ur:bytes` type. Product and vendor identity
//! live outside the UR type; the decoded CBOR message carries this protocol's
//! version and semantics.

use crc::{CRC_32_ISO_HDLC, Crc};
use sha2::{Digest as _, Sha256};
use std::collections::{HashMap, HashSet};
use std::fmt::Write as _;
use std::sync::LazyLock;
use std::time::Duration;
use zeroize::{Zeroize, Zeroizing};

pub mod independent_spend_bundle;
mod linked_tex;
pub mod logical_manifest;
mod resource_policy;
mod sensitive;
pub mod signing_round;
pub mod transparent_operation;
mod view_context;

pub use resource_policy::{
    PhaseBudget, PhaseBudgetPolicy, QrTransportProfile, QrTransportShape, ResourcePolicyError,
};
pub use transparent_operation::{
    OperationContextCommitment, OperationDigest, OperationEdge, OperationTransaction,
    TransparentOperationRequest, TransparentOperationResponse,
    compute_operation_context_commitment,
};

pub use linked_tex::{
    LINKED_TEX_SIGHASH_ALL, LinkedTexDigest, LinkedTexFundingRequest, LinkedTexPaymentRequest,
    LinkedTexPaymentResponse, LinkedTexRequest, LinkedTexResponse, TexAccountExtension,
    TexCapabilities, TexContextCommitment, TransparentDerSignature,
};
pub use view_context::{
    ACCOUNT_PAIRING_ENVELOPE_KIND, AccountPairingEnvelopeV1, MAX_ACCOUNT_PAIRING_ENVELOPE_BYTES,
};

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
pub const MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS: u32 = 180;
pub const MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS: usize = 512;
pub const MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS: usize = 2_048;
pub const MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES: usize = 2 * 1024 * 1024;
pub const SESSION_TIMEOUT: Duration = Duration::from_secs(120);

#[derive(Clone, Copy)]
struct UrAdmissionLimits {
    source_parts: u32,
    unique_fragments: usize,
    ingest_attempts: usize,
    cumulative_ur_bytes: usize,
}

const STANDARD_UR_ADMISSION: UrAdmissionLimits = UrAdmissionLimits {
    source_parts: MAX_FRAGMENT_COUNT,
    unique_fragments: MAX_UNIQUE_FRAGMENTS,
    ingest_attempts: MAX_INGEST_ATTEMPTS,
    cumulative_ur_bytes: MAX_CUMULATIVE_UR_BYTES,
};

const SIGNING_ROUND_REQUEST_UR_ADMISSION: UrAdmissionLimits = UrAdmissionLimits {
    source_parts: MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS,
    unique_fragments: MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS,
    ingest_attempts: MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS,
    cumulative_ur_bytes: MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES,
};

/// Whether one UR reassembly session has the canonical transport timeout.
///
/// Callers must pass elapsed time from one monotonic epoch to every receive
/// call in either mode. [`Self::Untimed`] disables only the session timeout;
/// the clock-regression and resource-limit checks remain active.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ReassemblyLifetime {
    #[default]
    Timed,
    Untimed,
}
/// Provisional software allocation bound for one response.
///
/// This is intentionally distinct from per-pool action limits and from QR byte
/// budgets. Production SDK fixtures already require 17 signatures; the final
/// supported-device bound remains subject to physical performance measurement.
pub const MAX_ACTION_SIGNATURES: usize = 64;
/// Maximum number of child transactions in one logical signing round.
pub const MAX_SIGNING_ROUND_MEMBERS: usize = 40;
/// Maximum number of action signatures across one logical signing-round response.
pub const MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES: usize = 96;
pub const MAX_UFVK_BYTES: usize = 1024;
pub const MIN_INDEPENDENT_BATCH_ITEMS: usize = 2;
pub const MAX_INDEPENDENT_BATCH_ITEMS: usize = 4;
pub const MAX_INDEPENDENT_BATCH_PCZT_BYTES: usize = MAX_PCZT_BYTES;
pub const MAX_LINKED_TEX_TOTAL_PCZT_BYTES: usize = MAX_PCZT_BYTES;
pub const MAX_TEX_ADDRESS_BYTES: usize = 128;
pub const MAX_MONEY_ZAT: u64 = 2_100_000_000_000_000;

const ACCOUNT_DOMAIN: &[u8] = b"zcash-offline-signer/account/v1";
const REQUEST_DOMAIN: &[u8] = b"zcash-offline-signer/request/v1";
const INDEPENDENT_BATCH_REQUEST_DOMAIN: &[u8] =
    b"zcash-offline-signer/independent-batch/request/v1";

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
digest_type!(BatchId);
digest_type!(BatchDigest);
digest_type!(EffectHash);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AccountCapabilities(pub u32);

impl AccountCapabilities {
    pub const VERIFY_ORCHARD_RECEIVE: u32 = 1 << 0;
    pub const SIGN_IRONWOOD: u32 = 1 << 1;
    /// Supports the versioned schema-2 single-transaction validator and signer.
    pub const SIGN_SHARED_SPEND_V2: u32 = 1 << 2;
    /// Supports one approval over a bounded bundle of independent schema-2 spends.
    pub const SIGN_INDEPENDENT_SPEND_BUNDLE_V1: u32 = 1 << 3;
    /// Supports verified one-time/refund Ironwood inputs under the selected O+T account.
    pub const SIGN_ONE_TIME_IVK_V1: u32 = 1 << 4;
    pub const LEGACY_ORDINARY_MASK: u32 = Self::VERIFY_ORCHARD_RECEIVE | Self::SIGN_IRONWOOD;
    pub const KNOWN_MASK: u32 = Self::LEGACY_ORDINARY_MASK
        | Self::SIGN_SHARED_SPEND_V2
        | Self::SIGN_INDEPENDENT_SPEND_BUNDLE_V1
        | Self::SIGN_ONE_TIME_IVK_V1;

    /// Retains the raw wire word, including features unknown to this build.
    pub fn new(bits: u32) -> Result<Self, Error> {
        Ok(Self(bits))
    }

    pub const fn known_bits(self) -> u32 {
        self.0 & Self::KNOWN_MASK
    }

    /// Unknown bits cannot satisfy a known-feature requirement.
    pub const fn supports(self, required: u32) -> bool {
        self.known_bits() & required == required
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
        let mut canonical_ufvk = Zeroizing::new(canonical_ufvk);
        let account_commitment = match (|| {
            validate_ufvk(&canonical_ufvk)?;
            AccountCapabilities::new(capabilities.0)?;
            compute_account_commitment(network, account_index, &canonical_ufvk)
        })() {
            Ok(commitment) => commitment,
            Err(error) => {
                canonical_ufvk.zeroize();
                #[cfg(test)]
                record_ufvk_temp_cleanup(canonical_ufvk.is_empty());
                return Err(error);
            }
        };
        Ok(Self {
            network,
            account_index,
            seed_fingerprint,
            canonical_ufvk: std::mem::take(&mut *canonical_ufvk),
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

impl Drop for SigningRequest {
    fn drop(&mut self) {
        self.pczt.zeroize();
        #[cfg(test)]
        SIGNING_REQUEST_DROPS
            .with(|count| count.set(count.get() + usize::from(self.pczt.is_empty())));
    }
}
#[cfg(test)]
std::thread_local! { static SIGNING_REQUEST_DROPS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) }; }
#[cfg(test)]
mod signing_request_cleanup_tests;

#[cfg(test)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct SensitiveCleanupStats {
    pub(crate) observed: usize,
    pub(crate) cleared: usize,
}

#[cfg(test)]
impl SensitiveCleanupStats {
    fn record(&mut self, cleared: bool) {
        self.observed += 1;
        self.cleared += usize::from(cleared);
    }
}

#[cfg(test)]
std::thread_local! {
    pub(crate) static PCZT_CONSTRUCTOR_CLEANUPS: std::cell::Cell<SensitiveCleanupStats> = const {
        std::cell::Cell::new(SensitiveCleanupStats { observed: 0, cleared: 0 })
    };
    pub(crate) static ACTION_SIGNATURE_DROPS: std::cell::Cell<SensitiveCleanupStats> = const {
        std::cell::Cell::new(SensitiveCleanupStats { observed: 0, cleared: 0 })
    };
    pub(crate) static DER_SIGNATURE_DROPS: std::cell::Cell<SensitiveCleanupStats> = const {
        std::cell::Cell::new(SensitiveCleanupStats { observed: 0, cleared: 0 })
    };
    pub(crate) static DER_SIGNATURE_CONSTRUCTOR_CLEANUPS: std::cell::Cell<SensitiveCleanupStats> =
        const { std::cell::Cell::new(SensitiveCleanupStats { observed: 0, cleared: 0 }) };
    pub(crate) static UFVK_TEMP_CLEANUPS: std::cell::Cell<SensitiveCleanupStats> = const {
        std::cell::Cell::new(SensitiveCleanupStats { observed: 0, cleared: 0 })
    };
}

#[cfg(test)]
pub(crate) fn record_pczt_constructor_cleanup(cleared: bool) {
    PCZT_CONSTRUCTOR_CLEANUPS.with(|stats| {
        let mut value = stats.get();
        value.record(cleared);
        stats.set(value);
    });
}

#[cfg(test)]
pub(crate) fn record_action_signature_drop(cleared: bool) {
    ACTION_SIGNATURE_DROPS.with(|stats| {
        let mut value = stats.get();
        value.record(cleared);
        stats.set(value);
    });
}

#[cfg(test)]
pub(crate) fn record_der_signature_drop(cleared: bool) {
    DER_SIGNATURE_DROPS.with(|stats| {
        let mut value = stats.get();
        value.record(cleared);
        stats.set(value);
    });
}

#[cfg(test)]
pub(crate) fn record_der_signature_constructor_cleanup(cleared: bool) {
    DER_SIGNATURE_CONSTRUCTOR_CLEANUPS.with(|stats| {
        let mut value = stats.get();
        value.record(cleared);
        stats.set(value);
    });
}

#[cfg(test)]
pub(crate) fn record_ufvk_temp_cleanup(cleared: bool) {
    UFVK_TEMP_CLEANUPS.with(|stats| {
        let mut value = stats.get();
        value.record(cleared);
        stats.set(value);
    });
}

#[cfg(test)]
mod owned_buffer_cleanup_tests;

impl SigningRequest {
    pub fn new(
        request_id: RequestId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        pczt: Vec<u8>,
    ) -> Result<Self, Error> {
        let mut pczt = Zeroizing::new(pczt);
        validate_pczt(&pczt)?;
        let request_digest =
            compute_request_digest(request_id, network, account_commitment, &pczt)?;
        Ok(Self {
            request_id,
            network,
            account_commitment,
            pczt: std::mem::take(&mut *pczt),
            request_digest,
        })
    }

    pub fn pczt(&self) -> &[u8] {
        &self.pczt
    }

    /// Transfers the private payload; its caller becomes responsible for cleanup.
    pub fn into_pczt(mut self) -> Vec<u8> {
        std::mem::take(&mut self.pczt)
    }
}

fn validate_signing_request(value: &SigningRequest) -> Result<(), Error> {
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
    Ok(())
}

fn encode_signing_request_body<W: minicbor::encode::Write>(
    encoder: &mut minicbor::Encoder<W>,
    value: &SigningRequest,
) -> Result<(), Error> {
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
    Ok(())
}

fn decode_signing_request_body(
    decoder: &mut minicbor::Decoder<'_>,
) -> Result<SigningRequest, Error> {
    let request_id = RequestId(read_fixed::<32>(decoder)?);
    let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
    let account = AccountCommitment(read_fixed::<32>(decoder)?);
    let pczt = decoder.bytes().map_err(|_| Error::CborDecode)?;
    validate_pczt(pczt)?;
    let claimed = RequestDigest(read_fixed::<32>(decoder)?);
    let request = SigningRequest::new(request_id, network, account, pczt.to_vec())?;
    if request.request_digest != claimed {
        return Err(Error::RequestDigestMismatch);
    }
    Ok(request)
}

/// Encodes the current seven-field signing request as a typed internal child.
///
/// This helper is crate-private so a future top-level kind-2 envelope can
/// change shape without recursively routing its children through `Message`.
pub(crate) fn encode_internal_signing_request(value: &SigningRequest) -> Result<Vec<u8>, Error> {
    validate_signing_request(value)?;
    let mut counter = minicbor::Encoder::new(sensitive::CountingWriter::default());
    encode_signing_request_body(&mut counter, value)?;
    let measured = counter.into_writer().len();
    if measured > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(measured));
    }
    let mut encoder = minicbor::Encoder::new(sensitive::SensitiveWriter::with_capacity(measured));
    encode_signing_request_body(&mut encoder, value)?;
    let mut bytes = encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)?;
    Ok(std::mem::take(&mut *bytes))
}

/// Decodes only the canonical seven-field internal signing request.
pub(crate) fn decode_internal_signing_request(bytes: &[u8]) -> Result<SigningRequest, Error> {
    if bytes.len() > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(bytes.len()));
    }
    let mut decoder = minicbor::Decoder::new(bytes);
    if decoder.array().map_err(|_| Error::CborDecode)? != Some(7) {
        return Err(Error::CborShape);
    }
    let version = decoder.u8().map_err(|_| Error::CborDecode)?;
    if version != PROTOCOL_VERSION {
        return Err(Error::UnsupportedVersion(version));
    }
    let kind = decoder.u8().map_err(|_| Error::CborDecode)?;
    if kind != 2 {
        return Err(Error::UnsupportedMessageKind(kind));
    }
    let request = decode_signing_request_body(&mut decoder)?;
    if decoder.position() != bytes.len() {
        return Err(Error::TrailingCbor);
    }
    if Zeroizing::new(encode_internal_signing_request(&request)?).as_slice() != bytes {
        return Err(Error::NonCanonicalCbor);
    }
    Ok(request)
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

impl Drop for ActionSignature {
    fn drop(&mut self) {
        self.signature.zeroize();
        #[cfg(test)]
        record_action_signature_drop(self.signature.iter().all(|byte| *byte == 0));
    }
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
        signatures.sort_unstable_by_key(|signature| (signature.pool as u8, signature.action_index));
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
pub struct IndependentBatchRequestItem {
    pub index: u32,
    pub request_id: RequestId,
    pczt: Zeroizing<Vec<u8>>,
    pub request_digest: RequestDigest,
    pub review_hash: ReviewHash,
    pub effect_hash: EffectHash,
    pub recipient_zat: u64,
    pub fee_zat: u64,
    pub total_debit_zat: u64,
}

impl IndependentBatchRequestItem {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        index: u32,
        request_id: RequestId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        pczt: Vec<u8>,
        review_hash: ReviewHash,
        effect_hash: EffectHash,
        recipient_zat: u64,
        fee_zat: u64,
        total_debit_zat: u64,
    ) -> Result<Self, Error> {
        let mut pczt = Zeroizing::new(pczt);
        let request_digest = match (|| {
            validate_pczt(&pczt)?;
            validate_item_amounts(recipient_zat, fee_zat, total_debit_zat)?;
            compute_request_digest(request_id, network, account_commitment, &pczt)
        })() {
            Ok(digest) => digest,
            Err(error) => {
                pczt.zeroize();
                #[cfg(test)]
                record_pczt_constructor_cleanup(pczt.is_empty());
                return Err(error);
            }
        };
        Ok(Self {
            index,
            request_id,
            pczt,
            request_digest,
            review_hash,
            effect_hash,
            recipient_zat,
            fee_zat,
            total_debit_zat,
        })
    }

    pub fn pczt(&self) -> &[u8] {
        &self.pczt
    }

    #[cfg(test)]
    fn into_pczt_for_test(self) -> Zeroizing<Vec<u8>> {
        self.pczt
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndependentBatchRequest {
    pub batch_id: BatchId,
    pub network: NetworkId,
    pub account_commitment: AccountCommitment,
    pub items: Vec<IndependentBatchRequestItem>,
    pub total_recipient_zat: u64,
    pub total_fee_zat: u64,
    pub total_debit_zat: u64,
    pub batch_digest: BatchDigest,
}

impl IndependentBatchRequest {
    pub fn new(
        batch_id: BatchId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        items: Vec<IndependentBatchRequestItem>,
    ) -> Result<Self, Error> {
        validate_batch_items(network, account_commitment, &items)?;
        let (total_recipient_zat, total_fee_zat, total_debit_zat) = aggregate_item_amounts(&items)?;
        let batch_digest = compute_independent_batch_digest(
            batch_id,
            network,
            account_commitment,
            &items,
            total_recipient_zat,
            total_fee_zat,
            total_debit_zat,
        )?;
        Ok(Self {
            batch_id,
            network,
            account_commitment,
            items,
            total_recipient_zat,
            total_fee_zat,
            total_debit_zat,
            batch_digest,
        })
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndependentBatchResponseItem {
    pub index: u32,
    pub effect_hash: EffectHash,
    pub response: SigningResponse,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndependentBatchResponse {
    pub batch_id: BatchId,
    pub account_commitment: AccountCommitment,
    pub batch_digest: BatchDigest,
    pub items: Vec<IndependentBatchResponseItem>,
}

impl IndependentBatchResponse {
    pub fn new(
        request: &IndependentBatchRequest,
        items: Vec<IndependentBatchResponseItem>,
    ) -> Result<Self, Error> {
        let response = Self {
            batch_id: request.batch_id,
            account_commitment: request.account_commitment,
            batch_digest: request.batch_digest,
            items,
        };
        validate_batch_response_structure(&response)?;
        response.verify_binding(request)?;
        Ok(response)
    }

    pub fn verify_binding(&self, request: &IndependentBatchRequest) -> Result<(), Error> {
        if self.batch_id != request.batch_id
            || self.account_commitment != request.account_commitment
            || self.batch_digest != request.batch_digest
        {
            return Err(Error::BatchBindingMismatch);
        }
        if self.items.len() != request.items.len() {
            return Err(Error::BatchResponseItemCount {
                expected: request.items.len(),
                actual: self.items.len(),
            });
        }
        for (index, (response_item, request_item)) in
            self.items.iter().zip(&request.items).enumerate()
        {
            if response_item.index != index as u32 || request_item.index != index as u32 {
                return Err(Error::NonCanonicalBatchItemOrder);
            }
            if response_item.effect_hash != request_item.effect_hash
                || response_item.response.request_id != request_item.request_id
                || response_item.response.account_commitment != request.account_commitment
                || response_item.response.request_digest != request_item.request_digest
                || response_item.response.review_hash != request_item.review_hash
            {
                return Err(Error::BatchItemBindingMismatch(index));
            }
        }
        Ok(())
    }

    fn from_wire(
        batch_id: BatchId,
        account_commitment: AccountCommitment,
        batch_digest: BatchDigest,
        items: Vec<IndependentBatchResponseItem>,
    ) -> Result<Self, Error> {
        let response = Self {
            batch_id,
            account_commitment,
            batch_digest,
            items,
        };
        validate_batch_response_structure(&response)?;
        Ok(response)
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Message {
    AccountExport(AccountExport),
    SigningRequest(SigningRequest),
    SigningResponse(SigningResponse),
    IndependentBatchRequest(IndependentBatchRequest),
    IndependentBatchResponse(IndependentBatchResponse),
    TexAccountExtension(TexAccountExtension),
    LinkedTexRequest(Box<LinkedTexRequest>),
    LinkedTexResponse(Box<LinkedTexResponse>),
    AccountPairingEnvelopeV1(Box<AccountPairingEnvelopeV1>),
    TransparentOperationRequest(Box<TransparentOperationRequest>),
    TransparentOperationResponse(Box<TransparentOperationResponse>),
}

impl Message {
    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        let mut bytes = self.encode_sensitive()?;
        Ok(std::mem::take(&mut *bytes))
    }

    pub(crate) fn encode_sensitive(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        self.validate_for_encode()?;
        let mut counter = minicbor::Encoder::new(sensitive::CountingWriter::default());
        self.encode_to(&mut counter)?;
        let measured = counter.into_writer().len();
        if matches!(self, Self::AccountPairingEnvelopeV1(_))
            && measured > MAX_ACCOUNT_PAIRING_ENVELOPE_BYTES
        {
            return Err(Error::AccountPairingEnvelopeTooLarge(measured));
        }
        if measured > MAX_ENVELOPE_BYTES {
            return Err(Error::EnvelopeTooLarge(measured));
        }
        let mut encoder =
            minicbor::Encoder::new(sensitive::SensitiveWriter::with_capacity(measured));
        self.encode_to(&mut encoder)?;
        encoder
            .into_writer()
            .finish()
            .map_err(|_| Error::CborEncode)
    }

    fn encode_to<W: minicbor::encode::Write>(
        &self,
        encoder: &mut minicbor::Encoder<W>,
    ) -> Result<(), Error> {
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
                encode_signing_request_body(encoder, value)?;
            }
            Self::SigningResponse(value) => {
                encode_signing_response(encoder, value)?;
            }
            Self::IndependentBatchRequest(value) => {
                encoder
                    .array(10)
                    .map_err(|_| Error::CborEncode)?
                    .u8(PROTOCOL_VERSION)
                    .map_err(|_| Error::CborEncode)?
                    .u8(4)
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.batch_id.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .u8(value.network as u8)
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.account_commitment.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .array(value.items.len() as u64)
                    .map_err(|_| Error::CborEncode)?;
                for item in &value.items {
                    encode_batch_request_item(encoder, item)?;
                }
                encoder
                    .u64(value.total_recipient_zat)
                    .map_err(|_| Error::CborEncode)?
                    .u64(value.total_fee_zat)
                    .map_err(|_| Error::CborEncode)?
                    .u64(value.total_debit_zat)
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.batch_digest.as_bytes())
                    .map_err(|_| Error::CborEncode)?;
            }
            Self::IndependentBatchResponse(value) => {
                encoder
                    .array(6)
                    .map_err(|_| Error::CborEncode)?
                    .u8(PROTOCOL_VERSION)
                    .map_err(|_| Error::CborEncode)?
                    .u8(5)
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.batch_id.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.account_commitment.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .bytes(value.batch_digest.as_bytes())
                    .map_err(|_| Error::CborEncode)?
                    .array(value.items.len() as u64)
                    .map_err(|_| Error::CborEncode)?;
                for item in &value.items {
                    encode_batch_response_item(encoder, item)?;
                }
            }
            Self::TexAccountExtension(value) => {
                linked_tex::encode_account_extension(encoder, value)?
            }
            Self::LinkedTexRequest(value) => linked_tex::encode_request(encoder, value)?,
            Self::LinkedTexResponse(value) => linked_tex::encode_response(encoder, value)?,
            Self::AccountPairingEnvelopeV1(value) => view_context::encode_pairing(encoder, value)?,
            Self::TransparentOperationRequest(value) => {
                transparent_operation::encode_request(encoder, value)?
            }
            Self::TransparentOperationResponse(value) => {
                transparent_operation::encode_response(encoder, value)?
            }
        }
        Ok(())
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
        let mut message = match kind {
            1 if length == 8 => {
                let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
                let account_index = decoder.u32().map_err(|_| Error::CborDecode)?;
                let seed_fingerprint = SeedFingerprint(read_fixed::<32>(&mut decoder)?);
                let canonical_ufvk = decoder.str().map_err(|_| Error::CborDecode)?;
                validate_ufvk(canonical_ufvk)?;
                let capabilities =
                    AccountCapabilities::new(decoder.u32().map_err(|_| Error::CborDecode)?)?;
                let claimed = AccountCommitment(read_fixed::<32>(&mut decoder)?);
                let mut account = AccountExport::new(
                    network,
                    account_index,
                    seed_fingerprint,
                    canonical_ufvk.to_owned(),
                    capabilities,
                )?;
                if account.account_commitment != claimed {
                    account.canonical_ufvk.zeroize();
                    #[cfg(test)]
                    record_ufvk_temp_cleanup(account.canonical_ufvk.is_empty());
                    return Err(Error::AccountCommitmentMismatch);
                }
                Self::AccountExport(account)
            }
            2 if length == 7 => Self::SigningRequest(decode_signing_request_body(&mut decoder)?),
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
            4 if length == 10 => {
                let batch_id = BatchId(read_fixed::<32>(&mut decoder)?);
                let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
                let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);
                let count = read_batch_item_count(&mut decoder)?;
                let mut items = Vec::with_capacity(count);
                for _ in 0..count {
                    items.push(decode_batch_request_item(
                        &mut decoder,
                        network,
                        account_commitment,
                    )?);
                }
                let claimed_recipient = decoder.u64().map_err(|_| Error::CborDecode)?;
                let claimed_fee = decoder.u64().map_err(|_| Error::CborDecode)?;
                let claimed_debit = decoder.u64().map_err(|_| Error::CborDecode)?;
                let claimed_digest = BatchDigest(read_fixed::<32>(&mut decoder)?);
                let request =
                    IndependentBatchRequest::new(batch_id, network, account_commitment, items)?;
                if (
                    request.total_recipient_zat,
                    request.total_fee_zat,
                    request.total_debit_zat,
                ) != (claimed_recipient, claimed_fee, claimed_debit)
                {
                    return Err(Error::BatchAmountMismatch);
                }
                if request.batch_digest != claimed_digest {
                    return Err(Error::BatchDigestMismatch);
                }
                Self::IndependentBatchRequest(request)
            }
            5 if length == 6 => {
                let batch_id = BatchId(read_fixed::<32>(&mut decoder)?);
                let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);
                let batch_digest = BatchDigest(read_fixed::<32>(&mut decoder)?);
                let count = read_batch_item_count(&mut decoder)?;
                let mut items = Vec::with_capacity(count);
                for _ in 0..count {
                    items.push(decode_batch_response_item(
                        &mut decoder,
                        account_commitment,
                    )?);
                }
                Self::IndependentBatchResponse(IndependentBatchResponse::from_wire(
                    batch_id,
                    account_commitment,
                    batch_digest,
                    items,
                )?)
            }
            6 if length == 8 => {
                Self::TexAccountExtension(linked_tex::decode_account_extension(&mut decoder)?)
            }
            7 if length == 14 => {
                Self::LinkedTexRequest(Box::new(linked_tex::decode_request(&mut decoder)?))
            }
            8 if length == 8 => {
                Self::LinkedTexResponse(Box::new(linked_tex::decode_response(&mut decoder)?))
            }
            9 if length == 3 && bytes.len() <= MAX_ACCOUNT_PAIRING_ENVELOPE_BYTES => {
                Self::AccountPairingEnvelopeV1(Box::new(view_context::decode_pairing(
                    &mut decoder,
                )?))
            }
            15 if length == 10 => Self::TransparentOperationRequest(Box::new(
                transparent_operation::decode_request(&mut decoder)?,
            )),
            16 if length == 8 => Self::TransparentOperationResponse(Box::new(
                transparent_operation::decode_response(&mut decoder)?,
            )),
            9 if bytes.len() > MAX_ACCOUNT_PAIRING_ENVELOPE_BYTES => {
                return Err(Error::AccountPairingEnvelopeTooLarge(bytes.len()));
            }
            1..=9 | 15..=16 => return Err(Error::CborShape),
            10 | 11 => return Err(Error::UnsupportedMessageKind(kind)),
            _ => return Err(Error::UnsupportedMessageKind(kind)),
        };
        if decoder.position() != bytes.len() {
            clear_temporary_account_export(&mut message);
            return Err(Error::TrailingCbor);
        }
        let canonical = match message.encode_sensitive() {
            Ok(bytes) => bytes,
            Err(error) => {
                clear_temporary_account_export(&mut message);
                return Err(error);
            }
        };
        if canonical.as_slice() != bytes {
            clear_temporary_account_export(&mut message);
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
                validate_signing_request(value)?;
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
            Self::IndependentBatchRequest(value) => {
                let rebuilt = IndependentBatchRequest::new(
                    value.batch_id,
                    value.network,
                    value.account_commitment,
                    value.items.clone(),
                )?;
                if rebuilt.total_recipient_zat != value.total_recipient_zat
                    || rebuilt.total_fee_zat != value.total_fee_zat
                    || rebuilt.total_debit_zat != value.total_debit_zat
                {
                    return Err(Error::BatchAmountMismatch);
                }
                if rebuilt.batch_digest != value.batch_digest {
                    return Err(Error::BatchDigestMismatch);
                }
            }
            Self::IndependentBatchResponse(value) => {
                validate_batch_response_structure(value)?;
            }
            Self::TexAccountExtension(value) => value.validate()?,
            Self::LinkedTexRequest(value) => value.validate()?,
            Self::LinkedTexResponse(value) => value.validate()?,
            Self::AccountPairingEnvelopeV1(value) => value.validate()?,
            Self::TransparentOperationRequest(value) => value.validate()?,
            Self::TransparentOperationResponse(value) => value.validate()?,
        }
        Ok(())
    }
}

fn clear_temporary_account_export(message: &mut Message) {
    let canonical_ufvk = match message {
        Message::AccountExport(account) => Some(&mut account.canonical_ufvk),
        Message::AccountPairingEnvelopeV1(envelope) => {
            Some(&mut envelope.base_account.canonical_ufvk)
        }
        _ => None,
    };
    if let Some(canonical_ufvk) = canonical_ufvk {
        canonical_ufvk.zeroize();
        #[cfg(test)]
        record_ufvk_temp_cleanup(canonical_ufvk.is_empty());
    }
}

pub(crate) fn encode_signing_response<W: minicbor::encode::Write>(
    encoder: &mut minicbor::Encoder<W>,
    value: &SigningResponse,
) -> Result<(), Error> {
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
    Ok(())
}

pub(crate) fn encode_signing_response_sensitive(
    value: &SigningResponse,
) -> Result<Zeroizing<Vec<u8>>, Error> {
    validate_signing_response(value)?;
    let mut counter = minicbor::Encoder::new(sensitive::CountingWriter::default());
    encode_signing_response(&mut counter, value)?;
    let measured = counter.into_writer().len();
    let mut encoder = minicbor::Encoder::new(sensitive::SensitiveWriter::with_capacity(measured));
    encode_signing_response(&mut encoder, value)?;
    encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)
}

fn encode_batch_request_item<W: minicbor::encode::Write>(
    encoder: &mut minicbor::Encoder<W>,
    item: &IndependentBatchRequestItem,
) -> Result<(), Error> {
    encoder
        .array(9)
        .map_err(|_| Error::CborEncode)?
        .u32(item.index)
        .map_err(|_| Error::CborEncode)?
        .bytes(item.request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(&item.pczt)
        .map_err(|_| Error::CborEncode)?
        .bytes(item.request_digest.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(item.review_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(item.effect_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u64(item.recipient_zat)
        .map_err(|_| Error::CborEncode)?
        .u64(item.fee_zat)
        .map_err(|_| Error::CborEncode)?
        .u64(item.total_debit_zat)
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}

fn decode_batch_request_item(
    decoder: &mut minicbor::Decoder<'_>,
    network: NetworkId,
    account_commitment: AccountCommitment,
) -> Result<IndependentBatchRequestItem, Error> {
    if decoder.array().map_err(|_| Error::CborDecode)? != Some(9) {
        return Err(Error::CborShape);
    }
    let index = decoder.u32().map_err(|_| Error::CborDecode)?;
    let request_id = RequestId(read_fixed::<32>(decoder)?);
    let pczt = decoder.bytes().map_err(|_| Error::CborDecode)?;
    let claimed_request_digest = RequestDigest(read_fixed::<32>(decoder)?);
    let review_hash = ReviewHash(read_fixed::<32>(decoder)?);
    let effect_hash = EffectHash(read_fixed::<32>(decoder)?);
    let recipient_zat = decoder.u64().map_err(|_| Error::CborDecode)?;
    let fee_zat = decoder.u64().map_err(|_| Error::CborDecode)?;
    let total_debit_zat = decoder.u64().map_err(|_| Error::CborDecode)?;
    let item = IndependentBatchRequestItem::new(
        index,
        request_id,
        network,
        account_commitment,
        pczt.to_vec(),
        review_hash,
        effect_hash,
        recipient_zat,
        fee_zat,
        total_debit_zat,
    )?;
    if item.request_digest != claimed_request_digest {
        return Err(Error::RequestDigestMismatch);
    }
    Ok(item)
}

fn encode_batch_response_item<W: minicbor::encode::Write>(
    encoder: &mut minicbor::Encoder<W>,
    item: &IndependentBatchResponseItem,
) -> Result<(), Error> {
    encoder
        .array(6)
        .map_err(|_| Error::CborEncode)?
        .u32(item.index)
        .map_err(|_| Error::CborEncode)?
        .bytes(item.response.request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(item.response.request_digest.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(item.response.review_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(item.effect_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .array(item.response.signatures.len() as u64)
        .map_err(|_| Error::CborEncode)?;
    for signature in &item.response.signatures {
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
    Ok(())
}

fn decode_batch_response_item(
    decoder: &mut minicbor::Decoder<'_>,
    account_commitment: AccountCommitment,
) -> Result<IndependentBatchResponseItem, Error> {
    if decoder.array().map_err(|_| Error::CborDecode)? != Some(6) {
        return Err(Error::CborShape);
    }
    let index = decoder.u32().map_err(|_| Error::CborDecode)?;
    let request_id = RequestId(read_fixed::<32>(decoder)?);
    let request_digest = RequestDigest(read_fixed::<32>(decoder)?);
    let review_hash = ReviewHash(read_fixed::<32>(decoder)?);
    let effect_hash = EffectHash(read_fixed::<32>(decoder)?);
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
            signature: read_fixed::<64>(decoder)?,
        });
    }
    Ok(IndependentBatchResponseItem {
        index,
        effect_hash,
        response: SigningResponse::new(
            request_id,
            account_commitment,
            request_digest,
            review_hash,
            signatures,
        )?,
    })
}

fn read_batch_item_count(decoder: &mut minicbor::Decoder<'_>) -> Result<usize, Error> {
    let count = decoder
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)? as usize;
    validate_batch_item_count(count)?;
    Ok(count)
}

fn validate_batch_item_count(count: usize) -> Result<(), Error> {
    if !(MIN_INDEPENDENT_BATCH_ITEMS..=MAX_INDEPENDENT_BATCH_ITEMS).contains(&count) {
        return Err(Error::IndependentBatchItemCount(count));
    }
    Ok(())
}

fn validate_item_amounts(
    recipient_zat: u64,
    fee_zat: u64,
    total_debit_zat: u64,
) -> Result<(), Error> {
    if recipient_zat > MAX_MONEY_ZAT
        || fee_zat > MAX_MONEY_ZAT
        || total_debit_zat > MAX_MONEY_ZAT
        || recipient_zat.checked_add(fee_zat) != Some(total_debit_zat)
    {
        return Err(Error::BatchAmountMismatch);
    }
    Ok(())
}

fn validate_batch_items(
    network: NetworkId,
    account_commitment: AccountCommitment,
    items: &[IndependentBatchRequestItem],
) -> Result<(), Error> {
    validate_batch_item_count(items.len())?;
    let mut total_pczt_bytes = 0_usize;
    let mut request_ids = HashSet::with_capacity(items.len());
    let mut request_digests = HashSet::with_capacity(items.len());
    let mut effect_hashes = HashSet::with_capacity(items.len());
    let mut exact_pczts = HashSet::with_capacity(items.len());
    for (index, item) in items.iter().enumerate() {
        if item.index != index as u32 {
            return Err(Error::NonCanonicalBatchItemOrder);
        }
        validate_pczt(&item.pczt)?;
        validate_item_amounts(item.recipient_zat, item.fee_zat, item.total_debit_zat)?;
        if compute_request_digest(item.request_id, network, account_commitment, &item.pczt)?
            != item.request_digest
        {
            return Err(Error::RequestDigestMismatch);
        }
        total_pczt_bytes = total_pczt_bytes
            .checked_add(item.pczt.len())
            .ok_or(Error::IndependentBatchPcztBytes(usize::MAX))?;
        if !request_ids.insert(item.request_id)
            || !request_digests.insert(item.request_digest)
            || !effect_hashes.insert(item.effect_hash)
            || !exact_pczts.insert(item.pczt.as_slice())
        {
            return Err(Error::DuplicateBatchItem);
        }
    }
    if total_pczt_bytes > MAX_INDEPENDENT_BATCH_PCZT_BYTES {
        return Err(Error::IndependentBatchPcztBytes(total_pczt_bytes));
    }
    Ok(())
}

fn aggregate_item_amounts(items: &[IndependentBatchRequestItem]) -> Result<(u64, u64, u64), Error> {
    let mut recipient = 0_u64;
    let mut fee = 0_u64;
    let mut debit = 0_u64;
    for item in items {
        recipient = recipient
            .checked_add(item.recipient_zat)
            .filter(|value| *value <= MAX_MONEY_ZAT)
            .ok_or(Error::BatchAmountMismatch)?;
        fee = fee
            .checked_add(item.fee_zat)
            .filter(|value| *value <= MAX_MONEY_ZAT)
            .ok_or(Error::BatchAmountMismatch)?;
        debit = debit
            .checked_add(item.total_debit_zat)
            .filter(|value| *value <= MAX_MONEY_ZAT)
            .ok_or(Error::BatchAmountMismatch)?;
    }
    if recipient.checked_add(fee) != Some(debit) {
        return Err(Error::BatchAmountMismatch);
    }
    Ok((recipient, fee, debit))
}

#[allow(clippy::too_many_arguments)]
fn compute_independent_batch_digest(
    batch_id: BatchId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    items: &[IndependentBatchRequestItem],
    total_recipient_zat: u64,
    total_fee_zat: u64,
    total_debit_zat: u64,
) -> Result<BatchDigest, Error> {
    let mut counter = minicbor::Encoder::new(sensitive::CountingWriter::default());
    encode_independent_batch_digest_preimage(
        &mut counter,
        batch_id,
        network,
        account_commitment,
        items,
        total_recipient_zat,
        total_fee_zat,
        total_debit_zat,
    )?;
    let measured = counter.into_writer().len();
    let mut encoder = minicbor::Encoder::new(sensitive::SensitiveWriter::with_capacity(measured));
    encode_independent_batch_digest_preimage(
        &mut encoder,
        batch_id,
        network,
        account_commitment,
        items,
        total_recipient_zat,
        total_fee_zat,
        total_debit_zat,
    )?;
    let preimage = encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)?;
    Ok(BatchDigest(domain_hash(
        INDEPENDENT_BATCH_REQUEST_DOMAIN,
        &preimage,
    )))
}

#[allow(clippy::too_many_arguments)]
fn encode_independent_batch_digest_preimage<W: minicbor::encode::Write>(
    encoder: &mut minicbor::Encoder<W>,
    batch_id: BatchId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    items: &[IndependentBatchRequestItem],
    total_recipient_zat: u64,
    total_fee_zat: u64,
    total_debit_zat: u64,
) -> Result<(), Error> {
    encoder
        .array(8)
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .bytes(batch_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u8(network as u8)
        .map_err(|_| Error::CborEncode)?
        .bytes(account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .array(items.len() as u64)
        .map_err(|_| Error::CborEncode)?;
    for item in items {
        encode_batch_request_item(encoder, item)?;
    }
    encoder
        .u64(total_recipient_zat)
        .map_err(|_| Error::CborEncode)?
        .u64(total_fee_zat)
        .map_err(|_| Error::CborEncode)?
        .u64(total_debit_zat)
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}

fn validate_signing_response(response: &SigningResponse) -> Result<(), Error> {
    validate_action_signatures(&response.signatures)
}

pub(crate) fn validate_action_signatures(signatures: &[ActionSignature]) -> Result<(), Error> {
    if signatures.is_empty() || signatures.len() > MAX_ACTION_SIGNATURES {
        return Err(Error::ActionSignatureCount(signatures.len()));
    }
    for pair in signatures.windows(2) {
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
    Ok(())
}

fn validate_batch_response_structure(response: &IndependentBatchResponse) -> Result<(), Error> {
    validate_batch_item_count(response.items.len())?;
    let mut request_ids = HashSet::with_capacity(response.items.len());
    let mut request_digests = HashSet::with_capacity(response.items.len());
    let mut effect_hashes = HashSet::with_capacity(response.items.len());
    for (index, item) in response.items.iter().enumerate() {
        if item.index != index as u32 {
            return Err(Error::NonCanonicalBatchItemOrder);
        }
        validate_signing_response(&item.response)?;
        if item.response.account_commitment != response.account_commitment {
            return Err(Error::BatchItemBindingMismatch(index));
        }
        if !request_ids.insert(item.response.request_id)
            || !request_digests.insert(item.response.request_digest)
            || !effect_hashes.insert(item.effect_hash)
        {
            return Err(Error::DuplicateBatchItem);
        }
    }
    Ok(())
}

pub fn compute_account_commitment(
    network: NetworkId,
    account_index: u32,
    canonical_ufvk: &str,
) -> Result<AccountCommitment, Error> {
    validate_ufvk(canonical_ufvk)?;
    let mut counter = minicbor::Encoder::new(sensitive::CountingWriter::default());
    encode_account_commitment_preimage(&mut counter, network, account_index, canonical_ufvk)?;
    let measured = counter.into_writer().len();
    let mut encoder = minicbor::Encoder::new(sensitive::SensitiveWriter::with_capacity(measured));
    encode_account_commitment_preimage(&mut encoder, network, account_index, canonical_ufvk)?;
    let preimage = encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)?;
    Ok(AccountCommitment(domain_hash(ACCOUNT_DOMAIN, &preimage)))
}

fn encode_account_commitment_preimage<W: minicbor::encode::Write>(
    encoder: &mut minicbor::Encoder<W>,
    network: NetworkId,
    account_index: u32,
    canonical_ufvk: &str,
) -> Result<(), Error> {
    encoder
        .array(3)
        .map_err(|_| Error::CborEncode)?
        .u8(network as u8)
        .map_err(|_| Error::CborEncode)?
        .u32(account_index)
        .map_err(|_| Error::CborEncode)?
        .str(canonical_ufvk)
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}

pub fn compute_request_digest(
    request_id: RequestId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    exact_pczt: &[u8],
) -> Result<RequestDigest, Error> {
    validate_pczt(exact_pczt)?;
    let capacity = exact_pczt.len().checked_add(128).ok_or(Error::CborEncode)?;
    let mut preimage = Zeroizing::new(Vec::with_capacity(capacity));
    let mut encoder = minicbor::Encoder::new(&mut *preimage);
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
    Ok(RequestDigest(domain_hash(REQUEST_DOMAIN, &preimage)))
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
    sensitive_primary: Option<SensitivePrimaryEncoder>,
    fragment_count: usize,
    emitted: usize,
}

impl UrFragmentEncoder {
    pub fn new(message: &Message, fragment_data_bytes: usize) -> Result<Self, Error> {
        Self::from_public_envelope(
            message.encode()?,
            fragment_data_bytes,
            STANDARD_UR_ADMISSION,
        )
    }

    /// Encodes a closed-codec signing-round request without admitting it to
    /// the global [`Message`] decoder.
    pub fn for_signing_round_request(
        request: &signing_round::SigningRoundRequest,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        Self::from_public_envelope(
            request.encode()?,
            fragment_data_bytes,
            SIGNING_ROUND_REQUEST_UR_ADMISSION,
        )
    }

    fn from_public_envelope(
        envelope: Vec<u8>,
        fragment_data_bytes: usize,
        limits: UrAdmissionLimits,
    ) -> Result<Self, Error> {
        if fragment_data_bytes == 0 || fragment_data_bytes > MAX_FRAGMENT_DATA_BYTES {
            return Err(Error::FragmentDataLimit(fragment_data_bytes));
        }
        if envelope.is_empty() || envelope.len() > MAX_ENVELOPE_BYTES {
            return Err(Error::EnvelopeTooLarge(envelope.len()));
        }
        let bytes = encode_ur_bytes_payload(&envelope)?;
        if bytes.len() <= fragment_data_bytes {
            return Ok(Self {
                inner: None,
                single: Some(ur::encode(&bytes, UR_TYPE)),
                sensitive_primary: None,
                fragment_count: 1,
                emitted: 0,
            });
        }
        let fragment_count = bytes.len().div_ceil(fragment_data_bytes);
        if fragment_count > limits.source_parts as usize {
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
            sensitive_primary: None,
            fragment_count,
            emitted: 0,
        })
    }

    /// Encodes one typed independent-spend-bundle response as its primary UR cycle.
    ///
    /// Unlike [`Self::new`], this path owns response-bearing payload and scratch
    /// storage in zeroizing buffers instead of placing it in the opaque upstream
    /// fountain encoder. It emits exactly `fragment_count()` frames and then
    /// returns [`Error::EncoderExhausted`]; later fountain redundancy is
    /// deliberately outside this response-only transport boundary.
    ///
    /// Zeroization bounds Rust-owned live buffers in this encoder. It cannot
    /// guarantee erasure of allocator, operating-system, or camera/display
    /// copies after a returned frame leaves this process boundary.
    pub fn for_independent_spend_bundle_response(
        response: &independent_spend_bundle::IndependentSpendBundleResponse,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        let envelope = independent_spend_bundle::encode_response_sensitive(response)?;
        Self::from_sensitive_envelope(envelope, fragment_data_bytes)
    }

    /// Encodes a closed-codec signing-round response as a zeroizing primary UR
    /// cycle without admitting it to the global [`Message`] decoder.
    pub fn for_signing_round_response(
        response: &signing_round::SigningRoundResponse,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        let envelope = signing_round::encode_response_sensitive(response)?;
        Self::from_sensitive_envelope(envelope, fragment_data_bytes)
    }

    fn from_sensitive_envelope(
        envelope: Zeroizing<Vec<u8>>,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        validate_fragment_data_bytes(fragment_data_bytes)?;
        if envelope.is_empty() || envelope.len() > MAX_ENVELOPE_BYTES {
            return Err(Error::EnvelopeTooLarge(envelope.len()));
        }
        let payload = encode_ur_bytes_payload_sensitive(&envelope)?;
        let sensitive_primary = SensitivePrimaryEncoder::new(payload, fragment_data_bytes)?;
        let fragment_count = sensitive_primary.fragment_count;
        Ok(Self {
            inner: None,
            single: None,
            sensitive_primary: Some(sensitive_primary),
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
        if let Some(encoder) = &mut self.sensitive_primary {
            let fragment = encoder.next_fragment()?;
            self.emitted += 1;
            return Ok(fragment);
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

fn validate_fragment_data_bytes(fragment_data_bytes: usize) -> Result<(), Error> {
    if fragment_data_bytes == 0 || fragment_data_bytes > MAX_FRAGMENT_DATA_BYTES {
        return Err(Error::FragmentDataLimit(fragment_data_bytes));
    }
    Ok(())
}

struct SensitivePrimaryEncoder {
    payload: Zeroizing<Vec<u8>>,
    fragment_count: usize,
    fragment_length: usize,
    message_length: u32,
    checksum: u32,
    emitted: usize,
}

impl SensitivePrimaryEncoder {
    fn new(payload: Zeroizing<Vec<u8>>, fragment_data_bytes: usize) -> Result<Self, Error> {
        if payload.is_empty() || payload.len() > MAX_UR_PAYLOAD_BYTES {
            return Err(Error::EnvelopeTooLarge(payload.len()));
        }
        let fragment_count = payload.len().div_ceil(fragment_data_bytes);
        if fragment_count > MAX_FRAGMENT_COUNT as usize {
            return Err(Error::FragmentCountLimit(fragment_count as u32));
        }
        let fragment_length = payload.len().div_ceil(fragment_count);
        let message_length = u32::try_from(payload.len()).map_err(|_| Error::UrEncode)?;
        let checksum = Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&payload);
        Ok(Self {
            payload,
            fragment_count,
            fragment_length,
            message_length,
            checksum,
            emitted: 0,
        })
    }

    fn next_fragment(&mut self) -> Result<String, Error> {
        if self.emitted >= self.fragment_count {
            return Err(Error::EncoderExhausted);
        }
        let sequence = self.emitted + 1;
        let fragment = if self.fragment_count == 1 {
            encode_single_primary_fragment(&self.payload)?
        } else {
            self.encode_multipart_primary_fragment(sequence)?
        };
        self.emitted += 1;
        if self.emitted == self.fragment_count {
            self.payload.zeroize();
        }
        Ok(fragment)
    }

    fn encode_multipart_primary_fragment(&self, sequence: usize) -> Result<String, Error> {
        let start = (sequence - 1)
            .checked_mul(self.fragment_length)
            .ok_or(Error::UrEncode)?;
        let end = start
            .checked_add(self.fragment_length)
            .map(|end| end.min(self.payload.len()))
            .ok_or(Error::UrEncode)?;
        let mut part = Zeroizing::new(vec![0; self.fragment_length]);
        part[..end - start].copy_from_slice(&self.payload[start..end]);
        let sequence = u32::try_from(sequence).map_err(|_| Error::UrEncode)?;
        let sequence_count = u32::try_from(self.fragment_count).map_err(|_| Error::UrEncode)?;
        let cbor = encode_fountain_part_sensitive(
            sequence,
            sequence_count,
            self.message_length,
            self.checksum,
            &part,
        )?;
        let prefix_len =
            "ur:bytes/".len() + decimal_len(sequence) + 1 + decimal_len(sequence_count) + 1;
        let encoded_len = prefix_len
            .checked_add(bytewords_minimal_len(cbor.len())?)
            .ok_or(Error::UrEncode)?;
        if encoded_len > MAX_UR_FRAGMENT_BYTES {
            return Err(Error::UrFragmentTooLarge(encoded_len));
        }
        let mut result = sensitive::SensitiveString::with_capacity(encoded_len);
        write!(&mut result, "ur:bytes/{sequence}-{sequence_count}/")
            .map_err(|_| Error::UrEncode)?;
        append_minimal_bytewords(&mut result, &cbor)?;
        result.finish().map_err(|_| Error::UrEncode)
    }
}

fn encode_single_primary_fragment(payload: &[u8]) -> Result<String, Error> {
    let encoded_len = "ur:bytes/"
        .len()
        .checked_add(bytewords_minimal_len(payload.len())?)
        .ok_or(Error::UrEncode)?;
    if encoded_len > MAX_UR_FRAGMENT_BYTES {
        return Err(Error::UrFragmentTooLarge(encoded_len));
    }
    let mut result = sensitive::SensitiveString::with_capacity(encoded_len);
    result
        .push_ascii(b"ur:bytes/")
        .map_err(|_| Error::UrEncode)?;
    append_minimal_bytewords(&mut result, payload)?;
    result.finish().map_err(|_| Error::UrEncode)
}

fn encode_fountain_part_sensitive(
    sequence: u32,
    sequence_count: u32,
    message_length: u32,
    checksum: u32,
    data: &[u8],
) -> Result<Zeroizing<Vec<u8>>, Error> {
    let mut counter = minicbor::Encoder::new(sensitive::CountingWriter::default());
    encode_fountain_part_to(
        &mut counter,
        sequence,
        sequence_count,
        message_length,
        checksum,
        data,
    )?;
    let measured = counter.into_writer().len();
    let mut encoder = minicbor::Encoder::new(sensitive::SensitiveWriter::with_capacity(measured));
    encode_fountain_part_to(
        &mut encoder,
        sequence,
        sequence_count,
        message_length,
        checksum,
        data,
    )?;
    encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)
}

fn encode_fountain_part_to<W: minicbor::encode::Write>(
    encoder: &mut minicbor::Encoder<W>,
    sequence: u32,
    sequence_count: u32,
    message_length: u32,
    checksum: u32,
    data: &[u8],
) -> Result<(), Error> {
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
    Ok(())
}

fn encode_ur_bytes_payload_sensitive(envelope: &[u8]) -> Result<Zeroizing<Vec<u8>>, Error> {
    let mut counter = minicbor::Encoder::new(sensitive::CountingWriter::default());
    counter.bytes(envelope).map_err(|_| Error::CborEncode)?;
    let measured = counter.into_writer().len();
    if measured > MAX_UR_PAYLOAD_BYTES {
        return Err(Error::EnvelopeTooLarge(envelope.len()));
    }
    let mut encoder = minicbor::Encoder::new(sensitive::SensitiveWriter::with_capacity(measured));
    encoder.bytes(envelope).map_err(|_| Error::CborEncode)?;
    encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)
}

fn decimal_len(value: u32) -> usize {
    value.checked_ilog10().map_or(1, |value| value as usize + 1)
}

fn bytewords_minimal_len(payload_len: usize) -> Result<usize, Error> {
    payload_len
        .checked_add(4)
        .and_then(|length| length.checked_mul(2))
        .ok_or(Error::UrEncode)
}

fn append_minimal_bytewords(
    output: &mut sensitive::SensitiveString,
    payload: &[u8],
) -> Result<(), Error> {
    for byte in payload.iter().copied().chain(
        Crc::<u32>::new(&CRC_32_ISO_HDLC)
            .checksum(payload)
            .to_be_bytes(),
    ) {
        output
            .push_ascii(&MINIMAL_BYTEWORDS[byte as usize])
            .map_err(|_| Error::UrEncode)?;
    }
    Ok(())
}

// The pinned upstream crate owns the canonical word list. Deriving this public
// lookup from one-byte public inputs avoids copying its table or licensing a
// second protocol constant while keeping private bytes out of its allocating
// `bytewords::encode` implementation.
static MINIMAL_BYTEWORDS: LazyLock<[[u8; 2]; 256]> = LazyLock::new(|| {
    let mut result = [[0; 2]; 256];
    for (byte, word) in result.iter_mut().enumerate() {
        let encoded = ur::bytewords::encode(&[byte as u8], ur::bytewords::Style::Minimal);
        word.copy_from_slice(&encoded.as_bytes()[..2]);
    }
    result
});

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
    inner: BoundedUrReassembler,
}

struct BoundedUrReassembler {
    decoder: ur::Decoder,
    lifetime: ReassemblyLifetime,
    limits: UrAdmissionLimits,
    started_at: Option<Duration>,
    last_observed_at: Option<Duration>,
    metadata: Option<SessionMetadata>,
    attempts: usize,
    cumulative_bytes: usize,
    seen: HashSet<[u8; 32]>,
    simple_parts: HashMap<u32, [u8; 32]>,
}

enum BoundedReceiveStatus<T> {
    Incomplete {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Duplicate {
        unique_fragments: usize,
        expected_fragments: u32,
    },
    Complete(T),
}

impl Default for UrReassembler {
    fn default() -> Self {
        Self::new()
    }
}

impl UrReassembler {
    /// Creates a reassembler with the canonical 120-second timeout.
    pub fn new() -> Self {
        Self {
            inner: BoundedUrReassembler::new(ReassemblyLifetime::Timed, STANDARD_UR_ADMISSION),
        }
    }

    /// Creates a reassembler whose session does not expire with elapsed time.
    ///
    /// Clock-regression and resource-limit checks remain active.
    pub fn new_untimed() -> Self {
        Self {
            inner: BoundedUrReassembler::new(ReassemblyLifetime::Untimed, STANDARD_UR_ADMISSION),
        }
    }

    pub fn reset(&mut self) {
        self.inner.reset();
    }

    /// Cancels the one pending session and discards all accumulated state.
    pub fn cancel(&mut self) {
        self.reset();
    }

    pub fn receive(&mut self, fragment: &str, now: Duration) -> Result<ReceiveStatus, Error> {
        self.inner
            .receive(fragment, now, Message::decode)
            .map(|status| match status {
                BoundedReceiveStatus::Incomplete {
                    unique_fragments,
                    expected_fragments,
                } => ReceiveStatus::Incomplete {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                } => ReceiveStatus::Duplicate {
                    unique_fragments,
                    expected_fragments,
                },
                BoundedReceiveStatus::Complete(message) => ReceiveStatus::Complete(message),
            })
    }
}

impl BoundedUrReassembler {
    fn new(lifetime: ReassemblyLifetime, limits: UrAdmissionLimits) -> Self {
        Self {
            decoder: ur::Decoder::default(),
            lifetime,
            limits,
            started_at: None,
            last_observed_at: None,
            metadata: None,
            attempts: 0,
            cumulative_bytes: 0,
            seen: HashSet::new(),
            simple_parts: HashMap::new(),
        }
    }

    fn reset(&mut self) {
        *self = Self::new(self.lifetime, self.limits);
    }

    fn receive<T>(
        &mut self,
        fragment: &str,
        now: Duration,
        decode: impl FnOnce(&[u8]) -> Result<T, Error>,
    ) -> Result<BoundedReceiveStatus<T>, Error> {
        let result = self.receive_inner(fragment, now, decode);
        if result.is_err() {
            self.reset();
        }
        result
    }

    fn receive_inner<T>(
        &mut self,
        fragment: &str,
        now: Duration,
        decode: impl FnOnce(&[u8]) -> Result<T, Error>,
    ) -> Result<BoundedReceiveStatus<T>, Error> {
        if self.last_observed_at.is_some_and(|last| now < last) {
            return Err(Error::ClockWentBackwards);
        }
        match self.started_at {
            Some(start)
                if self.lifetime == ReassemblyLifetime::Timed && now - start >= SESSION_TIMEOUT =>
            {
                self.reset();
                return Err(Error::SessionTimedOut);
            }
            None => self.started_at = Some(now),
            _ => {}
        }
        self.last_observed_at = Some(now);
        if fragment.len() > MAX_UR_FRAGMENT_BYTES {
            return Err(Error::UrFragmentTooLarge(fragment.len()));
        }
        if self.attempts >= self.limits.ingest_attempts {
            return Err(Error::IngestAttemptLimit);
        }
        let next_total = self
            .cumulative_bytes
            .checked_add(fragment.len())
            .ok_or(Error::CumulativeByteLimit)?;
        if next_total > self.limits.cumulative_ur_bytes {
            return Err(Error::CumulativeByteLimit);
        }
        self.attempts += 1;
        self.cumulative_bytes = next_total;

        let parsed = preflight(fragment, self.limits.source_parts)?;
        if let Some(bytes) = parsed.single_message {
            if self.metadata.is_some() || !self.seen.is_empty() {
                return Err(Error::MixedSession);
            }
            let message = decode_ur_bytes_payload(&bytes, decode)?;
            self.reset();
            return Ok(BoundedReceiveStatus::Complete(message));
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
            return Ok(BoundedReceiveStatus::Duplicate {
                unique_fragments: self.seen.len(),
                expected_fragments: metadata.sequence_count,
            });
        }
        if self.seen.len() >= self.limits.unique_fragments {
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
            let result = decode_ur_bytes_payload(&bytes, decode);
            self.reset();
            return result.map(BoundedReceiveStatus::Complete);
        }
        Ok(BoundedReceiveStatus::Incomplete {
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

fn preflight(fragment: &str, max_source_parts: u32) -> Result<Preflight, Error> {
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
    if header_count == 0 || header_count > max_source_parts {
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
    if sequence_count == 0 || sequence_count > max_source_parts {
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

fn decode_ur_bytes_payload<T>(
    bytes: &[u8],
    decode: impl FnOnce(&[u8]) -> Result<T, Error>,
) -> Result<T, Error> {
    if bytes.len() > MAX_UR_PAYLOAD_BYTES {
        return Err(Error::EnvelopeTooLarge(bytes.len()));
    }
    let mut decoder = minicbor::Decoder::new(bytes);
    let envelope = decoder.bytes().map_err(|_| Error::InvalidUrBytesCbor)?;
    if decoder.position() != bytes.len() {
        return Err(Error::InvalidUrBytesCbor);
    }
    if envelope.len() > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(envelope.len()));
    }
    if encode_ur_bytes_payload(envelope)?.as_slice() != bytes {
        return Err(Error::NonCanonicalCbor);
    }
    decode(envelope)
}

fn parse_canonical_u32(value: &str) -> Result<u32, Error> {
    if value.is_empty() || (value.len() > 1 && value.starts_with('0')) {
        return Err(Error::InvalidUrFraming);
    }
    value.parse().map_err(|_| Error::InvalidUrFraming)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Error {
    InvalidIndependentSpendBundle(&'static str),
    InvalidLogicalManifest(&'static str),
    InvalidSigningRound(&'static str),
    InvalidTransparentOperation(&'static str),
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
    AccountPairingEnvelopeTooLarge(usize),
    InvalidCanonicalUfvk,
    AccountCommitmentMismatch,
    RequestDigestMismatch,
    RequestBindingMismatch,
    ReviewBindingMismatch,
    ActionSignatureCount(usize),
    DuplicateActionSignature { pool: PoolId, action_index: u32 },
    NonCanonicalActionOrder,
    SignatureSetMismatch,
    IndependentBatchItemCount(usize),
    IndependentBatchPcztBytes(usize),
    NonCanonicalBatchItemOrder,
    DuplicateBatchItem,
    BatchAmountMismatch,
    BatchDigestMismatch,
    BatchBindingMismatch,
    BatchItemBindingMismatch(usize),
    BatchResponseItemCount { expected: usize, actual: usize },
    UnsupportedTexCapabilities(u32),
    InvalidTexAccountIndex(u32),
    InvalidTexAccountPubKey,
    TexContextCommitmentMismatch,
    InvalidTexAddress,
    LinkedTexPcztBytes(usize),
    LinkedTexAmountMismatch,
    LinkedTexDigestMismatch,
    LinkedTexBindingMismatch,
    InvalidTransparentSignature,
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
            reassembler.inner.seen.insert(digest);
        }
    }

    fn fill_bounded_seen(reassembler: &mut BoundedUrReassembler, count: usize) {
        for value in 0..count {
            let mut digest = [0_u8; 32];
            digest[..8].copy_from_slice(&(value as u64).to_be_bytes());
            reassembler.seen.insert(digest);
        }
    }

    #[test]
    fn request_encoder_enforces_exact_source_part_boundaries() {
        let full_envelope = vec![0; MAX_ENVELOPE_BYTES];
        let request = UrFragmentEncoder::from_public_envelope(
            full_envelope.clone(),
            400,
            SIGNING_ROUND_REQUEST_UR_ADMISSION,
        )
        .unwrap();
        assert_eq!(request.fragment_count(), 180);
        assert_eq!(
            UrFragmentEncoder::from_public_envelope(full_envelope, 400, STANDARD_UR_ADMISSION,)
                .map(|_| ()),
            Err(Error::FragmentCountLimit(180))
        );

        let exact_200 = UrFragmentEncoder::from_public_envelope(
            vec![0; 35_997],
            200,
            SIGNING_ROUND_REQUEST_UR_ADMISSION,
        )
        .unwrap();
        assert_eq!(exact_200.fragment_count(), 180);
        assert_eq!(
            UrFragmentEncoder::from_public_envelope(
                vec![0; 35_998],
                200,
                SIGNING_ROUND_REQUEST_UR_ADMISSION,
            )
            .map(|_| ()),
            Err(Error::FragmentCountLimit(181))
        );
    }

    #[test]
    fn request_accounting_guards_accept_exact_unique_and_cumulative_limits() {
        let fragments = fragments();
        let mut unique = BoundedUrReassembler::new(
            ReassemblyLifetime::Untimed,
            SIGNING_ROUND_REQUEST_UR_ADMISSION,
        );
        fill_bounded_seen(&mut unique, MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS - 1);
        assert!(matches!(
            unique
                .receive(&fragments[0], Duration::ZERO, Message::decode)
                .unwrap(),
            BoundedReceiveStatus::Incomplete {
                unique_fragments: MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS,
                ..
            }
        ));
        assert!(matches!(
            unique.receive(&fragments[1], Duration::from_secs(1), Message::decode),
            Err(Error::UniqueFragmentLimit)
        ));
        assert!(unique.seen.is_empty());

        let mut cumulative = BoundedUrReassembler::new(
            ReassemblyLifetime::Untimed,
            SIGNING_ROUND_REQUEST_UR_ADMISSION,
        );
        cumulative.cumulative_bytes =
            MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES - fragments[0].len();
        cumulative
            .receive(&fragments[0], Duration::ZERO, Message::decode)
            .unwrap();
        assert_eq!(
            cumulative.cumulative_bytes,
            MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES
        );
        assert!(matches!(
            cumulative.receive(&fragments[0], Duration::from_secs(1), Message::decode),
            Err(Error::CumulativeByteLimit)
        ));
        assert_eq!(cumulative.cumulative_bytes, 0);
        assert_eq!(
            cumulative.limits.cumulative_ur_bytes,
            MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES
        );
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
        assert!(reassembler.inner.seen.is_empty());
    }
}
