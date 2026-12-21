//! Canonical wire messages and bounded UR transport for Vizor Vault.
//!
//! Each message family has a distinct typed UR. Bodies are
//! deterministic CBOR maps; semantic binding hashes have separate preimages.

#![forbid(unsafe_code)]

use crc::{CRC_32_ISO_HDLC, Crc};
use sha2::{Digest as _, Sha256};
use std::collections::HashMap;
use std::fmt::Write as _;
use std::sync::LazyLock;
use std::time::Duration;
use zeroize::{Zeroize, Zeroizing};

pub mod binary_qr;
pub mod hash_domains;
pub mod logical_manifest;
mod map_cbor;
mod map_codec;
pub mod pq_keys;
mod proto;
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

pub use binary_qr::{
    BINARY_QR_VERSION, BinaryQrEncoder, BinaryQrReassembler, BinaryQrReceiveStatus,
    MAX_BINARY_QR_FRAME_BYTES, binary_qr_message_type, decode_base45, decode_message_proto,
    decode_message_proto_pending, encode_base45, encode_message_proto, is_binary_qr_frame_prefix,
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

/// Primary frames mixed into each repair frame that a response display schedules first.
const REPAIR_DEGREES: std::ops::RangeInclusive<usize> = 3..=5;

/// After the original cycle of a response with this many frames, a display shows the next
/// primary frame once in every this many frames: the larger of 2 and `fragment_count / 7`,
/// rounded.
pub const fn repair_interval(fragment_count: usize) -> usize {
    let interval = (2 * fragment_count + 7) / 14;
    if interval < 2 { 2 } else { interval }
}

/// How many frames a response display shows after its original cycle before it starts
/// again, so that at most `unique_budget` of them are repair frames, and no more than the
/// sequence numbers after the cycle. None follow a single frame.
pub const fn repair_tail_len(fragment_count: usize, unique_budget: usize) -> usize {
    if fragment_count < 2 {
        return 0;
    }
    let available = (MAX_SEQUENCE_NUMBER as usize).saturating_sub(fragment_count);
    let budget = if unique_budget < available {
        unique_budget
    } else {
        available
    };
    let interval = repair_interval(fragment_count);
    budget / (interval - 1) * interval
}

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

    pub const RESPONSE_FRAGMENT_BYTES: usize = 600;
    pub const ORDINARY_RESPONSE: ResponseLimit = super::ORDINARY_RESPONSE;
    pub const PQ_RESPONSE: ResponseLimit = PQ_RESPONSE_LIMIT;
    pub const COARSER_PIECE_BYTES: [usize; 2] = [200, 100];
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

/// Unique repair allowance for one signing response. Charge all coarser
/// originals, including any unselected cycle. Pass the returned budget to
/// both [repair_tail_len] and [UrFragmentEncoder::repair_tail].
///
/// Every complete group adds a repeated primary to the attempt count.
/// Only the other slots in the group consume new sequence numbers.
pub fn signing_response_repair_budget(primary: usize, coarser: &[usize]) -> Result<usize, Error> {
    let limits = UNIFIED_TRANSPORT;
    if primary == 0 || primary > limits.source_parts as usize || coarser.len() > 2 {
        return Err(Error::ResourceLimit);
    }
    let mut originals = primary;
    let mut previous = primary;
    for &count in coarser {
        if count <= previous || count > MAX_FRAGMENT_COUNT as usize {
            return Err(Error::ResourceLimit);
        }
        originals += count;
        previous = count;
    }
    let unique = limits
        .unique_fragments
        .checked_sub(originals)
        .ok_or(Error::UniqueFragmentLimit)?;
    let slots = MAX_SIGNING_RESPONSE_SLOTS
        .checked_sub(originals)
        .ok_or(Error::IngestAttemptLimit)?;
    if primary == 1 {
        return Ok(0);
    }
    let interval = repair_interval(primary);
    Ok(unique
        .min(MAX_SEQUENCE_NUMBER as usize - primary)
        .min(slots / interval * (interval - 1)))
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

pub struct UrFragmentEncoder {
    inner: Option<ur::Encoder>,
    single: Option<String>,
    sensitive: Option<SensitiveEncoder>,
    fragment_count: usize,
    emitted: usize,
}

// A single-part UR that was never emitted, such as an account QR carrying the
// UFVK, is cleared when the encoder drops.
impl Drop for UrFragmentEncoder {
    fn drop(&mut self) {
        if let Some(single) = &mut self.single {
            single.zeroize();
        }
    }
}

impl UrFragmentEncoder {
    pub fn new(message: &Message, fragment_data_bytes: usize) -> Result<Self, Error> {
        let kind = message.message_type();
        if matches!(kind, UrMessageType::RoundResponse) {
            return Self::from_sensitive_envelope(
                message.encode_sensitive()?,
                fragment_data_bytes,
                kind.as_str(),
            );
        }
        if kind == UrMessageType::Account {
            return Self::for_account(message);
        }
        Self::from_public_envelope(
            message.encode()?,
            fragment_data_bytes,
            kind.admission(),
            kind.as_str(),
        )
    }

    /// Validates the typed original map, then transports those exact bytes.
    /// Information fields are preserved without re-encoding known fields.
    /// This validates wire structure and embedded hashes, not transaction ownership
    /// or signing authority. Account maps use one UR and must fit its piece-data
    /// limit. Larger accounts must use [`Self::for_account_multipart`], which
    /// re-encodes the typed account and omits unknown information fields that
    /// decoding skipped.
    pub fn from_encoded_message(
        ur_type: UrMessageType,
        body: &[u8],
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        if ur_type == UrMessageType::Unknown {
            return Err(Error::UnsupportedRequest);
        }
        let _validated = Message::decode_for_ur_type(ur_type.as_str(), body)?;
        match ur_type {
            UrMessageType::Account => Self::from_account_body(body),
            UrMessageType::RoundResponse => Self::from_sensitive_envelope(
                Zeroizing::new(sensitive::copy_bytes(body)?),
                fragment_data_bytes,
                ur_type.as_str(),
            ),
            _ => Self::from_public_envelope(
                sensitive::copy_bytes(body)?,
                fragment_data_bytes,
                ur_type.admission(),
                ur_type.as_str(),
            ),
        }
    }

    /// Encodes an account in exactly one UR, bounded by [`MAX_FRAGMENT_DATA_BYTES`].
    /// Larger accounts must use [`Self::for_account_multipart`]. The renderer
    /// separately checks actual QR capacity at its error-correction level.
    pub fn for_account(message: &Message) -> Result<Self, Error> {
        if !matches!(message, Message::AccountExport(_)) {
            return Err(Error::UnsupportedRequest);
        }
        let body = message.encode_sensitive()?;
        Self::from_account_body(&body)
    }

    /// Repartitions the same canonical account body for a coarse QR display.
    /// Its primary cycle is bounded and owns zeroizing buffers.
    pub fn for_account_multipart(
        message: &Message,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        if !matches!(message, Message::AccountExport(_)) {
            return Err(Error::UnsupportedRequest);
        }
        let body = message.encode_sensitive()?;
        if body.len() > 2048 {
            return Err(Error::ResourceLimit);
        }
        if fragment_data_bytes >= body.len() {
            return Err(Error::FragmentDataLimit(fragment_data_bytes));
        }
        Self::from_sensitive_envelope(body, fragment_data_bytes, UrMessageType::Account.as_str())
    }

    fn from_account_body(body: &[u8]) -> Result<Self, Error> {
        if body.is_empty() || body.len() > 2048 {
            return Err(Error::ResourceLimit);
        }
        if body.len() > MAX_FRAGMENT_DATA_BYTES {
            return Err(Error::FragmentDataLimit(body.len()));
        }
        Ok(Self {
            inner: None,
            single: Some(encode_single_primary_fragment(
                body,
                UrMessageType::Account.as_str(),
            )?),
            sensitive: None,
            fragment_count: 1,
            emitted: 0,
        })
    }

    /// Encodes a typed signing-round request.
    pub fn for_signing_round_request(
        request: &signing_round::SigningRoundRequest,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        Self::from_public_envelope(
            request.encode()?,
            fragment_data_bytes,
            UrMessageType::RoundRequest.admission(),
            UrMessageType::RoundRequest.as_str(),
        )
    }

    fn from_public_envelope(
        envelope: Vec<u8>,
        fragment_data_bytes: usize,
        limits: UrAdmissionLimits,
        ur_type: &'static str,
    ) -> Result<Self, Error> {
        let bytes = Zeroizing::new(envelope);
        validate_fragment_data_bytes(fragment_data_bytes)?;
        if bytes.is_empty() || bytes.len() > limits.envelope_bytes {
            return Err(Error::EnvelopeTooLarge(bytes.len()));
        }
        if bytes.len() <= fragment_data_bytes {
            return Ok(Self {
                inner: None,
                single: Some(ur::encode(&bytes, ur_type)),
                sensitive: None,
                fragment_count: 1,
                emitted: 0,
            });
        }
        let fragment_count = bytes.len().div_ceil(fragment_data_bytes);
        if fragment_count > limits.source_parts as usize {
            return Err(Error::FragmentCountLimit(fragment_count as u32));
        }
        let inner =
            ur::Encoder::new(&bytes, fragment_data_bytes, ur_type).map_err(|_| Error::UrEncode)?;
        if inner.fragment_count() != fragment_count {
            return Err(Error::UrEncode);
        }
        Ok(Self {
            inner: Some(inner),
            single: None,
            sensitive: None,
            fragment_count,
            emitted: 0,
        })
    }

    /// Encodes a typed signing-round response as a zeroizing UR cycle: `fragment_count()`
    /// primary frames, then as many repair frames unless there is only one, and then
    /// `EncoderExhausted`. A repair frame can stand in for a primary frame that was missed.
    /// Rust-owned payload and scratch buffers are erased on exit; returned
    /// frames have their own caller-controlled lifetimes.
    pub fn for_signing_round_response(
        response: &signing_round::SigningRoundResponse,
        fragment_data_bytes: usize,
    ) -> Result<Self, Error> {
        let envelope = response.encode_sensitive()?;
        Self::from_sensitive_envelope(
            envelope,
            fragment_data_bytes,
            UrMessageType::RoundResponse.as_str(),
        )
    }

    fn from_sensitive_envelope(
        envelope: Zeroizing<Vec<u8>>,
        fragment_data_bytes: usize,
        ur_type: &'static str,
    ) -> Result<Self, Error> {
        validate_fragment_data_bytes(fragment_data_bytes)?;
        let sensitive = SensitiveEncoder::new(envelope, fragment_data_bytes, ur_type)?;
        let fragment_count = sensitive.fragment_count;
        Ok(Self {
            inner: None,
            single: None,
            sensitive: Some(sensitive),
            fragment_count,
            emitted: 0,
        })
    }

    pub fn fragment_count(&self) -> usize {
        self.fragment_count
    }

    /// The fragment of a response with this sequence number, as an unbounded upstream cycle
    /// would emit it. A response of one frame has only sequence 1; others have every sequence
    /// up to [`MAX_SEQUENCE_NUMBER`]. Fails once [`Self::next_fragment`] has emitted its cycle
    /// and erased the payload.
    pub fn fragment_with_sequence(&self, sequence: u32) -> Result<String, Error> {
        self.sensitive
            .as_ref()
            .ok_or(Error::UnsupportedRequest)?
            .fragment_with_sequence(sequence)
    }

    /// The sequence numbers that a display of a response shows after its original cycle,
    /// before it starts again: [`repair_tail_len`] frames, of which at most `unique_budget`
    /// are repair frames. Every [`repair_interval`]th frame, starting with the first, is the
    /// next primary frame in cycle order. Repair frames that mix 3 to 5 primary frames come
    /// between them, each time the one whose primary frames the repair frames before it mixed
    /// least, per primary frame, and the lowest sequence number on a tie. Other sequence
    /// numbers follow in order, should those run out.
    ///
    /// Each repair frame's primary frames are upstream's choice from its sequence number and
    /// the payload checksum, so a receiver decodes these frames unchanged.
    pub fn repair_tail(&self, unique_budget: usize) -> Result<Vec<u32>, Error> {
        self.sensitive
            .as_ref()
            .ok_or(Error::UnsupportedRequest)?
            .repair_tail(unique_budget)
    }

    pub fn next_fragment(&mut self) -> Result<String, Error> {
        if self.emitted >= MAX_SEQUENCE_NUMBER as usize {
            return Err(Error::EncoderExhausted);
        }
        if let Some(encoder) = &mut self.sensitive {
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

struct SensitiveEncoder {
    ur_type: &'static str,
    payload: Zeroizing<Vec<u8>>,
    fragment_count: usize,
    fragment_length: usize,
    message_length: u32,
    checksum: u32,
    emitted: usize,
}

impl SensitiveEncoder {
    fn new(
        payload: Zeroizing<Vec<u8>>,
        fragment_data_bytes: usize,
        ur_type: &'static str,
    ) -> Result<Self, Error> {
        let limits = UrMessageType::from_ur_type(ur_type).codec_limits();
        if payload.is_empty() || payload.len() > limits.envelope_bytes {
            return Err(Error::EnvelopeTooLarge(payload.len()));
        }
        let fragment_count = payload.len().div_ceil(fragment_data_bytes);
        if fragment_count > limits.source_parts as usize {
            return Err(Error::FragmentCountLimit(fragment_count as u32));
        }
        let fragment_length = payload.len().div_ceil(fragment_count);
        let message_length = u32::try_from(payload.len()).map_err(|_| Error::UrEncode)?;
        let checksum = Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&payload);
        Ok(Self {
            ur_type,
            payload,
            fragment_count,
            fragment_length,
            message_length,
            checksum,
            emitted: 0,
        })
    }

    /// The cycle that `next_fragment` emits before it erases the payload.
    fn total(&self) -> usize {
        match self.fragment_count {
            1 => 1,
            count => 2 * count,
        }
    }

    fn next_fragment(&mut self) -> Result<String, Error> {
        let total = self.total();
        if self.emitted >= total {
            return Err(Error::EncoderExhausted);
        }
        let sequence = self.emitted + 1;
        let fragment = if self.fragment_count == 1 {
            encode_single_primary_fragment(&self.payload, self.ur_type)?
        } else {
            self.encode_multipart_fragment(sequence)?
        };
        self.emitted += 1;
        if self.emitted == total {
            self.payload.zeroize();
        }
        Ok(fragment)
    }

    fn fragment_with_sequence(&self, sequence: u32) -> Result<String, Error> {
        // The payload is erased once the cycle has been emitted.
        if self.emitted >= self.total() {
            return Err(Error::EncoderExhausted);
        }
        let last = if self.fragment_count == 1 {
            1
        } else {
            MAX_SEQUENCE_NUMBER
        };
        if sequence == 0 || sequence > last {
            return Err(Error::SequenceNumberLimit(sequence));
        }
        if self.fragment_count == 1 {
            encode_single_primary_fragment(&self.payload, self.ur_type)
        } else {
            self.encode_multipart_fragment(sequence as usize)
        }
    }

    fn repair_tail(&self, unique_budget: usize) -> Result<Vec<u32>, Error> {
        let length = repair_tail_len(self.fragment_count, unique_budget);
        if length == 0 {
            return Ok(Vec::new());
        }
        let interval = repair_interval(self.fragment_count);
        let order = self.repair_order(length - length / interval)?;
        (0..length)
            .map(|position| {
                if position % interval == 0 {
                    u32::try_from(position / interval % self.fragment_count + 1)
                        .map_err(|_| Error::UrEncode)
                } else {
                    order
                        .get(position - position / interval - 1)
                        .copied()
                        .ok_or(Error::UrEncode)
                }
            })
            .collect()
    }

    /// The first `count` sequence numbers after the original cycle, in the order that a
    /// display shows them: first the frames that mix 3 to 5 pieces, each time the one whose
    /// pieces the frames before it mixed least, per piece (the lowest sequence number on a
    /// tie); then the rest in sequence order.
    fn repair_order(&self, count: usize) -> Result<Vec<u32>, Error> {
        let sequence_count = u32::try_from(self.fragment_count).map_err(|_| Error::UrEncode)?;
        let mut pool = Vec::new();
        let mut rest = Vec::new();
        for sequence in sequence_count + 1..=MAX_SEQUENCE_NUMBER {
            let pieces = self.pieces(sequence, sequence_count)?;
            if pieces.iter().any(|piece| *piece >= self.fragment_count) {
                return Err(Error::UrEncode);
            }
            if REPAIR_DEGREES.contains(&pieces.len()) {
                pool.push((sequence, pieces));
            } else {
                rest.push(sequence);
            }
        }
        let mut mixed = vec![0_usize; self.fragment_count];
        let mut order = Vec::with_capacity(count);
        while order.len() < count && !pool.is_empty() {
            let score = |pieces: &[usize]| {
                let sum: usize = pieces.iter().map(|piece| mixed[*piece]).sum();
                (sum, pieces.len())
            };
            let mut best = 0;
            let mut best_score = score(&pool[0].1);
            for (position, (_, pieces)) in pool.iter().enumerate().skip(1) {
                let (sum, degree) = score(pieces);
                // A smaller sum per piece, compared without division. The pool is in
                // sequence order, so a tie keeps the lower sequence number.
                if sum * best_score.1 < best_score.0 * degree {
                    best = position;
                    best_score = (sum, degree);
                }
            }
            let (sequence, pieces) = pool.remove(best);
            for piece in pieces {
                mixed[piece] += 1;
            }
            order.push(sequence);
        }
        order.extend(rest.into_iter().take(count.saturating_sub(order.len())));
        if order.len() != count {
            return Err(Error::UrEncode);
        }
        Ok(order)
    }

    fn encode_multipart_fragment(&self, sequence: usize) -> Result<String, Error> {
        let sequence = u32::try_from(sequence).map_err(|_| Error::UrEncode)?;
        let sequence_count = u32::try_from(self.fragment_count).map_err(|_| Error::UrEncode)?;
        let mut part = Zeroizing::new(vec![0; self.fragment_length]);
        for piece in self.pieces(sequence, sequence_count)? {
            let piece = self
                .payload
                .chunks(self.fragment_length)
                .nth(piece)
                .ok_or(Error::UrEncode)?;
            for (mixed, byte) in part.iter_mut().zip(piece) {
                *mixed ^= byte;
            }
        }
        let cbor = encode_fountain_part_sensitive(
            sequence,
            sequence_count,
            self.message_length,
            self.checksum,
            &part,
        )?;
        let prefix_len = (3 + self.ur_type.len() + 1)
            + decimal_len(sequence)
            + 1
            + decimal_len(sequence_count)
            + 1;
        let encoded_len = prefix_len
            .checked_add(bytewords_minimal_len(cbor.len())?)
            .ok_or(Error::UrEncode)?;
        if encoded_len > MAX_UR_FRAGMENT_BYTES {
            return Err(Error::UrFragmentTooLarge(encoded_len));
        }
        let mut result = sensitive::SensitiveString::with_capacity(encoded_len);
        write!(
            &mut result,
            "ur:{}/{sequence}-{sequence_count}/",
            self.ur_type
        )
        .map_err(|_| Error::UrEncode)?;
        append_minimal_bytewords(&mut result, &cbor)?;
        result.finish().map_err(|_| Error::UrEncode)
    }

    /// The pieces that a frame mixes: one for a primary frame, some for a repair frame.
    /// The choice is upstream's, made from the frame's header without its data.
    fn pieces(&self, sequence: u32, sequence_count: u32) -> Result<Vec<usize>, Error> {
        fountain_indexes(sequence, sequence_count, self.message_length, self.checksum)
    }
}

pub(crate) fn fountain_indexes(
    sequence: u32,
    sequence_count: u32,
    message_length: u32,
    checksum: u32,
) -> Result<Vec<usize>, Error> {
    let header =
        encode_fountain_part_sensitive(sequence, sequence_count, message_length, checksum, &[0])?;
    let part: ur::fountain::Part = minicbor::decode(&header).map_err(|_| Error::UrEncode)?;
    Ok(part.indexes())
}

// XOR is independent of order. Keep one fixed-size key per distinct set of
// source pieces within the active geometry, bounded by the unique frame budget.
type PieceSet = [u8; (UNIFIED_TRANSPORT.source_parts as usize).div_ceil(8)];

fn source_pieces(sequence: u32, metadata: SessionMetadata) -> Result<PieceSet, Error> {
    let mut pieces = PieceSet::default();
    let mut include = |index: usize| -> Result<(), Error> {
        *pieces.get_mut(index / 8).ok_or(Error::InvalidUrFraming)? |= 1 << (index % 8);
        Ok(())
    };
    if sequence <= metadata.sequence_count {
        include((sequence - 1) as usize)?;
    } else {
        for index in fountain_indexes(
            sequence,
            metadata.sequence_count,
            metadata.message_length,
            metadata.checksum,
        )
        .map_err(|_| Error::InvalidUrFraming)?
        {
            include(index)?;
        }
    }
    Ok(pieces)
}

fn encode_single_primary_fragment(payload: &[u8], ur_type: &'static str) -> Result<String, Error> {
    let encoded_len = (3 + ur_type.len() + 1)
        .checked_add(bytewords_minimal_len(payload.len())?)
        .ok_or(Error::UrEncode)?;
    if encoded_len > MAX_UR_FRAGMENT_BYTES {
        return Err(Error::UrFragmentTooLarge(encoded_len));
    }
    let mut result = sensitive::SensitiveString::with_capacity(encoded_len);
    result
        .push_ascii(format!("ur:{ur_type}/").as_bytes())
        .map_err(|_| Error::UrEncode)?;
    append_minimal_bytewords(&mut result, payload)?;
    result.finish().map_err(|_| Error::UrEncode)
}

pub(crate) fn encode_fountain_part_sensitive(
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
    requests_only: bool,
    inner: BoundedUrReassembler,
}

struct BoundedUrReassembler {
    family: Option<UrMessageType>,
    expected_family: Option<UrMessageType>,
    pending_bonsai: bool,
    decoder: ur::Decoder,
    lifetime: ReassemblyLifetime,
    limits: UrAdmissionLimits,
    initial_limits: UrAdmissionLimits,
    started_at: Option<Duration>,
    last_observed_at: Option<Duration>,
    metadata: Option<SessionMetadata>,
    attempts: usize,
    cumulative_bytes: usize,
    seen: HashMap<[u8; 32], usize>,
    geometry_epoch: usize,
    geometry_unique_fragments: usize,
    piece_hashes: HashMap<PieceSet, [u8; 32]>,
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
            decoder: ur::Decoder::default(),
            lifetime,
            limits,
            initial_limits: limits,
            started_at: None,
            last_observed_at: None,
            metadata: None,
            attempts: 0,
            cumulative_bytes: 0,
            seen: HashMap::new(),
            geometry_epoch: 0,
            geometry_unique_fragments: 0,
            piece_hashes: HashMap::new(),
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

        let parsed = preflight(fragment, self.limits)?;
        // Only Vault-displayed families offer a density change. Request
        // progress remains bounded to one geometry.
        let density_switch = !family.is_request();
        if let Some(bytes) = parsed.single_message {
            if let Some(current) = self.metadata {
                if !density_switch
                    || bytes.len() != current.message_length as usize
                    || bytes.len() == current.fragment_length
                    || Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&bytes) != current.checksum
                {
                    return Err(Error::MixedSession);
                }
                if self.seen.len() >= self.limits.unique_fragments {
                    return Err(Error::UniqueFragmentLimit);
                }
            } else if !self.seen.is_empty() {
                return Err(Error::MixedSession);
            }
            let message = decode_ur_bytes_payload(&bytes, self.limits, decode)?;
            self.reset();
            return Ok(BoundedReceiveStatus::Complete(message));
        }
        let metadata = parsed.metadata.ok_or(Error::InvalidUrFraming)?;
        if let Some(current) = self.metadata
            && current != metadata
        {
            if !density_switch
                || current.message_length != metadata.message_length
                || current.checksum != metadata.checksum
                || current.fragment_length == metadata.fragment_length
            {
                return Err(Error::MixedSession);
            }
            self.decoder = ur::Decoder::default();
            self.piece_hashes.clear();
            self.geometry_epoch += 1;
            self.geometry_unique_fragments = 0;
        }
        self.metadata = Some(metadata);

        let fragment_hash: [u8; 32] = Sha256::digest(fragment.as_bytes()).into();
        let last_geometry = self.seen.get(&fragment_hash).copied();
        if last_geometry == Some(self.geometry_epoch) {
            return Ok(BoundedReceiveStatus::Duplicate {
                unique_fragments: self.geometry_unique_fragments,
                expected_fragments: metadata.sequence_count,
            });
        }
        if last_geometry.is_none() && self.seen.len() >= self.limits.unique_fragments {
            return Err(Error::UniqueFragmentLimit);
        }
        let pieces = source_pieces(parsed.sequence, metadata)?;
        let data_hash: [u8; 32] = Sha256::digest(&parsed.part_data).into();
        if self
            .piece_hashes
            .get(&pieces)
            .is_some_and(|previous| *previous != data_hash)
        {
            return Err(Error::MixedSession);
        }
        self.piece_hashes.insert(pieces, data_hash);
        self.seen.insert(fragment_hash, self.geometry_epoch);
        self.geometry_unique_fragments += 1;

        self.decoder
            .receive(fragment)
            .map_err(|_| Error::InvalidUrFraming)?;
        if self.decoder.complete() {
            let bytes = Zeroizing::new(
                self.decoder
                    .message()
                    .map_err(|_| Error::InvalidUrFraming)?
                    .ok_or(Error::InvalidUrFraming)?,
            );
            if Crc::<u32>::new(&CRC_32_ISO_HDLC).checksum(&bytes) != metadata.checksum {
                return Err(Error::MixedSession);
            }
            let result = decode_ur_bytes_payload(&bytes, self.limits, decode);
            self.reset();
            return result.map(BoundedReceiveStatus::Complete);
        }
        Ok(BoundedReceiveStatus::Incomplete {
            unique_fragments: self.geometry_unique_fragments,
            expected_fragments: metadata.sequence_count,
        })
    }
}

struct Preflight {
    single_message: Option<Zeroizing<Vec<u8>>>,
    metadata: Option<SessionMetadata>,
    sequence: u32,
    part_data: Zeroizing<Vec<u8>>,
}

fn preflight(fragment: &str, limits: UrAdmissionLimits) -> Result<Preflight, Error> {
    let max_source_parts = limits.source_parts;
    if !fragment.is_ascii() {
        return Err(Error::InvalidUrFraming);
    }
    let kind = ur_message_type(fragment);
    if kind == UrMessageType::Unknown {
        return Err(Error::UnsupportedRequest);
    }
    let prefix = format!("ur:{}/", kind.as_str());
    let rest = fragment.strip_prefix(&prefix).ok_or(Error::InvalidUrType)?;
    let pieces: Vec<&str> = rest.split('/').collect();
    if pieces.len() == 1 {
        let (kind, bytes) = ur::decode(fragment).map_err(|_| Error::InvalidUrFraming)?;
        let bytes = Zeroizing::new(bytes);
        if kind != ur::ur::Kind::SinglePart || bytes.len() > limits.envelope_bytes {
            return Err(Error::InvalidUrFraming);
        }
        if bytes.len() > MAX_FRAGMENT_DATA_BYTES {
            return Err(Error::FragmentDataLimit(bytes.len()));
        }
        return Ok(Preflight {
            single_message: Some(bytes),
            metadata: None,
            sequence: 0,
            part_data: Zeroizing::new(Vec::new()),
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
    let part_cbor = Zeroizing::new(part_cbor);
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
        || encode_fountain_part_sensitive(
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
    if message_length == 0 || message_length as usize > limits.envelope_bytes {
        return Err(Error::ClaimedMessageLength(message_length));
    }
    if part_data.is_empty() || part_data.len() > MAX_FRAGMENT_DATA_BYTES {
        return Err(Error::FragmentDataLimit(part_data.len()));
    }
    let padded = (sequence_count as usize)
        .checked_mul(part_data.len())
        .ok_or(Error::ClaimedMessageLength(message_length))?;
    let lower = padded.saturating_sub(part_data.len());
    if message_length as usize > padded
        || message_length as usize <= lower
        || part_data.len() != (message_length as usize).div_ceil(sequence_count as usize)
    {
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
        part_data: Zeroizing::new(part_data.to_vec()),
    })
}

fn decode_ur_bytes_payload<T>(
    bytes: &[u8],
    limits: UrAdmissionLimits,
    decode: impl FnOnce(&[u8]) -> Result<T, Error>,
) -> Result<T, Error> {
    if bytes.len() > limits.envelope_bytes {
        return Err(Error::EnvelopeTooLarge(bytes.len()));
    }
    decode(bytes)
}

fn parse_canonical_u32(value: &str) -> Result<u32, Error> {
    if value.is_empty()
        || !value.bytes().all(|b| b.is_ascii_digit())
        || (value.len() > 1 && value.starts_with('0'))
    {
        return Err(Error::InvalidUrFraming);
    }
    value.parse().map_err(|_| Error::InvalidUrFraming)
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
mod boundary_tests {
    use super::*;

    #[test]
    fn response_capacity_uses_actual_direct_body_bytes_at_each_density() {
        for (piece, bytes, cap) in [(600, 57_570, 96), (200, 51_200, 256), (100, 25_600, 256)] {
            let encode = |size| {
                UrFragmentEncoder::from_sensitive_envelope(
                    Zeroizing::new(vec![0x5a; size]),
                    piece,
                    UrMessageType::RoundResponse.as_str(),
                )
            };
            let mut encoder = encode(bytes).unwrap();
            assert_eq!(encoder.fragment_count(), cap);
            let frame = Zeroizing::new(encoder.next_fragment().unwrap());
            let parsed = preflight(&frame, ROUND_RESPONSE_TRANSPORT).unwrap();
            assert_eq!(parsed.metadata.unwrap().message_length as usize, bytes);
            if piece == 600 {
                // The transport can carry a Bonsai round, but an ordinary pending
                // request still rejects its first oversized header.
                let over = encode(bytes + 1).unwrap().next_fragment().unwrap();
                assert!(
                    matches!(preflight(&over,ROUND_RESPONSE_TRANSPORT), Err(Error::ClaimedMessageLength(n)) if n as usize==bytes+1)
                );
            } else {
                assert_eq!(
                    encode(bytes + 1).map(|_| ()),
                    Err(Error::FragmentCountLimit(257))
                );
            }
        }
    }

    #[test]
    fn repair_schedule_degrees_are_the_pieces_that_upstream_decodes() {
        let body: Vec<u8> = (0..7_890_u32)
            .map(|value| (value * 31 % 251) as u8)
            .collect();
        let kind = UrMessageType::RoundResponse.as_str();
        let encoder =
            UrFragmentEncoder::from_sensitive_envelope(Zeroizing::new(body.clone()), 600, kind)
                .unwrap();
        let count = encoder.fragment_count();
        assert_eq!(count, 14);
        let sensitive = encoder.sensitive.as_ref().unwrap();
        let mut upstream = ur::Encoder::new(&body, 600, kind).unwrap();
        let mut scheduled = 0;
        for sequence in 1..=MAX_SEQUENCE_NUMBER {
            let fragment = upstream.next_part().unwrap();
            let (_, cbor) = ur::decode(&fragment).unwrap();
            let part: ur::fountain::Part = minicbor::decode(&cbor).unwrap();
            let pieces = sensitive.pieces(sequence, count as u32).unwrap();
            assert_eq!(pieces, part.indexes(), "sequence {sequence}");
            if sequence as usize > count && REPAIR_DEGREES.contains(&pieces.len()) {
                scheduled += 1;
            }
        }
        // A display of one signature shows 123 repair frames, all from that pool.
        assert!(scheduled > 123, "{scheduled}");
        let tail = encoder.repair_tail(123).unwrap();
        for sequence in tail.iter().filter(|sequence| **sequence as usize > count) {
            let degree = sensitive.pieces(*sequence, count as u32).unwrap().len();
            assert!(REPAIR_DEGREES.contains(&degree), "sequence {sequence}");
        }
    }

    fn fragments() -> Vec<String> {
        let request = SigningRequest::new(
            RequestId([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([2; 32]),
            vec![3; 3000],
        )
        .unwrap();
        encode_ur_fragments(&owned_buffer_cleanup_tests::round_request(request)).unwrap()
    }

    fn fill_seen(reassembler: &mut UrReassembler, count: usize) {
        for value in 0..count {
            let mut digest = [0_u8; 32];
            digest[..8].copy_from_slice(&(value as u64).to_be_bytes());
            reassembler.inner.seen.insert(digest, 0);
        }
        reassembler.inner.geometry_unique_fragments = count;
    }

    fn fill_bounded_seen(reassembler: &mut BoundedUrReassembler, count: usize) {
        for value in 0..count {
            let mut digest = [0_u8; 32];
            digest[..8].copy_from_slice(&(value as u64).to_be_bytes());
            reassembler.seen.insert(digest, 0);
        }
        reassembler.geometry_unique_fragments = count;
    }

    fn density_frames() -> [Vec<String>; 3] {
        let body = vec![0x42; 480];
        [240, 120, 60].map(|size| {
            let mut encoder = UrFragmentEncoder::from_sensitive_envelope(
                Zeroizing::new(body.clone()),
                size,
                UrMessageType::RoundResponse.as_str(),
            )
            .unwrap();
            (0..encoder.fragment_count())
                .map(|_| encoder.next_fragment().unwrap())
                .collect()
        })
    }

    fn receive_density(
        receiver: &mut BoundedUrReassembler,
        frame: &str,
        millis: u64,
    ) -> Result<BoundedReceiveStatus<Vec<u8>>, Error> {
        receiver.receive(frame, Duration::from_millis(millis), |body| {
            Ok(body.to_vec())
        })
    }

    #[test]
    fn density_restarts_progress_and_carries_receive_budgets() {
        let [first, second, third] = density_frames();
        let first = &first[0];
        let second = &second[0];
        let third = &third[0];
        for (limits, final_frame, final_time, expected) in [
            (
                UrAdmissionLimits {
                    ingest_attempts: 3,
                    ..STANDARD_UR_ADMISSION
                },
                third,
                3,
                Error::IngestAttemptLimit,
            ),
            (
                UrAdmissionLimits {
                    cumulative_ur_bytes: 2 * first.len() + second.len(),
                    ..STANDARD_UR_ADMISSION
                },
                third,
                3,
                Error::CumulativeByteLimit,
            ),
            (
                UrAdmissionLimits {
                    unique_fragments: 2,
                    ..STANDARD_UR_ADMISSION
                },
                third,
                3,
                Error::UniqueFragmentLimit,
            ),
            (
                STANDARD_UR_ADMISSION,
                third,
                SESSION_TIMEOUT.as_millis() as u64,
                Error::SessionTimedOut,
            ),
            (STANDARD_UR_ADMISSION, third, 1, Error::ClockWentBackwards),
        ] {
            let mut receiver = BoundedUrReassembler::new(ReassemblyLifetime::Timed, limits);
            // Pin the session before injecting independent, tighter test counters.
            receiver.family = Some(UrMessageType::RoundResponse);
            for (millis, (frame, count)) in [(first, 2), (second, 4), (first, 2)]
                .into_iter()
                .enumerate()
            {
                assert!(matches!(
                    receive_density(&mut receiver, frame, millis as u64),
                    Ok(BoundedReceiveStatus::Incomplete {
                        unique_fragments: 1, expected_fragments,
                    }) if expected_fragments == count
                ));
            }
            assert!(matches!(
                receive_density(&mut receiver, final_frame, final_time),
                Err(error) if error == expected
            ));
        }
    }

    fn decode_round_request(body: &[u8]) -> Result<Message, Error> {
        Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), body)
    }

    #[test]
    fn generic_receiver_restores_standard_limits_after_a_round_session() {
        let mut receiver = UrReassembler::new();
        let mut round = UrFragmentEncoder::from_public_envelope(
            vec![0; MAX_ENVELOPE_BYTES],
            400,
            UNIFIED_TRANSPORT,
            UrMessageType::RoundRequest.as_str(),
        )
        .unwrap();
        let frame = round.next_fragment().unwrap();
        assert!(matches!(
            receiver.receive(&frame, Duration::ZERO),
            Ok(ReceiveStatus::Incomplete { .. })
        ));
        assert_eq!(
            receiver.inner.limits.source_parts,
            MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS
        );
        receiver.cancel();
        assert_eq!(receiver.inner.limits.source_parts, MAX_FRAGMENT_COUNT);
        let mut oversized_single = UrFragmentEncoder::from_public_envelope(
            vec![0; MAX_ENVELOPE_BYTES],
            400,
            UNIFIED_TRANSPORT,
            UrMessageType::Account.as_str(),
        )
        .unwrap();
        assert_eq!(
            receiver.receive(&oversized_single.next_fragment().unwrap(), Duration::ZERO),
            Err(Error::FragmentCountLimit(180))
        );
        assert_eq!(receiver.inner.limits.source_parts, MAX_FRAGMENT_COUNT);
    }

    #[test]
    fn request_encoder_enforces_exact_source_part_boundaries() {
        let request = UrFragmentEncoder::from_public_envelope(
            vec![0; MAX_SIGNING_ENVELOPE_BYTES],
            512,
            UNIFIED_TRANSPORT,
            UrMessageType::RoundRequest.as_str(),
        )
        .unwrap();
        assert_eq!(request.fragment_count(), 256);

        let exact_200 = UrFragmentEncoder::from_public_envelope(
            vec![0; 51_200],
            200,
            UNIFIED_TRANSPORT,
            UrMessageType::RoundRequest.as_str(),
        )
        .unwrap();
        assert_eq!(exact_200.fragment_count(), 256);
        assert_eq!(
            UrFragmentEncoder::from_public_envelope(
                vec![0; 51_201],
                200,
                UNIFIED_TRANSPORT,
                UrMessageType::RoundRequest.as_str(),
            )
            .map(|_| ()),
            Err(Error::FragmentCountLimit(257))
        );
    }

    #[test]
    fn request_accounting_guards_accept_exact_unique_and_cumulative_limits() {
        let fragments = fragments();
        let mut unique = BoundedUrReassembler::new(ReassemblyLifetime::Untimed, UNIFIED_TRANSPORT);
        fill_bounded_seen(&mut unique, MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS - 1);
        assert!(matches!(
            unique
                .receive(&fragments[0], Duration::ZERO, decode_round_request)
                .unwrap(),
            BoundedReceiveStatus::Incomplete {
                unique_fragments: MAX_SIGNING_ROUND_REQUEST_UNIQUE_FRAGMENTS,
                ..
            }
        ));
        assert!(matches!(
            unique.receive(&fragments[1], Duration::from_secs(1), decode_round_request),
            Err(Error::UniqueFragmentLimit)
        ));
        assert!(unique.seen.is_empty());

        let mut cumulative =
            BoundedUrReassembler::new(ReassemblyLifetime::Untimed, UNIFIED_TRANSPORT);
        cumulative.cumulative_bytes =
            MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES - fragments[0].len();
        cumulative
            .receive(&fragments[0], Duration::ZERO, decode_round_request)
            .unwrap();
        assert_eq!(
            cumulative.cumulative_bytes,
            MAX_SIGNING_ROUND_REQUEST_CUMULATIVE_UR_BYTES
        );
        assert!(matches!(
            cumulative.receive(&fragments[0], Duration::from_secs(1), decode_round_request,),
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
        let response = owned_buffer_cleanup_tests::round_response(vec![ActionSignature {
            pool: PoolId::Ironwood,
            action_index: 0,
            signature: [1; 64].into(),
        }]);
        let mut encoder = UrFragmentEncoder::new(&response, 100).unwrap();
        let fragments: Vec<_> = (0..encoder.fragment_count())
            .map(|_| encoder.next_fragment().unwrap())
            .collect();
        let mut reassembler = UrReassembler::new();
        fill_seen(&mut reassembler, MAX_SIGNING_RESPONSE_UNIQUE_FRAGMENTS - 1);
        assert!(matches!(
            reassembler.receive(&fragments[0], Duration::ZERO).unwrap(),
            ReceiveStatus::Incomplete {
                unique_fragments: MAX_SIGNING_RESPONSE_UNIQUE_FRAGMENTS,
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

#[cfg(test)]
mod qr_boundary_vectors;
