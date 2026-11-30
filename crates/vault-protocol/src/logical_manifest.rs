//! Canonical metadata for one complete ordered signing operation.
//!
//! A manifest binds public request identities, a contiguous round partition,
//! and declared forward dependency coordinates. It does not inspect PCZTs,
//! prove ownership or dependencies, authorize signing, or admit a wire route.

use std::collections::HashSet;

use minicbor::{Decoder, Encoder, encode::Write};
use sha2::{Digest as _, Sha256};

use crate::{
    AccountCommitment, Error, MAX_ENVELOPE_BYTES, NetworkId, PoolId, RequestDigest, RequestId,
    read_fixed,
};

const MANIFEST_DOMAIN: &[u8] = b"zcash-offline-signer/logical-spend-manifest/v1\0";
const CHILD_MIN_ENCODED_BYTES: usize = 70;
const ROUND_MIN_ENCODED_BYTES: usize = 4;
const EDGE_MIN_ENCODED_BYTES: usize = 7;

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct LogicalOperationId([u8; 32]);

// Correlatable digests stay out of diagnostic output.
impl std::fmt::Debug for LogicalOperationId {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("LogicalOperationId").finish_non_exhaustive()
    }
}

impl LogicalOperationId {
    pub const fn new(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct LogicalManifestDigest([u8; 32]);

// Correlatable digests stay out of diagnostic output.
impl std::fmt::Debug for LogicalManifestDigest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("LogicalManifestDigest")
            .finish_non_exhaustive()
    }
}

impl LogicalManifestDigest {
    pub const fn new(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LogicalManifestChild {
    ordinal: u32,
    request_id: RequestId,
    request_digest: RequestDigest,
}

impl LogicalManifestChild {
    pub const fn new(ordinal: u32, request_id: RequestId, request_digest: RequestDigest) -> Self {
        Self {
            ordinal,
            request_id,
            request_digest,
        }
    }

    pub const fn ordinal(&self) -> u32 {
        self.ordinal
    }

    pub const fn request_id(&self) -> RequestId {
        self.request_id
    }

    pub const fn request_digest(&self) -> RequestDigest {
        self.request_digest
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LogicalManifestRound {
    round_index: u32,
    start_ordinal: u32,
    end_ordinal_exclusive: u32,
}

impl LogicalManifestRound {
    pub const fn new(round_index: u32, start_ordinal: u32, end_ordinal_exclusive: u32) -> Self {
        Self {
            round_index,
            start_ordinal,
            end_ordinal_exclusive,
        }
    }

    pub const fn round_index(&self) -> u32 {
        self.round_index
    }

    pub const fn start_ordinal(&self) -> u32 {
        self.start_ordinal
    }

    pub const fn end_ordinal_exclusive(&self) -> u32 {
        self.end_ordinal_exclusive
    }
}

/// A declared same-pool parent-output to child-input coordinate.
///
/// The same-pool requirement reflects that a consumed note or outpoint remains
/// in its pool. Cross-pool value movement is represented by transaction
/// outputs and inputs, not by claiming one output is directly consumed in a
/// different pool.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LogicalManifestEdge {
    parent_ordinal: u32,
    parent_pool: PoolId,
    parent_output_index: u32,
    child_ordinal: u32,
    child_pool: PoolId,
    child_input_index: u32,
}

impl LogicalManifestEdge {
    pub const fn new(
        parent_ordinal: u32,
        parent_pool: PoolId,
        parent_output_index: u32,
        child_ordinal: u32,
        child_pool: PoolId,
        child_input_index: u32,
    ) -> Self {
        Self {
            parent_ordinal,
            parent_pool,
            parent_output_index,
            child_ordinal,
            child_pool,
            child_input_index,
        }
    }

    pub const fn parent_ordinal(&self) -> u32 {
        self.parent_ordinal
    }

    pub const fn parent_pool(&self) -> PoolId {
        self.parent_pool
    }

    pub const fn parent_output_index(&self) -> u32 {
        self.parent_output_index
    }

    pub const fn child_ordinal(&self) -> u32 {
        self.child_ordinal
    }

    pub const fn child_pool(&self) -> PoolId {
        self.child_pool
    }

    pub const fn child_input_index(&self) -> u32 {
        self.child_input_index
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LogicalSigningManifest {
    operation_id: LogicalOperationId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    children: Vec<LogicalManifestChild>,
    rounds: Vec<LogicalManifestRound>,
    edges: Vec<LogicalManifestEdge>,
    digest: LogicalManifestDigest,
}

impl LogicalSigningManifest {
    pub fn new(
        operation_id: LogicalOperationId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        children: Vec<LogicalManifestChild>,
        rounds: Vec<LogicalManifestRound>,
        edges: Vec<LogicalManifestEdge>,
    ) -> Result<Self, Error> {
        validate(&children, &rounds, &edges)?;
        let encoded = encode_fields(
            operation_id,
            network,
            account_commitment,
            &children,
            &rounds,
            &edges,
        )?;
        check_envelope(&encoded)?;
        let digest = digest(&encoded);
        Ok(Self {
            operation_id,
            network,
            account_commitment,
            children,
            rounds,
            edges,
            digest,
        })
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, Error> {
        check_envelope(bytes)?;
        let mut decoder = Decoder::new(bytes);
        if decoder.array().map_err(|_| Error::CborDecode)? != Some(6) {
            return Err(Error::CborShape);
        }
        let operation_id = LogicalOperationId(read_fixed::<32>(&mut decoder)?);
        let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
        let account_commitment = AccountCommitment(read_fixed::<32>(&mut decoder)?);

        let child_count = read_count(&mut decoder, bytes.len(), CHILD_MIN_ENCODED_BYTES, false)?;
        let mut children = Vec::with_capacity(child_count);
        for _ in 0..child_count {
            if decoder.array().map_err(|_| Error::CborDecode)? != Some(3) {
                return Err(Error::CborShape);
            }
            children.push(LogicalManifestChild::new(
                decoder.u32().map_err(|_| Error::CborDecode)?,
                RequestId(read_fixed::<32>(&mut decoder)?),
                RequestDigest(read_fixed::<32>(&mut decoder)?),
            ));
        }

        let round_count = read_count(&mut decoder, bytes.len(), ROUND_MIN_ENCODED_BYTES, false)?;
        let mut rounds = Vec::with_capacity(round_count);
        for _ in 0..round_count {
            if decoder.array().map_err(|_| Error::CborDecode)? != Some(3) {
                return Err(Error::CborShape);
            }
            rounds.push(LogicalManifestRound::new(
                decoder.u32().map_err(|_| Error::CborDecode)?,
                decoder.u32().map_err(|_| Error::CborDecode)?,
                decoder.u32().map_err(|_| Error::CborDecode)?,
            ));
        }

        let edge_count = read_count(&mut decoder, bytes.len(), EDGE_MIN_ENCODED_BYTES, true)?;
        let mut edges = Vec::with_capacity(edge_count);
        for _ in 0..edge_count {
            if decoder.array().map_err(|_| Error::CborDecode)? != Some(6) {
                return Err(Error::CborShape);
            }
            edges.push(LogicalManifestEdge::new(
                decoder.u32().map_err(|_| Error::CborDecode)?,
                PoolId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?,
                decoder.u32().map_err(|_| Error::CborDecode)?,
                decoder.u32().map_err(|_| Error::CborDecode)?,
                PoolId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?,
                decoder.u32().map_err(|_| Error::CborDecode)?,
            ));
        }
        if decoder.position() != bytes.len() {
            return Err(Error::TrailingCbor);
        }
        let value = Self::new(
            operation_id,
            network,
            account_commitment,
            children,
            rounds,
            edges,
        )?;
        if value.encode()?.as_slice() != bytes {
            return Err(Error::NonCanonicalCbor);
        }
        Ok(value)
    }

    pub fn encode(&self) -> Result<Vec<u8>, Error> {
        self.encode_bounded(MAX_ENVELOPE_BYTES)
    }

    /// Encodes canonical manifest bytes without allowing the output vector to
    /// grow beyond an explicit caller bound.
    pub fn encode_bounded(&self, max_bytes: usize) -> Result<Vec<u8>, Error> {
        encode_fields_bounded(
            self.operation_id,
            self.network,
            self.account_commitment,
            &self.children,
            &self.rounds,
            &self.edges,
            max_bytes.min(MAX_ENVELOPE_BYTES),
        )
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

    pub fn children(&self) -> &[LogicalManifestChild] {
        &self.children
    }

    pub fn rounds(&self) -> &[LogicalManifestRound] {
        &self.rounds
    }

    pub fn edges(&self) -> &[LogicalManifestEdge] {
        &self.edges
    }

    pub const fn digest(&self) -> LogicalManifestDigest {
        self.digest
    }
}

fn read_count(
    decoder: &mut Decoder<'_>,
    input_len: usize,
    minimum_item_bytes: usize,
    empty_allowed: bool,
) -> Result<usize, Error> {
    let raw = decoder
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)?;
    let count = usize::try_from(raw).map_err(|_| invalid("array count"))?;
    if !empty_allowed && count == 0 {
        return Err(invalid("empty array"));
    }
    let remaining = input_len
        .checked_sub(decoder.position())
        .ok_or(Error::CborDecode)?;
    if count > remaining / minimum_item_bytes {
        return Err(invalid("array count exceeds encoded input"));
    }
    Ok(count)
}

fn validate(
    children: &[LogicalManifestChild],
    rounds: &[LogicalManifestRound],
    edges: &[LogicalManifestEdge],
) -> Result<(), Error> {
    if children.is_empty() || rounds.is_empty() {
        return Err(invalid("empty manifest"));
    }
    let mut request_ids = HashSet::with_capacity(children.len());
    let mut request_digests = HashSet::with_capacity(children.len());
    for (index, child) in children.iter().enumerate() {
        if child.ordinal != index as u32 {
            return Err(invalid("child order"));
        }
        if !request_ids.insert(child.request_id) || !request_digests.insert(child.request_digest) {
            return Err(invalid("duplicate child identity"));
        }
    }

    let mut next_ordinal = 0_u32;
    for (index, round) in rounds.iter().enumerate() {
        if round.round_index != index as u32
            || round.start_ordinal != next_ordinal
            || round.end_ordinal_exclusive <= round.start_ordinal
        {
            return Err(invalid("round partition"));
        }
        next_ordinal = round.end_ordinal_exclusive;
    }
    if usize::try_from(next_ordinal).ok() != Some(children.len()) {
        return Err(invalid("round coverage"));
    }

    let mut previous = None;
    for edge in edges {
        if edge.parent_pool != edge.child_pool {
            return Err(invalid("edge pool"));
        }
        if edge.parent_ordinal >= edge.child_ordinal
            || usize::try_from(edge.child_ordinal)
                .ok()
                .is_none_or(|ordinal| ordinal >= children.len())
        {
            return Err(invalid("edge endpoint"));
        }
        let key = edge_key(edge);
        if previous.is_some_and(|value| value >= key) {
            return Err(invalid("edge order"));
        }
        previous = Some(key);
    }
    Ok(())
}

fn edge_key(edge: &LogicalManifestEdge) -> (u32, u8, u32, u32, u8, u32) {
    (
        edge.parent_ordinal,
        edge.parent_pool as u8,
        edge.parent_output_index,
        edge.child_ordinal,
        edge.child_pool as u8,
        edge.child_input_index,
    )
}

fn encode_fields(
    operation_id: LogicalOperationId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    children: &[LogicalManifestChild],
    rounds: &[LogicalManifestRound],
    edges: &[LogicalManifestEdge],
) -> Result<Vec<u8>, Error> {
    encode_fields_bounded(
        operation_id,
        network,
        account_commitment,
        children,
        rounds,
        edges,
        MAX_ENVELOPE_BYTES,
    )
}

fn encode_fields_bounded(
    operation_id: LogicalOperationId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    children: &[LogicalManifestChild],
    rounds: &[LogicalManifestRound],
    edges: &[LogicalManifestEdge],
    max_bytes: usize,
) -> Result<Vec<u8>, Error> {
    let mut counter = Encoder::new(ManifestCountingWriter::default());
    encode_fields_into(
        &mut counter,
        operation_id,
        network,
        account_commitment,
        children,
        rounds,
        edges,
    )?;
    let measured = counter.into_writer().len;
    if measured > max_bytes || measured > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(measured));
    }
    let mut writer = ManifestBoundedWriter::new(measured)?;
    encode_fields_into(
        &mut Encoder::new(&mut writer),
        operation_id,
        network,
        account_commitment,
        children,
        rounds,
        edges,
    )?;
    writer.finish()
}

fn encode_fields_into<W: Write>(
    encoder: &mut Encoder<W>,
    operation_id: LogicalOperationId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    children: &[LogicalManifestChild],
    rounds: &[LogicalManifestRound],
    edges: &[LogicalManifestEdge],
) -> Result<(), Error> {
    encoder
        .array(6)
        .and_then(|value| value.bytes(operation_id.as_bytes()))
        .and_then(|value| value.u8(network as u8))
        .and_then(|value| value.bytes(account_commitment.as_bytes()))
        .and_then(|value| value.array(children.len() as u64))
        .map_err(|_| Error::CborEncode)?;
    for child in children {
        encoder
            .array(3)
            .and_then(|value| value.u32(child.ordinal))
            .and_then(|value| value.bytes(child.request_id.as_bytes()))
            .and_then(|value| value.bytes(child.request_digest.as_bytes()))
            .map_err(|_| Error::CborEncode)?;
    }
    encoder
        .array(rounds.len() as u64)
        .map_err(|_| Error::CborEncode)?;
    for round in rounds {
        encoder
            .array(3)
            .and_then(|value| value.u32(round.round_index))
            .and_then(|value| value.u32(round.start_ordinal))
            .and_then(|value| value.u32(round.end_ordinal_exclusive))
            .map_err(|_| Error::CborEncode)?;
    }
    encoder
        .array(edges.len() as u64)
        .map_err(|_| Error::CborEncode)?;
    for edge in edges {
        encoder
            .array(6)
            .and_then(|value| value.u32(edge.parent_ordinal))
            .and_then(|value| value.u8(edge.parent_pool as u8))
            .and_then(|value| value.u32(edge.parent_output_index))
            .and_then(|value| value.u32(edge.child_ordinal))
            .and_then(|value| value.u8(edge.child_pool as u8))
            .and_then(|value| value.u32(edge.child_input_index))
            .map_err(|_| Error::CborEncode)?;
    }
    Ok(())
}

#[derive(Default)]
struct ManifestCountingWriter {
    len: usize,
}

impl Write for ManifestCountingWriter {
    type Error = ();

    fn write_all(&mut self, bytes: &[u8]) -> Result<(), Self::Error> {
        match self.len.checked_add(bytes.len()) {
            Some(next) => self.len = next,
            None => return Err(()),
        }
        Ok(())
    }
}

struct ManifestBoundedWriter {
    bytes: Vec<u8>,
    measured: usize,
}

impl ManifestBoundedWriter {
    fn new(measured: usize) -> Result<Self, Error> {
        let mut bytes = Vec::new();
        bytes
            .try_reserve_exact(measured)
            .map_err(|_| Error::CborEncode)?;
        Ok(Self { bytes, measured })
    }

    fn finish(self) -> Result<Vec<u8>, Error> {
        if self.bytes.len() != self.measured {
            return Err(Error::CborEncode);
        }
        Ok(self.bytes)
    }
}

impl Write for &mut ManifestBoundedWriter {
    type Error = ();

    fn write_all(&mut self, incoming: &[u8]) -> Result<(), Self::Error> {
        let next = self.bytes.len().checked_add(incoming.len()).ok_or(())?;
        if next > self.measured || next > self.bytes.capacity() {
            return Err(());
        }
        self.bytes.extend_from_slice(incoming);
        Ok(())
    }
}

fn digest(bytes: &[u8]) -> LogicalManifestDigest {
    let mut hash = Sha256::new();
    hash.update(MANIFEST_DOMAIN);
    hash.update(bytes);
    LogicalManifestDigest(hash.finalize().into())
}

fn check_envelope(bytes: &[u8]) -> Result<(), Error> {
    if bytes.len() > MAX_ENVELOPE_BYTES {
        return Err(Error::EnvelopeTooLarge(bytes.len()));
    }
    Ok(())
}

fn invalid(reason: &'static str) -> Error {
    Error::InvalidLogicalManifest(reason)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn children(count: usize) -> Vec<LogicalManifestChild> {
        (0..count)
            .map(|index| {
                let mut id = [0; 32];
                id[..8].copy_from_slice(&(index as u64).to_be_bytes());
                let mut digest = [0xff; 32];
                digest[..8].copy_from_slice(&(index as u64).to_be_bytes());
                LogicalManifestChild::new(index as u32, RequestId(id), RequestDigest(digest))
            })
            .collect()
    }

    fn manifest(
        child_count: usize,
        rounds: Vec<LogicalManifestRound>,
        edges: Vec<LogicalManifestEdge>,
    ) -> LogicalSigningManifest {
        LogicalSigningManifest::new(
            LogicalOperationId::new([1; 32]),
            NetworkId::Testnet,
            AccountCommitment([2; 32]),
            children(child_count),
            rounds,
            edges,
        )
        .unwrap()
    }

    fn one() -> LogicalSigningManifest {
        manifest(1, vec![LogicalManifestRound::new(0, 0, 1)], vec![])
    }

    fn edge(parent: u32, child: u32, action: u32) -> LogicalManifestEdge {
        LogicalManifestEdge::new(
            parent,
            PoolId::Orchard,
            action,
            child,
            PoolId::Orchard,
            action,
        )
    }

    #[test]
    fn round_trips_one_and_sixty_one_children() {
        let one = one();
        assert_eq!(
            LogicalSigningManifest::decode(&one.encode().unwrap()).unwrap(),
            one
        );

        let large = manifest(
            61,
            vec![
                LogicalManifestRound::new(0, 0, 20),
                LogicalManifestRound::new(1, 20, 40),
                LogicalManifestRound::new(2, 40, 61),
            ],
            (1..61).map(|child| edge(child - 1, child, child)).collect(),
        );
        let bytes = large.encode().unwrap();
        assert!(bytes.len() < MAX_ENVELOPE_BYTES);
        assert_eq!(LogicalSigningManifest::decode(&bytes).unwrap(), large);
    }

    #[test]
    fn bounded_encoding_preserves_canonical_bytes_and_rejects_one_less() {
        let value = manifest(
            3,
            vec![LogicalManifestRound::new(0, 0, 3)],
            vec![edge(0, 1, 0), edge(1, 2, 1)],
        );
        let canonical = value.encode().unwrap();
        assert_eq!(value.encode_bounded(canonical.len()).unwrap(), canonical);
        assert_eq!(
            value.encode_bounded(canonical.len() - 1),
            Err(Error::EnvelopeTooLarge(canonical.len()))
        );
    }

    #[test]
    fn digest_binds_every_manifest_field() {
        let base = manifest(
            2,
            vec![LogicalManifestRound::new(0, 0, 2)],
            vec![edge(0, 1, 3)],
        );
        let mut variants = Vec::new();
        variants.push(
            LogicalSigningManifest::new(
                LogicalOperationId::new([9; 32]),
                base.network,
                base.account_commitment,
                base.children.clone(),
                base.rounds.clone(),
                base.edges.clone(),
            )
            .unwrap(),
        );
        variants.push(
            LogicalSigningManifest::new(
                base.operation_id,
                NetworkId::Mainnet,
                base.account_commitment,
                base.children.clone(),
                base.rounds.clone(),
                base.edges.clone(),
            )
            .unwrap(),
        );
        variants.push(
            LogicalSigningManifest::new(
                base.operation_id,
                base.network,
                AccountCommitment([8; 32]),
                base.children.clone(),
                base.rounds.clone(),
                base.edges.clone(),
            )
            .unwrap(),
        );
        let mut changed_id = base.children.clone();
        changed_id[1].request_id = RequestId([7; 32]);
        variants.push(
            LogicalSigningManifest::new(
                base.operation_id,
                base.network,
                base.account_commitment,
                changed_id,
                base.rounds.clone(),
                base.edges.clone(),
            )
            .unwrap(),
        );
        let mut changed_digest = base.children.clone();
        changed_digest[1].request_digest = RequestDigest([6; 32]);
        variants.push(
            LogicalSigningManifest::new(
                base.operation_id,
                base.network,
                base.account_commitment,
                changed_digest,
                base.rounds.clone(),
                base.edges.clone(),
            )
            .unwrap(),
        );
        variants.push(
            LogicalSigningManifest::new(
                base.operation_id,
                base.network,
                base.account_commitment,
                base.children.clone(),
                vec![
                    LogicalManifestRound::new(0, 0, 1),
                    LogicalManifestRound::new(1, 1, 2),
                ],
                base.edges.clone(),
            )
            .unwrap(),
        );
        variants.push(
            LogicalSigningManifest::new(
                base.operation_id,
                base.network,
                base.account_commitment,
                base.children.clone(),
                base.rounds.clone(),
                vec![edge(0, 1, 4)],
            )
            .unwrap(),
        );
        assert!(variants.iter().all(|value| value.digest != base.digest));
    }

    #[test]
    fn rejects_child_and_partition_inconsistencies() {
        let mut cases = Vec::new();
        let mut wrong_ordinal = children(2);
        wrong_ordinal[1].ordinal = 2;
        cases.push((wrong_ordinal, vec![LogicalManifestRound::new(0, 0, 2)]));
        let mut duplicate_id = children(2);
        duplicate_id[1].request_id = duplicate_id[0].request_id;
        cases.push((duplicate_id, vec![LogicalManifestRound::new(0, 0, 2)]));
        let mut duplicate_digest = children(2);
        duplicate_digest[1].request_digest = duplicate_digest[0].request_digest;
        cases.push((duplicate_digest, vec![LogicalManifestRound::new(0, 0, 2)]));
        for rounds in [
            vec![LogicalManifestRound::new(0, 0, 1)],
            vec![LogicalManifestRound::new(0, 0, 0)],
            vec![
                LogicalManifestRound::new(0, 0, 1),
                LogicalManifestRound::new(1, 0, 2),
            ],
            vec![
                LogicalManifestRound::new(0, 0, 1),
                LogicalManifestRound::new(2, 1, 2),
            ],
        ] {
            cases.push((children(2), rounds));
        }
        for (children, rounds) in cases {
            assert!(
                LogicalSigningManifest::new(
                    LogicalOperationId::new([1; 32]),
                    NetworkId::Testnet,
                    AccountCommitment([2; 32]),
                    children,
                    rounds,
                    vec![],
                )
                .is_err()
            );
        }
    }

    #[test]
    fn rejects_invalid_edges() {
        let base_rounds = vec![LogicalManifestRound::new(0, 0, 3)];
        let cases = [
            vec![LogicalManifestEdge::new(
                0,
                PoolId::Sapling,
                0,
                1,
                PoolId::Orchard,
                0,
            )],
            vec![LogicalManifestEdge::new(
                0,
                PoolId::Orchard,
                0,
                1,
                PoolId::Ironwood,
                0,
            )],
            vec![edge(1, 0, 0)],
            vec![edge(0, 3, 0)],
            vec![edge(0, 1, 1), edge(0, 1, 0)],
            vec![edge(0, 1, 0), edge(0, 1, 0)],
        ];
        for edges in cases {
            assert!(
                LogicalSigningManifest::new(
                    LogicalOperationId::new([1; 32]),
                    NetworkId::Testnet,
                    AccountCommitment([2; 32]),
                    children(3),
                    base_rounds.clone(),
                    edges,
                )
                .is_err()
            );
        }
    }

    #[test]
    fn rejects_noncanonical_malformed_and_oversized_encodings() {
        let bytes = one().encode().unwrap();

        let mut nonminimal = bytes.clone();
        let mut decoder = Decoder::new(&bytes);
        decoder.array().unwrap();
        decoder.bytes().unwrap();
        let network_offset = decoder.position();
        nonminimal.splice(network_offset..network_offset + 1, [0x18, 0x02]);
        assert_eq!(
            LogicalSigningManifest::decode(&nonminimal),
            Err(Error::NonCanonicalCbor)
        );

        let mut trailing = bytes.clone();
        trailing.push(0);
        assert_eq!(
            LogicalSigningManifest::decode(&trailing),
            Err(Error::TrailingCbor)
        );

        let mut indefinite = bytes.clone();
        indefinite[0] = 0x9f;
        assert_eq!(
            LogicalSigningManifest::decode(&indefinite),
            Err(Error::CborShape)
        );

        let mut unknown_version = bytes.clone();
        unknown_version[0] = 0x87;
        unknown_version.insert(1, 1);
        assert_eq!(
            LogicalSigningManifest::decode(&unknown_version),
            Err(Error::CborShape)
        );

        let mut unknown_network = bytes.clone();
        unknown_network[network_offset] = 9;
        assert_eq!(
            LogicalSigningManifest::decode(&unknown_network),
            Err(Error::UnsupportedNetwork(9))
        );

        assert!(matches!(
            LogicalSigningManifest::decode(&vec![0; MAX_ENVELOPE_BYTES + 1]),
            Err(Error::EnvelopeTooLarge(_))
        ));
    }

    #[test]
    fn rejects_count_before_allocation() {
        let mut encoder = Encoder::new(Vec::new());
        encoder
            .array(6)
            .unwrap()
            .bytes(&[1; 32])
            .unwrap()
            .u8(NetworkId::Testnet as u8)
            .unwrap()
            .bytes(&[2; 32])
            .unwrap()
            .array(u64::MAX)
            .unwrap();
        assert!(matches!(
            LogicalSigningManifest::decode(&encoder.into_writer()),
            Err(Error::InvalidLogicalManifest("array count"))
                | Err(Error::InvalidLogicalManifest(
                    "array count exceeds encoded input"
                ))
        ));
    }

    fn encode_with_invalid_edge_integer(pool_overflow: bool) -> Vec<u8> {
        let mut encoder = Encoder::new(Vec::new());
        encoder
            .array(6)
            .unwrap()
            .bytes(&[1; 32])
            .unwrap()
            .u8(NetworkId::Testnet as u8)
            .unwrap()
            .bytes(&[2; 32])
            .unwrap()
            .array(2)
            .unwrap();
        for index in 0_u8..2 {
            encoder
                .array(3)
                .unwrap()
                .u32(index.into())
                .unwrap()
                .bytes(&[index; 32])
                .unwrap()
                .bytes(&[index + 2; 32])
                .unwrap();
        }
        encoder
            .array(1)
            .unwrap()
            .array(3)
            .unwrap()
            .u32(0)
            .unwrap()
            .u32(0)
            .unwrap()
            .u32(2)
            .unwrap()
            .array(1)
            .unwrap()
            .array(6)
            .unwrap()
            .u32(0)
            .unwrap();
        if pool_overflow {
            encoder.u16(256).unwrap().u32(0).unwrap();
        } else {
            encoder
                .u8(PoolId::Orchard as u8)
                .unwrap()
                .u64(u32::MAX as u64 + 1)
                .unwrap();
        }
        encoder
            .u32(1)
            .unwrap()
            .u8(PoolId::Orchard as u8)
            .unwrap()
            .u32(0)
            .unwrap();
        encoder.into_writer()
    }

    #[test]
    fn rejects_pool_and_index_integer_overflow() {
        assert_eq!(
            LogicalSigningManifest::decode(&encode_with_invalid_edge_integer(true)),
            Err(Error::CborDecode)
        );
        assert_eq!(
            LogicalSigningManifest::decode(&encode_with_invalid_edge_integer(false)),
            Err(Error::CborDecode)
        );
    }
}
