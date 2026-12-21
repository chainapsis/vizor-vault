//! Strict, zero-allocation Protobuf wire pre-validator.
//!
//! Runs BEFORE `prost::Message::decode` on every untrusted QR frame and message
//! body to enforce fail-closed invariants that standard proto3 decoders relax:
//! - Rejects unknown field numbers
//! - Rejects duplicate non-repeated fields
//! - Rejects out-of-order tags (tags must be strictly increasing for singular
//!   fields and contiguous / non-decreasing for repeated fields)
//! - Rejects non-canonical / overlong varints (e.g. `0x80 0x00` for `0`)
//! - Rejects disallowed wire types (including deprecated groups 3/4)
//! - Enforces recursion depth (<= 8), per-field byte limits, and container
//!   repetition ceilings before `prost` allocates.

use crate::{
    Error, MAX_ACTION_SIGNATURES, MAX_FRAGMENT_DATA_BYTES, MAX_PCZT_BYTES,
    MAX_SIGNING_ENVELOPE_BYTES, MAX_SIGNING_ROUND_MEMBERS, pq_keys::MAX_PQ_KEYS,
};

const MAX_DEPTH: u8 = 8;

const WIRE_VARINT: u64 = 0;
const WIRE_LEN: u64 = 2;
const WIRE_FIXED32: u64 = 5;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ProtoSchema {
    QrFrame,
    AccountExport,
    PqKeys,
    SigningRequest,
    Transaction,
    SigningResponse,
    Member,
    Signature,
    ProofKey,
}

#[derive(Clone, Copy)]
struct FieldSpec {
    wire_type: u64,
    repeated: bool,
    max_len: usize,
    max_count: usize,
    nested: Option<ProtoSchema>,
}

impl FieldSpec {
    const fn varint() -> Self {
        Self {
            wire_type: WIRE_VARINT,
            repeated: false,
            max_len: 0,
            max_count: 1,
            nested: None,
        }
    }

    const fn fixed32() -> Self {
        Self {
            wire_type: WIRE_FIXED32,
            repeated: false,
            max_len: 4,
            max_count: 1,
            nested: None,
        }
    }

    const fn bytes(max_len: usize) -> Self {
        Self {
            wire_type: WIRE_LEN,
            repeated: false,
            max_len,
            max_count: 1,
            nested: None,
        }
    }

    const fn repeated_bytes(max_len: usize, max_count: usize) -> Self {
        Self {
            wire_type: WIRE_LEN,
            repeated: true,
            max_len,
            max_count,
            nested: None,
        }
    }

    const fn message(nested: ProtoSchema, max_len: usize) -> Self {
        Self {
            wire_type: WIRE_LEN,
            repeated: false,
            max_len,
            max_count: 1,
            nested: Some(nested),
        }
    }

    const fn repeated_message(nested: ProtoSchema, max_len: usize, max_count: usize) -> Self {
        Self {
            wire_type: WIRE_LEN,
            repeated: true,
            max_len,
            max_count,
            nested: Some(nested),
        }
    }
}

impl ProtoSchema {
    fn field(self, number: u32) -> Option<FieldSpec> {
        match (self, number) {
            // QRFrame
            (Self::QrFrame, 1..=5) => Some(FieldSpec::varint()),
            (Self::QrFrame, 6 | 8) => Some(FieldSpec::fixed32()),
            (Self::QrFrame, 7) => Some(FieldSpec::bytes(MAX_FRAGMENT_DATA_BYTES)),

            // AccountExport
            (Self::AccountExport, 2 | 3) => Some(FieldSpec::varint()),
            (Self::AccountExport, 4 | 6) => Some(FieldSpec::bytes(32)),
            (Self::AccountExport, 5) => Some(FieldSpec::bytes(1024)),
            (Self::AccountExport, 21) => Some(FieldSpec::bytes(256)),
            (Self::AccountExport, 23) => Some(FieldSpec::message(Self::PqKeys, 1024)),
            (Self::AccountExport, 24) => Some(FieldSpec::bytes(64)),

            // PqKeys
            (Self::PqKeys, 1..=3) => Some(FieldSpec::varint()),
            (Self::PqKeys, 4) => Some(FieldSpec::repeated_bytes(40, MAX_PQ_KEYS)),

            // SigningRequest
            (Self::SigningRequest, 2 | 4) => Some(FieldSpec::bytes(32)),
            (Self::SigningRequest, 3) => Some(FieldSpec::varint()),
            (Self::SigningRequest, 9) => Some(FieldSpec::repeated_message(
                Self::Transaction,
                MAX_SIGNING_ENVELOPE_BYTES,
                MAX_SIGNING_ROUND_MEMBERS,
            )),

            // Transaction
            (Self::Transaction, 1) => Some(FieldSpec::varint()),
            (Self::Transaction, 2 | 4) => Some(FieldSpec::bytes(32)),
            (Self::Transaction, 3) => Some(FieldSpec::bytes(MAX_PCZT_BYTES)),

            // SigningResponse
            (Self::SigningResponse, 2 | 4 | 7 | 8) => Some(FieldSpec::bytes(32)),
            (Self::SigningResponse, 3) => Some(FieldSpec::varint()),
            (Self::SigningResponse, 10) => Some(FieldSpec::repeated_message(
                Self::Member,
                MAX_SIGNING_ENVELOPE_BYTES,
                MAX_SIGNING_ROUND_MEMBERS,
            )),
            (Self::SigningResponse, 11) => Some(FieldSpec::repeated_message(Self::ProofKey, 96, 2)),

            // Member
            (Self::Member, 1) => Some(FieldSpec::repeated_message(
                Self::Signature,
                crate::signing_limits::PQ_SIGNATURE_BYTES + 32,
                MAX_ACTION_SIGNATURES,
            )),

            // Signature
            (Self::Signature, 1 | 2) => Some(FieldSpec::varint()),
            (Self::Signature, 3) => {
                Some(FieldSpec::bytes(crate::signing_limits::PQ_SIGNATURE_BYTES))
            }

            // ProofKey
            (Self::ProofKey, 1) => Some(FieldSpec::varint()),
            (Self::ProofKey, 2) => Some(FieldSpec::bytes(64)),

            _ => None,
        }
    }
}

/// Validates that `bytes` is a strictly canonical Protobuf encoding of `schema`.
pub(crate) fn validate_strict_proto(bytes: &[u8], schema: ProtoSchema) -> Result<(), Error> {
    validate_message(bytes, schema, 1)
}

fn validate_message(bytes: &[u8], schema: ProtoSchema, depth: u8) -> Result<(), Error> {
    if depth > MAX_DEPTH {
        return Err(Error::ResourceLimit);
    }
    let mut pos = 0usize;
    let mut last_field: Option<u32> = None;
    let mut repeat_count: usize = 0;

    while pos < bytes.len() {
        let key = read_canonical_varint(bytes, &mut pos)?;
        let wire_type = key & 0x07;
        let field_u64 = key >> 3;
        let field_num = u32::try_from(field_u64).map_err(|_| Error::CborShape)?;
        if field_num == 0 {
            return Err(Error::CborShape);
        }

        let spec = schema.field(field_num).ok_or(Error::CborShape)?;
        if wire_type != spec.wire_type {
            return Err(Error::CborShape);
        }

        if let Some(prev) = last_field {
            if field_num < prev {
                return Err(Error::NonCanonicalCbor);
            }
            if field_num == prev {
                if !spec.repeated {
                    return Err(Error::NonCanonicalCbor);
                }
                repeat_count = repeat_count.checked_add(1).ok_or(Error::ResourceLimit)?;
                if repeat_count > spec.max_count {
                    return Err(Error::ResourceLimit);
                }
            } else {
                last_field = Some(field_num);
                repeat_count = 1;
            }
        } else {
            last_field = Some(field_num);
            repeat_count = 1;
        }

        match wire_type {
            WIRE_VARINT => {
                let value = read_canonical_varint(bytes, &mut pos)?;
                // All varints in our schema are uint32 / enum (<= u32::MAX).
                if value > u64::from(u32::MAX) {
                    return Err(Error::CborShape);
                }
            }
            WIRE_FIXED32 => {
                let end = pos.checked_add(4).ok_or(Error::ResourceLimit)?;
                if end > bytes.len() {
                    return Err(Error::CborDecode);
                }
                pos = end;
            }
            WIRE_LEN => {
                let len_u64 = read_canonical_varint(bytes, &mut pos)?;
                let len = usize::try_from(len_u64).map_err(|_| Error::ResourceLimit)?;
                if len > spec.max_len {
                    return Err(Error::ResourceLimit);
                }
                let end = pos.checked_add(len).ok_or(Error::ResourceLimit)?;
                let slice = bytes.get(pos..end).ok_or(Error::CborDecode)?;
                if let Some(nested) = spec.nested {
                    validate_message(slice, nested, depth + 1)?;
                }
                pos = end;
            }
            _ => return Err(Error::CborShape),
        }
    }

    Ok(())
}

/// Reads an unsigned LEB128 varint and rejects non-canonical (overlong) forms.
fn read_canonical_varint(bytes: &[u8], pos: &mut usize) -> Result<u64, Error> {
    let mut value: u64 = 0;
    let mut shift: u32 = 0;
    let start = *pos;

    loop {
        let byte = *bytes.get(*pos).ok_or(Error::CborDecode)?;
        *pos += 1;
        let len = *pos - start;
        if len > 10 {
            return Err(Error::NonCanonicalCbor);
        }
        // 10th byte may only carry bit 0 (value <= 1) for a 64-bit unsigned int.
        if len == 10 && byte > 1 {
            return Err(Error::NonCanonicalCbor);
        }
        let low = u64::from(byte & 0x7F);
        // Overlong encoding: multi-byte varint whose final byte is 0x00.
        if (byte & 0x80) == 0 {
            if len > 1 && low == 0 {
                return Err(Error::NonCanonicalCbor);
            }
            value |= low << shift;
            return Ok(value);
        }
        value |= low << shift;
        shift += 7;
    }
}
