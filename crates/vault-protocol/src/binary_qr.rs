//! Mode B Binary QR transport: Strict Protobuf + Fountain Code + Raw Binary QR,
//! plus an RFC 9285 Base45 string adapter for diagnostics/fallback.
//!
//! Security invariants:
//! - Every untrusted wire frame and decoded message body passes through
//!   [`crate::proto::strict::validate_strict_proto`] before `prost::Message::decode`.
//! - Every scalar and `fixed32` field uses explicit proto3 presence (`Option<T>`),
//!   so zero values and `0x00000000` CRC-32 checksums are always encoded on the
//!   wire and never silently elided.
//! - Cryptographic binding digests (`account_commitment`, `request_digest`,
//!   `round_digest`, `aggregate_review_hash`, and `pq_binding_signature`) remain
//!   computed over their independent domain-separated preimages in `hash_domains.rs`.

use crate::{
    AccountCommitment, AccountExport, ActionSignature, Error, MAX_ACTION_SIGNATURES,
    MAX_FRAGMENT_DATA_BYTES, MAX_SEQUENCE_NUMBER, Message, NetworkId, PoolId, RequestDigest,
    RequestId, ReviewHash, SESSION_TIMEOUT, SaplingProofKeyScope, ScopedSaplingProofKey,
    SeedFingerprint, SigningRequest, UrAdmissionLimits, UrMessageType,
    logical_manifest::LogicalOperationId,
    pq_keys::{AccountPqKeys, PQ_PROFILE_REGULAR, PQ_PUBLIC_KEY_BYTES, PQ_SCHEME_BONSAI},
    proto::{
        generated as pb,
        strict::{ProtoSchema, validate_strict_proto},
    },
    signing_round::{
        SigningRoundDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem, validate_response_shape,
    },
    validate_action_signatures,
};
use crc::{CRC_32_ISO_HDLC, Crc};
use prost::Message as _;
use std::collections::HashSet;
use std::ops::Deref;
use std::time::Duration;
#[cfg(test)]
use zeroize::Zeroize;
use zeroize::Zeroizing;

/// Owned sensitive frame payload that always erases its allocation on drop.
struct SensitivePayload {
    bytes: Zeroizing<Vec<u8>>,
}

impl SensitivePayload {
    fn new(bytes: Vec<u8>) -> Self {
        Self {
            bytes: Zeroizing::new(bytes),
        }
    }
}

impl Deref for SensitivePayload {
    type Target = [u8];

    fn deref(&self) -> &[u8] {
        &self.bytes
    }
}

#[cfg(test)]
impl Drop for SensitivePayload {
    fn drop(&mut self) {
        if !self.bytes.is_empty() {
            self.bytes.as_mut_slice().zeroize();
            let cleared = self.bytes.iter().all(|&b| b == 0);
            self.bytes.clear();
            tests::record_payload_cleanup(cleared);
        }
    }
}

struct DecodedQrFrame {
    kind: UrMessageType,
    sequence: u32,
    sequence_count: u32,
    message_length: u32,
    message_checksum: u32,
    payload: SensitivePayload,
    #[cfg(test)]
    frame_checksum: u32,
}

#[cfg(test)]
pub(crate) fn record_qr_frame_drop_cleanup(cleared: bool) {
    tests::record_qr_frame_cleanup(cleared);
}

/// Protocol version carried in `QRFrame.version`.
pub const BINARY_QR_VERSION: u32 = 1;

/// Maximum serialized byte size of a single binary `QRFrame` on the wire.
/// Leaves ample headroom for `MAX_FRAGMENT_DATA_BYTES` (1536) + protobuf frame header + CRC.
pub const MAX_BINARY_QR_FRAME_BYTES: usize = 2048;

const CRC: Crc<u32> = Crc::<u32>::new(&CRC_32_ISO_HDLC);

/// Tag byte for `QRFrame.frame_checksum` (field 8, wire type 5 = fixed32): `(8 << 3) | 5 = 0x45`.
const FRAME_CHECKSUM_TAG: u8 = (8 << 3) | 5;

/// O(1), zero-allocation classifier for a raw binary `QRFrame` prefix.
///
/// Because `QRFrame` strictly orders tags and requires `version = 1` (tag 1, varint: `0x08 0x01`)
/// followed by `type` (tag 2, varint: `0x10 <type>`), binary frames cannot collide with
/// ASCII `ur:` prefixes (`0x75 0x72 0x3A`) or Zcash addresses.
pub fn binary_qr_message_type(bytes: &[u8]) -> UrMessageType {
    if bytes.len() < 4 || bytes[0] != 0x08 || bytes[1] != 0x01 || bytes[2] != 0x10 {
        return UrMessageType::Unknown;
    }
    match bytes[3] {
        1 => UrMessageType::Account,
        2 => UrMessageType::RoundRequest,
        3 => UrMessageType::RoundResponse,
        _ => UrMessageType::Unknown,
    }
}

/// Returns `true` if `bytes` begins with the canonical `QRFrame` version-1 prefix (`0x08 0x01 0x10`).
pub fn is_binary_qr_frame_prefix(bytes: &[u8]) -> bool {
    bytes.len() >= 4 && bytes[0] == 0x08 && bytes[1] == 0x01 && bytes[2] == 0x10
}

fn ur_type_to_proto(kind: UrMessageType) -> Result<i32, Error> {
    match kind {
        UrMessageType::Account => Ok(pb::MessageType::Account as i32),
        UrMessageType::RoundRequest => Ok(pb::MessageType::SignRequest as i32),
        UrMessageType::RoundResponse => Ok(pb::MessageType::SignResponse as i32),
        UrMessageType::Unknown => Err(Error::InvalidUrType),
    }
}

fn proto_to_ur_type(value: i32) -> Result<UrMessageType, Error> {
    match pb::MessageType::try_from(value) {
        Ok(pb::MessageType::Account) => Ok(UrMessageType::Account),
        Ok(pb::MessageType::SignRequest) => Ok(UrMessageType::RoundRequest),
        Ok(pb::MessageType::SignResponse) => Ok(UrMessageType::RoundResponse),
        _ => Err(Error::UnsupportedRequest),
    }
}

// ---------------------------------------------------------------------------
// Domain <-> Strict Protobuf Body Conversion
// ---------------------------------------------------------------------------

/// Encodes a domain [`Message`] into its canonical Protobuf body bytes.
pub fn encode_message_proto(message: &Message) -> Result<Zeroizing<Vec<u8>>, Error> {
    match message {
        Message::AccountExport(account) => encode_account_proto(account),
        Message::SigningRoundRequest(request) => encode_request_proto(request),
        Message::SigningRoundResponse(response) => encode_response_proto(response),
    }
}

/// Decodes a canonical Protobuf body for `kind` into a validated domain [`Message`].
pub fn decode_message_proto(kind: UrMessageType, body: &[u8]) -> Result<Message, Error> {
    decode_message_proto_pending(kind, body, false)
}

/// Decodes a canonical Protobuf body with optional pending-Bonsai admission ceiling.
pub fn decode_message_proto_pending(
    kind: UrMessageType,
    body: &[u8],
    pending_bonsai: bool,
) -> Result<Message, Error> {
    let limits = if pending_bonsai {
        kind.codec_limits()
    } else {
        kind.admission()
    };
    if body.is_empty() || body.len() > limits.envelope_bytes {
        return Err(Error::EnvelopeTooLarge(body.len()));
    }
    match kind {
        UrMessageType::Account => {
            if body.len() > 2048 {
                return Err(Error::ResourceLimit);
            }
            validate_strict_proto(body, ProtoSchema::AccountExport)?;
            let mut raw = pb::AccountExport::decode(body).map_err(|_| Error::CborDecode)?;
            let result = decode_account_proto(&raw);
            raw.zeroize_sensitive();
            Ok(Message::AccountExport(result?))
        }
        UrMessageType::RoundRequest => {
            validate_strict_proto(body, ProtoSchema::SigningRequest)?;
            let mut raw = pb::SigningRequest::decode(body).map_err(|_| Error::CborDecode)?;
            let result = decode_request_proto(&raw);
            raw.zeroize_sensitive();
            Ok(Message::SigningRoundRequest(Box::new(result?)))
        }
        UrMessageType::RoundResponse => {
            validate_strict_proto(body, ProtoSchema::SigningResponse)?;
            let mut raw = pb::SigningResponse::decode(body).map_err(|_| Error::CborDecode)?;
            let result = decode_response_proto(&raw, body.len(), pending_bonsai);
            raw.zeroize_sensitive();
            Ok(Message::SigningRoundResponse(Box::new(result?)))
        }
        UrMessageType::Unknown => Err(Error::UnsupportedRequest),
    }
}

fn encode_account_proto(a: &AccountExport) -> Result<Zeroizing<Vec<u8>>, Error> {
    let (pq_keys, pq_binding_signature) = match &a.pq_keys {
        Some(keys) => {
            let sig = keys.binding_signature().ok_or(Error::CborShape)?.to_vec();
            let pb_keys = pb::PqKeys {
                scheme: Some(u32::from(PQ_SCHEME_BONSAI)),
                profile: Some(u32::from(PQ_PROFILE_REGULAR)),
                start_index: Some(0),
                public_keys: keys.public_keys().iter().map(|k| k.to_vec()).collect(),
            };
            (Some(pb_keys), Some(sig))
        }
        None => (None, None),
    };
    let mut msg = pb::AccountExport {
        network: Some(a.network as u32),
        account_index: Some(a.account_index),
        seed_fingerprint: Some(a.seed_fingerprint.as_bytes().to_vec()),
        canonical_ufvk: Some(a.canonical_ufvk.clone()),
        account_commitment: Some(a.account_commitment.as_bytes().to_vec()),
        display_name: a.display_name.clone(),
        pq_keys,
        pq_binding_signature,
    };
    let mut out = Zeroizing::new(Vec::with_capacity(msg.encoded_len()));
    let encode_res = msg.encode(&mut *out);
    msg.zeroize_sensitive();
    encode_res.map_err(|_| Error::CborEncode)?;
    if out.len() > 2048 {
        return Err(Error::EnvelopeTooLarge(out.len()));
    }
    Ok(out)
}

fn decode_account_proto(raw: &pb::AccountExport) -> Result<AccountExport, Error> {
    let network_u8 =
        u8::try_from(raw.network.ok_or(Error::CborShape)?).map_err(|_| Error::CborShape)?;
    let network = NetworkId::try_from(network_u8)?;
    let account_index = raw.account_index.ok_or(Error::CborShape)?;
    let fingerprint_bytes: [u8; 32] = raw
        .seed_fingerprint
        .as_deref()
        .ok_or(Error::CborShape)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: 32 })?;
    let ufvk = raw.canonical_ufvk.as_ref().ok_or(Error::CborShape)?.clone();
    let commitment_bytes: [u8; 32] = raw
        .account_commitment
        .as_deref()
        .ok_or(Error::CborShape)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: 32 })?;

    let mut account = AccountExport::new(
        network,
        account_index,
        SeedFingerprint(fingerprint_bytes),
        ufvk,
    )?;
    if account.account_commitment.as_bytes() != &commitment_bytes {
        return Err(Error::AccountCommitmentMismatch);
    }
    if let Some(name) = &raw.display_name {
        account = account.with_display_name(Some(name.clone()))?;
    }
    match (&raw.pq_keys, &raw.pq_binding_signature) {
        (Some(keys_pb), Some(sig_bytes)) => {
            if keys_pb.scheme != Some(u32::from(PQ_SCHEME_BONSAI))
                || keys_pb.profile != Some(u32::from(PQ_PROFILE_REGULAR))
                || keys_pb.start_index != Some(0)
            {
                return Err(Error::CborShape);
            }
            let mut public_keys = Vec::with_capacity(keys_pb.public_keys.len());
            for key in &keys_pb.public_keys {
                let fixed: [u8; PQ_PUBLIC_KEY_BYTES] =
                    key.as_slice()
                        .try_into()
                        .map_err(|_| Error::InvalidFixedLength {
                            expected: PQ_PUBLIC_KEY_BYTES,
                        })?;
                public_keys.push(fixed);
            }
            let sig: [u8; 64] = sig_bytes
                .as_slice()
                .try_into()
                .map_err(|_| Error::InvalidFixedLength { expected: 64 })?;
            let pq = AccountPqKeys::new(public_keys)?.with_binding_signature(sig);
            account = account.with_pq_keys(Some(pq));
        }
        (None, None) => {}
        _ => return Err(Error::CborShape),
    }
    Ok(account)
}

fn encode_request_proto(r: &SigningRoundRequest) -> Result<Zeroizing<Vec<u8>>, Error> {
    r.validate_for_encode()?;
    let mut msg = pb::SigningRequest {
        operation_id: Some(r.operation_id().as_bytes().to_vec()),
        network: Some(r.network() as u32),
        account_commitment: Some(r.account_commitment().as_bytes().to_vec()),
        children: r
            .children()
            .iter()
            .map(|c| pb::Transaction {
                ordinal: Some(c.ordinal()),
                request_id: Some(c.request().request_id.as_bytes().to_vec()),
                pczt: Some(c.request().pczt().to_vec()),
                request_digest: Some(c.request().request_digest.as_bytes().to_vec()),
            })
            .collect(),
    };
    let mut out = Zeroizing::new(Vec::with_capacity(msg.encoded_len()));
    let encode_res = msg.encode(&mut *out);
    msg.zeroize_sensitive();
    encode_res.map_err(|_| Error::CborEncode)?;
    if out.len() > UrMessageType::RoundRequest.admission().envelope_bytes {
        return Err(Error::EnvelopeTooLarge(out.len()));
    }
    Ok(out)
}

fn decode_request_proto(raw: &pb::SigningRequest) -> Result<SigningRoundRequest, Error> {
    let op_bytes: [u8; 32] = raw
        .operation_id
        .as_deref()
        .ok_or(Error::CborShape)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: 32 })?;
    let network_u8 =
        u8::try_from(raw.network.ok_or(Error::CborShape)?).map_err(|_| Error::CborShape)?;
    let network = NetworkId::try_from(network_u8)?;
    let account_bytes: [u8; 32] = raw
        .account_commitment
        .as_deref()
        .ok_or(Error::CborShape)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: 32 })?;
    let account = AccountCommitment::new(account_bytes);

    let mut children = Vec::new();
    children
        .try_reserve_exact(raw.children.len())
        .map_err(|_| Error::ResourceLimit)?;
    for child in &raw.children {
        let ordinal = child.ordinal.ok_or(Error::CborShape)?;
        let req_id: [u8; 32] = child
            .request_id
            .as_deref()
            .ok_or(Error::CborShape)?
            .try_into()
            .map_err(|_| Error::InvalidFixedLength { expected: 32 })?;
        let pczt = child.pczt.as_deref().ok_or(Error::CborShape)?.to_vec();
        let req_digest: [u8; 32] = child
            .request_digest
            .as_deref()
            .ok_or(Error::CborShape)?
            .try_into()
            .map_err(|_| Error::InvalidFixedLength { expected: 32 })?;

        let signing_req = SigningRequest::new(RequestId::new(req_id), network, account, pczt)?;
        if signing_req.request_digest != RequestDigest::new(req_digest) {
            return Err(Error::RequestDigestMismatch);
        }
        children.push(SigningRoundRequestChild::new(ordinal, signing_req));
    }

    SigningRoundRequest::new(
        LogicalOperationId::new(op_bytes),
        network,
        account,
        children,
    )
}

fn encode_response_proto(r: &SigningRoundResponse) -> Result<Zeroizing<Vec<u8>>, Error> {
    validate_response_shape(r)?;
    let mut msg = pb::SigningResponse {
        operation_id: Some(r.operation_id().as_bytes().to_vec()),
        network: Some(r.network() as u32),
        account_commitment: Some(r.account_commitment().as_bytes().to_vec()),
        round_digest: Some(r.round_digest().as_bytes().to_vec()),
        aggregate_review_hash: Some(r.aggregate_review_hash().as_bytes().to_vec()),
        children: r
            .children()
            .iter()
            .map(|c| pb::Member {
                signatures: c
                    .signatures()
                    .iter()
                    .map(|s| pb::Signature {
                        pool: Some(s.pool as u32),
                        action: Some(s.action_index),
                        signature: Some(s.signature.to_vec()),
                    })
                    .collect(),
            })
            .collect(),
        sapling_proof_keys: r
            .sapling_proof_keys()
            .iter()
            .map(|k| pb::ProofKey {
                scope: Some(k.scope() as u32),
                key: Some(k.key_bytes().to_vec()),
            })
            .collect(),
    };
    let mut out = Zeroizing::new(Vec::with_capacity(msg.encoded_len()));
    let encode_res = msg.encode(&mut *out);
    msg.zeroize_sensitive();
    encode_res.map_err(|_| Error::CborEncode)?;
    if out.len() > r.limit().bytes {
        return Err(Error::EnvelopeTooLarge(out.len()));
    }
    Ok(out)
}

fn decode_response_proto(
    raw: &pb::SigningResponse,
    body_len: usize,
    pending_bonsai: bool,
) -> Result<SigningRoundResponse, Error> {
    let op_bytes: [u8; 32] = raw
        .operation_id
        .as_deref()
        .ok_or(Error::CborShape)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: 32 })?;
    let network_u8 =
        u8::try_from(raw.network.ok_or(Error::CborShape)?).map_err(|_| Error::CborShape)?;
    let network = NetworkId::try_from(network_u8)?;
    let account_bytes: [u8; 32] = raw
        .account_commitment
        .as_deref()
        .ok_or(Error::CborShape)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: 32 })?;
    let round_digest_bytes: [u8; 32] = raw
        .round_digest
        .as_deref()
        .ok_or(Error::CborShape)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: 32 })?;
    let review_hash_bytes: [u8; 32] = raw
        .aggregate_review_hash
        .as_deref()
        .ok_or(Error::CborShape)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: 32 })?;

    let mut children = Vec::new();
    children
        .try_reserve_exact(raw.children.len())
        .map_err(|_| Error::ResourceLimit)?;
    for member in &raw.children {
        if member.signatures.is_empty() || member.signatures.len() > MAX_ACTION_SIGNATURES {
            return Err(Error::ActionSignatureCount(member.signatures.len()));
        }
        let mut sigs = Vec::new();
        sigs.try_reserve_exact(member.signatures.len())
            .map_err(|_| Error::ResourceLimit)?;
        for s in &member.signatures {
            let pool_u8 =
                u8::try_from(s.pool.ok_or(Error::CborShape)?).map_err(|_| Error::CborShape)?;
            let pool = PoolId::try_from(pool_u8)?;
            let action_index = s.action.ok_or(Error::CborShape)?;
            let sig_bytes = s.signature.as_deref().ok_or(Error::CborShape)?;
            if sig_bytes.len() != pool.signature_bytes() {
                return Err(Error::InvalidFixedLength {
                    expected: pool.signature_bytes(),
                });
            }
            sigs.push(ActionSignature {
                pool,
                action_index,
                signature: sig_bytes.into(),
            });
        }
        validate_action_signatures(&sigs)?;
        children.push(SigningRoundResponseItem::new(sigs));
    }

    let mut sapling_proof_keys = Vec::new();
    for pk in &raw.sapling_proof_keys {
        let scope_u8 =
            u8::try_from(pk.scope.ok_or(Error::CborShape)?).map_err(|_| Error::CborShape)?;
        let scope = SaplingProofKeyScope::try_from(scope_u8)?;
        let key_bytes = pk.key.as_deref().ok_or(Error::CborShape)?;
        sapling_proof_keys.push(ScopedSaplingProofKey::from_bytes(scope, key_bytes)?);
    }

    let value = SigningRoundResponse {
        pending_bonsai,
        operation_id: LogicalOperationId::new(op_bytes),
        network,
        account_commitment: AccountCommitment::new(account_bytes),
        round_digest: SigningRoundDigest::new(round_digest_bytes),
        aggregate_review_hash: ReviewHash(review_hash_bytes),
        children,
        sapling_proof_keys,
    };
    validate_response_shape(&value)?;
    if body_len > value.limit().bytes {
        return Err(Error::EnvelopeTooLarge(body_len));
    }
    Ok(value)
}

// ---------------------------------------------------------------------------
// QRFrame Binary Encoding / Decoding (with Explicit Zero-CRC Support)
// ---------------------------------------------------------------------------

fn encode_qr_frame(
    kind: UrMessageType,
    sequence: u32,
    sequence_count: u32,
    message_length: u32,
    message_checksum: u32,
    mut payload: Zeroizing<Vec<u8>>,
) -> Result<Zeroizing<Vec<u8>>, Error> {
    let proto_kind = ur_type_to_proto(kind)?;
    let mut prefix_frame = pb::QrFrame {
        version: Some(BINARY_QR_VERSION),
        r#type: Some(proto_kind),
        sequence: Some(sequence),
        sequence_count: Some(sequence_count),
        message_length: Some(message_length),
        message_checksum: Some(message_checksum),
        payload: Some(std::mem::take(&mut *payload)),
        frame_checksum: None,
    };
    let prefix_len = prefix_frame.encoded_len();
    let total_len = prefix_len.checked_add(5).ok_or(Error::UrEncode)?;
    if total_len > MAX_BINARY_QR_FRAME_BYTES {
        prefix_frame.zeroize_sensitive();
        return Err(Error::UrFragmentTooLarge(total_len));
    }
    let mut out = Zeroizing::new(Vec::with_capacity(total_len));
    let enc_res = prefix_frame.encode(&mut *out);
    prefix_frame.zeroize_sensitive();
    enc_res.map_err(|_| Error::UrEncode)?;

    let frame_crc = CRC.checksum(&out);
    out.push(FRAME_CHECKSUM_TAG);
    out.extend_from_slice(&frame_crc.to_le_bytes());
    Ok(out)
}

fn decode_and_verify_qr_frame(wire: &[u8]) -> Result<DecodedQrFrame, Error> {
    if wire.is_empty() || wire.len() > MAX_BINARY_QR_FRAME_BYTES {
        return Err(Error::UrFragmentTooLarge(wire.len()));
    }
    // Strict wire pre-validation before any prost allocation.
    validate_strict_proto(wire, ProtoSchema::QrFrame)?;

    // Field 8 (`frame_checksum`, fixed32) MUST be the final 5 bytes on the wire.
    if wire.len() < 5 || wire[wire.len() - 5] != FRAME_CHECKSUM_TAG {
        return Err(Error::InvalidUrFraming);
    }
    let expected_crc = u32::from_le_bytes(
        wire[wire.len() - 4..]
            .try_into()
            .map_err(|_| Error::InvalidUrFraming)?,
    );
    let actual_crc = CRC.checksum(&wire[..wire.len() - 5]);
    if actual_crc != expected_crc {
        return Err(Error::InvalidUrFraming);
    }

    // `pb::QrFrame` zeroizes `payload` on Drop, so any validation failure below
    // erases the decoded payload before returning.
    let mut frame = pb::QrFrame::decode(wire).map_err(|_| Error::InvalidUrFraming)?;
    if frame.version != Some(BINARY_QR_VERSION) {
        return Err(Error::UnsupportedRequest);
    }
    let kind = proto_to_ur_type(frame.r#type.ok_or(Error::InvalidUrFraming)?)?;
    // Require explicit presence of every field (0 values including 0x00000000 CRC are valid).
    let sequence = frame.sequence.ok_or(Error::InvalidUrFraming)?;
    let sequence_count = frame.sequence_count.ok_or(Error::InvalidUrFraming)?;
    let message_length = frame.message_length.ok_or(Error::InvalidUrFraming)?;
    let message_checksum = frame.message_checksum.ok_or(Error::InvalidUrFraming)?;
    let payload_len = frame
        .payload
        .as_deref()
        .ok_or(Error::InvalidUrFraming)?
        .len();
    let frame_checksum = frame.frame_checksum.ok_or(Error::InvalidUrFraming)?;

    if sequence == 0
        || sequence > MAX_SEQUENCE_NUMBER
        || sequence_count == 0
        || message_length == 0
        || payload_len == 0
        || payload_len > MAX_FRAGMENT_DATA_BYTES
    {
        return Err(Error::InvalidUrFraming);
    }
    if sequence_count == 1 && (sequence != 1 || payload_len != message_length as usize) {
        return Err(Error::InvalidUrFraming);
    }
    let payload = SensitivePayload::new(frame.payload.take().ok_or(Error::InvalidUrFraming)?);
    #[cfg(not(test))]
    let _ = frame_checksum;
    Ok(DecodedQrFrame {
        kind,
        sequence,
        sequence_count,
        message_length,
        message_checksum,
        payload,
        #[cfg(test)]
        frame_checksum,
    })
}

// ---------------------------------------------------------------------------
// Public Binary QR Fountain Encoder & Reassembler
// ---------------------------------------------------------------------------

/// Multi-part fountain encoder emitting Mode B binary Protobuf `QRFrame` bytes.
pub struct BinaryQrEncoder {
    kind: UrMessageType,
    body: Zeroizing<Vec<u8>>,
    message_length: u32,
    message_checksum: u32,
    fragment_length: usize,
    fragment_count: usize,
    next_sequence: u32,
}

impl BinaryQrEncoder {
    pub fn for_account(message: &Message) -> Result<Self, Error> {
        let Message::AccountExport(_) = message else {
            return Err(Error::InvalidUrType);
        };
        let body = encode_message_proto(message)?;
        let piece = body.len().max(1);
        Self::from_proto_body(UrMessageType::Account, body, piece)
    }

    pub fn for_account_multipart(
        message: &Message,
        max_fragment_len: usize,
    ) -> Result<Self, Error> {
        let Message::AccountExport(_) = message else {
            return Err(Error::InvalidUrType);
        };
        let body = encode_message_proto(message)?;
        Self::from_proto_body(UrMessageType::Account, body, max_fragment_len)
    }

    pub fn for_signing_round_request(
        request: &SigningRoundRequest,
        max_fragment_len: usize,
    ) -> Result<Self, Error> {
        let body = encode_request_proto(request)?;
        Self::from_proto_body(UrMessageType::RoundRequest, body, max_fragment_len)
    }

    pub fn for_signing_round_response(
        response: &SigningRoundResponse,
        max_fragment_len: usize,
    ) -> Result<Self, Error> {
        let body = encode_response_proto(response)?;
        Self::from_proto_body(UrMessageType::RoundResponse, body, max_fragment_len)
    }

    pub fn from_proto_body(
        kind: UrMessageType,
        body: Zeroizing<Vec<u8>>,
        max_fragment_len: usize,
    ) -> Result<Self, Error> {
        if body.is_empty() {
            return Err(Error::UrEncode);
        }
        if max_fragment_len == 0 || max_fragment_len > MAX_FRAGMENT_DATA_BYTES {
            return Err(Error::FragmentDataLimit(max_fragment_len));
        }
        let limits = kind.codec_limits();
        if body.len() > limits.envelope_bytes {
            return Err(Error::EnvelopeTooLarge(body.len()));
        }
        let fragment_count = body.len().div_ceil(max_fragment_len);
        if fragment_count > limits.source_parts as usize {
            return Err(Error::FragmentCountLimit(fragment_count as u32));
        }
        let fragment_length = if fragment_count == 1 {
            body.len()
        } else {
            body.len().div_ceil(fragment_count)
        };
        let message_length = u32::try_from(body.len()).map_err(|_| Error::UrEncode)?;
        let message_checksum = CRC.checksum(&body);
        Ok(Self {
            kind,
            body,
            message_length,
            message_checksum,
            fragment_length,
            fragment_count,
            next_sequence: 1,
        })
    }

    pub fn fragment_count(&self) -> usize {
        self.fragment_count
    }

    pub fn body_len(&self) -> usize {
        self.body.len()
    }

    /// Encodes the next sequential binary `QRFrame` (`1..=fragment_count`, then fountain repair frames).
    pub fn next_fragment_bytes(&mut self) -> Result<Zeroizing<Vec<u8>>, Error> {
        let seq = self.next_sequence;
        let frame = self.fragment_with_sequence_bytes(seq)?;
        self.next_sequence = seq.checked_add(1).ok_or(Error::UrEncode)?;
        Ok(frame)
    }

    /// Encodes a specific 1-based sequence frame as raw binary QR bytes.
    pub fn fragment_with_sequence_bytes(&self, sequence: u32) -> Result<Zeroizing<Vec<u8>>, Error> {
        if sequence == 0 || sequence > MAX_SEQUENCE_NUMBER {
            return Err(Error::UrEncode);
        }
        if self.fragment_count == 1 {
            if sequence != 1 {
                return Err(Error::UrEncode);
            }
            return encode_qr_frame(
                self.kind,
                1,
                1,
                self.message_length,
                self.message_checksum,
                Zeroizing::new(self.body.to_vec()),
            );
        }
        let seq_count = u32::try_from(self.fragment_count).map_err(|_| Error::UrEncode)?;
        let part_data = if sequence <= seq_count {
            let index = (sequence - 1) as usize;
            let start = index * self.fragment_length;
            let end = (start + self.fragment_length).min(self.body.len());
            let mut buf = Zeroizing::new(vec![0u8; self.fragment_length]);
            buf[..end - start].copy_from_slice(&self.body[start..end]);
            buf
        } else {
            let pieces = crate::fountain_indexes(
                sequence,
                seq_count,
                self.message_length,
                self.message_checksum,
            )?;
            let mut mixed = Zeroizing::new(vec![0u8; self.fragment_length]);
            for piece_idx in pieces {
                let start = piece_idx * self.fragment_length;
                let end = (start + self.fragment_length).min(self.body.len());
                for (dst, src) in mixed.iter_mut().zip(&self.body[start..end]) {
                    *dst ^= *src;
                }
            }
            mixed
        };
        encode_qr_frame(
            self.kind,
            sequence,
            seq_count,
            self.message_length,
            self.message_checksum,
            part_data,
        )
    }

    /// Thin RFC 9285 Base45 string encoding of the next frame (diagnostics / fallback).
    pub fn next_fragment_base45(&mut self) -> Result<Zeroizing<String>, Error> {
        let raw = self.next_fragment_bytes()?;
        Ok(Zeroizing::new(encode_base45(&raw)))
    }
}

/// Receive status for [`BinaryQrReassembler`].
#[derive(Debug, PartialEq, Eq)]
pub enum BinaryQrReceiveStatus {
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

#[derive(Clone, Copy, PartialEq, Eq)]
struct SessionMeta {
    kind: UrMessageType,
    sequence_count: u32,
    message_length: u32,
    message_checksum: u32,
    fragment_length: usize,
}

/// Bounded Mode B binary QR reassembler with strict Protobuf validation and fountain decoding.
pub struct BinaryQrReassembler {
    timed: bool,
    pending_bonsai: bool,
    expected_family: Option<UrMessageType>,
    limits: UrAdmissionLimits,
    started_at: Option<Duration>,
    last_now: Option<Duration>,
    attempts: usize,
    cumulative_bytes: usize,
    seen_sequences: HashSet<u32>,
    meta: Option<SessionMeta>,
    decoder: ur::fountain::Decoder,
}

impl BinaryQrReassembler {
    pub fn new() -> Self {
        Self::with_mode(true, None, false)
    }

    pub fn new_untimed() -> Self {
        Self::with_mode(false, None, false)
    }

    pub fn for_family(kind: UrMessageType, timed: bool, pending_bonsai: bool) -> Self {
        Self::with_mode(timed, Some(kind), pending_bonsai)
    }

    fn with_mode(
        timed: bool,
        expected_family: Option<UrMessageType>,
        pending_bonsai: bool,
    ) -> Self {
        let limits = match expected_family {
            Some(kind) if pending_bonsai => kind.codec_limits(),
            Some(kind) => kind.admission(),
            None => UrMessageType::RoundRequest.admission(),
        };
        Self {
            timed,
            pending_bonsai,
            expected_family,
            limits,
            started_at: None,
            last_now: None,
            attempts: 0,
            cumulative_bytes: 0,
            seen_sequences: HashSet::new(),
            meta: None,
            decoder: ur::fountain::Decoder::default(),
        }
    }

    pub fn reset(&mut self) {
        self.started_at = None;
        self.last_now = None;
        self.attempts = 0;
        self.cumulative_bytes = 0;
        self.seen_sequences.clear();
        self.meta = None;
        self.decoder = ur::fountain::Decoder::default();
    }

    /// Decodes a Base45-encoded binary `QRFrame` string and feeds it to [`Self::receive_bytes`].
    pub fn receive_base45(
        &mut self,
        encoded: &str,
        now: Duration,
    ) -> Result<BinaryQrReceiveStatus, Error> {
        let raw = Zeroizing::new(decode_base45(encoded)?);
        self.receive_bytes(&raw, now)
    }

    /// Ingests one raw binary `QRFrame` byte slice. Any error resets session state (fail-closed).
    pub fn receive_bytes(
        &mut self,
        wire: &[u8],
        now: Duration,
    ) -> Result<BinaryQrReceiveStatus, Error> {
        match self.receive_bytes_inner(wire, now) {
            Ok(status) => Ok(status),
            Err(err) => {
                self.reset();
                Err(err)
            }
        }
    }

    fn receive_bytes_inner(
        &mut self,
        wire: &[u8],
        now: Duration,
    ) -> Result<BinaryQrReceiveStatus, Error> {
        if let Some(prev) = self.last_now
            && now < prev
        {
            return Err(Error::ClockWentBackwards);
        }
        self.last_now = Some(now);
        if self.timed {
            let started = *self.started_at.get_or_insert(now);
            if now.saturating_sub(started) > SESSION_TIMEOUT {
                return Err(Error::SessionTimedOut);
            }
        }

        self.attempts = self
            .attempts
            .checked_add(1)
            .ok_or(Error::IngestAttemptLimit)?;
        if self.attempts > self.limits.ingest_attempts {
            return Err(Error::IngestAttemptLimit);
        }
        self.cumulative_bytes = self
            .cumulative_bytes
            .checked_add(wire.len())
            .ok_or(Error::CumulativeByteLimit)?;
        if self.cumulative_bytes > self.limits.cumulative_ur_bytes {
            return Err(Error::CumulativeByteLimit);
        }

        let decoded = decode_and_verify_qr_frame(wire)?;
        let kind = decoded.kind;
        if let Some(expected) = self.expected_family
            && kind != expected
        {
            return Err(Error::InvalidUrType);
        }
        let kind_limits = if self.pending_bonsai {
            kind.codec_limits()
        } else {
            kind.admission()
        };

        let sequence = decoded.sequence;
        let sequence_count = decoded.sequence_count;
        let message_length = decoded.message_length;
        let message_checksum = decoded.message_checksum;
        let payload = decoded.payload;

        if sequence_count > kind_limits.source_parts {
            return Err(Error::FragmentCountLimit(sequence_count));
        }
        if message_length as usize > kind_limits.envelope_bytes {
            return Err(Error::EnvelopeTooLarge(message_length as usize));
        }

        // Single-part fast path.
        if sequence_count == 1 {
            if self.meta.is_some() {
                return Err(Error::InvalidUrFraming);
            }
            if CRC.checksum(&payload) != message_checksum {
                return Err(Error::InvalidUrFraming);
            }
            let msg = decode_message_proto_pending(kind, &payload, self.pending_bonsai)?;
            self.reset();
            return Ok(BinaryQrReceiveStatus::Complete(msg));
        }

        // Multi-part fountain path.
        let meta = SessionMeta {
            kind,
            sequence_count,
            message_length,
            message_checksum,
            fragment_length: payload.len(),
        };
        if let Some(existing) = self.meta {
            if existing != meta {
                return Err(Error::InvalidUrFraming);
            }
        } else {
            self.meta = Some(meta);
        }

        if !self.seen_sequences.insert(sequence) {
            return Ok(BinaryQrReceiveStatus::Duplicate {
                unique_fragments: self.seen_sequences.len(),
                expected_fragments: sequence_count,
            });
        }
        if self.seen_sequences.len() > kind_limits.unique_fragments {
            return Err(Error::UniqueFragmentLimit);
        }

        // Feed the exact fountain part into `ur::fountain::Decoder` via its canonical CBOR part tuple.
        let cbor_part = crate::encode_fountain_part_sensitive(
            sequence,
            sequence_count,
            message_length,
            message_checksum,
            &payload,
        )?;
        let part: ur::fountain::Part =
            minicbor::decode(&cbor_part).map_err(|_| Error::InvalidUrFraming)?;
        self.decoder
            .receive(part)
            .map_err(|_| Error::InvalidUrFraming)?;

        if self.decoder.complete() {
            let reassembled = Zeroizing::new(
                self.decoder
                    .message()
                    .map_err(|_| Error::InvalidUrFraming)?
                    .ok_or(Error::InvalidUrFraming)?,
            );
            if reassembled.len() != message_length as usize
                || CRC.checksum(&reassembled) != message_checksum
            {
                return Err(Error::InvalidUrFraming);
            }
            let msg = decode_message_proto_pending(kind, &reassembled, self.pending_bonsai)?;
            self.reset();
            return Ok(BinaryQrReceiveStatus::Complete(msg));
        }

        Ok(BinaryQrReceiveStatus::Incomplete {
            unique_fragments: self.seen_sequences.len(),
            expected_fragments: sequence_count,
        })
    }
}

impl Default for BinaryQrReassembler {
    fn default() -> Self {
        Self::new()
    }
}

// ---------------------------------------------------------------------------
// Thin RFC 9285 Base45 Adapter (QR Alphanumeric, 8.25 bits/byte)
// ---------------------------------------------------------------------------

const BASE45_ALPHABET: &[u8; 45] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:";

fn base45_value(byte: u8) -> Option<u32> {
    match byte {
        b'0'..=b'9' => Some(u32::from(byte - b'0')),
        b'A'..=b'Z' => Some(u32::from(byte - b'A') + 10),
        b' ' => Some(36),
        b'$' => Some(37),
        b'%' => Some(38),
        b'*' => Some(39),
        b'+' => Some(40),
        b'-' => Some(41),
        b'.' => Some(42),
        b'/' => Some(43),
        b':' => Some(44),
        _ => None,
    }
}

/// Encodes arbitrary bytes into canonical RFC 9285 Base45 (QR Alphanumeric subset).
pub fn encode_base45(input: &[u8]) -> String {
    let mut out = String::with_capacity((input.len() / 2) * 3 + (input.len() % 2) * 2);
    for chunk in input.chunks(2) {
        if chunk.len() == 2 {
            let n = (u32::from(chunk[0]) << 8) | u32::from(chunk[1]);
            let c = n % 45;
            let d = (n / 45) % 45;
            let e = n / (45 * 45);
            out.push(BASE45_ALPHABET[c as usize] as char);
            out.push(BASE45_ALPHABET[d as usize] as char);
            out.push(BASE45_ALPHABET[e as usize] as char);
        } else {
            let n = u32::from(chunk[0]);
            let c = n % 45;
            let d = n / 45;
            out.push(BASE45_ALPHABET[c as usize] as char);
            out.push(BASE45_ALPHABET[d as usize] as char);
        }
    }
    out
}

/// Decodes RFC 9285 Base45 into bytes, rejecting invalid lengths, characters, and >65535 overflow.
pub fn decode_base45(input: &str) -> Result<Vec<u8>, Error> {
    let bytes = input.as_bytes();
    if bytes.len() % 3 == 1 {
        return Err(Error::InvalidUrFraming);
    }
    let mut out = Zeroizing::new(Vec::with_capacity(
        (bytes.len() / 3) * 2 + usize::from(bytes.len() % 3 == 2),
    ));
    for chunk in bytes.chunks(3) {
        if chunk.len() == 3 {
            let c = base45_value(chunk[0]).ok_or(Error::InvalidUrFraming)?;
            let d = base45_value(chunk[1]).ok_or(Error::InvalidUrFraming)?;
            let e = base45_value(chunk[2]).ok_or(Error::InvalidUrFraming)?;
            let n = c + d * 45 + e * 45 * 45;
            if n > 0xFFFF {
                return Err(Error::InvalidUrFraming);
            }
            out.push((n >> 8) as u8);
            out.push((n & 0xFF) as u8);
        } else {
            let c = base45_value(chunk[0]).ok_or(Error::InvalidUrFraming)?;
            let d = base45_value(chunk[1]).ok_or(Error::InvalidUrFraming)?;
            let n = c + d * 45;
            if n > 0xFF {
                return Err(Error::InvalidUrFraming);
            }
            out.push(n as u8);
        }
    }
    Ok(std::mem::take(&mut *out))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
    struct CleanupCounts {
        observed: usize,
        cleared: usize,
    }

    thread_local! {
        static PAYLOAD_CLEANUPS: Cell<CleanupCounts> = const { Cell::new(CleanupCounts { observed: 0, cleared: 0 }) };
        static QR_FRAME_CLEANUPS: Cell<CleanupCounts> = const { Cell::new(CleanupCounts { observed: 0, cleared: 0 }) };
    }

    pub(super) fn record_payload_cleanup(cleared: bool) {
        PAYLOAD_CLEANUPS.with(|counts| {
            let mut next = counts.get();
            next.observed += 1;
            if cleared {
                next.cleared += 1;
            }
            counts.set(next);
        });
    }

    pub(super) fn record_qr_frame_cleanup(cleared: bool) {
        QR_FRAME_CLEANUPS.with(|counts| {
            let mut next = counts.get();
            next.observed += 1;
            if cleared {
                next.cleared += 1;
            }
            counts.set(next);
        });
    }

    fn reset_cleanup_counts() {
        PAYLOAD_CLEANUPS.with(|c| c.set(CleanupCounts::default()));
        QR_FRAME_CLEANUPS.with(|c| c.set(CleanupCounts::default()));
    }

    fn payload_cleanups() -> CleanupCounts {
        PAYLOAD_CLEANUPS.with(Cell::get)
    }

    fn qr_frame_cleanups() -> CleanupCounts {
        QR_FRAME_CLEANUPS.with(Cell::get)
    }

    fn sample_account(with_pq: bool) -> Message {
        let mut account = AccountExport::new(
            NetworkId::Mainnet,
            0,
            SeedFingerprint([0x42; 32]),
            "uview1public-binary-qr-test-ufvk".to_owned(),
        )
        .unwrap()
        .with_display_name(Some("Primary Vault".to_owned()))
        .unwrap();
        if with_pq {
            let pq = AccountPqKeys::new(vec![[0xAB; PQ_PUBLIC_KEY_BYTES]])
                .unwrap()
                .with_binding_signature([0xCD; 64]);
            account = account.with_pq_keys(Some(pq));
        }
        Message::AccountExport(account)
    }

    fn sample_round_request(pczt_len: usize) -> SigningRoundRequest {
        let account = AccountCommitment::new([0x11; 32]);
        let req = SigningRequest::new(
            RequestId::new([0x22; 32]),
            NetworkId::Mainnet,
            account,
            vec![0x5A; pczt_len],
        )
        .unwrap();
        SigningRoundRequest::new(
            LogicalOperationId::new([0x33; 32]),
            NetworkId::Mainnet,
            account,
            vec![SigningRoundRequestChild::new(0, req)],
        )
        .unwrap()
    }

    fn sample_round_response(
        request: &SigningRoundRequest,
        with_sapling_pk: bool,
    ) -> SigningRoundResponse {
        let sig = ActionSignature {
            pool: if with_sapling_pk {
                PoolId::Sapling
            } else {
                PoolId::Orchard
            },
            action_index: 0,
            signature: [0x77; 64].into(),
        };
        let pks = if with_sapling_pk {
            vec![
                ScopedSaplingProofKey::from_bytes(SaplingProofKeyScope::External, &[0x99; 64])
                    .unwrap(),
            ]
        } else {
            vec![]
        };
        SigningRoundResponse::new_with_sapling_proof_keys(
            request,
            ReviewHash([0x88; 32]),
            vec![SigningRoundResponseItem::new(vec![sig])],
            pks,
        )
        .unwrap()
    }

    #[test]
    fn account_export_round_trips_plain_and_pq() {
        for with_pq in [false, true] {
            let msg = sample_account(with_pq);
            let mut enc = BinaryQrEncoder::for_account(&msg).unwrap();
            assert_eq!(enc.fragment_count(), 1);
            let frame = enc.next_fragment_bytes().unwrap();
            assert_eq!(binary_qr_message_type(&frame), UrMessageType::Account);

            let mut rx = BinaryQrReassembler::new_untimed();
            let status = rx.receive_bytes(&frame, Duration::ZERO).unwrap();
            let BinaryQrReceiveStatus::Complete(decoded) = status else {
                panic!("expected complete");
            };
            assert!(decoded == msg);
        }
    }

    #[test]
    fn multipart_fountain_recovers_dropped_first_frame_with_repair() {
        let req = sample_round_request(2400);
        let enc = BinaryQrEncoder::for_signing_round_request(&req, 600).unwrap();
        assert!(enc.fragment_count() >= 4);

        let mut rx = BinaryQrReassembler::for_family(UrMessageType::RoundRequest, false, false);
        let mut completed = None;
        // Intentionally drop sequence 1; deliver 2..=count then repair frames until complete.
        for seq in 2..=64u32 {
            let frame = enc.fragment_with_sequence_bytes(seq).unwrap();
            assert_eq!(binary_qr_message_type(&frame), UrMessageType::RoundRequest);
            if let BinaryQrReceiveStatus::Complete(msg) =
                rx.receive_bytes(&frame, Duration::ZERO).unwrap()
            {
                completed = Some(msg);
                break;
            }
        }
        let Message::SigningRoundRequest(decoded) = completed.expect("repair should complete")
        else {
            panic!("expected round request");
        };
        assert_eq!(*decoded, req);
    }

    #[test]
    fn signing_response_with_sapling_proof_key_round_trips() {
        let req = sample_round_request(128);
        let resp = sample_round_response(&req, true);
        let mut enc = BinaryQrEncoder::for_signing_round_response(&resp, 600).unwrap();
        let frame = enc.next_fragment_bytes().unwrap();
        assert_eq!(binary_qr_message_type(&frame), UrMessageType::RoundResponse);

        let mut rx = BinaryQrReassembler::for_family(UrMessageType::RoundResponse, false, false);
        let BinaryQrReceiveStatus::Complete(Message::SigningRoundResponse(decoded)) =
            rx.receive_bytes(&frame, Duration::ZERO).unwrap()
        else {
            panic!("expected round response");
        };
        assert_eq!(decoded.round_digest(), resp.round_digest());
        assert_eq!(decoded.sapling_proof_keys().len(), 1);
        assert_eq!(
            decoded.sapling_proof_keys()[0].scope(),
            SaplingProofKeyScope::External
        );
    }

    #[test]
    fn explicit_zero_crc_is_encoded_and_verified_without_elision() {
        // Construct a frame whose message_checksum is explicitly 0x00000000 and verify
        // that prost encodes it as 5 bytes (tag 0x35 + 4 zero bytes) instead of eliding it.
        let frame_bytes = encode_qr_frame(
            UrMessageType::Account,
            1,
            1,
            4,
            0x0000_0000,
            Zeroizing::new(vec![1, 2, 3, 4]),
        )
        .unwrap();
        let decoded = decode_and_verify_qr_frame(&frame_bytes).unwrap();
        assert_eq!(decoded.kind, UrMessageType::Account);
        assert_eq!(decoded.message_checksum, 0x0000_0000);
        assert_ne!(decoded.frame_checksum, 0);
    }

    #[test]
    fn strict_validator_rejects_unknown_duplicate_out_of_order_and_overlong_varints() {
        // 1. Unknown field tag (field 99 on QRFrame)
        let unknown = [0x08, 0x01, 0x98, 0x06, 0x01];
        assert!(matches!(
            validate_strict_proto(&unknown, ProtoSchema::QrFrame),
            Err(Error::CborShape)
        ));

        // 2. Duplicate singular field (version=1 twice)
        let duplicate = [0x08, 0x01, 0x08, 0x01];
        assert!(matches!(
            validate_strict_proto(&duplicate, ProtoSchema::QrFrame),
            Err(Error::NonCanonicalCbor)
        ));

        // 3. Out-of-order tags (field 2 before field 1)
        let out_of_order = [0x10, 0x01, 0x08, 0x01];
        assert!(matches!(
            validate_strict_proto(&out_of_order, ProtoSchema::QrFrame),
            Err(Error::NonCanonicalCbor)
        ));

        // 4. Overlong varint (version = 1 encoded as 0x81 0x00)
        let overlong = [0x08, 0x81, 0x00];
        assert!(matches!(
            validate_strict_proto(&overlong, ProtoSchema::QrFrame),
            Err(Error::NonCanonicalCbor)
        ));

        // 5. Corrupted 1-byte bitflip in QRFrame fails CRC check
        let msg = sample_account(false);
        let mut enc = BinaryQrEncoder::for_account(&msg).unwrap();
        let mut frame = enc.next_fragment_bytes().unwrap().to_vec();
        let mid = frame.len() / 2;
        frame[mid] ^= 0x01;
        assert!(decode_and_verify_qr_frame(&frame).is_err());
    }

    #[test]
    fn base45_rfc9285_vectors_and_frame_round_trip() {
        assert_eq!(encode_base45(b"AB"), "BB8");
        assert_eq!(encode_base45(b"Hello!!"), "%69 VD92EX0");
        assert_eq!(encode_base45(b"base-45"), "UJCLQE7W581");
        assert_eq!(encode_base45(b"ietf!"), "QED8WEX0");

        for (raw, b45) in [
            (&b"AB"[..], "BB8"),
            (&b"Hello!!"[..], "%69 VD92EX0"),
            (&b"base-45"[..], "UJCLQE7W581"),
            (&b"ietf!"[..], "QED8WEX0"),
        ] {
            assert_eq!(decode_base45(b45).unwrap(), raw);
        }

        // Invalid length (len % 3 == 1) and overflowing triplet (":::" > 65535) fail closed.
        assert!(decode_base45("A").is_err());
        assert!(decode_base45(":::").is_err());

        // Full AccountExport via Base45 adapter
        let msg = sample_account(true);
        let mut enc = BinaryQrEncoder::for_account(&msg).unwrap();
        let b45 = enc.next_fragment_base45().unwrap();
        let mut rx = BinaryQrReassembler::new_untimed();
        let BinaryQrReceiveStatus::Complete(decoded) =
            rx.receive_base45(&b45, Duration::ZERO).unwrap()
        else {
            panic!("expected complete");
        };
        assert!(decoded == msg);
    }

    #[test]
    fn extracted_payloads_and_invalid_frames_are_zeroized_on_every_exit() {
        // 1. Multipart signing response carrying a Sapling proof-generation key:
        //    normal parts, duplicate early return, and completion all zeroize extracted payloads.
        let req = sample_round_request(128);
        let resp = sample_round_response(&req, true);
        let enc = BinaryQrEncoder::for_signing_round_response(&resp, 100).unwrap();
        assert!(enc.fragment_count() >= 3);
        let f1 = enc.fragment_with_sequence_bytes(1).unwrap();
        let f2 = enc.fragment_with_sequence_bytes(2).unwrap();

        let mut rx = BinaryQrReassembler::for_family(UrMessageType::RoundResponse, false, false);
        reset_cleanup_counts();
        assert!(matches!(
            rx.receive_bytes(&f1, Duration::ZERO).unwrap(),
            BinaryQrReceiveStatus::Incomplete { .. }
        ));
        assert_eq!(
            payload_cleanups(),
            CleanupCounts {
                observed: 1,
                cleared: 1
            }
        );

        // Duplicate sequence early return still erases the extracted payload.
        reset_cleanup_counts();
        assert!(matches!(
            rx.receive_bytes(&f1, Duration::ZERO).unwrap(),
            BinaryQrReceiveStatus::Duplicate { .. }
        ));
        assert_eq!(
            payload_cleanups(),
            CleanupCounts {
                observed: 1,
                cleared: 1
            }
        );

        // Remaining frames complete cleanly and erase every extracted payload.
        reset_cleanup_counts();
        let mut completed = None;
        for seq in 2..=(enc.fragment_count() as u32 + 4) {
            let frame = enc.fragment_with_sequence_bytes(seq).unwrap();
            if let BinaryQrReceiveStatus::Complete(msg) =
                rx.receive_bytes(&frame, Duration::ZERO).unwrap()
            {
                completed = Some(msg);
                break;
            }
        }
        assert!(matches!(completed, Some(Message::SigningRoundResponse(_))));
        let stats = payload_cleanups();
        assert!(stats.observed >= 2);
        assert_eq!(stats.observed, stats.cleared);

        // 2. Resource-limit early returns (FragmentCountLimit & EnvelopeTooLarge) erase payload.
        let limits = UrMessageType::RoundResponse.admission();
        let too_many_parts = encode_qr_frame(
            UrMessageType::RoundResponse,
            1,
            limits.source_parts + 1,
            64,
            0x1234_5678,
            Zeroizing::new(vec![0xAB; 64]),
        )
        .unwrap();
        reset_cleanup_counts();
        assert!(matches!(
            rx.receive_bytes(&too_many_parts, Duration::ZERO),
            Err(Error::FragmentCountLimit(_))
        ));
        assert_eq!(
            payload_cleanups(),
            CleanupCounts {
                observed: 1,
                cleared: 1
            }
        );

        let too_large_envelope = encode_qr_frame(
            UrMessageType::RoundResponse,
            1,
            2,
            (limits.envelope_bytes as u32) + 1,
            0x1234_5678,
            Zeroizing::new(vec![0xCD; 64]),
        )
        .unwrap();
        reset_cleanup_counts();
        assert!(matches!(
            rx.receive_bytes(&too_large_envelope, Duration::ZERO),
            Err(Error::EnvelopeTooLarge(_))
        ));
        assert_eq!(
            payload_cleanups(),
            CleanupCounts {
                observed: 1,
                cleared: 1
            }
        );

        // 3. Family mismatch early return erases the extracted payload.
        let mut account_rx = BinaryQrReassembler::for_family(UrMessageType::Account, false, false);
        reset_cleanup_counts();
        assert!(matches!(
            account_rx.receive_bytes(&f2, Duration::ZERO),
            Err(Error::InvalidUrType)
        ));
        assert_eq!(
            payload_cleanups(),
            CleanupCounts {
                observed: 1,
                cleared: 1
            }
        );

        // 4. Decode-level validation failures erase the decoded `pb::QrFrame` payload on Drop.
        for bad_wire in [
            // sequence == 0 with valid CRC
            encode_qr_frame(
                UrMessageType::RoundResponse,
                0,
                2,
                64,
                0x1111_2222,
                Zeroizing::new(vec![0xEE; 32]),
            )
            .unwrap(),
            // sequence_count == 1 with mismatched message_length
            encode_qr_frame(
                UrMessageType::RoundResponse,
                1,
                1,
                100,
                0x1111_2222,
                Zeroizing::new(vec![0xEF; 32]),
            )
            .unwrap(),
        ] {
            reset_cleanup_counts();
            assert!(matches!(
                decode_and_verify_qr_frame(&bad_wire),
                Err(Error::InvalidUrFraming)
            ));
            assert_eq!(payload_cleanups(), CleanupCounts::default());
            assert_eq!(
                qr_frame_cleanups(),
                CleanupCounts {
                    observed: 1,
                    cleared: 1
                }
            );
        }
    }
}
