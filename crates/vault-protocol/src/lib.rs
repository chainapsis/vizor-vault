//! Typed offline signing and bounded Protobuf QR transport.

#![forbid(unsafe_code)]

use crc::{CRC_32_ISO_HDLC, Crc};
use sha2::{Digest as _, Sha256};
use std::collections::BTreeMap;
use std::time::Duration;
use zeroize::{Zeroize, Zeroizing};

mod erasure;
mod frame;
mod protobuf;
pub use frame::{UrFragmentEncoder, is_primary_frame, qr_frame_bytes, qr_frame_text};
pub mod hash_domains;
pub mod logical_manifest;
mod map_cbor;
mod map_codec;
pub mod pq_keys;
mod resource_policy;
mod sapling_proof_key;
mod sensitive;
#[cfg(test)]
mod signing_capacity_tests;
pub mod signing_round;
pub use sapling_proof_key::{SaplingProofKeyScope, ScopedSaplingProofKey};
mod wire;
pub use wire::{
    MAX_UR_TYPE_HEADER_BYTES, PROTOCOL_NAMESPACE, UrMessageType, governance_key,
    is_protocol_ur_type, is_protocol_ur_type_bytes, one_time_ivk_key, reserved_pczt_prefix,
    ur_message_type, ur_message_type_bytes,
};

pub use resource_policy::{
    PhaseBudget, PhaseBudgetPolicy, QrTransportProfile, QrTransportShape, ResourcePolicyError,
};

// Provisional software limits. Physical camera/device testing may lower them.
//
// Every byte budget of a signing request follows from one root, the QR
// transport envelope (`UNIFIED_TRANSPORT.envelope_bytes`). Raising capacity
// means raising that root: the PCZT budgets below and the review budgets in
// [`signing_limits`] scale with it. Action and signature limits are per
// transaction and stay independent of it.

/// One ordinary signer PCZT: half the envelope, so the largest PCZT leaves
/// room in its request for another nearly as large.
pub const MAX_PCZT_BYTES: usize = UNIFIED_TRANSPORT.envelope_bytes / 2;
/// Display-only recovery warning boundary for an own transparent address: an index
/// strictly greater than this may lie beyond where an ordinary restore scans. It is no
/// admission limit; every non-hardened index stays valid and signable. Each review
/// decides which scopes it applies to.
pub const TRANSPARENT_INDEX_WARNING_THRESHOLD: u32 = 1_000;
pub const MAX_ENVELOPE_BYTES: usize = 70 * 1024;
pub const MAX_UR_PAYLOAD_BYTES: usize = MAX_ENVELOPE_BYTES;
pub const DEFAULT_FRAGMENT_DATA_BYTES: usize = 800;
pub const MAX_FRAGMENT_DATA_BYTES: usize = 1536;
pub const MAX_UR_FRAGMENT_BYTES: usize = 4096;
pub const MAX_FRAGMENT_COUNT: u32 = 128;
pub const MAX_SEQUENCE_NUMBER: u32 = 1024;
pub const MAX_UNIQUE_FRAGMENTS: usize = 256;
pub const MAX_INGEST_ATTEMPTS: usize = 512;
pub const MAX_CUMULATIVE_UR_BYTES: usize = 512 * 1024;
pub const MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS: u32 = UNIFIED_TRANSPORT.source_parts;
pub const MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS: usize = UNIFIED_TRANSPORT.unique_fragments;
pub const MAX_SIGNING_ROUND_REQUEST_INGEST_ATTEMPTS: usize = UNIFIED_TRANSPORT.ingest_attempts;
pub const MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES: usize =
    UNIFIED_TRANSPORT.cumulative_ur_bytes;
pub const MAX_SIGNING_ENVELOPE_BYTES: usize = UNIFIED_TRANSPORT.envelope_bytes;
/// The most PCZT bytes one signing request carries: what the envelope leaves
/// after the round request around two children just under
/// [`MAX_PCZT_BYTES`], the fewest children with the shortest length heads that
/// reach it. A child of exactly [`MAX_PCZT_BYTES`] takes a longer length head
/// and each further child more framing, so such a request meets the envelope
/// with fewer PCZT bytes: [`signing_round_request_framing`] gives the exact
/// framing of any request, and the envelope limit applies to the whole of it.
pub const MAX_SIGNING_TOTAL_PCZT_BYTES: usize = UNIFIED_TRANSPORT.envelope_bytes
    - signing_round_request_framing(&[MAX_PCZT_BYTES - 1, MAX_PCZT_BYTES - 1]);
/// Shared transport ceilings for ordinary and post-quantum responses. An ordinary
/// response envelope is further bounded by [signing_limits::ORDINARY_RESPONSE].
pub const MAX_SIGNING_RESPONSE_SOURCE_PARTS: u32 = UNIFIED_TRANSPORT.source_parts;
pub const MAX_SIGNING_RESPONSE_UNIQUE_FRAGMENTS: usize = UNIFIED_TRANSPORT.unique_fragments;
/// Counts every displayed slot, including repeated originals.
pub const MAX_SIGNING_RESPONSE_SLOTS: usize = UNIFIED_TRANSPORT.ingest_attempts / 2;
pub const SESSION_TIMEOUT: Duration = Duration::from_secs(120);

#[derive(Clone, Copy)]
struct UrAdmissionLimits {
    envelope_bytes: usize,
    source_parts: u32,
    unique_fragments: usize,
    ingest_attempts: usize,
    cumulative_ur_bytes: usize,
}

const STANDARD_UR_ADMISSION: UrAdmissionLimits = UrAdmissionLimits {
    envelope_bytes: MAX_ENVELOPE_BYTES,
    source_parts: MAX_FRAGMENT_COUNT,
    unique_fragments: MAX_UNIQUE_FRAGMENTS,
    ingest_attempts: MAX_INGEST_ATTEMPTS,
    cumulative_ur_bytes: MAX_CUMULATIVE_UR_BYTES,
};

const UNIFIED_TRANSPORT: UrAdmissionLimits = UrAdmissionLimits {
    envelope_bytes: 131_072,
    source_parts: 256,
    unique_fragments: 512,
    ingest_attempts: 1_024,
    cumulative_ur_bytes: 1_572_864,
};

/// Display ceilings for the canonical response and its primary cycle.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ResponseLimit {
    pub frames: usize,
    pub bytes: usize,
}

const PQ_RESPONSE_LIMIT: ResponseLimit = response_limit(UNIFIED_TRANSPORT.envelope_bytes);

const fn response_limit(bytes: usize) -> ResponseLimit {
    ResponseLimit {
        bytes,
        frames: bytes.div_ceil(signing_limits::RESPONSE_FRAGMENT_BYTES),
    }
}

/// The exact canonical CBOR bytes of a round request around children of
/// these PCZT lengths, in order, excluding the PCZT bytes: the operation ID,
/// network, account and children keys, then per child its ordinal, request
/// ID, PCZT length head and request hash. With the PCZT lengths it gives the
/// request's envelope length.
pub const fn signing_round_request_framing(pczt_lengths: &[usize]) -> usize {
    const ROUND_FIELDS: usize = 1 + (1 + 2 + 32) + (1 + 1) + (1 + 2 + 32) + 1;
    const CHILD_FIELDS: usize = 1 + 1 + (1 + 2 + 32) + 1 + (1 + 2 + 32);
    let mut framing = ROUND_FIELDS + cbor_head_bytes(pczt_lengths.len());
    let mut ordinal = 0;
    while ordinal < pczt_lengths.len() {
        framing += CHILD_FIELDS + cbor_head_bytes(ordinal) + cbor_head_bytes(pczt_lengths[ordinal]);
        ordinal += 1;
    }
    framing
}

/// Canonical CBOR head length of an unsigned value.
const fn cbor_head_bytes(value: usize) -> usize {
    if value < 24 {
        1
    } else if value < 256 {
        2
    } else if value < 65_536 {
        3
    } else {
        5
    }
}

/// Largest canonical round response that the member and signature caps admit.
///
/// Every signature takes the widest action index a reviewed PCZT can carry,
/// as many members as possible take a two-byte signature count, and both
/// Sapling proof keys are present. The response map fields are fixed size.
const fn max_round_response_bytes(members: usize, signatures: usize) -> usize {
    const FIXED_MAP: usize = 144;
    const SIGNATURE_WITHOUT_INDEX: usize = 68;
    const SAPLING_PROOF_KEYS: usize = 2 + 2 * 68;
    let widest_index = if signing_limits::MAX_ACTIONS_PER_POOL > MAX_ACTION_SIGNATURES {
        signing_limits::MAX_ACTIONS_PER_POOL
    } else {
        MAX_ACTION_SIGNATURES
    } - 1;
    // A count of 24 or more takes a two-byte head; every other member keeps one signature.
    let mut wide_counts = (signatures - members) / 23;
    if wide_counts > members {
        wide_counts = members;
    }
    FIXED_MAP
        + cbor_head_bytes(members)
        + members
        + wide_counts
        + signatures * (SIGNATURE_WITHOUT_INDEX + cbor_head_bytes(widest_index))
        + SAPLING_PROOF_KEYS
}

/// Display and receive ceiling of an ordinary round response, derived from the
/// member and signature caps.
const ORDINARY_RESPONSE: ResponseLimit = response_limit(max_round_response_bytes(
    MAX_SIGNING_ROUND_MEMBERS,
    MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
));

const ROUND_RESPONSE_TRANSPORT: UrAdmissionLimits = UrAdmissionLimits {
    envelope_bytes: ORDINARY_RESPONSE.bytes,
    ..UNIFIED_TRANSPORT
};

/// Shared signing policy for SDK consumers and the generated mobile adapters.
pub mod signing_limits {
    use super::{PQ_RESPONSE_LIMIT, ResponseLimit};

    pub use super::{
        MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES as SIGNATURES, MAX_SIGNING_ROUND_MEMBERS as MEMBERS,
    };
    pub const MAX_PQ_INPUTS: usize = 16;
    pub const MAX_PQ_TRANSPARENT_INPUTS: usize = 20;
    pub const MAX_PQ_PCZT_BYTES: usize = 8 * 1024;
    pub const PQ_SIGNATURE_BYTES: usize = 7_812;
    /// All originals in a Wallet plan, possibly split across multiple requests.
    pub const MAX_PLAN_ORIGINALS: usize = 64;
    const _: () = assert!(MEMBERS <= MAX_PLAN_ORIGINALS);

    // Independent up-front reservations, unchanged through the device runs that
    // measured the member and signature caps. Do not scale them with those counts.
    pub const FACTS: usize = 5_120;
    pub const ACCOUNTED_REVIEW_BYTES: usize = 2_787_347;
    // A review grows with the PCZT it describes, so its budgets follow the
    // PCZT budgets. Each factor is the expansion of a request the bytes bind:
    // the most review bytes per compact PCZT byte of any request kind packed
    // until one more member would not form a request. Over every kind of round
    // request Vault accepts, measured through the mobile adapter, that is at
    // most JSON 3.257 and CBOR 1.287 (one recipient and three change outputs);
    // packings the member ceiling stops reach 3.718 and 1.342 (one recipient
    // and one change output). Each factor is rounded up from those, then
    // given an eighth more.
    //
    // A request that a count stops first is bounded by that count, not by the
    // factors. Quantum-Safe coins (`MAX_PQ_INPUTS`), the member ceiling and
    // the intermediates let small members reach about 9.3 JSON bytes per
    // PCZT byte, but only on a small fraction of the PCZT budget. The
    // vault-mobile request kind gate packs every kind until the first limit
    // stops it and requires each review within these absolute budgets, so
    // raising a count limit fails the gate if the larger round would not fit.
    pub const REVIEW_JSON_PER_PCZT_BYTE: (usize, usize) = (15, 4);
    pub const REVIEW_CBOR_PER_PCZT_BYTE: (usize, usize) = (11, 8);
    pub const REVIEW_HEADROOM: (usize, usize) = (9, 8);

    const fn review_budget(pczt_bytes: usize, (num, den): (usize, usize)) -> usize {
        let (more, than) = REVIEW_HEADROOM;
        (pczt_bytes * num).div_ceil(den) * more / than
    }

    /// The whole round review JSON of a request filled to its PCZT budget.
    pub const REVIEW_JSON_BYTES: usize = review_budget(
        super::MAX_SIGNING_TOTAL_PCZT_BYTES,
        REVIEW_JSON_PER_PCZT_BYTE,
    );
    /// One member's review JSON, for a PCZT at its limit.
    pub const MEMBER_JSON_BYTES: usize =
        review_budget(super::MAX_PCZT_BYTES, REVIEW_JSON_PER_PCZT_BYTE);

    pub const RESPONSE_FRAGMENT_BYTES: usize = 882;
    pub const ORDINARY_RESPONSE: ResponseLimit = super::ORDINARY_RESPONSE;
    pub const PQ_RESPONSE: ResponseLimit = PQ_RESPONSE_LIMIT;
    pub const COARSER_PIECE_BYTES: [usize; 1] = [RESPONSE_FRAGMENT_BYTES / 2];
    pub const MAX_SIDE: usize = 117;
    pub const MAX_RESPONSE_METADATA_BYTES: usize = 4 * 1024;

    pub const MAX_ACTIONS_PER_POOL: usize = 64;
    pub const MAX_TOTAL_ACTIONS: usize = 128;
    pub const MAX_REVIEW_ITEMS: usize = 128;
    /// One member's review CBOR, for a PCZT at its limit.
    pub const MAX_REVIEW_CBOR_BYTES: usize =
        review_budget(super::MAX_PCZT_BYTES, REVIEW_CBOR_PER_PCZT_BYTE);
    pub const MAX_REVIEW_ADDRESS_BYTES: usize = 512;
    pub const MAX_INTERMEDIATES: usize = 64;
    pub const MAX_PQ_OUTPUTS: usize = 16;
    pub const MAX_ROUND_NAME_BYTES: usize = 384;
    pub const MAX_ROUND_ADDRESS_BYTES: usize = 128;
    pub const MAX_MONEY: u64 = 21_000_000 * 100_000_000;
    pub const BALLOT_DIVISOR: u64 = 12_500_000;
    pub const MAX_VOTING_BALLOTS: u64 = MAX_MONEY / BALLOT_DIVISOR;
}

impl UrMessageType {
    // Typed decoding and encoding enforce the content-dependent bound after
    // checking the signature coordinates. Unbound receivers stay narrow.
    fn codec_limits(self) -> UrAdmissionLimits {
        if self == Self::RoundResponse {
            UNIFIED_TRANSPORT
        } else {
            self.admission()
        }
    }
    fn admission(self) -> UrAdmissionLimits {
        match self {
            Self::RoundRequest => UNIFIED_TRANSPORT,
            Self::RoundResponse => ROUND_RESPONSE_TRANSPORT,
            Self::Account | Self::Unknown => STANDARD_UR_ADMISSION,
        }
    }
}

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
/// Maximum number of child transactions in one logical signing round: the
/// largest member count measured on devices.
pub const MAX_SIGNING_ROUND_MEMBERS: usize = 64;
/// Maximum number of action signatures across one logical signing-round
/// response: the largest signature count measured on devices.
pub const MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES: usize = 817;
pub const MAX_UFVK_BYTES: usize = 1024;
pub const MAX_LINKED_TEX_TOTAL_PCZT_BYTES: usize = MAX_PCZT_BYTES;
pub const MAX_TEX_ADDRESS_BYTES: usize = 128;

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
        #[derive(Clone, Copy, PartialEq, Eq, Hash)]
        pub struct $name(pub [u8; 32]);

        // Identifiers and digests are correlatable private wallet data, so
        // diagnostic output names the type without its bytes.
        impl std::fmt::Debug for $name {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.debug_tuple(stringify!($name)).finish_non_exhaustive()
            }
        }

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

/// The account supported by Vault. Receiver and child indices are independent.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum VaultAccountIndex {
    Zero = 0,
}

impl VaultAccountIndex {
    pub const SELECTED: Self = Self::Zero;

    pub const fn value(self) -> u32 {
        self as u32
    }
}

impl TryFrom<u32> for VaultAccountIndex {
    type Error = Error;

    fn try_from(value: u32) -> Result<Self, Error> {
        if value == Self::SELECTED.value() {
            Ok(Self::SELECTED)
        } else {
            Err(Error::InvalidAccountIndex(value))
        }
    }
}

#[derive(Clone)]
pub struct AccountExport {
    pub network: NetworkId,
    pub account_index: u32,
    pub seed_fingerprint: SeedFingerprint,
    pub canonical_ufvk: String,
    pub account_commitment: AccountCommitment,
    pub display_name: Option<String>,
    /// Fields 23 and 24 carry the public keys and their unverified signature.
    pub pq_keys: Option<pq_keys::AccountPqKeys>,
}

/// Zeroizes a rejected or replaced wallet display name before it is dropped.
fn clear_display_name(name: &mut Option<String>) {
    if let Some(name) = name {
        name.zeroize();
        #[cfg(test)]
        record_display_name_cleanup(name.is_empty());
    }
}

// Every owner of an export, including clones and exports rejected by a later
// builder step, clears its UFVK and display name.
impl Drop for AccountExport {
    fn drop(&mut self) {
        self.canonical_ufvk.zeroize();
        if let Some(name) = &mut self.display_name {
            name.zeroize();
        }
        #[cfg(test)]
        record_account_export_drop(
            self.canonical_ufvk.is_empty()
                && self.display_name.as_ref().is_none_or(String::is_empty),
        );
    }
}

// Private wallet data (the UFVK, name, commitment and fingerprint) stays out of
// diagnostic output.
impl std::fmt::Debug for AccountExport {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AccountExport")
            .field("network", &self.network)
            .field("account_index", &self.account_index)
            .finish_non_exhaustive()
    }
}

/// Equality compares network, index, UFVK and account commitment. It ignores
/// the derivation fingerprint, display name and signed PQ key extension.
/// Compare encoded bytes for wire equality and verify PQ keys separately.
impl PartialEq for AccountExport {
    fn eq(&self, other: &Self) -> bool {
        self.network == other.network
            && self.account_index == other.account_index
            && self.canonical_ufvk == other.canonical_ufvk
            && self.account_commitment == other.account_commitment
    }
}
impl Eq for AccountExport {}

impl AccountExport {
    /// Compare the account and the claimed ZIP 32 origin. This does not
    /// authenticate that origin or replace fresh seed verification.
    pub fn same_account_and_fingerprint(&self, other: &Self) -> bool {
        self == other && self.seed_fingerprint == other.seed_fingerprint
    }

    /// Recheck the public wire field on every admission.
    pub fn checked_index(&self) -> Result<VaultAccountIndex, Error> {
        self.account_index.try_into()
    }

    pub fn new(
        network: NetworkId,
        account_index: u32,
        seed_fingerprint: SeedFingerprint,
        canonical_ufvk: String,
    ) -> Result<Self, Error> {
        let mut canonical_ufvk = Zeroizing::new(canonical_ufvk);
        let account_commitment = match (|| {
            VaultAccountIndex::try_from(account_index)?;
            validate_ufvk(&canonical_ufvk)?;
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
            account_commitment,
            display_name: None,
            pq_keys: None,
        })
    }
    pub fn with_display_name(mut self, mut name: Option<String>) -> Result<Self, Error> {
        if name.as_ref().is_some_and(|name| name.len() > 64) {
            clear_display_name(&mut name);
            return Err(Error::ResourceLimit);
        }
        clear_display_name(&mut self.display_name);
        self.display_name = name;
        Ok(self)
    }

    /// Adds the post-quantum keys and their binding signature. They are not part
    /// of the account ID.
    pub fn with_pq_keys(mut self, keys: Option<pq_keys::AccountPqKeys>) -> Self {
        self.pq_keys = keys;
        self
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct SigningRequest {
    pub request_id: RequestId,
    pub network: NetworkId,
    pub account_commitment: AccountCommitment,
    pczt: Vec<u8>,
    pub request_digest: RequestDigest,
}

// The PCZT and correlatable request bindings stay out of diagnostic output.
impl std::fmt::Debug for SigningRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SigningRequest")
            .field("network", &self.network)
            .finish_non_exhaustive()
    }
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
    pub(crate) static ACTION_SIGNATURE_DROPS: std::cell::Cell<SensitiveCleanupStats> = const {
        std::cell::Cell::new(SensitiveCleanupStats { observed: 0, cleared: 0 })
    };
    pub(crate) static UFVK_TEMP_CLEANUPS: std::cell::Cell<SensitiveCleanupStats> = const {
        std::cell::Cell::new(SensitiveCleanupStats { observed: 0, cleared: 0 })
    };
    pub(crate) static ACCOUNT_EXPORT_DROPS: std::cell::Cell<SensitiveCleanupStats> = const {
        std::cell::Cell::new(SensitiveCleanupStats { observed: 0, cleared: 0 })
    };
    pub(crate) static DISPLAY_NAME_CLEANUPS: std::cell::Cell<SensitiveCleanupStats> = const {
        std::cell::Cell::new(SensitiveCleanupStats { observed: 0, cleared: 0 })
    };
}

#[cfg(test)]
pub(crate) fn record_display_name_cleanup(cleared: bool) {
    DISPLAY_NAME_CLEANUPS.with(|stats| {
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
pub(crate) fn record_account_export_drop(cleared: bool) {
    ACCOUNT_EXPORT_DROPS.with(|stats| {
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

    fn verify_digest(&self) -> Result<(), Error> {
        let digest = compute_request_digest(
            self.request_id,
            self.network,
            self.account_commitment,
            self.pczt(),
        )?;
        if digest != self.request_digest {
            return Err(Error::RequestDigestMismatch);
        }
        Ok(())
    }

    /// Transfers the private payload; its caller becomes responsible for cleanup.
    pub fn into_pczt(mut self) -> Vec<u8> {
        std::mem::take(&mut self.pczt)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum PoolId {
    Transparent = 1,
    Sapling = 2,
    Orchard = 3,
    Ironwood = 4,
    QuantumSafe = 5,
}

impl PoolId {
    pub const fn signature_bytes(self) -> usize {
        match self {
            Self::QuantumSafe => signing_limits::PQ_SIGNATURE_BYTES,
            Self::Transparent | Self::Sapling | Self::Orchard | Self::Ironwood => 64,
        }
    }
}

impl TryFrom<u8> for PoolId {
    type Error = Error;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            1 => Ok(Self::Transparent),
            2 => Ok(Self::Sapling),
            3 => Ok(Self::Orchard),
            4 => Ok(Self::Ironwood),
            5 => Ok(Self::QuantumSafe),
            _ => Err(Error::UnsupportedPool(value)),
        }
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct ActionSignature {
    pub pool: PoolId,
    pub action_index: u32,
    pub signature: Box<[u8]>,
}

impl ActionSignature {
    pub fn compact(&self) -> Result<[u8; 64], Error> {
        self.signature
            .as_ref()
            .try_into()
            .map_err(|_| Error::CborShape)
    }
}

// Signature bytes stay out of diagnostic output.
impl std::fmt::Debug for ActionSignature {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ActionSignature")
            .field("pool", &self.pool)
            .field("action_index", &self.action_index)
            .finish_non_exhaustive()
    }
}

impl Drop for ActionSignature {
    fn drop(&mut self) {
        self.signature.zeroize();
        #[cfg(test)]
        record_action_signature_drop(self.signature.iter().all(|byte| *byte == 0));
    }
}

#[derive(Clone, Debug)]
pub struct SigningResponse {
    pub request_id: RequestId,
    pub account_commitment: AccountCommitment,
    pub request_digest: RequestDigest,
    pub review_hash: ReviewHash,
    pub signatures: Vec<ActionSignature>,
}

impl PartialEq for SigningResponse {
    fn eq(&self, other: &Self) -> bool {
        self.request_id == other.request_id
            && self.account_commitment == other.account_commitment
            && self.request_digest == other.request_digest
            && self.review_hash == other.review_hash
            && self.signatures == other.signatures
    }
}
impl Eq for SigningResponse {}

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
        validate_action_signatures(&signatures)?;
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
        request.verify_digest()?;
        if self.review_hash != review_hash {
            return Err(Error::ReviewBindingMismatch);
        }
        Ok(())
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum Message {
    AccountExport(AccountExport),
    SigningRoundRequest(Box<signing_round::SigningRoundRequest>),
    SigningRoundResponse(Box<signing_round::SigningRoundResponse>),
}

impl Message {
    pub fn message_type(&self) -> UrMessageType {
        match self {
            Self::AccountExport(_) => UrMessageType::Account,
            Self::SigningRoundRequest(_) => UrMessageType::RoundRequest,
            Self::SigningRoundResponse(_) => UrMessageType::RoundResponse,
        }
    }
    pub fn ur_type(&self) -> &'static str {
        self.message_type().as_str()
    }
    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        if let Self::SigningRoundResponse(response) = self
            && !response.sapling_proof_keys().is_empty()
        {
            return Err(Error::InvalidSigningRound(
                "sensitive response requires zeroizing encoding",
            ));
        }
        let mut bytes = self.encode_sensitive()?;
        Ok(std::mem::take(&mut *bytes))
    }
    pub fn encode_sensitive(&self) -> Result<Zeroizing<Vec<u8>>, Error> {
        self.validate_for_encode()?;
        let mut counter = minicbor::Encoder::new(sensitive::CountingWriter::default());
        map_codec::encode(self, &mut counter)?;
        let length = counter.into_writer().len();
        if length
            > match self {
                Self::SigningRoundResponse(r) => r.limit().bytes,
                _ => self.message_type().admission().envelope_bytes,
            }
            || (matches!(self, Self::AccountExport(_)) && length > 2048)
        {
            return Err(Error::EnvelopeTooLarge(length));
        }
        let mut encoder =
            minicbor::Encoder::new(sensitive::SensitiveWriter::try_with_capacity(length)?);
        map_codec::encode(self, &mut encoder)?;
        encoder
            .into_writer()
            .finish()
            .map_err(|_| Error::CborEncode)
    }
    pub fn decode_for_ur_type(ur_type: &str, bytes: &[u8]) -> Result<Self, Error> {
        map_codec::decode(UrMessageType::from_ur_type(ur_type), bytes)
    }
    fn validate_for_encode(&self) -> Result<(), Error> {
        match self {
            Self::AccountExport(a) => {
                a.checked_index()?;
                if a.display_name.as_ref().is_some_and(|name| name.len() > 64) {
                    return Err(Error::ResourceLimit);
                }
                validate_ufvk(&a.canonical_ufvk)?;
                if compute_account_commitment(a.network, a.account_index, &a.canonical_ufvk)?
                    != a.account_commitment
                {
                    return Err(Error::AccountCommitmentMismatch);
                }
            }
            Self::SigningRoundRequest(r) => r.validate_for_encode()?,
            Self::SigningRoundResponse(r) => signing_round::validate_response_shape(r)?,
        }
        Ok(())
    }
}

pub(crate) fn validate_action_signatures(signatures: &[ActionSignature]) -> Result<(), Error> {
    if signatures.is_empty() || signatures.len() > MAX_ACTION_SIGNATURES {
        return Err(Error::ActionSignatureCount(signatures.len()));
    }
    if signatures
        .iter()
        .any(|s| s.signature.len() != s.pool.signature_bytes())
    {
        return Err(Error::CborShape);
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

/// Hashes the bounded ASCII representation supplied by the caller. Before
/// trusting an account, the recipient must independently decode and check
/// the exact network and canonical UFVK profile (see PROTOCOL.md).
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
    Ok(AccountCommitment(domain_hash(
        hash_domains::ACCOUNT,
        &preimage,
    )))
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
        .array(4)
        .map_err(|_| Error::CborEncode)?
        .bytes(request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u8(network as u8)
        .map_err(|_| Error::CborEncode)?
        .bytes(account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(exact_pczt)
        .map_err(|_| Error::CborEncode)?;
    Ok(RequestDigest(domain_hash(hash_domains::REQUEST, &preimage)))
}

fn domain_hash(domain: &[u8], canonical_cbor: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(domain);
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

pub fn encode_ur_fragments(message: &Message) -> Result<Vec<String>, Error> {
    if let Message::SigningRoundResponse(response) = message
        && !response.sapling_proof_keys().is_empty()
    {
        return Err(Error::InvalidSigningRound(
            "sensitive response requires transient fragment ownership",
        ));
    }
    let mut encoder = UrFragmentEncoder::new(message, DEFAULT_FRAGMENT_DATA_BYTES)?;
    (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment())
        .collect()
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
    requests_only: bool,
    inner: BoundedUrReassembler,
}

struct BoundedUrReassembler {
    family: Option<UrMessageType>,
    expected_family: Option<UrMessageType>,
    pending_bonsai: bool,

    lifetime: ReassemblyLifetime,
    limits: UrAdmissionLimits,
    initial_limits: UrAdmissionLimits,
    started_at: Option<Duration>,
    last_observed_at: Option<Duration>,
    metadata: Option<frame::Meta>,
    attempts: usize,
    cumulative_bytes: usize,
    rows: BTreeMap<usize, Zeroizing<Vec<u8>>>,
    unique: usize,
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
            requests_only: false,
            inner: BoundedUrReassembler::new(ReassemblyLifetime::Timed, STANDARD_UR_ADMISSION),
        }
    }

    /// Creates a reassembler whose session does not expire with elapsed time.
    ///
    /// Clock-regression and resource-limit checks remain active.
    pub fn new_untimed() -> Self {
        Self {
            requests_only: false,
            inner: BoundedUrReassembler::new(ReassemblyLifetime::Untimed, STANDARD_UR_ADMISSION),
        }
    }

    pub fn new_for(kind: UrMessageType) -> Self {
        let mut value = Self::new();
        value.inner.expected_family = Some(kind);
        value
    }
    pub fn new_untimed_for(kind: UrMessageType) -> Self {
        let mut value = Self::new_untimed();
        value.inner.expected_family = Some(kind);
        value
    }
    pub fn new_requests() -> Self {
        let mut value = Self::new();
        value.requests_only = true;
        value
    }
    pub fn new_untimed_requests() -> Self {
        let mut value = Self::new_untimed();
        value.requests_only = true;
        value
    }
    pub fn reset(&mut self) {
        self.inner.reset();
    }

    /// Cancels the one pending session and discards all accumulated state.
    pub fn cancel(&mut self) {
        self.reset();
    }

    pub fn receive(&mut self, fragment: &str, now: Duration) -> Result<ReceiveStatus, Error> {
        let kind = ur_message_type(fragment);
        if kind == UrMessageType::Unknown || (self.requests_only && !kind.is_request()) {
            self.reset();
            return Err(Error::UnsupportedRequest);
        }
        self.inner
            .receive(fragment, now, |body| {
                Message::decode_for_ur_type(kind.as_str(), body)
            })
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
            family: None,
            expected_family: None,
            pending_bonsai: false,

            lifetime,
            limits,
            initial_limits: limits,
            started_at: None,
            last_observed_at: None,
            metadata: None,
            attempts: 0,
            cumulative_bytes: 0,
            rows: BTreeMap::new(),
            unique: 0,
        }
    }

    fn with_family(mut self, family: UrMessageType) -> Self {
        self.expected_family = Some(family);
        self
    }
    fn reset(&mut self) {
        let pending_bonsai = self.pending_bonsai;
        let expected = self.expected_family;
        *self = Self::new(self.lifetime, self.initial_limits);
        self.expected_family = expected;
        self.pending_bonsai = pending_bonsai;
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
        let family = ur_message_type(fragment);
        if family == UrMessageType::Unknown {
            return Err(Error::UnsupportedRequest);
        }
        if self
            .expected_family
            .is_some_and(|expected| expected != family)
        {
            return Err(Error::UnsupportedRequest);
        }
        if self.family.is_some_and(|active| active != family) {
            return Err(Error::MixedSession);
        }
        if self.family.is_none() {
            self.limits = if self.pending_bonsai {
                family.codec_limits()
            } else {
                family.admission()
            };
            self.family = Some(family);
        }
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

        self.ingest(family, fragment, decode)
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Error {
    InvalidIndependentSpendBundle(&'static str),
    InvalidSigningRound(&'static str),
    InvalidTransparentOperation(&'static str),
    InvalidAccountIndex(u32),
    UnsupportedRequest,
    ResourceLimit,
    UnsupportedMessageKind(u8),
    UnsupportedNetwork(u8),
    UnsupportedPool(u8),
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
mod qr_boundary_vectors;
