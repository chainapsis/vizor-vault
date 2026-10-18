//! Computed prefix representation for an already validated graph.
//!
//! This module deliberately has no wire decoder, FFI, persistence, signing,
//! admission, or publication API. A returned value is computed evidence only.

#[cfg(test)]
use std::{
    alloc::{GlobalAlloc, Layout, System},
    mem::size_of,
    sync::atomic::{AtomicBool, AtomicUsize, Ordering},
};

use minicbor::{Encoder, encode::Write};
use seal_protocol::{
    PoolId,
    logical_manifest::{LogicalManifestRound, LogicalSigningManifest},
};
use sha2::{Digest as _, Sha256};

use crate::{
    spend_v2::{OutputRoleV2, SignatureLocationV2},
    transparent_inputs::{TransparentInputScope, TransparentOutputClassification},
};

use super::{
    GraphCheckError, OrderedValidatedMember, OutputCoordinate, RetainedGraphFacts,
    RetainedShieldedInput, RetainedShieldedOutput, RetainedTransparentInput,
    RetainedTransparentOutput, check_verified_round, pool_id,
};

const PREFIX_VERSION: u8 = 1;
const PREFIX_DOMAIN: &[u8] = b"zcash-offline-signer/unified-spend-prefix/v1\0";
#[cfg(test)]
const MEASUREMENT_ENCODING_BOUND: usize = 8 * 1024 * 1024;

#[cfg(test)]
thread_local! {
    static FAIL_NEXT_PRIOR_SIGNATURE_LOCATION_COPY: std::cell::Cell<bool> = const {
        std::cell::Cell::new(false)
    };
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct RetainedSignatureLocation {
    pool: PoolId,
    action_index: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct RetainedMemberBinding {
    ordinal: u32,
    request_id: [u8; 32],
    request_digest: [u8; 32],
    review_hash: [u8; 32],
    effect_hash: [u8; 32],
    shielded_sighash: [u8; 32],
    signature_locations: Vec<RetainedSignatureLocation>,
}

/// A complete native-computed prefix candidate.
///
/// The type is intentionally non-`Clone`; it grants no acceptance or
/// publication authority and cannot be decoded or imported.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct ComputedNativePrefix {
    manifest_canonical: Vec<u8>,
    accepted_round_index: u32,
    members: Vec<RetainedMemberBinding>,
    graph: RetainedGraphFacts,
    canonical_cbor: Vec<u8>,
    digest: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum PrefixError {
    Graph(GraphCheckError),
    ManifestEncoding,
    PrefixIdentity,
    UnsupportedPool,
    GrowthOverflow,
    Encoding,
    EncodingBound,
}

#[cfg(test)]
#[derive(Clone, Copy, Debug)]
struct PrefixResourceUsage {
    canonical_cbor_bytes: usize,
    digest_input_bytes: usize,
    retained_struct_known_capacity_bytes: usize,
    transparent_script_capacity_bytes: usize,
    consumed_coordinate_capacity_bytes: usize,
}

#[cfg(test)]
fn checked_add_payload(total: &mut usize, count: usize, item: usize) -> Result<(), PrefixError> {
    *total = total
        .checked_add(count.checked_mul(item).ok_or(PrefixError::GrowthOverflow)?)
        .ok_or(PrefixError::GrowthOverflow)?;
    Ok(())
}

impl From<GraphCheckError> for PrefixError {
    fn from(value: GraphCheckError) -> Self {
        Self::Graph(value)
    }
}

pub(crate) fn compute_prefix_round(
    manifest: &LogicalSigningManifest,
    round: &LogicalManifestRound,
    prior: Option<&ComputedNativePrefix>,
    members: &[OrderedValidatedMember<'_>],
    encoding_bound: usize,
) -> Result<ComputedNativePrefix, PrefixError> {
    let manifest_canonical = manifest.encode_bounded(encoding_bound).map_err(|error| {
        if matches!(
            error,
            seal_protocol::Error::EnvelopeTooLarge(_) | seal_protocol::Error::CborEncode
        ) {
            PrefixError::EncodingBound
        } else {
            PrefixError::ManifestEncoding
        }
    })?;
    match prior {
        Some(prefix)
            if prefix.manifest_canonical == manifest_canonical
                && prefix.graph.operation_id == manifest.operation_id()
                && prefix.graph.manifest_digest == manifest.digest()
                && prefix.graph.network == manifest.network()
                && prefix.graph.account_commitment == manifest.account_commitment()
                && prefix.accepted_round_index.checked_add(1) == Some(round.round_index()) => {}
        Some(_) => return Err(PrefixError::PrefixIdentity),
        None if round.round_index() == 0 => {}
        None => return Err(PrefixError::PrefixIdentity),
    }
    let graph = check_verified_round(manifest, round, prior.map(|prefix| &prefix.graph), members)?;

    let mut retained_members = copy_prior_members(prior, members.len())?;
    for member in members {
        retained_members.push(retain_member(member)?);
    }

    let mut prefix = ComputedNativePrefix {
        manifest_canonical,
        accepted_round_index: round.round_index(),
        members: retained_members,
        graph,
        canonical_cbor: Vec::new(),
        digest: [0; 32],
    };
    let measured = measure_encoding(&prefix)?;
    if measured > encoding_bound {
        return Err(PrefixError::EncodingBound);
    }
    let mut writer = BoundedWriter::new(measured, encoding_bound)?;
    encode_prefix(&mut Encoder::new(&mut writer), &prefix)?;
    prefix.canonical_cbor = writer.finish()?;
    let mut hash = Sha256::new();
    hash.update(PREFIX_DOMAIN);
    hash.update(&prefix.canonical_cbor);
    prefix.digest = hash.finalize().into();
    Ok(prefix)
}

fn copy_prior_members(
    prior: Option<&ComputedNativePrefix>,
    additional: usize,
) -> Result<Vec<RetainedMemberBinding>, PrefixError> {
    let prior_len = prior.map_or(0, |prefix| prefix.members.len());
    let total = prior_len
        .checked_add(additional)
        .ok_or(PrefixError::GrowthOverflow)?;
    let mut members = Vec::new();
    members
        .try_reserve_exact(total)
        .map_err(|_| PrefixError::GrowthOverflow)?;
    if let Some(prefix) = prior {
        for member in &prefix.members {
            #[cfg(test)]
            if FAIL_NEXT_PRIOR_SIGNATURE_LOCATION_COPY.with(|fault| fault.replace(false)) {
                return Err(PrefixError::GrowthOverflow);
            }
            let mut signature_locations = Vec::new();
            signature_locations
                .try_reserve_exact(member.signature_locations.len())
                .map_err(|_| PrefixError::GrowthOverflow)?;
            for location in &member.signature_locations {
                signature_locations.push(RetainedSignatureLocation {
                    pool: location.pool,
                    action_index: location.action_index,
                });
            }
            members.push(RetainedMemberBinding {
                ordinal: member.ordinal,
                request_id: member.request_id,
                request_digest: member.request_digest,
                review_hash: member.review_hash,
                effect_hash: member.effect_hash,
                shielded_sighash: member.shielded_sighash,
                signature_locations,
            });
        }
    }
    Ok(members)
}

#[cfg(test)]
pub(crate) fn fail_next_prior_signature_location_copy_for_test() {
    FAIL_NEXT_PRIOR_SIGNATURE_LOCATION_COPY.with(|fault| fault.set(true));
}

#[cfg(feature = "native-vault")]
impl ComputedNativePrefix {
    pub(crate) fn digest(&self) -> [u8; 32] {
        self.digest
    }

    pub(crate) fn canonical_cbor(&self) -> &[u8] {
        &self.canonical_cbor
    }

    pub(crate) fn graph(&self) -> &RetainedGraphFacts {
        &self.graph
    }

    pub(crate) const fn accepted_round_index(&self) -> u32 {
        self.accepted_round_index
    }

    pub(crate) const fn next_ordinal(&self) -> u32 {
        self.graph.next_ordinal
    }
}

fn retain_member(
    member: &OrderedValidatedMember<'_>,
) -> Result<RetainedMemberBinding, PrefixError> {
    let required = member.validated.required_signatures();
    let mut signatures = Vec::new();
    signatures
        .try_reserve_exact(required.len())
        .map_err(|_| PrefixError::GrowthOverflow)?;
    for location in required {
        signatures.push(retain_signature(location)?);
    }
    Ok(RetainedMemberBinding {
        ordinal: member.global_ordinal,
        request_id: *member.validated.request_id().as_bytes(),
        request_digest: *member.validated.request_digest().as_bytes(),
        review_hash: *member.validated.review_hash().as_bytes(),
        effect_hash: *member.validated.effect_hash(),
        shielded_sighash: *member.validated.shielded_sighash(),
        signature_locations: signatures,
    })
}

fn retain_signature(
    location: &SignatureLocationV2,
) -> Result<RetainedSignatureLocation, PrefixError> {
    Ok(RetainedSignatureLocation {
        pool: pool_id(location.pool).map_err(|_| PrefixError::UnsupportedPool)?,
        action_index: location.action_index,
    })
}

#[derive(Default)]
struct CountingWriter {
    len: usize,
    overflow: bool,
}

impl Write for CountingWriter {
    type Error = ();

    fn write_all(&mut self, bytes: &[u8]) -> Result<(), Self::Error> {
        match self.len.checked_add(bytes.len()) {
            Some(next) => self.len = next,
            None => {
                self.overflow = true;
                return Err(());
            }
        }
        Ok(())
    }
}

struct BoundedWriter {
    bytes: Vec<u8>,
    measured: usize,
    bound: usize,
}

impl BoundedWriter {
    fn new(measured: usize, bound: usize) -> Result<Self, PrefixError> {
        if measured > bound {
            return Err(PrefixError::EncodingBound);
        }
        let mut bytes = Vec::new();
        bytes
            .try_reserve_exact(measured)
            .map_err(|_| PrefixError::GrowthOverflow)?;
        Ok(Self {
            bytes,
            measured,
            bound,
        })
    }

    fn finish(self) -> Result<Vec<u8>, PrefixError> {
        if self.bytes.len() != self.measured {
            return Err(PrefixError::Encoding);
        }
        Ok(self.bytes)
    }
}

impl Write for &mut BoundedWriter {
    type Error = ();

    fn write_all(&mut self, incoming: &[u8]) -> Result<(), Self::Error> {
        let next = self.bytes.len().checked_add(incoming.len()).ok_or(())?;
        if next > self.measured || next > self.bound || next > self.bytes.capacity() {
            return Err(());
        }
        self.bytes.extend_from_slice(incoming);
        Ok(())
    }
}

fn measure_encoding(prefix: &ComputedNativePrefix) -> Result<usize, PrefixError> {
    let mut writer = CountingWriter::default();
    encode_prefix(&mut Encoder::new(&mut writer), prefix)?;
    if writer.overflow {
        return Err(PrefixError::GrowthOverflow);
    }
    Ok(writer.len)
}

fn encode_prefix<W: Write>(
    encoder: &mut Encoder<W>,
    prefix: &ComputedNativePrefix,
) -> Result<(), PrefixError> {
    encoder
        .array(13)
        .map_err(|_| PrefixError::Encoding)?
        .u8(PREFIX_VERSION)
        .map_err(|_| PrefixError::Encoding)?
        .bytes(prefix.graph.operation_id.as_bytes())
        .map_err(|_| PrefixError::Encoding)?
        .bytes(&prefix.manifest_canonical)
        .map_err(|_| PrefixError::Encoding)?
        .u8(prefix.graph.network as u8)
        .map_err(|_| PrefixError::Encoding)?
        .bytes(prefix.graph.account_commitment.as_bytes())
        .map_err(|_| PrefixError::Encoding)?
        .u32(prefix.accepted_round_index)
        .map_err(|_| PrefixError::Encoding)?
        .u32(prefix.graph.next_ordinal)
        .map_err(|_| PrefixError::Encoding)?;
    encode_members(encoder, &prefix.members)?;
    encode_shielded_inputs(encoder, &prefix.graph.shielded_inputs)?;
    encode_transparent_inputs(encoder, &prefix.graph.transparent_inputs)?;
    encode_shielded_outputs(encoder, &prefix.graph.shielded_outputs)?;
    encode_transparent_outputs(encoder, &prefix.graph.transparent_outputs)?;
    encode_consumed(encoder, &prefix.graph.consumed_outputs)?;
    Ok(())
}

fn encode_members<W: Write>(
    encoder: &mut Encoder<W>,
    members: &[RetainedMemberBinding],
) -> Result<(), PrefixError> {
    let mut ordered = Vec::new();
    ordered
        .try_reserve_exact(members.len())
        .map_err(|_| PrefixError::GrowthOverflow)?;
    ordered.extend(members);
    // The complete graph validator binds one member to each unique ordinal.
    ordered.sort_unstable_by_key(|member| member.ordinal);
    encoder
        .array(u64::try_from(ordered.len()).map_err(|_| PrefixError::GrowthOverflow)?)
        .map_err(|_| PrefixError::Encoding)?;
    for member in ordered {
        encoder
            .array(7)
            .map_err(|_| PrefixError::Encoding)?
            .u32(member.ordinal)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&member.request_id)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&member.request_digest)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&member.review_hash)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&member.effect_hash)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&member.shielded_sighash)
            .map_err(|_| PrefixError::Encoding)?
            .array(
                u64::try_from(member.signature_locations.len())
                    .map_err(|_| PrefixError::GrowthOverflow)?,
            )
            .map_err(|_| PrefixError::Encoding)?;
        for location in &member.signature_locations {
            encoder
                .array(2)
                .map_err(|_| PrefixError::Encoding)?
                .u8(location.pool as u8)
                .map_err(|_| PrefixError::Encoding)?
                .u32(location.action_index)
                .map_err(|_| PrefixError::Encoding)?;
        }
    }
    Ok(())
}

fn encode_shielded_inputs<W: Write>(
    encoder: &mut Encoder<W>,
    inputs: &[RetainedShieldedInput],
) -> Result<(), PrefixError> {
    let mut ordered = Vec::new();
    ordered
        .try_reserve_exact(inputs.len())
        .map_err(|_| PrefixError::GrowthOverflow)?;
    ordered.extend(inputs);
    // A validated member enumerates each pool action once; the member ordinal
    // makes the coordinate unique across the complete graph.
    ordered.sort_unstable_by_key(|input| (input.ordinal, input.pool as u8, input.action_index));
    encoder
        .array(u64::try_from(ordered.len()).map_err(|_| PrefixError::GrowthOverflow)?)
        .map_err(|_| PrefixError::Encoding)?;
    for input in ordered {
        encoder
            .array(7)
            .map_err(|_| PrefixError::Encoding)?
            .u32(input.ordinal)
            .map_err(|_| PrefixError::Encoding)?
            .u8(input.pool as u8)
            .map_err(|_| PrefixError::Encoding)?
            .u32(input.action_index)
            .map_err(|_| PrefixError::Encoding)?
            .u64(input.value_zat)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&input.recipient)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&input.nullifier)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&input.note_commitment)
            .map_err(|_| PrefixError::Encoding)?;
    }
    Ok(())
}

fn encode_transparent_inputs<W: Write>(
    encoder: &mut Encoder<W>,
    inputs: &[RetainedTransparentInput],
) -> Result<(), PrefixError> {
    let mut ordered = Vec::new();
    ordered
        .try_reserve_exact(inputs.len())
        .map_err(|_| PrefixError::GrowthOverflow)?;
    ordered.extend(inputs);
    // Transparent action indexes are unique within each validated member.
    ordered.sort_unstable_by_key(|input| (input.ordinal, input.fact.action_index));
    encoder
        .array(u64::try_from(ordered.len()).map_err(|_| PrefixError::GrowthOverflow)?)
        .map_err(|_| PrefixError::Encoding)?;
    for input in ordered {
        encoder
            .array(10)
            .map_err(|_| PrefixError::Encoding)?
            .u32(input.ordinal)
            .map_err(|_| PrefixError::Encoding)?
            .u32(input.fact.action_index)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&input.fact.prevout_txid)
            .map_err(|_| PrefixError::Encoding)?
            .u32(input.fact.prevout_index)
            .map_err(|_| PrefixError::Encoding)?
            .u64(input.fact.value_zat)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&input.fact.pubkey)
            .map_err(|_| PrefixError::Encoding)?
            .u8(scope_tag(input.fact.scope))
            .map_err(|_| PrefixError::Encoding)?
            .u32(input.fact.child_index)
            .map_err(|_| PrefixError::Encoding)?
            .u8(input.fact.sighash_type)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&input.fact.sighash)
            .map_err(|_| PrefixError::Encoding)?;
    }
    Ok(())
}

fn encode_shielded_outputs<W: Write>(
    encoder: &mut Encoder<W>,
    outputs: &[RetainedShieldedOutput],
) -> Result<(), PrefixError> {
    let mut ordered = Vec::new();
    ordered
        .try_reserve_exact(outputs.len())
        .map_err(|_| PrefixError::GrowthOverflow)?;
    ordered.extend(outputs);
    // A validated member enumerates each pool action once; the member ordinal
    // makes the coordinate unique across the complete graph.
    ordered.sort_unstable_by_key(|output| (output.ordinal, output.pool as u8, output.action_index));
    encoder
        .array(u64::try_from(ordered.len()).map_err(|_| PrefixError::GrowthOverflow)?)
        .map_err(|_| PrefixError::Encoding)?;
    for output in ordered {
        encoder
            .array(7)
            .map_err(|_| PrefixError::Encoding)?
            .u32(output.ordinal)
            .map_err(|_| PrefixError::Encoding)?
            .u8(output.pool as u8)
            .map_err(|_| PrefixError::Encoding)?
            .u32(output.action_index)
            .map_err(|_| PrefixError::Encoding)?
            .u64(output.value_zat)
            .map_err(|_| PrefixError::Encoding)?;
        match output.receiver {
            Some(receiver) => encoder
                .bytes(&receiver)
                .map_err(|_| PrefixError::Encoding)?,
            None => encoder.null().map_err(|_| PrefixError::Encoding)?,
        };
        match output.role {
            Some(role) => encoder
                .u8(output_role_tag(role))
                .map_err(|_| PrefixError::Encoding)?,
            None => encoder.null().map_err(|_| PrefixError::Encoding)?,
        };
        encoder
            .bytes(&output.note_commitment)
            .map_err(|_| PrefixError::Encoding)?;
    }
    Ok(())
}

fn encode_transparent_outputs<W: Write>(
    encoder: &mut Encoder<W>,
    outputs: &[RetainedTransparentOutput],
) -> Result<(), PrefixError> {
    let mut ordered = Vec::new();
    ordered
        .try_reserve_exact(outputs.len())
        .map_err(|_| PrefixError::GrowthOverflow)?;
    ordered.extend(outputs);
    // Transparent action indexes are unique within each validated member.
    ordered.sort_unstable_by_key(|output| (output.ordinal, output.fact.action_index));
    encoder
        .array(u64::try_from(ordered.len()).map_err(|_| PrefixError::GrowthOverflow)?)
        .map_err(|_| PrefixError::Encoding)?;
    for output in ordered {
        encoder
            .array(6)
            .map_err(|_| PrefixError::Encoding)?
            .u32(output.ordinal)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&output.parent_effect_hash)
            .map_err(|_| PrefixError::Encoding)?
            .u32(output.fact.action_index)
            .map_err(|_| PrefixError::Encoding)?
            .u64(output.fact.value_zat)
            .map_err(|_| PrefixError::Encoding)?
            .bytes(&output.fact.script_pubkey)
            .map_err(|_| PrefixError::Encoding)?;
        encode_transparent_classification(encoder, &output.fact.classification)?;
    }
    Ok(())
}

fn encode_transparent_classification<W: Write>(
    encoder: &mut Encoder<W>,
    classification: &TransparentOutputClassification,
) -> Result<(), PrefixError> {
    match classification {
        TransparentOutputClassification::External => {
            encoder
                .array(1)
                .map_err(|_| PrefixError::Encoding)?
                .u8(0)
                .map_err(|_| PrefixError::Encoding)?;
        }
        TransparentOutputClassification::OwnedExternal {
            pubkey,
            child_index,
        } => {
            encoder
                .array(3)
                .map_err(|_| PrefixError::Encoding)?
                .u8(1)
                .map_err(|_| PrefixError::Encoding)?
                .bytes(pubkey)
                .map_err(|_| PrefixError::Encoding)?
                .u32(*child_index)
                .map_err(|_| PrefixError::Encoding)?;
        }
        TransparentOutputClassification::VerifiedChange {
            pubkey,
            scope,
            child_index,
        } => {
            encoder
                .array(4)
                .map_err(|_| PrefixError::Encoding)?
                .u8(2)
                .map_err(|_| PrefixError::Encoding)?
                .bytes(pubkey)
                .map_err(|_| PrefixError::Encoding)?
                .u8(scope_tag(*scope))
                .map_err(|_| PrefixError::Encoding)?
                .u32(*child_index)
                .map_err(|_| PrefixError::Encoding)?;
        }
    }
    Ok(())
}

fn encode_consumed<W: Write>(
    encoder: &mut Encoder<W>,
    consumed: &[OutputCoordinate],
) -> Result<(), PrefixError> {
    encoder
        .array(u64::try_from(consumed.len()).map_err(|_| PrefixError::GrowthOverflow)?)
        .map_err(|_| PrefixError::Encoding)?;
    for coordinate in consumed {
        encoder
            .array(3)
            .map_err(|_| PrefixError::Encoding)?
            .u32(coordinate.ordinal)
            .map_err(|_| PrefixError::Encoding)?
            .u8(coordinate.pool)
            .map_err(|_| PrefixError::Encoding)?
            .u32(coordinate.action_index)
            .map_err(|_| PrefixError::Encoding)?;
    }
    Ok(())
}

fn scope_tag(scope: TransparentInputScope) -> u8 {
    match scope {
        TransparentInputScope::External => 0,
        TransparentInputScope::Internal => 1,
        TransparentInputScope::Ephemeral => 2,
    }
}

fn output_role_tag(role: OutputRoleV2) -> u8 {
    match role {
        OutputRoleV2::ExternalPayment => 0,
        OutputRoleV2::OwnedExternalPayment => 1,
        OutputRoleV2::OwnedInternal => 2,
    }
}

#[cfg(test)]
fn retained_payload(prefix: &ComputedNativePrefix) -> Result<PrefixResourceUsage, PrefixError> {
    let mut bytes = size_of::<ComputedNativePrefix>();
    checked_add_payload(
        &mut bytes,
        prefix.manifest_canonical.capacity(),
        size_of::<u8>(),
    )?;
    checked_add_payload(
        &mut bytes,
        prefix.members.capacity(),
        size_of::<RetainedMemberBinding>(),
    )?;
    for member in &prefix.members {
        checked_add_payload(
            &mut bytes,
            member.signature_locations.capacity(),
            size_of::<RetainedSignatureLocation>(),
        )?;
    }
    checked_add_payload(
        &mut bytes,
        prefix.graph.shielded_inputs.capacity(),
        size_of::<RetainedShieldedInput>(),
    )?;
    checked_add_payload(
        &mut bytes,
        prefix.graph.shielded_outputs.capacity(),
        size_of::<RetainedShieldedOutput>(),
    )?;
    checked_add_payload(
        &mut bytes,
        prefix.graph.transparent_inputs.capacity(),
        size_of::<RetainedTransparentInput>(),
    )?;
    checked_add_payload(
        &mut bytes,
        prefix.graph.transparent_outputs.capacity(),
        size_of::<RetainedTransparentOutput>(),
    )?;
    let transparent_script_capacity_bytes = prefix
        .graph
        .transparent_outputs
        .iter()
        .try_fold(0usize, |sum, output| {
            sum.checked_add(output.fact.script_pubkey.capacity())
        })
        .ok_or(PrefixError::GrowthOverflow)?;
    bytes = bytes
        .checked_add(transparent_script_capacity_bytes)
        .ok_or(PrefixError::GrowthOverflow)?;
    let consumed_coordinate_capacity_bytes = prefix
        .graph
        .consumed_outputs
        .capacity()
        .checked_mul(size_of::<OutputCoordinate>())
        .ok_or(PrefixError::GrowthOverflow)?;
    bytes = bytes
        .checked_add(consumed_coordinate_capacity_bytes)
        .ok_or(PrefixError::GrowthOverflow)?;
    checked_add_payload(
        &mut bytes,
        prefix.canonical_cbor.capacity(),
        size_of::<u8>(),
    )?;
    Ok(PrefixResourceUsage {
        canonical_cbor_bytes: prefix.canonical_cbor.len(),
        digest_input_bytes: PREFIX_DOMAIN
            .len()
            .checked_add(prefix.canonical_cbor.len())
            .ok_or(PrefixError::GrowthOverflow)?,
        retained_struct_known_capacity_bytes: bytes,
        transparent_script_capacity_bytes,
        consumed_coordinate_capacity_bytes,
    })
}

#[cfg(test)]
struct RequestedSystem;

#[cfg(test)]
static REQUESTED_LIVE: AtomicUsize = AtomicUsize::new(0);
#[cfg(test)]
static SCOPED_PEAK: AtomicUsize = AtomicUsize::new(0);
#[cfg(test)]
static SCOPE_ACTIVE: AtomicBool = AtomicBool::new(false);
#[cfg(test)]
static MEASUREMENT_BROKEN: AtomicBool = AtomicBool::new(false);

#[cfg(test)]
#[global_allocator]
static GLOBAL: RequestedSystem = RequestedSystem;

#[cfg(test)]
fn update_peak(value: usize) {
    if !SCOPE_ACTIVE.load(Ordering::Relaxed) {
        return;
    }
    let mut peak = SCOPED_PEAK.load(Ordering::Relaxed);
    while value > peak {
        match SCOPED_PEAK.compare_exchange_weak(peak, value, Ordering::Relaxed, Ordering::Relaxed) {
            Ok(_) => break,
            Err(actual) => peak = actual,
        }
    }
}

#[cfg(test)]
fn add_live(bytes: usize) {
    if bytes == 0 {
        return;
    }
    match REQUESTED_LIVE.try_update(Ordering::Relaxed, Ordering::Relaxed, |current| {
        current.checked_add(bytes)
    }) {
        Ok(previous) => update_peak(previous + bytes),
        Err(_) => MEASUREMENT_BROKEN.store(true, Ordering::Relaxed),
    }
}

#[cfg(test)]
fn subtract_live(bytes: usize) {
    if bytes == 0 {
        return;
    }
    if REQUESTED_LIVE
        .try_update(Ordering::Relaxed, Ordering::Relaxed, |current| {
            current.checked_sub(bytes)
        })
        .is_err()
    {
        MEASUREMENT_BROKEN.store(true, Ordering::Relaxed);
    }
}

#[cfg(test)]
unsafe impl GlobalAlloc for RequestedSystem {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let value = unsafe { System.alloc(layout) };
        if !value.is_null() {
            add_live(layout.size());
        }
        value
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        let value = unsafe { System.alloc_zeroed(layout) };
        if !value.is_null() {
            add_live(layout.size());
        }
        value
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        subtract_live(layout.size());
        unsafe { System.dealloc(ptr, layout) };
    }

    unsafe fn realloc(&self, ptr: *mut u8, old: Layout, new_size: usize) -> *mut u8 {
        let value = unsafe { System.realloc(ptr, old, new_size) };
        if !value.is_null() {
            if new_size >= old.size() {
                add_live(new_size - old.size());
            } else {
                subtract_live(old.size() - new_size);
            }
        }
        value
    }
}

#[cfg(test)]
#[derive(Clone, Copy, Debug)]
struct RequestedHeapMeasurement {
    baseline_requested_live: usize,
    peak_requested_live: usize,
    final_requested_live: usize,
    peak_delta_from_baseline: usize,
    final_delta_from_baseline: usize,
}

#[cfg(test)]
struct RequestedHeapScope {
    baseline: usize,
    finished: bool,
}

#[cfg(test)]
impl RequestedHeapScope {
    fn begin() -> Result<Self, &'static str> {
        if SCOPE_ACTIVE
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            return Err("nested allocation measurement");
        }
        if MEASUREMENT_BROKEN.load(Ordering::SeqCst) {
            SCOPE_ACTIVE.store(false, Ordering::SeqCst);
            return Err("allocation counter was already invalid");
        }
        let baseline = REQUESTED_LIVE.load(Ordering::SeqCst);
        SCOPED_PEAK.store(baseline, Ordering::SeqCst);
        Ok(Self {
            baseline,
            finished: false,
        })
    }

    fn finish(mut self) -> Result<RequestedHeapMeasurement, &'static str> {
        SCOPE_ACTIVE.store(false, Ordering::SeqCst);
        self.finished = true;
        if MEASUREMENT_BROKEN.load(Ordering::SeqCst) {
            return Err("allocation counter overflow or underflow");
        }
        let peak = SCOPED_PEAK.load(Ordering::SeqCst);
        let final_live = REQUESTED_LIVE.load(Ordering::SeqCst);
        let peak_delta = peak
            .checked_sub(self.baseline)
            .ok_or("allocation peak fell below baseline")?;
        let final_delta = final_live
            .checked_sub(self.baseline)
            .ok_or("requested live bytes fell below baseline")?;
        Ok(RequestedHeapMeasurement {
            baseline_requested_live: self.baseline,
            peak_requested_live: peak,
            final_requested_live: final_live,
            peak_delta_from_baseline: peak_delta,
            final_delta_from_baseline: final_delta,
        })
    }
}

#[cfg(test)]
impl Drop for RequestedHeapScope {
    fn drop(&mut self) {
        if !self.finished {
            MEASUREMENT_BROKEN.store(true, Ordering::SeqCst);
            SCOPE_ACTIVE.store(false, Ordering::SeqCst);
        }
    }
}

#[cfg(test)]
mod tests {
    use std::{fs, path::Path};

    use minicbor::Decoder;
    use seal_protocol::{
        NetworkId,
        logical_manifest::{
            LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
        },
    };
    use serde_json::Value;
    use sha2::Sha256;

    use crate::{
        spend_v2::{SpendPolicyV2, SpendScopeV2, validate_spend_v2},
        transparent_operation::ValidatedTransparentOperation,
    };

    use super::*;
    use crate::verified_graph::tests::{
        LoadedFixture, derive_edges, load_fixture, load_transparent_operation,
    };

    struct C2Shape {
        name: &'static str,
        nodes: usize,
        edges: usize,
        manifest_digest: &'static str,
        partitions: &'static [(u32, u32)],
    }

    const C2_SHAPES: &[C2Shape] = &[
        C2Shape {
            name: "direct-canonical",
            nodes: 1,
            edges: 0,
            manifest_digest: "139c7a67347a3c22bae35f4e56889e2e5addea0771ee093c57538b8adab5c948",
            partitions: &[(0, 1)],
        },
        C2Shape {
            name: "consolidation",
            nodes: 3,
            edges: 2,
            manifest_digest: "3d6f1c5da1c13606f794d1e122f051fadee6249de223c58bc851a2a2e952aadb",
            partitions: &[(0, 1), (1, 3)],
        },
        C2Shape {
            name: "fanout",
            nodes: 15,
            edges: 14,
            manifest_digest: "ceaae7177bb714f509f057461d65d6b3849c0006ca3b37b39ace4e89f6b59dcf",
            partitions: &[(0, 8), (8, 15)],
        },
        C2Shape {
            name: "multi-stage",
            nodes: 61,
            edges: 60,
            manifest_digest: "92112360bfe66c4b303e535cb6257845180aed9730cff2e36d6cb27f369d343c",
            partitions: &[
                (0, 2),
                (2, 4),
                (4, 12),
                (12, 24),
                (24, 36),
                (36, 48),
                (48, 60),
                (60, 61),
            ],
        },
    ];

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|byte| format!("{byte:02x}")).collect()
    }

    fn c2_manifest(fixture: &LoadedFixture, shape: &C2Shape) -> LogicalSigningManifest {
        let root =
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/approved-schedule-producer");
        let index: Value =
            serde_json::from_slice(&fs::read(root.join("INDEX.json")).unwrap()).unwrap();
        let descriptor = index["fixtures"]
            .as_array()
            .unwrap()
            .iter()
            .find(|entry| entry["fixture"].as_str() == Some(shape.name))
            .unwrap();
        let descriptor_sha = descriptor["manifest"]["sha256"].as_str().unwrap();
        let mut operation = Sha256::new();
        operation.update(b"seal-test-host/d10-measurement-operation/v1\0");
        operation.update(descriptor_sha.as_bytes());
        operation.update(shape.name.as_bytes());
        let rounds = shape
            .partitions
            .iter()
            .enumerate()
            .map(|(index, (start, end))| LogicalManifestRound::new(index as u32, *start, *end))
            .collect();
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new(operation.finalize().into()),
            fixture.manifest.network(),
            fixture.manifest.account_commitment(),
            fixture.manifest.children().to_vec(),
            rounds,
            fixture.manifest.edges().to_vec(),
        )
        .unwrap();
        assert_eq!(hex(manifest.digest().as_bytes()), shape.manifest_digest);
        manifest
    }

    fn compute_all(
        manifest: &LogicalSigningManifest,
        validated: &[&crate::spend_v2::ValidatedSpendV2],
    ) -> ComputedNativePrefix {
        let mut prefix = None;
        for round in manifest.rounds() {
            let members = (round.start_ordinal()..round.end_ordinal_exclusive())
                .map(|ordinal| OrderedValidatedMember {
                    global_ordinal: ordinal,
                    validated: validated[ordinal as usize],
                })
                .collect::<Vec<_>>();
            prefix = Some(
                compute_prefix_round(
                    manifest,
                    round,
                    prefix.as_ref(),
                    &members,
                    MEASUREMENT_ENCODING_BOUND,
                )
                .unwrap(),
            );
        }
        prefix.unwrap()
    }

    #[test]
    fn prior_signature_locations_are_copied_into_distinct_fallible_storage() {
        let fixture = load_fixture("consolidation", 3, 2);
        let manifest = c2_manifest(&fixture, &C2_SHAPES[1]);
        let first = [OrderedValidatedMember {
            global_ordinal: 0,
            validated: &fixture.validated[0],
        }];
        let prefix = compute_prefix_round(
            &manifest,
            &manifest.rounds()[0],
            None,
            &first,
            MEASUREMENT_ENCODING_BOUND,
        )
        .unwrap();
        let copied = copy_prior_members(Some(&prefix), 0).unwrap();
        assert_eq!(copied, prefix.members);
        for (copied, prior) in copied.iter().zip(&prefix.members) {
            if !prior.signature_locations.is_empty() {
                assert_ne!(
                    copied.signature_locations.as_ptr(),
                    prior.signature_locations.as_ptr()
                );
            }
        }

        let prior_digest = prefix.digest;
        let prior_canonical = prefix.canonical_cbor.clone();
        let prior_locations = prefix
            .members
            .iter()
            .map(|member| member.signature_locations.clone())
            .collect::<Vec<_>>();
        fail_next_prior_signature_location_copy_for_test();
        assert_eq!(
            copy_prior_members(Some(&prefix), 0),
            Err(PrefixError::GrowthOverflow)
        );
        assert_eq!(prefix.digest, prior_digest);
        assert_eq!(prefix.canonical_cbor, prior_canonical);
        assert_eq!(
            prefix
                .members
                .iter()
                .map(|member| member.signature_locations.clone())
                .collect::<Vec<_>>(),
            prior_locations
        );
    }

    #[test]
    fn allocation_free_member_order_is_canonical_above_the_stable_sort_stack_cutoff() {
        // Serializer-only regression. Graph validation supplies contiguous,
        // unique member ordinals; this does not claim a 513-member request is
        // admitted or construct a PCZT with that shape.
        let mut members = (0..513u32)
            .map(|ordinal| RetainedMemberBinding {
                ordinal,
                request_id: [ordinal as u8; 32],
                request_digest: [0; 32],
                review_hash: [0; 32],
                effect_hash: [0; 32],
                shielded_sighash: [0; 32],
                signature_locations: Vec::new(),
            })
            .collect::<Vec<_>>();
        let mut ascending = Vec::new();
        encode_members(&mut Encoder::new(&mut ascending), &members).unwrap();
        members.reverse();
        let mut descending = Vec::new();
        encode_members(&mut Encoder::new(&mut descending), &members).unwrap();
        assert_eq!(descending, ascending);
    }

    #[test]
    fn canonical_prefix_binds_complete_manifest_members_and_facts() {
        let fixture = load_fixture("consolidation", 3, 2);
        let manifest = c2_manifest(&fixture, &C2_SHAPES[1]);
        let refs = fixture.validated.iter().collect::<Vec<_>>();
        let mut prefix = compute_all(&manifest, &refs);
        let mut decoder = Decoder::new(&prefix.canonical_cbor);
        assert_eq!(decoder.array().unwrap(), Some(13));
        assert_eq!(decoder.u8().unwrap(), PREFIX_VERSION);
        assert_eq!(decoder.bytes().unwrap(), manifest.operation_id().as_bytes());
        assert_eq!(decoder.bytes().unwrap(), prefix.manifest_canonical);
        assert_eq!(prefix.members.len(), 3);
        assert_eq!(prefix.graph.consumed_outputs.len(), 2);
        assert_eq!(prefix.graph.next_ordinal, 3);
        assert_eq!(prefix.digest, digest(&prefix.canonical_cbor));
        let original = prefix.digest;
        assert_eq!(
            hex(&original),
            "40c1e203238b2e929d74d8f7493f70722ead7475a1ac2bb41f01c31f5c32e810",
            "allocation-free ordering must preserve the stable-sort canonical bytes"
        );
        prefix.members.reverse();
        prefix.graph.shielded_inputs.reverse();
        prefix.graph.transparent_inputs.reverse();
        prefix.graph.shielded_outputs.reverse();
        prefix.graph.transparent_outputs.reverse();
        assert_eq!(reencode_digest(&prefix), original, "canonical ordering");
        let mut candidate = prefix;
        candidate.manifest_canonical[0] ^= 1;
        assert_ne!(reencode_digest(&candidate), original, "manifest bytes");
        candidate.manifest_canonical[0] ^= 1;
        candidate.members[0].request_id[0] ^= 1;
        assert_ne!(reencode_digest(&candidate), original, "request id");
        candidate.members[0].request_id[0] ^= 1;
        candidate.members[0].request_digest[0] ^= 1;
        assert_ne!(reencode_digest(&candidate), original, "request digest");
        candidate.members[0].request_digest[0] ^= 1;
        candidate.members[0].review_hash[0] ^= 1;
        assert_ne!(reencode_digest(&candidate), original, "review hash");
        candidate.members[0].review_hash[0] ^= 1;
        candidate.members[0].effect_hash[0] ^= 1;
        assert_ne!(reencode_digest(&candidate), original, "effect hash");
        candidate.members[0].effect_hash[0] ^= 1;
        candidate.members[0].shielded_sighash[0] ^= 1;
        assert_ne!(reencode_digest(&candidate), original, "shielded sighash");
        candidate.members[0].shielded_sighash[0] ^= 1;
        candidate.members[0].signature_locations[0].action_index ^= 1;
        assert_ne!(
            reencode_digest(&candidate),
            original,
            "signature coordinate"
        );
        candidate.members[0].signature_locations[0].action_index ^= 1;
        candidate.graph.shielded_inputs[0].value_zat ^= 1;
        assert_ne!(reencode_digest(&candidate), original, "input value");
        candidate.graph.shielded_inputs[0].value_zat ^= 1;
        candidate.graph.shielded_inputs[0].recipient[0] ^= 1;
        assert_ne!(reencode_digest(&candidate), original, "input recipient");
        candidate.graph.shielded_inputs[0].recipient[0] ^= 1;
        candidate.graph.shielded_inputs[0].nullifier[0] ^= 1;
        assert_ne!(reencode_digest(&candidate), original, "input nullifier");
        candidate.graph.shielded_inputs[0].nullifier[0] ^= 1;
        candidate.graph.shielded_outputs[0].note_commitment[0] ^= 1;
        assert_ne!(reencode_digest(&candidate), original, "output commitment");
        candidate.graph.shielded_outputs[0].note_commitment[0] ^= 1;
        candidate.graph.shielded_outputs[0].role = match candidate.graph.shielded_outputs[0].role {
            Some(_) => None,
            None => Some(OutputRoleV2::OwnedInternal),
        };
        assert_ne!(reencode_digest(&candidate), original, "output role");
    }

    #[test]
    fn actual_manifest_omission_identity_and_continuity_fail_without_prior_mutation() {
        let fixture = load_fixture("consolidation", 3, 2);
        let good = c2_manifest(&fixture, &C2_SHAPES[1]);
        let first_member = [OrderedValidatedMember {
            global_ordinal: 0,
            validated: &fixture.validated[0],
        }];

        let omitted = LogicalSigningManifest::new(
            good.operation_id(),
            good.network(),
            good.account_commitment(),
            good.children().to_vec(),
            good.rounds().to_vec(),
            good.edges()[1..].to_vec(),
        )
        .unwrap();
        let prior = compute_prefix_round(
            &omitted,
            &omitted.rounds()[0],
            None,
            &first_member,
            MEASUREMENT_ENCODING_BOUND,
        )
        .unwrap();
        let before_digest = prior.digest;
        let before_bytes = prior.canonical_cbor.clone();
        let later = [
            OrderedValidatedMember {
                global_ordinal: 1,
                validated: &fixture.validated[1],
            },
            OrderedValidatedMember {
                global_ordinal: 2,
                validated: &fixture.validated[2],
            },
        ];
        assert_eq!(
            compute_prefix_round(
                &omitted,
                &omitted.rounds()[1],
                Some(&prior),
                &later,
                MEASUREMENT_ENCODING_BOUND,
            ),
            Err(PrefixError::Graph(GraphCheckError::MissingDeclaredEdge))
        );
        assert_eq!(prior.digest, before_digest);
        assert_eq!(prior.canonical_cbor, before_bytes);

        let wrong_child = LogicalManifestChild::new(
            0,
            seal_protocol::RequestId::new([9; 32]),
            *fixture.validated[0].request_digest(),
        );
        let wrong_identity = LogicalSigningManifest::new(
            good.operation_id(),
            good.network(),
            good.account_commitment(),
            std::iter::once(wrong_child)
                .chain(good.children()[1..].iter().cloned())
                .collect(),
            good.rounds().to_vec(),
            good.edges().to_vec(),
        )
        .unwrap();
        assert_eq!(
            compute_prefix_round(
                &wrong_identity,
                &wrong_identity.rounds()[0],
                None,
                &first_member,
                MEASUREMENT_ENCODING_BOUND,
            ),
            Err(PrefixError::Graph(GraphCheckError::MemberIdentity))
        );

        let first_good = compute_prefix_round(
            &good,
            &good.rounds()[0],
            None,
            &first_member,
            MEASUREMENT_ENCODING_BOUND,
        )
        .unwrap();
        let wrong_operation = LogicalSigningManifest::new(
            LogicalOperationId::new([10; 32]),
            good.network(),
            good.account_commitment(),
            good.children().to_vec(),
            good.rounds().to_vec(),
            good.edges().to_vec(),
        )
        .unwrap();
        assert_eq!(
            compute_prefix_round(
                &wrong_operation,
                &wrong_operation.rounds()[1],
                Some(&first_good),
                &later,
                MEASUREMENT_ENCODING_BOUND,
            ),
            Err(PrefixError::PrefixIdentity)
        );
    }

    #[test]
    fn exact_encoding_bound_and_continuity_fail_without_mutating_prior() {
        let fixture = load_fixture("consolidation", 3, 2);
        let manifest = c2_manifest(&fixture, &C2_SHAPES[1]);
        let first = [OrderedValidatedMember {
            global_ordinal: 0,
            validated: &fixture.validated[0],
        }];
        let prefix = compute_prefix_round(
            &manifest,
            &manifest.rounds()[0],
            None,
            &first,
            MEASUREMENT_ENCODING_BOUND,
        )
        .unwrap();
        let exact = prefix.canonical_cbor.len();
        let exact_prefix =
            compute_prefix_round(&manifest, &manifest.rounds()[0], None, &first, exact).unwrap();
        assert_eq!(exact_prefix.canonical_cbor.len(), exact);
        assert_eq!(
            compute_prefix_round(&manifest, &manifest.rounds()[0], None, &first, exact - 1,),
            Err(PrefixError::EncodingBound)
        );
        let before_digest = prefix.digest;
        let before_bytes = prefix.canonical_cbor.clone();
        let later_members = [
            OrderedValidatedMember {
                global_ordinal: 1,
                validated: &fixture.validated[1],
            },
            OrderedValidatedMember {
                global_ordinal: 2,
                validated: &fixture.validated[2],
            },
        ];
        assert_eq!(
            compute_prefix_round(
                &manifest,
                &manifest.rounds()[1],
                None,
                &later_members,
                MEASUREMENT_ENCODING_BOUND,
            ),
            Err(PrefixError::PrefixIdentity)
        );
        assert_eq!(prefix.digest, before_digest);
        assert_eq!(prefix.canonical_cbor, before_bytes);

        let mut counter = CountingWriter {
            len: usize::MAX,
            overflow: false,
        };
        assert!(counter.write_all(&[1]).is_err());
        assert!(counter.overflow);
    }

    #[test]
    fn distinct_requests_spending_the_same_input_are_rejected_across_rounds() {
        let fixture = load_fixture("direct-canonical", 1, 0);
        let original = &fixture.validated[0];
        let mut repeated_request = fixture.requests[0].clone();
        repeated_request.request_id = seal_protocol::RequestId::new([77; 32]);
        repeated_request.request_digest = seal_protocol::compute_request_digest(
            repeated_request.request_id,
            repeated_request.network,
            repeated_request.account_commitment,
            repeated_request.pczt(),
        )
        .unwrap();
        let repeated = validate_spend_v2(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            &repeated_request,
            &fixture.account,
            SpendScopeV2::Single,
        )
        .unwrap();
        assert_ne!(original.request_id(), repeated.request_id());
        assert_ne!(original.request_digest(), repeated.request_digest());
        let children = vec![
            LogicalManifestChild::new(0, *original.request_id(), *original.request_digest()),
            LogicalManifestChild::new(1, *repeated.request_id(), *repeated.request_digest()),
        ];
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([77; 32]),
            NetworkId::Testnet,
            original.account_commitment(),
            children,
            vec![
                LogicalManifestRound::new(0, 0, 1),
                LogicalManifestRound::new(1, 1, 2),
            ],
            vec![],
        )
        .unwrap();
        let first = compute_prefix_round(
            &manifest,
            &manifest.rounds()[0],
            None,
            &[OrderedValidatedMember {
                global_ordinal: 0,
                validated: original,
            }],
            MEASUREMENT_ENCODING_BOUND,
        )
        .unwrap();
        let before = first.digest;
        assert_eq!(
            compute_prefix_round(
                &manifest,
                &manifest.rounds()[1],
                Some(&first),
                &[OrderedValidatedMember {
                    global_ordinal: 1,
                    validated: &repeated,
                }],
                MEASUREMENT_ENCODING_BOUND,
            ),
            Err(PrefixError::Graph(GraphCheckError::DuplicateInput))
        );
        assert_eq!(first.digest, before);
    }

    #[test]
    fn actual_transparent_facts_are_included_in_canonical_prefix() {
        let (linked, independent, manifest) = transparent_graph();
        let validated = linked
            .members()
            .iter()
            .chain(independent.members())
            .collect::<Vec<_>>();
        let mut prefix = compute_all(&manifest, &validated);
        assert!(!prefix.graph.transparent_inputs.is_empty());
        assert!(!prefix.graph.transparent_outputs.is_empty());
        assert_eq!(prefix.graph.consumed_outputs.len(), 1);
        let usage = retained_payload(&prefix).unwrap();
        assert!(usage.transparent_script_capacity_bytes > 0);
        assert_eq!(prefix.digest, digest(&prefix.canonical_cbor));
        let original = prefix.digest;
        assert_eq!(
            hex(&original),
            "9ed744bd206599927dc05e44d83e8b5ff45ef706097208560ead940f80dffcf0",
            "allocation-free ordering must preserve transparent canonical bytes"
        );
        prefix.members.reverse();
        prefix.graph.shielded_inputs.reverse();
        prefix.graph.transparent_inputs.reverse();
        prefix.graph.shielded_outputs.reverse();
        prefix.graph.transparent_outputs.reverse();
        assert_eq!(reencode_digest(&prefix), original, "canonical ordering");
        prefix.graph.transparent_inputs[0].fact.prevout_txid[0] ^= 1;
        assert_ne!(reencode_digest(&prefix), original);
        prefix.graph.transparent_inputs[0].fact.prevout_txid[0] ^= 1;
        prefix.graph.transparent_outputs[0].fact.script_pubkey[0] ^= 1;
        assert_ne!(reencode_digest(&prefix), original);
        prefix.graph.transparent_outputs[0].fact.script_pubkey[0] ^= 1;
        prefix.graph.consumed_outputs.clear();
        assert_ne!(reencode_digest(&prefix), original);
    }

    #[test]
    #[ignore = "measurement-only; run exactly with --ignored --test-threads=1"]
    fn measure_actual_prefix_payload_and_requested_heap() {
        let mut reports = Vec::new();
        for shape in C2_SHAPES {
            let fixture = load_fixture(shape.name, shape.nodes, shape.edges);
            let manifest = c2_manifest(&fixture, shape);
            let scope = RequestedHeapScope::begin().unwrap();
            let refs = fixture.validated.iter().collect::<Vec<_>>();
            let prefix = compute_all(&manifest, &refs);
            let usage = retained_payload(&prefix).unwrap();
            // The reference vector is transient measurement harness state. It
            // contributes to the peak, but not to the final live-prefix delta.
            drop(refs);
            let measurement = scope.finish().unwrap();
            reports.push(report_line(
                shape.name,
                "sealed-c2-fixed-round-partition",
                manifest.digest().as_bytes(),
                shape.partitions.len(),
                &prefix,
                usage,
                measurement,
            ));
        }

        let (linked, independent, manifest) = transparent_graph();
        let scope = RequestedHeapScope::begin().unwrap();
        let transparent = linked
            .members()
            .iter()
            .chain(independent.members())
            .collect::<Vec<_>>();
        let prefix = compute_all(&manifest, &transparent);
        let usage = retained_payload(&prefix).unwrap();
        drop(transparent);
        let measurement = scope.finish().unwrap();
        reports.push(report_line(
            "actual-transparent-linked-plus-independent",
            "one-child-existing-validator-fixture",
            manifest.digest().as_bytes(),
            manifest.rounds().len(),
            &prefix,
            usage,
            measurement,
        ));

        for report in reports {
            println!("D10_PREFIX_MEASUREMENT {report}");
        }
    }

    fn transparent_graph() -> (
        ValidatedTransparentOperation,
        ValidatedTransparentOperation,
        LogicalSigningManifest,
    ) {
        let linked = load_transparent_operation("linked-ordinary-transparent-parent-testnet");
        let independent = load_transparent_operation("ordinary-transparent-external-testnet");
        assert_eq!(linked.members().len(), 2);
        assert_eq!(independent.members().len(), 1);
        let refs = linked
            .members()
            .iter()
            .chain(independent.members())
            .collect::<Vec<_>>();
        let children = refs
            .iter()
            .enumerate()
            .map(|(ordinal, item)| {
                LogicalManifestChild::new(
                    ordinal as u32,
                    *item.request_id(),
                    *item.request_digest(),
                )
            })
            .collect();
        let manifest = LogicalSigningManifest::new(
            LogicalOperationId::new([21; 32]),
            NetworkId::Testnet,
            linked.account_commitment(),
            children,
            (0..3)
                .map(|ordinal| LogicalManifestRound::new(ordinal, ordinal, ordinal + 1))
                .collect(),
            derive_edges(&refs),
        )
        .unwrap();
        (linked, independent, manifest)
    }

    fn digest(canonical: &[u8]) -> [u8; 32] {
        let mut hash = Sha256::new();
        hash.update(PREFIX_DOMAIN);
        hash.update(canonical);
        hash.finalize().into()
    }

    fn reencode_digest(prefix: &ComputedNativePrefix) -> [u8; 32] {
        let measured = measure_encoding(prefix).unwrap();
        let mut writer = BoundedWriter::new(measured, measured).unwrap();
        encode_prefix(&mut Encoder::new(&mut writer), prefix).unwrap();
        digest(&writer.finish().unwrap())
    }

    fn report_line(
        name: &str,
        partition: &str,
        manifest_digest: &[u8; 32],
        rounds: usize,
        prefix: &ComputedNativePrefix,
        usage: PrefixResourceUsage,
        heap: RequestedHeapMeasurement,
    ) -> String {
        format!(
            concat!(
                "{{\"fixture\":\"{}\",\"partition\":\"{}\",",
                "\"manifestDigest\":\"{}\",\"rounds\":{},\"members\":{},",
                "\"canonicalCborBytes\":{},\"digestInputBytes\":{},",
                "\"retainedStructAndKnownCapacityBytes\":{},\"transparentScriptCapacityBytes\":{},",
                "\"retainedManifestObject\":false,",
                "\"consumedCoordinateCapacityBytes\":{},",
                "\"baselineRequestedLive\":{},\"peakRequestedLive\":{},",
                "\"finalRequestedLive\":{},\"peakDeltaFromBaseline\":{},",
                "\"finalDeltaAfterTransientReferenceDrop\":{},",
                "\"allocatorMode\":\"process-global-System-requested-bytes\",",
                "\"testThreading\":\"exact-filter---test-threads=1; measured code synchronous and spawns no workers; participating thread IDs not instrumented\",",
                "\"authority\":false,\"shippingCap\":\"not_selected\",",
                "\"retainedPayloadExclusions\":[",
                "\"input manifest backing storage outside the retained prefix\",",
                "\"temporary edge and encoder reference-vector capacity freed before retention\",",
                "\"allocator metadata alignment and fragmentation\"],",
                "\"requestedHeapScopeExclusions\":[\"stack\",",
                "\"fixture and validator storage live before scope\",",
                "\"native viewing/session owners\",\"signing and proof crypto\",",
                "\"placeholder and real response construction\",",
                "\"QR renderer and camera surfaces\",\"JNI Swift Kotlin Dart and OS copies\"]}}"
            ),
            name,
            partition,
            hex(manifest_digest),
            rounds,
            prefix.members.len(),
            usage.canonical_cbor_bytes,
            usage.digest_input_bytes,
            usage.retained_struct_known_capacity_bytes,
            usage.transparent_script_capacity_bytes,
            usage.consumed_coordinate_capacity_bytes,
            heap.baseline_requested_live,
            heap.peak_requested_live,
            heap.final_requested_live,
            heap.peak_delta_from_baseline,
            heap.final_delta_from_baseline,
        )
    }
}
